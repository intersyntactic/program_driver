import 'dart:convert';

import 'package:checked_json/checked_json.dart' show JsonValue;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';
import 'package:is_program_driver/src/runner_wire.dart';
import 'package:is_program_request_vocabulary/is_program_request_vocabulary.dart';
import 'package:is_relative_path_vocabulary/is_relative_path_vocabulary.dart';
import 'package:test/test.dart';

final git = ProgramName.parse('git')!;
final folder = ProgramsFolder.parse('/opt/programs')!;
final gitFile = folder.fileFor(git);

/// Each line as the runner's socket carries it, so a change to the bytes
/// shows here. The driver and the runner both write and read them, from
/// one release. Keys come in sorted order, as checked_json writes them.
const lines = (
  runRequest:
      '{"kind":"run","programToRun":{"args":{"args":["status","--short"],'
      r'"inFolder":"a/b","stdin":"é\n"},"file":"/opt/programs/git"}}',
  runRequestRoot:
      '{"kind":"run","programToRun":{"args":{"args":[],"inFolder":"",'
      '"stdin":null},"file":"/opt/programs/git"}}',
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
  installed: '{"folder":"/opt/programs","programs":["dart","git","sh"]}',
);

void main() {
  final runRequest = RunFileRequest(
    gitFile,
    Args.parse(
      ['status', '--short'],
      stdin: 'é\n',
      inFolder: RelativePath.parse('a/b')!,
    )!,
  );
  final replies = <String, RunnerReply>{
    lines.reportedStdout: const Reported(Printed(Channel.stdout, 'hi\n')),
    lines.reportedStderr: const Reported(Printed(Channel.stderr, 'oops')),
    lines.finishedExited: const Finished(
      Ran(Exited(0, stdout: 'a', stderr: '')),
    ),
    lines.finishedKilled: const Finished(
      Ran(Killed('timed out after 600s', stdout: '', stderr: 'b')),
    ),
    lines.finishedNothingRan: const Finished(NothingRan('not a start: x')),
    lines.finishedStopped: const Finished(
      StoppedPartway(why: 'lost', done: null),
    ),
  };

  group('writes these bytes', () {
    test('a run request', () {
      expect(jsonEncode(runRequest.toJson()), lines.runRequest);
      expect(
        jsonEncode(RunFileRequest(gitFile, Args.parse([])!).toJson()),
        lines.runRequestRoot,
      );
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
      final root = RunnerRequest.fromJson(
        JsonValue.decode(lines.runRequestRoot),
      );
      expect(root, isA<RunFileRequest>());
      expect((root as RunFileRequest).args.inFolder, RelativePath.root);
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
      refused(
        () => request({
          'kind': 'run',
          'programToRun': {
            'file': '/opt/programs/git',
            'args': {'args': <String>[], 'stdin': null, 'inFolder': ''},
            'as': 'root',
          },
        }),
      );
    });

    test('a file that is not a clean absolute path', () {
      for (final file in ['sh', '/opt/../bin/sh', '/opt/programs/']) {
        refused(
          () => request({
            'kind': 'run',
            'programToRun': {
              'file': file,
              'args': {'args': <String>[], 'stdin': null, 'inFolder': ''},
            },
          }),
        );
      }
    });

    test('a folder outside the root', () {
      refused(
        () => request({
          'kind': 'run',
          'programToRun': {
            'file': '/opt/programs/git',
            'args': {'args': <String>[], 'stdin': null, 'inFolder': '/etc'},
          },
        }),
      );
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
