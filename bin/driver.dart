/// Runs the program driver: a unit of the driver
/// `<agency>-program-driver-suit-N`, which takes the runs the flight
/// director allows that driver from the logbook, has the suit's program
/// runner carry each out, and records its outcome.
///
///     INVOCATION_ID=0123456789abcdef0123456789abcdef \
///       PROGRAM_RUNNER_SOCKET=/run/is-hart-program/hart-suit-3/driver.sock \
///       LOGBOOK_READ_SOCKET=/run/intersyntactic-logbook-read/logbook.sock \
///       LOGBOOK_WRITE_SOCKET=/run/intersyntactic-logbook/logbook.sock \
///       dart run bin/driver.dart
///
/// It runs as the user `<agency>-program-driver-suit-N` (or
/// `<agency>-program-driver-root` on a one-user box), never as the suit, and
/// never runs a program itself. `INVOCATION_ID` is systemd's, set for every
/// unit it starts.
///
/// Its own user, as the kernel names it, says which driver it is: the
/// agency and the suit. A user that is no program driver's exits 78. It
/// connects to `PROGRAM_RUNNER_SOCKET` and confirms the listener runs as
/// that suit and is the main process of `<agency>-program-contained@N` or
/// `<agency>-program-open@N` (`@root` on a one-user box).
///
/// Exits 78 when it cannot start as configured, on a machine that can never
/// confirm a runner (no pidfd of a peer, no `systemctl`), or when the
/// logbook refuses its serving entry or its subscription: a restart would
/// not change any of them. Exits 75 when the runner can't be reached or
/// confirmed, or doesn't say which programs it runs, as while it is still
/// starting, or when the take loop stops on an error. It never retries: a
/// refused connection ends it at once, and it waits 30 seconds only for a
/// runner that doesn't answer.
///
/// A SIGTERM or SIGINT during start-up ends it at once, since nothing is
/// running yet. Once it is taking, it lets the starts already running
/// finish and records their outcomes, then exits.
library;

import 'dart:async';
import 'dart:io';

import 'package:is_driver_unit_take_loop/is_driver_unit_take_loop.dart'
    show ServingRefused, UnitRun;
import 'package:is_driver_version_check/is_driver_version_check.dart'
    show Pidfd;
import 'package:is_logbook_client/is_logbook_client.dart';
import 'package:is_program_driver/src/allowed_starts.dart';
import 'package:is_program_driver/src/program_runner_socket.dart';
import 'package:is_program_driver/src/runner_wire.dart' show Installed;
import 'package:is_program_driver/src/runner_check.dart';
import 'package:is_program_driver/src/suit_files.dart' show SuitFiles;
import 'package:is_program_driver/src/system_program.dart';
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart' show UserId;
import 'package:is_trajectory_os_user_vocabulary/is_trajectory_os_user_vocabulary.dart'
    show ProgramDriverUser;

