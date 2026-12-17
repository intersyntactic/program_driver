import 'dart:convert';

import 'package:checked_json/checked_json.dart' show JsonValue;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';
import 'package:is_program_driver/src/runner_wire.dart';
import 'package:is_program_request_vocabulary/is_program_request_vocabulary.dart';
import 'package:is_relative_path_vocabulary/is_relative_path_vocabulary.dart';
import 'package:test/test.dart';

final git = ProgramName.parse('git')!;

/// Each line as the runner's socket carries it, so a change to the bytes
/// shows here. The driver and the runner both write and read them, from
/// one release. Keys come in sorted order, as checked_json writes them.
const lines = (
  runRequest:
      '{"kind":"run","programToRun":{"args":{"args":["status","--short"],'
      r'"inFolder":"a/b","stdin":"é\n"},"program":"git"}}',
  runRequestRoot:
      '{"kind":"run","programToRun":{"args":{"args":[],"inFolder":"",'
      '"stdin":null},"program":"git"}}',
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
  names: '["dart","git","sh"]',
);

void main() {
  final runRequest = RunProgramRequest(
    git,
    Args(
      ['status', '--short'],
      stdin: 'é\n',
      inFolder: RelativePath.parse('a/b')!,
    ),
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
        jsonEncode(RunProgramRequest(git, const Args([])).toJson()),
        lines.runRequestRoot,
      );
    });

    test('a list request', () {
      expect(
        jsonEncode(const ListInstalledProgramsRequest().toJson()),
        lines.listRequest,
      );
    });

    test('every reply', () {
      for (final MapEntry(key: line, value: reply) in replies.entries) {
        expect(jsonEncode(reply.toJson()), line);
      }
    });

    test('the names, sorted', () {
      expect(
        jsonEncode(
          programNamesToJson({
            ProgramName.parse('sh')!,
            git,
            ProgramName.parse('dart')!,
          }),
        ),
        lines.names,
      );
    });
  });

  group('reads them back', () {
    test('a run request', () {
      final read = programRequestFromJson(JsonValue.decode(lines.runRequest));
      expect(jsonEncode(read.toJson()), lines.runRequest);
      final root = programRequestFromJson(
        JsonValue.decode(lines.runRequestRoot),
      );
      expect(root, isA<RunProgramRequest>());
      expect((root as RunProgramRequest).args.inFolder, RelativePath.root);
    });

    test('a list request', () {
      expect(
        programRequestFromJson(JsonValue.decode(lines.listRequest)),
        isA<ListInstalledProgramsRequest>(),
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

    test('the names', () {
      expect(programNamesFromJson(JsonValue.decode(lines.names)), {
        git,
        ProgramName.parse('sh')!,
        ProgramName.parse('dart')!,
      });
    });
  });

  group('refuses', () {
    void refused(Object? Function() read) =>
        expect(read, throwsA(isA<FormatException>()));

    ProgramRequest request(Object? json) =>
        programRequestFromJson(JsonValue.parse(json));
    RunnerReply reply(Object? json) =>
        RunnerReply.fromJson(JsonValue.parse(json));
    Set<ProgramName> names(Object? json) =>
        programNamesFromJson(JsonValue.parse(json));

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
            'program': 'git',
            'args': {'args': <String>[], 'stdin': null, 'inFolder': ''},
            'as': 'root',
          },
        }),
      );
    });

    test('a program name holding a slash', () {
      refused(
        () => request({
          'kind': 'run',
          'programToRun': {
            'program': '/bin/sh',
            'args': {'args': <String>[], 'stdin': null, 'inFolder': ''},
          },
        }),
      );
    });

    test('a folder outside the root', () {
      refused(
        () => request({
          'kind': 'run',
          'programToRun': {
            'program': 'git',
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

    test('a name listed twice, or a list that is not one', () {
      refused(() => names(['git', 'git']));
      refused(() => names('git'));
      refused(() => names(['a b']));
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
