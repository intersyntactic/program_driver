/// Runs the program driver: a unit of the driver `program-driver-suit-N`,
/// which takes the runs the flight director allows that driver from the
/// logbook,
/// has the suit's program runner carry each out, and records its outcome.
///
///     INVOCATION_ID=0123456789abcdef0123456789abcdef \
///       DRIVER_NAME=program-driver-suit-3 \
///       TRAJECTORY_WEARING_SUIT=<trajectory> \
///       PROGRAM_RUNNER_SOCKET=/run/program/suit-3/driver.sock \
///       LOGBOOK_READ_SOCKET=/run/intersyntactic-logbook-read/logbook.sock \
///       LOGBOOK_WRITE_SOCKET=/run/intersyntactic-logbook/logbook.sock \
///       dart run bin/driver.dart
///
/// It runs as the user `program-driver-suit-N`, never as the suit, and
/// never runs a program itself. `INVOCATION_ID` is systemd's, set for
/// every unit it starts.
///
/// `TRAJECTORY_WEARING_SUIT` is the trajectory the deck chief started the
/// unit for, 64 lower-case hex digits. It takes only the runs allowed on
/// that trajectory, for the whole life of the process, and skips one
/// allowed on any other with no outcome.
///
/// Its suit is the runner's: it connects to `PROGRAM_RUNNER_SOCKET`,
/// confirms the listener is the main process of the suit's runner unit,
/// and reads the suit from the user the kernel names. `DRIVER_NAME` and the
/// driver's own user are only checked against that suit's driver: either
/// one naming another exits 78.
///
/// Exits 78 when it cannot start as configured (including without
/// `TRAJECTORY_WEARING_SUIT`), on a machine that can never
/// confirm a runner (no pidfd of a peer, no `systemctl`), or when the
/// logbook refuses its serving entry or its subscription: a restart would
/// not change any of them. Exits 75 when the runner can't be reached,
/// confirmed or asked for its programs within 30 seconds, as while the
/// runner is still starting, or when the take loop stops on an error.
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
import 'package:is_program_driver/src/system_program.dart';
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart' show UserId;
import 'package:is_node_vocabulary/is_node_vocabulary.dart' show TrajectoryId;

Future<void> main() async {
  final env = Platform.environment;
  final named = env['DRIVER_NAME'] ?? _fail('DRIVER_NAME is not set');
  final run =
      UnitRun.fromEnvironment(env) ??
      _fail('INVOCATION_ID is not a run id (${env['INVOCATION_ID']})');
  final wornBy =
      TrajectoryId.parse(
        env['TRAJECTORY_WEARING_SUIT'] ??
            _fail('TRAJECTORY_WEARING_SUIT is not set'),
      ) ??
      _fail(
        'TRAJECTORY_WEARING_SUIT is not a trajectory '
        '(${env['TRAJECTORY_WEARING_SUIT']})',
      );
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

  final check = RunnerCheck();
  final runner = await _measureRunner(File(runnerSocket), check);
  for (final (setting, name) in [
    ('DRIVER_NAME', named),
    ('its own user', ownName),
  ]) {
    if (runner.whyNotNamed(setting, name) case final why?) _fail(why);
  }
  final runnerSocketChecked = ProgramRunnerSocket(
    File(runnerSocket),
    confirmRunner: check.confirmsRunnerOf(runner),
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
    wornBy: wornBy,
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
