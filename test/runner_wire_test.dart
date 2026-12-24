import 'dart:convert';
import 'dart:typed_data';

import 'package:checked_json/checked_json.dart' show JsonValue;
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_executor/is_executor.dart' as executor;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';
import 'package:is_program_driver/src/routed_results.dart';
import 'package:is_program_driver/src/runner_wire.dart';
import 'package:is_program_request_vocabulary/is_program_request_vocabulary.dart';
import 'package:is_relative_path_vocabulary/is_relative_path_vocabulary.dart';
import 'package:test/test.dart';

final git = ProgramName.parse('git')!;
final folder = ProgramsFolder.parse('/opt/programs')!;
final gitFile = folder.fileFor(git);
final docx = MediaType.parse(
  'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
)!;

/// The first four bytes of a zip, which is what a .docx is.
final zipHead = Uint8List.fromList([0x50, 0x4b, 3, 4]);

/// Each line as the runner's socket carries it, so a change to the bytes
/// shows here. The driver and the runner both write and read them, from
/// one release. Keys come in sorted order, as checked_json writes them.
const lines = (
  runRequest:
      '{"kind":"run","programToRun":{"args":{"args":["status","--short"],'
      r'"inFolder":"a/b","stdin":{"kind":"text","text":"é\n"}},'
      '"file":"/opt/programs/git"},"route":{"kind":"outcome"},'
      '"timeLimit":30}',
  runRequestRoot:
      '{"kind":"run","programToRun":{"args":{"args":[],"inFolder":"",'
      '"stdin":{"kind":"none"}},"file":"/opt/programs/git"},'
      '"route":{"kind":"outcome"}}',
  runRequestFetched:
      '{"fetchedFile":"UEsDBA==","kind":"run","programToRun":{"args":{'
      '"args":[],"inFolder":"","stdin":{"kind":"fetchedFile","sha256":'
      '"8dcc7e601606217f3b754766511182a916b17e9a26a94c9d887104eba92e9bb2"}},'
      '"file":"/opt/programs/git"},"route":{"contentType":'
      '"application/vnd.openxmlformats-officedocument.wordprocessingml.document",'
      '"kind":"builtFile","mostBytes":1000}}',
  listRequest: '{"kind":"list"}',
  reportedStdout:
      '{"kind":"reported","progress":{"channel":"stdout","kind":"printed",'
      r'"text":"hi\n"}}',
  reportedStderr:
      '{"kind":"reported","progress":{"channel":"stderr","kind":"printed",'
      '"text":"oops"}}',
  finishedExited:
      '{"kind":"finished","outcome":{"kind":"ran","output":{"exitCode":0,'
      '"kind":"exited","stderr":"","stdout":"a"}}}',
  finishedKilled:
      '{"kind":"finished","outcome":{"kind":"ran","output":{"kind":"killed",'
      '"stderr":"b","stdout":"","why":"timed out after 600s"}}}',
  finishedNothingRan:
      '{"kind":"finished","outcome":{"kind":"nothingRan",'
      '"why":"not a start: x"}}',
  finishedStopped:
      '{"kind":"finished","outcome":{"kind":"stoppedPartway","why":"lost"}}',
  routedExited:
      '{"kind":"finishedRouted","outcome":{"kind":"ran","output":{'
      '"exitCode":0,"kind":"exited","stderr":"","stdout":"UEsDBA=="}}}',
  routedKilled:
      '{"kind":"finishedRouted","outcome":{"kind":"ran","output":{'
      '"kind":"killed","stderr":"x","why":"timed out after 30s"}}}',
  installed: '{"folder":"/opt/programs","programs":["dart","git","sh"]}',
);

/// A run request's JSON with [args] and [route], for refusals that must
/// fail for their own reason, not a missing route.
Map<String, Object?> runJson({
  Object? file = '/opt/programs/git',
  Map<String, Object?> args = const {
    'args': <String>[],
    'stdin': {'kind': 'none'},
    'inFolder': '',
  },
  Map<String, Object?> extra = const {},
}) => {
  'kind': 'run',
  'programToRun': {'file': file, 'args': args},
  'route': {'kind': 'outcome'},
  ...extra,
};

