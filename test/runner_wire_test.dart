import 'dart:convert';

import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';
import 'package:is_program_driver/src/runner_wire.dart';
import 'package:is_program_request_vocabulary/is_program_request_vocabulary.dart';
import 'package:is_relative_path_vocabulary/is_relative_path_vocabulary.dart';
import 'package:test/test.dart';

final git = ProgramName.parse('git')!;

/// Each line as is_program_request_vocabulary 0.1 and is_outcome_vocabulary
/// 0.1 encoded it, printed by those packages' own encoders. A caller still
/// on them (the airlock, until the cutover) sends and reads exactly these.
const version01 = (
  runRequest:
      '{"kind":"run","programToRun":{"program":"git","args":{"args":'
      r'["status","--short"],"stdin":"é\n","inFolder":"a/b"}}}',
  runRequestRoot:
      '{"kind":"run","programToRun":{"program":"git","args":{"args":[],'
      '"stdin":null,"inFolder":""}}}',
  listRequest: '{"kind":"list"}',
  reportedStdout:
      '{"kind":"reported","progress":{"kind":"printed","channel":"stdout",'
      r'"text":"hi\n"}}',
  reportedStderr:
      '{"kind":"reported","progress":{"kind":"printed","channel":"stderr",'
      '"text":"oops"}}',
  finishedExited:
      '{"kind":"finished","outcome":{"kind":"ran","output":{"kind":"exited",'
      '"exitCode":0,"stdout":"a","stderr":""}}}',
  finishedKilled:
      '{"kind":"finished","outcome":{"kind":"ran","output":{"kind":"killed",'
      '"why":"timed out after 600s","stdout":"","stderr":"b"}}}',
  finishedNothingRan:
      '{"kind":"finished","outcome":{"kind":"nothingRan",'
      '"why":"not a start: x"}}',
  finishedStopped:
      '{"kind":"finished","outcome":{"kind":"stoppedPartway","why":"lost",'
      '"done":null}}',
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
    version01.reportedStdout: const Reported(Printed(Channel.stdout, 'hi\n')),
    version01.reportedStderr: const Reported(Printed(Channel.stderr, 'oops')),
    version01.finishedExited: const Finished(
      Ran(Exited(0, stdout: 'a', stderr: '')),
    ),
    version01.finishedKilled: const Finished(
      Ran(Killed('timed out after 600s', stdout: '', stderr: 'b')),
    ),
    version01.finishedNothingRan: const Finished(NothingRan('not a start: x')),
    version01.finishedStopped: const Finished(
      StoppedPartway(why: 'lost', done: null),
    ),
  };

  group('writes the bytes 0.1 wrote', () {
    test('a run request', () {
      expect(jsonEncode(runRequest.toJson()), version01.runRequest);
      expect(
        jsonEncode(RunProgramRequest(git, const Args([])).toJson()),
        version01.runRequestRoot,
      );
    });

    test('a list request', () {
      expect(
        jsonEncode(const ListInstalledProgramsRequest().toJson()),
        version01.listRequest,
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
        version01.names,
      );
    });
  });

  group('reads what 0.1 wrote', () {
    test('a run request', () {
      final read = programRequestFromJson(jsonDecode(version01.runRequest));
      expect(jsonEncode(read.toJson()), version01.runRequest);
      final root = programRequestFromJson(jsonDecode(version01.runRequestRoot));
      expect(root, isA<RunProgramRequest>());
      expect((root as RunProgramRequest).args.inFolder, RelativePath.root);
    });

    test('a list request', () {
      expect(
        programRequestFromJson(jsonDecode(version01.listRequest)),
        isA<ListInstalledProgramsRequest>(),
      );
    });

    test('every reply, back to the same bytes', () {
      for (final line in replies.keys) {
        expect(
          jsonEncode(RunnerReply.fromJson(jsonDecode(line)).toJson()),
          line,
        );
      }
    });

    test('the names', () {
      expect(programNamesFromJson(jsonDecode(version01.names)), {
        git,
        ProgramName.parse('sh')!,
        ProgramName.parse('dart')!,
      });
    });
  });

  group('refuses', () {
    void refused(Object? Function() read) =>
        expect(read, throwsA(isA<FormatException>()));

    test('a request that is not one', () {
      refused(() => programRequestFromJson(<String, Object?>{}));
      refused(() => programRequestFromJson(['run']));
      refused(() => programRequestFromJson({'kind': 'delete'}));
    });

    test('a field a request does not have', () {
      refused(() => programRequestFromJson({'kind': 'list', 'all': true}));
      refused(
        () => programRequestFromJson({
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
        () => programRequestFromJson({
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
        () => programRequestFromJson({
          'kind': 'run',
          'programToRun': {
            'program': 'git',
            'args': {'args': <String>[], 'stdin': null, 'inFolder': '/etc'},
          },
        }),
      );
    });

    test('a reply of an unknown kind or channel', () {
      refused(() => RunnerReply.fromJson({'kind': 'progress'}));
      refused(
        () => RunnerReply.fromJson({
          'kind': 'reported',
          'progress': {'kind': 'printed', 'channel': 'stdlog', 'text': ''},
        }),
      );
      refused(
        () => RunnerReply.fromJson({
          'kind': 'reported',
          'progress': {'kind': 'reply', 'channel': 'stdout', 'text': ''},
        }),
      );
    });

    test('a name listed twice, or a list that is not one', () {
      refused(() => programNamesFromJson(['git', 'git']));
      refused(() => programNamesFromJson('git'));
      refused(() => programNamesFromJson(['a b']));
    });
  });
}