Future<void> main() async {
  final env = Platform.environment;
  final run =
      UnitRun.fromEnvironment(env) ??
      _fail('INVOCATION_ID is not a run id (${env['INVOCATION_ID']})');
  final [runnerSocket, readSocket, writeSocket] = [
    for (final name in [
      'PROGRAM_RUNNER_SOCKET',
      'LOGBOOK_READ_SOCKET',
      'LOGBOOK_WRITE_SOCKET',
    ])
      env[name] ?? _fail('$name is not set'),
  ];
  final number = _ownUid() ?? _fail('cannot read its own user');
  final user =
      UserId.parse(number) ?? _fail('runs as uid $number, which names no one');
  final ownName =
      await nameUserWithId(user) ?? _fail('uid $number names no user');
  final driverUser =
      ProgramDriverUser.parse(ownName) ??
      _fail('it runs as $ownName, which is no program driver\'s user');

  final check = RunnerCheck(driverUser);
  final runner = await _measureRunner(File(runnerSocket), check);
  final runnerSocketChecked = ProgramRunnerSocket(
    File(runnerSocket),
    confirmRunner: check.confirmsRunner,
    files: SuitFiles.of(driverUser),
  );
  final Installed installed;
  try {
    installed = await runnerSocketChecked.installed().timeout(
      const Duration(seconds: 30),
    );
  } on InstalledProgramsUnknown catch (e) {
    _unavailable('$e');
  } on TimeoutException {
    _unavailable('the runner did not say which programs it runs in 30s');
  }
  final entries = StartTakeEntries(
    runner: runner,
    run: run,
    user: user,
    programsFolder: installed.folder,
    installedPrograms: installed.programs,
  );

  final reader = LogbookReader(readSocket);
  final loop = takeLoopOfAllowedStarts(
    entries: entries,
    subscribe: reader.subscribe,
    write: LogbookWriter(writeSocket).write,
    runner: runnerSocketChecked,
  );
  stdout.writeln(
    'taking starts allowed to ${entries.driver} from the logbook as uid '
    '$number, run ${run.id}, through the runner on $runnerSocket',
  );
  // Watched only from here: before the loop exists nothing is running, so a
  // stop during start-up takes the default action and ends the process.
  unawaited(_stopSignal().then((_) => loop.close()));
  try {
    await loop.run();
  } on ServingRefused catch (e) {
    _fail('$e');
  } on ReadRefused catch (e) {
    _fail('the logbook refused its subscription: ${e.why}');
  } on Exception catch (e) {
    await loop.close();
    _unavailable('the take loop stopped: $e');
  }
  // However run() ended, close() waits for the starts already running and
  // their outcomes before the process exits.
  await loop.close();
  exit(0);
}

/// The runner on [socket], confirmed by [check].
Future<RunnerConfirmed> _measureRunner(File socket, RunnerCheck check) async {
  // A machine that can never confirm a runner is a configuration a restart
  // won't change, whether or not a runner is listening yet.
  if (!Pidfd.isSupported) {
    _fail('this machine can not read a peer\'s pidfd (Linux 6.5 or later)');
  }
  if (SystemProgram.systemctl.find() == null) {
    _fail(SystemProgram.systemctl.missing);
  }
  final Socket connection;
  try {
    connection = await Socket.connect(
      InternetAddress(socket.path, type: InternetAddressType.unix),
      0,
    ).timeout(const Duration(seconds: 30));
  } on SocketException catch (e) {
    _unavailable('the runner on ${socket.path}: ${e.message}');
  } on TimeoutException {
    _unavailable('the runner on ${socket.path} did not answer in 30s');
  }
  try {
    return switch (await check.measure(connection)) {
      final RunnerConfirmed runner => runner,
      final RunnerOfAnotherUser other => _fail(
        'the listener on ${socket.path} is not its suit\'s runner: $other',
      ),
      RunnerNotConfirmed(:final why) => _unavailable(
        'the listener on ${socket.path} is not confirmed as a runner: $why',
      ),
    };
  } finally {
    connection.destroy();
  }
}

/// Completes on the first SIGTERM or SIGINT.
Future<void> _stopSignal() {
  final stop = Completer<void>();
  for (final signal in [ProcessSignal.sigterm, ProcessSignal.sigint]) {
    signal.watch().listen((_) {
      if (!stop.isCompleted) stop.complete();
    });
  }
  return stop.future;
}

int? _ownUid() {
  final id = SystemProgram.id.find() ?? _fail(SystemProgram.id.missing);
  final r = Process.runSync(id.path, ['-u']);
  return r.exitCode == 0 ? int.tryParse('${r.stdout}'.trim()) : null;
}

Never _fail(String why) {
  stderr.writeln('is_program_driver driver: $why');
  exit(78);
}

Never _unavailable(String why) {
  stderr.writeln('is_program_driver driver: $why');
  exit(75);
}
