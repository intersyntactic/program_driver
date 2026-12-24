import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart' show UserId;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';
import 'package:is_program_driver/is_program_driver.dart';
import 'package:is_program_driver/src/program_runner_socket.dart';
import 'package:is_program_driver/src/runner_wire.dart';
import 'package:is_program_request_vocabulary/is_program_request_vocabulary.dart';
import 'package:test/test.dart';

final me = UserId.parse(
  int.parse(Process.runSync('id', ['-u']).stdout.toString().trim()),
)!;
final sh = ProgramName.parse('sh')!;

Future<String?> accepted(Socket _) async => null;

void main() {
  late Directory dir;
  late Directory root;
  late File socket;
  late ProgramsFolder programsFolder;

  AbsoluteProgramPath shFile() => programsFolder.fileFor(sh);

  setUp(() async {
    // A Unix socket's path is short on macOS, so not under the test's own
    // temp directory.
    dir = await Directory('/tmp').createTemp('prs');
    root = await Directory('${dir.path}/home').create();
    socket = File('${dir.path}/s');
    await Link('${dir.path}/programs/sh').create('/bin/sh', recursive: true);
    programsFolder = ProgramsFolder.parse(
      Directory('${dir.path}/programs').resolveSymbolicLinksSync(),
    )!;
  });
  tearDown(() => dir.delete(recursive: true));

  Future<void> startRunner() async {
    final runner = await ProgramDriver.start(
      root: root,
      // A test's folders are its own user's, under a /tmp anyone may write,
      // so the folder is read as if root had installed it.
      programs: InstalledPrograms.read(
        Directory('${dir.path}/programs'),
        driverUser: me.number,
        stat: (_) => (owner: 0, mode: 493), // 0755
      ),
      caller: me,
      socket: socket,
      timeout: const Duration(seconds: 30),
    );
    addTearDown(runner.close);
  }

  /// A server at [socket] that answers every connection with [lines], then
  /// hangs up, standing in for a runner that fails partway.
  Future<void> startFakeRunner(List<String> lines) async {
    final server = await ServerSocket.bind(
      InternetAddress(socket.path, type: InternetAddressType.unix),
      0,
    );
    addTearDown(server.close);
    server.listen((s) async {
      await s.drain<void>();
      for (final line in lines) {
        s.write('$line\n');
      }
      await s.close();
    });
  }

  Future<Outcome<RunResult>> run(
    ProgramRunnerSocket runner,
    String script, {
    void Function(Printed printed)? report,
  }) => runner.runFile(
    shFile(),
    Args.parse(['-c', script])!,
    route: const StdoutToOutcome(),
    timeLimit: null,
    report: report ?? (_) {},
  );

  test('runs a program through a confirmed runner', () async {
    await startRunner();
    final printed = <Printed>[];
    final out = await run(
      ProgramRunnerSocket(socket, confirmRunner: accepted, files: null),
      'echo hi; touch ran',
      report: printed.add,
    );
    final exited = (out as Ran<RunResult>).output as Exited;
    expect(exited.exitCode, 0);
    expect(exited.output!.stdout, 'hi\n');
    expect([for (final p in printed) p.text], ['hi\n']);
    expect(File('${root.path}/ran').existsSync(), isTrue);
  });

  test('sends nothing to a connection it can not confirm', () async {
    await startRunner();
    final out = await run(
      ProgramRunnerSocket(
        socket,
        confirmRunner: (_) async => 'its pid is not MainPID',
        files: null,
      ),
      'touch ran',
    );
    expect(
      (out as NothingRan).why,
      'program runner: not the runner: its pid is not MainPID',
    );
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(File('${root.path}/ran').existsSync(), isFalse);
  });

  test('takes a check that throws as a refusal, never a pass', () async {
    await startRunner();
    final out = await run(
      ProgramRunnerSocket(
        socket,
        confirmRunner: (_) async =>
            throw const FileSystemException('fdinfo unreadable'),
        files: null,
      ),
      'touch ran',
    );
    expect((out as NothingRan).why, contains('could not be confirmed'));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(File('${root.path}/ran').existsSync(), isFalse);
  });

  test('says nothing ran when there is no runner to reach', () async {
    final out = await run(
      ProgramRunnerSocket(socket, confirmRunner: accepted, files: null),
      'true',
    );
    expect(out, isA<NothingRan>());
  });

  test('says it may have run when the runner stops partway', () async {
    await startFakeRunner([
      jsonEncode(const Reported(Printed(Channel.stdout, 'half')).toJson()),
    ]);
    final out = await run(
      ProgramRunnerSocket(socket, confirmRunner: accepted, files: null),
      'true',
    );
    expect(out, isA<StoppedPartway<RunResult>>());
    expect((out as StoppedPartway<RunResult>).done, isNull);
  });

  test('says it may have run when the runner answers nonsense', () async {
    // A token found nowhere else, so any echo of the refused line, quoted
    // or not, shows in the outcome.
    const token = 'zqxjNotAnOutcome';
    await startFakeRunner(['{"kind":"finished","outcome":{"kind":"$token"}}']);
    final out = await run(
      ProgramRunnerSocket(socket, confirmRunner: accepted, files: null),
      'true',
    );
    final why = (out as StoppedPartway<RunResult>).why;
    expect(why, contains('unreadable'));
    expect(why, isNot(contains(token)));
  });

  test('asks the runner which programs it runs', () async {
    await startRunner();
    final installed = await ProgramRunnerSocket(
      socket,
      confirmRunner: accepted,
      files: null,
    ).installed();
    expect(installed.folder, programsFolder);
    expect(installed.programs, {sh});
  });

  test('does not ask a runner it can not confirm', () async {
    await startRunner();
    expect(
      ProgramRunnerSocket(
        socket,
        confirmRunner: (_) async => 'not MainPID',
        files: null,
      ).installed(),
      throwsA(isA<InstalledProgramsUnknown>()),
    );
  });
}