void main() {
  final runRequest = RunFileRequest.of(
    gitFile,
    Args.parse(
      ['status', '--short'],
      stdin: TextStdin.parse('é\n')!,
      inFolder: RelativePath.parse('a/b')!,
    )!,
    fetched: null,
    route: const StdoutToOutcome(),
    timeLimit: RunTimeLimit.of(const Duration(seconds: 30)),
  )!;
  final fetchedArgs = Args.parse(
    [],
    stdin: FetchedFileStdin(ObjectId.of(zipHead)),
  )!;
  final fetchedRequest = RunFileRequest.of(
    gitFile,
    fetchedArgs,
    fetched: zipHead,
    route: StdoutToBuiltFile.upTo(1000, docx)!,
    timeLimit: null,
  )!;
  final replies = <String, RunnerReply>{
    lines.reportedStdout: const Reported(Printed(Channel.stdout, 'hi\n')),
    lines.reportedStderr: const Reported(Printed(Channel.stderr, 'oops')),
    lines.finishedExited: const Finished(
      Ran(Exited(0, output: (stdout: 'a', stderr: ''))),
    ),
    lines.finishedKilled: const Finished(
      Ran(Killed('timed out after 600s', output: (stdout: '', stderr: 'b'))),
    ),
    lines.finishedNothingRan: const Finished(NothingRan('not a start: x')),
    lines.finishedStopped: const Finished(
      StoppedPartway(why: 'lost', done: null),
    ),
    lines.routedExited: FinishedRouted(
      Ran(RoutedExited(0, zipHead, stderr: '')),
    ),
    lines.routedKilled: const FinishedRouted(
      Ran(RoutedKilled('timed out after 30s', stderr: 'x')),
    ),
  };

  group('writes these bytes', () {
    test('a run request', () {
      expect(jsonEncode(runRequest.toJson()), lines.runRequest);
      expect(
        jsonEncode(
          RunFileRequest.of(
            gitFile,
            Args.parse([])!,
            fetched: null,
            route: const StdoutToOutcome(),
            timeLimit: null,
          )!.toJson(),
        ),
        lines.runRequestRoot,
      );
    });

    test('a fetched file\'s bytes, as base64, only with a fetched stdin', () {
      expect(jsonEncode(fetchedRequest.toJson()), lines.runRequestFetched);
    });

    test('a list request', () {
      expect(
        jsonEncode(const ListInstalledRequest().toJson()),
        lines.listRequest,
      );
    });

    test('every reply', () {
      for (final MapEntry(key: line, value: reply) in replies.entries) {
        expect(jsonEncode(reply.toJson()), line);
      }
    });

    test('the folder and the names, sorted', () {
      expect(
        jsonEncode(
          installedToJson((
            folder: folder,
            programs: {
              ProgramName.parse('sh')!,
              git,
              ProgramName.parse('dart')!,
            },
          )),
        ),
        lines.installed,
      );
    });
  });

  group('reads them back', () {
    test('a run request', () {
      final read = RunnerRequest.fromJson(JsonValue.decode(lines.runRequest));
      expect(jsonEncode(read.toJson()), lines.runRequest);
      read as RunFileRequest;
      expect(read.timeLimit?.seconds, 30);
      expect(read.input, isA<executor.TextInput>());
      final root = RunnerRequest.fromJson(
        JsonValue.decode(lines.runRequestRoot),
      );
      expect(root, isA<RunFileRequest>());
      root as RunFileRequest;
      expect(root.args.inFolder, RelativePath.root);
      expect(root.timeLimit, isNull);
      expect(root.input, isA<executor.NoInput>());
    });

    test('a fetched file\'s bytes, as what the program reads', () {
      final read = RunnerRequest.fromJson(
        JsonValue.decode(lines.runRequestFetched),
      );
      read as RunFileRequest;
      expect(
        read.input,
        isA<executor.ByteInput>().having((i) => i.bytes, 'bytes', zipHead),
      );
      expect(
        read.route,
        isA<StdoutToBuiltFile>().having((r) => r.mostBytes, 'mostBytes', 1000),
      );
    });

    test('a list request', () {
      expect(
        RunnerRequest.fromJson(JsonValue.decode(lines.listRequest)),
        isA<ListInstalledRequest>(),
      );
    });

    test('every reply, back to the same bytes', () {
      for (final line in replies.keys) {
        expect(
          jsonEncode(RunnerReply.fromJson(JsonValue.decode(line)).toJson()),
          line,
        );
      }
    });

    test('a stop with what was done unknown, as unknown', () {
      final reply = RunnerReply.fromJson(
        JsonValue.decode(lines.finishedStopped),
      );
      final stopped = (reply as Finished).outcome as StoppedPartway<RunResult>;
      expect(stopped.done, isNull);
    });

    test('the folder and the names', () {
      final read = installedFromJson(JsonValue.decode(lines.installed));
      expect(read.folder, folder);
      expect(read.programs, {
        git,
        ProgramName.parse('sh')!,
        ProgramName.parse('dart')!,
      });
    });
  });

  group('refuses', () {
    void refused(Object? Function() read) =>
        expect(read, throwsA(isA<FormatException>()));

    RunnerRequest request(Object? json) =>
        RunnerRequest.fromJson(JsonValue.parse(json));
    RunnerReply reply(Object? json) =>
        RunnerReply.fromJson(JsonValue.parse(json));
    Installed installed(Object? json) =>
        installedFromJson(JsonValue.parse(json));

    test('a request that is not one', () {
      refused(() => request(<String, Object?>{}));
      refused(() => request(['run']));
      refused(() => request({'kind': 'delete'}));
    });

    test('a field a request does not have', () {
      refused(() => request({'kind': 'list', 'all': true}));
      refused(() => request(runJson(extra: {'as': 'root'})));
      refused(
        () => request({
          ...runJson(),
          'programToRun': {
            'file': '/opt/programs/git',
            'args': {
              'args': <String>[],
              'stdin': {'kind': 'none'},
              'inFolder': '',
            },
            'as': 'root',
          },
        }),
      );
    });

    test('a run with no route', () {
      refused(() => request({...runJson()}..remove('route')));
    });

    test('a file that is not a clean absolute path', () {
      for (final file in ['sh', '/opt/../bin/sh', '/opt/programs/']) {
        refused(() => request(runJson(file: file)));
      }
    });

    test('a folder outside the root', () {
      refused(
        () => request(
          runJson(
            args: {
              'args': <String>[],
              'stdin': {'kind': 'none'},
              'inFolder': '/etc',
            },
          ),
        ),
      );
    });

    test(
      'fetched bytes with no fetched stdin, or a fetched stdin with none',
      () {
        // The control: the same request with no bytes reads.
        expect(request(runJson()), isA<RunFileRequest>());
        refused(() => request(runJson(extra: {'fetchedFile': 'UEsDBA=='})));
        final fetchedArgsJson = {
          'args': <String>[],
          'stdin': {'kind': 'fetchedFile', 'sha256': ObjectId.of(zipHead).hex},
          'inFolder': '',
        };
        refused(() => request(runJson(args: fetchedArgsJson)));
        expect(
          RunFileRequest.of(
            gitFile,
            Args.parse([])!,
            fetched: zipHead,
            route: const StdoutToOutcome(),
            timeLimit: null,
          ),
          isNull,
        );
        expect(
          RunFileRequest.of(
            gitFile,
            fetchedArgs,
            fetched: null,
            route: StdoutToBuiltFile.upTo(1000, docx)!,
            timeLimit: null,
          ),
          isNull,
        );
      },
    );

    test('fetched bytes that are not base64', () {
      refused(
        () => request(
          runJson(
            args: {
              'args': <String>[],
              'stdin': {
                'kind': 'fetchedFile',
                'sha256': ObjectId.of(zipHead).hex,
              },
              'inFolder': '',
            },
            extra: {'fetchedFile': 'not base64!'},
          ),
        ),
      );
    });

    test('a time limit that is not a positive whole second', () {
      refused(() => request(runJson(extra: {'timeLimit': 0})));
      refused(() => request(runJson(extra: {'timeLimit': -5})));
      refused(() => request(runJson(extra: {'timeLimit': 'soon'})));
    });

    test('a reply of an unknown kind or channel', () {
      refused(() => reply({'kind': 'progress'}));
      refused(
        () => reply({
          'kind': 'reported',
          'progress': {'kind': 'printed', 'channel': 'stdlog', 'text': ''},
        }),
      );
      refused(
        () => reply({
          'kind': 'reported',
          'progress': {'kind': 'reply', 'channel': 'stdout', 'text': ''},
        }),
      );
    });

    test('a finished run whose done is written as null', () {
      refused(
        () => reply({
          'kind': 'finished',
          'outcome': {'kind': 'stoppedPartway', 'why': 'lost', 'done': null},
        }),
      );
    });

    test('a name listed twice, a list that is not one, or no clean folder', () {
      Map<String, Object?> listing(Object? folder, Object? programs) => {
        'folder': folder,
        'programs': programs,
      };
      refused(() => installed(listing('/opt/programs', ['git', 'git'])));
      refused(() => installed(listing('/opt/programs', 'git')));
      refused(() => installed(listing('/opt/programs', ['a b'])));
      refused(() => installed(listing('programs', ['git'])));
      refused(() => installed(['git']));
      refused(
        () => installed({
          ...listing('/opt/programs', ['git']),
          'as': 'root',
        }),
      );
    });

    test('a line with a key named twice', () {
      // Kept last-wins, this line would be a valid Finished, as the control
      // shows, so only the refusal of the repeated key can fail it.
      const outcome = '"outcome":{"kind":"nothingRan","why":"x"}';
      expect(
        RunnerReply.fromJson(JsonValue.decode('{"kind":"finished",$outcome}')),
        isA<Finished>(),
      );
      refused(
        () => RunnerReply.fromJson(
          JsonValue.decode('{"kind":"reported","kind":"finished",$outcome}'),
        ),
      );
    });
  });
}
