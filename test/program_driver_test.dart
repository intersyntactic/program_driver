import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:checked_json/checked_json.dart' show JsonValue;
import 'package:is_executor/is_executor.dart'
    show
        CommandInput,
        ExecResult,
        ExecStart,
        ExecStarted,
        KilledForTimeout,
        Signalled,
        StdoutAs,
        Termination,
        TerminationUnknown,
        WhyKilled;
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart' show UserId;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';
import 'package:is_program_driver/is_program_driver.dart';
import 'package:is_program_driver/src/runner_wire.dart';
import 'package:is_program_request_vocabulary/is_program_request_vocabulary.dart';
import 'package:is_relative_path_vocabulary/is_relative_path_vocabulary.dart';
import 'package:is_unix_socket_user_check/is_unix_socket_user_check.dart';
import 'package:test/test.dart';

final me = UserId.parse(
  int.parse((Process.runSync('id', ['-u']).stdout as String).trim()),
)!;
final sh = ProgramName.parse('sh')!;

void main() {
  late Directory dir;
  late Directory root;
  late File socket;

  /// The file the runner starts for [program]: its programs folder, with
  /// links followed as the runner reads it, and the name.
  AbsoluteProgramPath fileOf(ProgramName program) => ProgramsFolder.parse(
    Directory('${dir.path}/programs').resolveSymbolicLinksSync(),
  )!.fileFor(program);

  setUp(() async {
    // A Unix socket's path is short on macOS, so not under the test's own
    // temp directory.
    dir = await Directory('/tmp').createTemp('pd');
    root = await Directory('${dir.path}/home').create();
    socket = File('${dir.path}/s');
    await Link('${dir.path}/programs/sh').create('/bin/sh', recursive: true);
  });
  tearDown(() => dir.delete(recursive: true));

  Future<ProgramDriver> start({
    UserId? caller,
    Duration timeout = const Duration(seconds: 30),
    int maxOutputBytes = ProgramDriver.defaultMaxOutputBytes,
    SocketUserReader? socketUserReader,
    StartsProgram startProgram = startWithTheExecutor,
  }) async {
    final driver = await ProgramDriver.start(
      root: root,
      // A test's folders are its own user's, under a /tmp anyone may write,
      // so the folder is read as if root had installed it.
      programs: InstalledPrograms.read(
        Directory('${dir.path}/programs'),
        driverUser: me.number,
        stat: (_) => (owner: 0, mode: 493), // 0755
      ),
      caller: caller ?? me,
      socket: socket,
      timeout: timeout,
      maxOutputBytes: maxOutputBytes,
      socketUserReader: socketUserReader,
      startProgram: startProgram,
    );
    addTearDown(driver.close);
    return driver;
  }

  Future<List<String>> raw(String request) async {
    final s = await Socket.connect(
      InternetAddress(socket.path, type: InternetAddressType.unix),
      0,
    );
    s.add(utf8.encode(request));
    await s.close();
    return const LineSplitter().convert(await utf8.decoder.bind(s).join());
  }

  /// Asks the driver to run [program], passing on each [Printed] to [report]
  /// as it comes: the outcome, or null when the driver hangs up before it
  /// sends one.
  Future<Outcome<RunResult>?> runProgram(
    ProgramName program,
    Args args, {
    required void Function(Printed printed) report,
  }) async {
    final s = await Socket.connect(
      InternetAddress(socket.path, type: InternetAddressType.unix),
      0,
    );
    try {
      s.add(
        utf8.encode(
          jsonEncode(
            RunFileRequest.of(
              fileOf(program),
              args,
              fetched: null,
              route: const StdoutToOutcome(),
              timeLimit: null,
            )!.toJson(),
          ),
        ),
      );
      await s.close();
      await for (final line
          in s
              .cast<List<int>>()
              .transform(utf8.decoder)
              .transform(const LineSplitter())) {
        switch (RunnerReply.fromJson(JsonValue.decode(line))) {
          case Reported(:final printed):
            report(printed);
          case Finished(:final outcome):
            return outcome;
          case FinishedRouted():
            fail('a run to the outcome answered as routed');
        }
      }
    } on SocketException {
      // A peer the driver turns away is hung up on.
    }
    return null;
  }

  test('runs a program in its folder, reporting what it prints', () async {
    await start();
    await Directory('${root.path}/trees/a').create(recursive: true);
    final reported = <Printed>[];
    final out = await runProgram(
      sh,
      Args.parse(
        ['-c', r'basename "$PWD"; cat >&2; exit 3'],
        stdin: TextStdin.parse('in')!,
        inFolder: RelativePath('trees/a'),
      )!,
      report: reported.add,
    );
    final exited = (out as Ran<RunResult>).output as Exited;
    expect(exited.exitCode, 3);
    expect(exited.output!.stdout, 'a\n');
    expect(exited.output!.stderr, 'in');
    expect([
      for (final p in reported) (p.channel, p.text),
    ], unorderedEquals([(Channel.stdout, 'a\n'), (Channel.stderr, 'in')]));
  });

  test('answers a line per message, the last one finished', () async {
    await start();
    final lines = await raw(
      jsonEncode({
        'kind': 'run',
        'programToRun': {
          'file': fileOf(sh).toJson(),
          'args': Args.parse(['-c', 'echo x'])!.toJson(),
        },
        'route': const StdoutToOutcome().toJson(),
      }),
    );
    expect(
      [for (final l in lines) (jsonDecode(l) as Map)['kind']],
      ['reported', 'finished'],
    );
  });

  test('refuses a folder outside its root, and starts nothing', () async {
    await start();
    final out = await runProgram(
      sh,
      Args.parse(['-c', 'touch ran'], inFolder: RelativePath('..'))!,
      report: (_) {},
    );
    expect(out, isA<NothingRan>());
    expect(File('${dir.path}/ran').existsSync(), isFalse);
  });

  test('kills a program that runs past its timeout', () async {
    await start(timeout: const Duration(seconds: 1));
    final out = await runProgram(
      sh,
      Args.parse(['-c', 'sleep 30'])!,
      report: (_) {},
    );
    expect((out as Ran<RunResult>).output, isA<Killed>());
  });

  test('says a program ended by a signal it did not send was killed, '
      'not that it exited', () async {
    await start();
    final out = await runProgram(
      sh,
      Args.parse(['-c', r'echo before; kill -9 $$'])!,
      report: (_) {},
    );
    final killed = (out as Ran<RunResult>).output as Killed;
    expect(killed.why, 'ended by signal 9');
    expect(killed.output!.stdout, 'before\n');
  });

  test('refuses what is not a start', () async {
    await start();
    final lines = await raw('{"program":"sh -c \'touch ran\'"}');
    final finished =
        RunnerReply.fromJson(JsonValue.decode(lines.single)) as Finished;
    expect((finished.outcome as NothingRan).why, startsWith('not a start'));
  });

  test('answers nobody but its caller, and starts nothing', () async {
    await start(caller: UserId.parse(me.number + 1));
    final out = await runProgram(
      sh,
      Args.parse(['-c', 'touch ran'])!,
      report: (_) => fail('reported to a refused caller'),
    );
    expect(out, isNull);
    expect(File('${root.path}/ran').existsSync(), isFalse);
  });

  test('turns away a peer whose user cannot be read', () async {
    // The kernel answers with fewer bytes than a ucred holds.
    await start(
      socketUserReader: SocketUserReader(
        kernel: Kernel.linux,
        readOption: (_, _) => Uint8List(0),
      ),
    );
    final out = await runProgram(
      sh,
      Args.parse(['-c', 'touch ran'])!,
      report: (_) => fail('reported to an unknown peer'),
    );
    expect(out, isNull);
    expect(File('${root.path}/ran').existsSync(), isFalse);
  });

  test('kills every program still running as it closes', () async {
    final driver = await start();
    final started = Completer<void>();
    final run = runProgram(
      sh,
      Args.parse(['-c', 'echo started; sleep 30; touch survived'])!,
      report: (_) {
        if (!started.isCompleted) started.complete();
      },
    );
    await started.future;
    final stopwatch = Stopwatch()..start();
    await driver.close();
    final out = await run;
    expect(stopwatch.elapsed, lessThan(const Duration(seconds: 10)));
    final stopped = out as StoppedPartway<RunResult>;
    expect(stopped.why, 'killed as the program runner stopped');
    expect(stopped.done, isNull);
    expect(File('${root.path}/survived').existsSync(), isFalse);
  });

  /// Starts nothing: a program that printed `partial`, was killed for
  /// [whyKilled] if at all, and ended as [termination] says, once
  /// [untilKilled] is false or the runner kills it.
  StartsProgram endsAs(
    Termination termination, {
    WhyKilled? whyKilled,
    bool untilKilled = false,
  }) {
    final ended = Completer<void>();
    if (!untilKilled) ended.complete();
    return <O extends Object>(
      String path,
      Args args, {
      required CommandInput input,
      required StdoutAs<O> stdoutAs,
      required Directory root,
      required Duration timeout,
      required Duration? quiet,
      required int maxOutputBytes,
    }) => (
      stdout: Stream<O>.empty(),
      stderr: const Stream<String>.empty(),
      result: ended.future.then<ExecStart<O>>(
        (_) => ExecStarted(
          ExecResult(
            exitCode: -1,
            stdout: switch ('partial') {
              final O text => text,
              _ => fail('only a run to the outcome is started here'),
            },
            stderr: '',
            whyKilled: whyKilled,
            termination: termination,
          ),
        ),
      ),
      kill: () async => ended.complete(),
    );
  }

  test('a program whose command parent was lost stopped partway', () async {
    await start(startProgram: endsAs(const TerminationUnknown()));
    final out = await runProgram(sh, Args.parse([])!, report: (_) {});
    final stopped = out as StoppedPartway<RunResult>;
    expect(stopped.why, contains('command parent was lost'));
    expect(stopped.done, isNull);
  });

  test('a program that crashes as the runner stops is Killed and keeps its '
      'output', () async {
    final driver = await start(
      startProgram: endsAs(const Signalled(11), untilKilled: true),
    );
    final run = runProgram(sh, Args.parse([])!, report: (_) {});
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await driver.close();
    final killed = (await run as Ran<RunResult>).output as Killed;
    expect(killed.why, 'ended by signal 11');
    expect(killed.output!.stdout, 'partial');
  });

  test('a program that dies of SIGTERM as the runner stops, before the '
      'runner kills it, stopped partway', () async {
    final driver = await start(
      startProgram: endsAs(const Signalled(15), untilKilled: true),
    );
    final run = runProgram(sh, Args.parse([])!, report: (_) {});
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await driver.close();
    expect(
      await run,
      isA<StoppedPartway<RunResult>>().having(
        (s) => s.why,
        'why',
        'killed as the program runner stopped',
      ),
    );
  });

  test('a program that dies of a signal by itself is Killed', () async {
    await start(startProgram: endsAs(const Signalled(11)));
    final out = await runProgram(sh, Args.parse([])!, report: (_) {});
    final killed = (out as Ran<RunResult>).output as Killed;
    expect(killed.why, 'ended by signal 11');
    expect(killed.output!.stdout, 'partial');
  });

  test('a program that timed out is Killed and keeps its output, even when '
      'its end was not seen', () async {
    await start(
      startProgram: endsAs(
        const TerminationUnknown(),
        whyKilled: const KilledForTimeout(),
      ),
    );
    final out = await runProgram(sh, Args.parse([])!, report: (_) {});
    final killed = (out as Ran<RunResult>).output as Killed;
    expect(killed.why, startsWith('timed out after'));
    expect(killed.output!.stdout, 'partial');
  });

  test('kills a program started just before it closes', () async {
    // Closed as the start goes out, the program may not yet lead its own
    // group; whatever stage it reached, it must not run on.
    final driver = await start();
    final run = runProgram(
      sh,
      Args.parse(['-c', 'sleep 1; touch survived'])!,
      report: (_) {},
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await driver.close();
    await run;
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(File('${root.path}/survived').existsSync(), isFalse);
  });

  test('starts nothing for a request still arriving as it closes', () async {
    final driver = await start();
    final s = await Socket.connect(
      InternetAddress(socket.path, type: InternetAddressType.unix),
      0,
    );
    s.add(
      utf8.encode(
        jsonEncode(
          RunFileRequest.of(
            fileOf(sh),
            Args.parse(['-c', 'touch ran'])!,
            fetched: null,
            route: const StdoutToOutcome(),
            timeLimit: null,
          )!.toJson(),
        ),
      ),
    );
    await s.flush();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await driver.close();
    await s.close();
    final lines = const LineSplitter().convert(
      await utf8.decoder.bind(s).join(),
    );
    expect(
      RunnerReply.fromJson(JsonValue.decode(lines.single)),
      isA<Finished>().having(
        (f) => f.outcome,
        'outcome',
        isA<NothingRan>().having(
          (n) => n.why,
          'why',
          'the program runner is stopping',
        ),
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(File('${root.path}/ran').existsSync(), isFalse);
  });

  test('refuses a program not installed, though it is on the PATH', () async {
    await start();
    final out = await runProgram(
      ProgramName.parse('cat')!,
      Args.parse([])!,
      report: (_) => fail('reported for a program never started'),
    );
    expect((out as NothingRan).why, contains('installed'));
  });

  test(
    'refuses a file outside its programs folder, and starts nothing',
    () async {
      // /bin/sh is what the installed sh links to, so only the folder differs.
      await start();
      Future<NothingRan> refused(String file) async {
        final lines = await raw(
          jsonEncode({
            'kind': 'run',
            'programToRun': {
              'file': file,
              'args': Args.parse(['-c', 'touch ran'])!.toJson(),
            },
            'route': const StdoutToOutcome().toJson(),
          }),
        );
        final finished =
            RunnerReply.fromJson(JsonValue.decode(lines.single)) as Finished;
        return finished.outcome as NothingRan;
      }

      expect(
        (await refused('/bin/sh')).why,
        contains('not a program installed'),
      );
      expect(
        (await refused('${dir.path}/programs/../programs/sh')).why,
        startsWith('not a start'),
      );
      expect(File('${root.path}/ran').existsSync(), isFalse);
    },
  );

  test('says which programs it runs', () async {
    await start();
    final lines = await raw(jsonEncode(const ListInstalledRequest().toJson()));
    final installed = installedFromJson(JsonValue.decode(lines.single));
    expect(installed.programs, {sh});
    expect(installed.folder.fileFor(sh), fileOf(sh));
  });

  /// Runs `sh -c [script]`, returning its outcome and what it reported.
  Future<(Outcome<RunResult>, List<Printed>)> runSh(String script) async {
    final reported = <Printed>[];
    final out = await runProgram(
      sh,
      Args.parse(['-c', script])!,
      report: reported.add,
    );
    return (out ?? fail('the driver hung up without an outcome'), reported);
  }

  String printed(List<Printed> reported, Channel channel) => [
    for (final p in reported)
      if (p.channel == channel) p.text,
  ].join();

  test('kills a program that prints past its limit, keeping only that '
      'much', () async {
    await start(maxOutputBytes: 10);
    final stopwatch = Stopwatch()..start();
    final (out, reported) = await runSh(
      'printf 0123456789abcdef; sleep 30; touch survived',
    );
    expect(stopwatch.elapsed, lessThan(const Duration(seconds: 10)));
    final killed = (out as Ran<RunResult>).output as Killed;
    expect(killed.why, 'printed more than 10 bytes on stdout');
    expect(killed.output!.stdout, '0123456789');
    expect(printed(reported, Channel.stdout), '0123456789');
    expect(File('${root.path}/survived').existsSync(), isFalse);
  });

  test('lets a program print exactly its limit', () async {
    await start(maxOutputBytes: 10);
    final (out, _) = await runSh('printf 0123456789');
    final exited = (out as Ran<RunResult>).output as Exited;
    expect(exited.exitCode, 0);
    expect(exited.output!.stdout, '0123456789');
  });

  test('cuts what it keeps where a character ends', () async {
    // `a` is one byte and `é` two, so four bytes end inside the second `é`.
    await start(maxOutputBytes: 4);
    final (out, reported) = await runSh('printf aéé');
    final killed = (out as Ran<RunResult>).output as Killed;
    expect(killed.output!.stdout, 'aé');
    expect(printed(reported, Channel.stdout), 'aé');
  });

  test('keeps output holding a noncharacter, as U+FFFD, and keeps '
      'running', () async {
    await start();
    // U+FDD0 in UTF-8, on stdout and on stderr.
    final (out, reported) = await runSh(
      r"printf 'a\357\267\220b'; printf 'c\357\267\220d' >&2",
    );
    final exited = (out as Ran<RunResult>).output as Exited;
    expect(exited.output!.stdout, 'a�b');
    expect(exited.output!.stderr, 'c�d');
    expect(printed(reported, Channel.stdout), 'a�b');
    expect(printed(reported, Channel.stderr), 'c�d');
    final (again, _) = await runSh('echo still here');
    expect(
      ((again as Ran<RunResult>).output as Exited).output!.stdout,
      'still here\n',
    );
  });

  test('a run whose result fails with an Exception ends only its own '
      'connection, and the runner answers the next request', () async {
    var first = true;
    await start(
      startProgram:
          <O extends Object>(
            String path,
            Args args, {
            required CommandInput input,
            required StdoutAs<O> stdoutAs,
            required Directory root,
            required Duration timeout,
            required Duration? quiet,
            required int maxOutputBytes,
          }) {
            if (!first) {
              return startWithTheExecutor<O>(
                path,
                args,
                input: input,
                stdoutAs: stdoutAs,
                root: root,
                timeout: timeout,
                quiet: quiet,
                maxOutputBytes: maxOutputBytes,
              );
            }
            first = false;
            return (
              stdout: Stream<O>.empty(),
              stderr: const Stream<String>.empty(),
              result: Future<ExecStart<O>>.error(
                const FileSystemException('the run was lost'),
              ),
              kill: () async {},
            );
          },
    );
    final lost = await runProgram(
      sh,
      Args.parse(['-c', 'true'])!,
      report: (_) {},
    );
    expect(lost, isNull);
    final (again, _) = await runSh('echo still here');
    expect(
      ((again as Ran<RunResult>).output as Exited).output!.stdout,
      'still here\n',
    );
  });

  test('holds stderr to the same limit', () async {
    await start(maxOutputBytes: 10);
    final (out, reported) = await runSh('printf 0123456789abcdef >&2');
    final killed = (out as Ran<RunResult>).output as Killed;
    expect(killed.why, 'printed more than 10 bytes on stderr');
    expect(killed.output!.stderr, '0123456789');
    expect(printed(reported, Channel.stderr), '0123456789');
  });

  test('its socket is readable and writable by owner and group only', () async {
    await start();
    expect(socket.statSync().modeString(), 'rw-rw----');
  });
}
