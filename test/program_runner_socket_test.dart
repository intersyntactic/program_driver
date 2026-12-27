import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart' show UserId;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';
import 'package:is_program_driver/is_program_driver.dart';
import 'package:is_program_driver/src/program_runner_socket.dart';
import 'package:is_program_driver/src/runner_wire.dart';
import 'package:is_program_driver/src/suit_files.dart';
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

  Future<ProgramDriver> startRunner({
    Duration timeout = const Duration(seconds: 30),
  }) async {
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
      timeout: timeout,
    );
    addTearDown(runner.close);
    return runner;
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
  group('a run routed by its allow', () {
    late SuitFiles files;
    late List<String> journal;
    final docx = MediaType.parse(
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    )!;
    // A zip's first bytes, then bytes no text decoder keeps as they are.
    final binary = Uint8List.fromList([
      0x50, 0x4b, 3, 4, 0xff, 0xfe, 0, 0x80, 10, 13, //
    ]);

    setUp(() {
      files = SuitFiles(
        fetched: Directory('${dir.path}/fetched')..createSync(),
        built: Directory('${dir.path}/built')..createSync(),
      );
      journal = [];
    });

    ProgramRunnerSocket client({required bool rootSuit}) => ProgramRunnerSocket(
      socket,
      confirmRunner: accepted,
      files: rootSuit ? null : files,
      journal: journal.add,
    );

    Future<Outcome<RunResult>> runRouted(
      String script, {
      StdinSource stdin = const NoStdin(),
      required StdoutRoute route,
      RunTimeLimit? timeLimit,
      bool rootSuit = false,
      List<Printed>? reported,
    }) => client(rootSuit: rootSuit).runFile(
      shFile(),
      Args.parse(['-c', script], stdin: stdin)!,
      route: route,
      timeLimit: timeLimit,
      report: reported?.add ?? (_) {},
    );

    ObjectId fetch(Uint8List bytes, {Uint8List? storedAs}) {
      final id = ObjectId.of(bytes);
      File('${files.fetched.path}/${id.hex}')
          .writeAsBytesSync(storedAs ?? bytes);
      return id;
    }

    test(
      'a fetched file reaches the program as its bytes, and what it prints '
      'comes back as a built file, byte for byte, reporting nothing',
      () async {
        await startRunner();
        final reported = <Printed>[];
        final out = await runRouted(
          'cat',
          stdin: FetchedFileStdin(fetch(binary)),
          route: StdoutToBuiltFile.upTo(1000, docx)!,
          reported: reported,
        );
        final saved = (out as Ran<RunResult>).output as BuiltFileSaved;
        expect(saved.file, ObjectId.of(binary));
        expect(saved.byteCount, binary.length);
        expect(saved.contentType, docx);
        expect(
          File('${files.built.path}/${saved.file.hex}').readAsBytesSync(),
          binary,
        );
        expect(reported, isEmpty);
      },
    );

    test('a fetched file whose bytes hash otherwise starts nothing', () async {
      await startRunner();
      final id = fetch(binary, storedAs: Uint8List.fromList([1, 2, 3]));
      final out = await runRouted(
        'touch ran',
        stdin: FetchedFileStdin(id),
        route: StdoutToBuiltFile.upTo(1000, docx)!,
      );
      expect((out as NothingRan).why, contains('hash'));
      expect(File('${root.path}/ran').existsSync(), isFalse);
    });

    test('on root, which has no folders, a fetched-file or built-file run '
        'starts nothing', () async {
      await startRunner();
      final fetched = await runRouted(
        'touch ran',
        stdin: FetchedFileStdin(ObjectId.of(binary)),
        route: StdoutToTextWindow.upTo(100)!,
        rootSuit: true,
      );
      expect((fetched as NothingRan).why, contains('no fetched files'));
      final built = await runRouted(
        'touch ran',
        route: StdoutToBuiltFile.upTo(1000, docx)!,
        rootSuit: true,
      );
      expect((built as NothingRan).why, contains('no built files'));
      expect(File('${root.path}/ran').existsSync(), isFalse);
    });

    test(
      'a text window is read from stdout, and nothing is reported',
      () async {
        await startRunner();
        final line = TextWindowRead(
          TextWindow.parse(text: 'héllo', start: 0, end: 5, total: 5)!,
          release: ProgramRelease.parse('is_docx_reader', '0.3.0')!,
        ).toProgramLine();
        final reported = <Printed>[];
        final out = await runRouted(
          'cat',
          stdin: TextStdin.parse('$line\n')!,
          route: StdoutToTextWindow.upTo(100)!,
          reported: reported,
        );
        final read = (out as Ran<RunResult>).output as TextWindowRead;
        expect(read.window.text, 'héllo');
        expect(reported, isEmpty);
      },
    );

    test(
      'a failing routed run withholds what it printed, and journals it',
      () async {
        await startRunner();
        final out = await runRouted(
          'echo the secret is 42; echo boom: the secret is 42 >&2; exit 2',
          route: StdoutToTextWindow.upTo(100)!,
        );
        final exited = (out as Ran<RunResult>).output as Exited;
        expect(exited.exitCode, 2);
        expect(exited.output, isNull);
        expect(jsonEncode(exited.toJson()), isNot(contains('secret')));
        expect(journal.join('\n'), contains('boom'));
      },
    );

    test(
      'a built file past its cap is withheld, and nothing is saved',
      () async {
        await startRunner();
        final out = await runRouted(
          'head -c 100 /dev/zero',
          route: StdoutToBuiltFile.upTo(10, docx)!,
        );
        final exited = (out as Ran<RunResult>).output as Exited;
        expect(exited.output, isNull);
        expect(journal.join('\n'), contains('100 bytes, over 10'));
        expect(files.built.listSync(), isEmpty);
      },
    );

    test('stderr past a small built-file cap still saves the file', () async {
      await startRunner();
      final out = await runRouted(
        'head -c 500 /dev/zero >&2; printf docx',
        route: StdoutToBuiltFile.upTo(10, docx)!,
      );
      final saved = (out as Ran<RunResult>).output as BuiltFileSaved;
      expect(saved.byteCount, 4);
    });

    test('a built file past the runner\'s own output cap is saved', () async {
      final runner = await ProgramDriver.start(
        root: root,
        programs: InstalledPrograms.read(
          Directory('${dir.path}/programs'),
          driverUser: me.number,
          stat: (_) => (owner: 0, mode: 493),
        ),
        caller: me,
        socket: socket,
        timeout: const Duration(seconds: 30),
        maxOutputBytes: 10,
      );
      addTearDown(runner.close);
      final out = await runRouted(
        'head -c 100 /dev/zero',
        route: StdoutToBuiltFile.upTo(1000, docx)!,
      );
      final saved = (out as Ran<RunResult>).output as BuiltFileSaved;
      expect(saved.byteCount, 100);
    });

    test(
      'a runner refusing a routed run as a plain outcome is NothingRan',
      () async {
        await startFakeRunner([
          jsonEncode(const Finished(NothingRan('not a start: bad')).toJson()),
        ]);
        final out = await runRouted(
          'touch ran',
          route: StdoutToBuiltFile.upTo(1000, docx)!,
        );
        expect((out as NothingRan).why, 'not a start: bad');
      },
    );

    test('a routed run the runner stops is stopped partway, and nothing is '
        'saved', () async {
      final runner = await startRunner();
      final run = runRouted(
        'printf partial; touch started; sleep 30',
        route: StdoutToBuiltFile.upTo(1000, docx)!,
      );
      while (!File('${root.path}/started').existsSync()) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await runner.close();
      final stopped = await run as StoppedPartway<RunResult>;
      expect(stopped.why, 'killed as the program runner stopped');
      expect(stopped.done, isNull);
      expect(files.built.listSync(), isEmpty);
    });

    test('the allow\'s time limit stops a run', () async {
      await startRunner();
      final out = await runRouted(
        'sleep 5',
        route: const StdoutToOutcome(),
        timeLimit: RunTimeLimit.of(const Duration(seconds: 1)),
      );
      expect(
        ((out as Ran<RunResult>).output as Killed).why,
        'timed out after 1s',
      );
    });

    test(
      'a time limit past the runner\'s own is held to the runner\'s',
      () async {
        await startRunner(timeout: const Duration(seconds: 1));
        final out = await runRouted(
          'sleep 5',
          route: const StdoutToOutcome(),
          timeLimit: RunTimeLimit.of(const Duration(seconds: 60)),
        );
        expect(
          ((out as Ran<RunResult>).output as Killed).why,
          'timed out after 1s',
        );
      },
    );
  });
}
