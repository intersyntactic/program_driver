import 'dart:async';
import 'dart:io';

import 'package:is_driver_unit_take_loop/is_driver_unit_take_loop.dart'
    show ProgramDriver;
import 'package:is_driver_version_check/is_driver_version_check.dart'
    show
        Exited,
        PeerPidfdOpened,
        PeerPidfdUnreadable,
        PeerPidfdUnsupported,
        Pidfd,
        Reaped,
        Running,
        Unobservable;
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart' show UserId;
import 'package:is_trajectory_os_user_vocabulary/is_trajectory_os_user_vocabulary.dart'
    show NumberedSuit, OneUser, ProgramDriverUser, Suit;
import 'package:is_unix_socket_user_check/is_unix_socket_user_check.dart';

import 'program_runner_socket.dart' show ConfirmsRunner;
import 'system_program.dart';

/// Reads the process on the other end of [connection] from the kernel,
/// hands its pid to [check], and once [check] passes confirms that same
/// process is still running, so a pid reused in between never passes. Why
/// not, or null when [check] passed and the process outlived it.
typedef ChecksPeerProcess = Future<String?> Function(
  Socket connection,
  Future<String?> Function(int pid) check,
);

/// The name of the user [user] names on this machine; null when none does.
typedef NamesUser = Future<String?> Function(UserId user);

/// The `MainPID` of [unit], 0 when it has none; null when it could not be
/// read.
typedef ReadsMainPid = Future<int?> Function(RunnerUnit unit);

/// A suit's network mode, which picks the one of its two runner units that
/// runs: with the network cut off, or open.
enum NetworkMode { contained, open }

/// One of a suit's two runner units, as systemd names it:
/// `<agency>-program-<mode>@<n>.service`, or `@root` on a one-user box.
/// Made only from a program driver's user, so no other agency's or suit's
/// unit can reach `systemctl`.
final class RunnerUnit {
  const RunnerUnit._(this.driver, this.network);

  final ProgramDriverUser driver;
  final NetworkMode network;

  /// The suit the unit runs as.
  Suit get suit => driver.suit;

  /// Both of [driver]'s suit's runner units; exactly one runs while the suit
  /// is assigned.
  static List<RunnerUnit> of(ProgramDriverUser driver) => [
    for (final network in NetworkMode.values) RunnerUnit._(driver, network),
  ];

  String get name {
    final instance = switch (driver.suit) {
      NumberedSuit(:final n) => '$n',
      OneUser(:final name) => name,
    };
    return '${driver.agency.name}-program-${network.name}@$instance.service';
  }

  @override
  String toString() => name;
}

/// What [RunnerCheck.measure] found on a connection to the runner's socket.
sealed class RunnerMeasurement {
  const RunnerMeasurement();
}

/// The listener is the main process of [user]'s suit's runner unit,
/// running as that suit: the suit whose programs this driver may start.
/// Made only by [RunnerCheck.measure], so the suit is always one the
/// kernel named for both ends.
final class RunnerConfirmed extends RunnerMeasurement {
  const RunnerConfirmed._(this.user);

  /// This driver's own user, as the kernel named it.
  final ProgramDriverUser user;

  Suit get suit => user.suit;

  /// The driver whose starts this runner runs.
  ProgramDriver get driver => ProgramDriver(user);

  @override
  String toString() => 'the runner of $suit';
}

/// The listener runs as [runsAs], a user that isn't this driver's suit: a
/// unit pointed at another suit's runner, which a restart won't change.
final class RunnerOfAnotherUser extends RunnerMeasurement {
  const RunnerOfAnotherUser._(this.runsAs, this.driver);

  final String runsAs;
  final ProgramDriverUser driver;

  @override
  String toString() => 'it runs as $runsAs, not $driver\'s suit ${driver.suit}';
}

/// The listener could not be confirmed as a runner, because [why]. Every
/// read that could not be made lands here, never as a pass.
final class RunnerNotConfirmed extends RunnerMeasurement {
  const RunnerNotConfirmed(this.why);

  final String why;

  @override
  String toString() => why;
}

/// Confirms the process listening on the runner's socket is [driver]'s
/// suit's runner, before anything is sent to it.
///
/// The socket's folder is the suit's own, so a program the runner started
/// can delete the socket and listen at its path; it would pass a check of
/// the user. It can never be its unit's main process, so the listener's pid
/// must be the `MainPID` of exactly one of the suit's two runner units,
/// read after the pid, and the listener must still be alive after that.
final class RunnerCheck {
  RunnerCheck(
    this.driver, {
    SocketUserReader? userReader,
    this.checkPeerProcess = checkPeerProcessByPidfd,
    this.nameUser = nameUserWithId,
    this.readMainPid = readMainPidWithSystemctl,
  }) : userReader = userReader ?? SocketUserReader();

  /// This driver's own user, whose suit the runner must run as.
  final ProgramDriverUser driver;

  final SocketUserReader userReader;
  final ChecksPeerProcess checkPeerProcess;
  final NamesUser nameUser;
  final ReadsMainPid readMainPid;

  /// [driver]'s suit's runner, once the listener on [connection] runs as
  /// that suit and is the main process of one of its runner units.
  Future<RunnerMeasurement> measure(Socket connection) async {
    final UserId user;
    switch (userReader.read(connection)) {
      case UserRead(user: final read):
        user = read;
      case Unread(:final why):
        return RunnerNotConfirmed('its user could not be read: $why');
    }
    final name = await nameUser(user);
    if (name == null) return RunnerNotConfirmed('uid $user names no user');
    final suit = driver.suit;
    if (Suit.parse(name) != suit) {
      return RunnerOfAnotherUser._(name, driver);
    }
    final units = RunnerUnit.of(driver);
    final why = await checkPeerProcess(connection, (pid) async {
      final running = <int>[];
      for (final unit in units) {
        final mainPid = await readMainPid(unit);
        if (mainPid == null) return 'the MainPID of $unit could not be read';
        if (mainPid > 0) running.add(mainPid);
      }
      if (running.length != 1) {
        return '${running.length} of ${units.join(' and ')} have a main '
            'process, not one';
      }
      return running.single == pid
          ? null
          : 'its pid $pid is not the MainPID ${running.single} of $suit\'s '
                'runner unit';
    });
    return why == null ? RunnerConfirmed._(driver) : RunnerNotConfirmed(why);
  }

  /// A [ConfirmsRunner] that passes only [driver]'s suit's runner, checked
  /// again on each connection, so the socket's path can't later lead it to
  /// another suit's runner.
  ConfirmsRunner get confirmsRunner =>
      (connection) async => switch (await measure(connection)) {
        RunnerConfirmed() => null,
        final RunnerOfAnotherUser other => '$other',
        RunnerNotConfirmed(:final why) => why,
      };
}

/// [ChecksPeerProcess] by the peer's pidfd (`SO_PEERPIDFD`): the pid it
/// names, then, after [check], that the same process has not exited. A
/// pidfd can't be reused as a pid can.
Future<String?> checkPeerProcessByPidfd(
  Socket connection,
  Future<String?> Function(int pid) check,
) async {
  final Pidfd pidfd;
  switch (Pidfd.ofSocket(connection)) {
    case PeerPidfdOpened(pidfd: final opened):
      pidfd = opened;
    case PeerPidfdUnsupported():
      return 'this machine can not read a peer\'s pidfd';
    case PeerPidfdUnreadable(:final error):
      return 'its pidfd could not be read: ${error.message}';
  }
  try {
    final int pid;
    switch (pidfd.state()) {
      case Running(pid: final running):
        pid = running;
      case Exited() || Reaped():
        return 'it has ended';
      case Unobservable(:final cause):
        return 'its process could not be read: ${cause.name}';
    }
    final why = await check(pid);
    if (why != null) return why;
    return switch (pidfd.state()) {
      Running(pid: final now) when now == pid => null,
      Running() || Exited() || Reaped() => 'it ended during the check',
      Unobservable(:final cause) =>
        'its process could not be read again: ${cause.name}',
    };
  } finally {
    pidfd.close();
  }
}

/// How long a helper the check runs (`id`, `systemctl`) may take before it
/// is killed and its read counts as not made.
const helperLimit = Duration(seconds: 10);

/// What [program] printed on stdout when it exited 0 within [limit]; null
/// when it failed, or ran past [limit] and was killed.
Future<String?> stdoutOf(
  File program,
  List<String> args, {
  Duration limit = helperLimit,
}) async {
  final Process process;
  try {
    process = await Process.start(program.path, args);
  } on ProcessException {
    return null;
  }
  final stdout = process.stdout.transform(systemEncoding.decoder).join();
  unawaited(process.stderr.drain<void>());
  try {
    final code = await process.exitCode.timeout(limit);
    return code == 0 ? await stdout : null;
  } on TimeoutException {
    process.kill(ProcessSignal.sigkill);
    return null;
  }
}

/// [NamesUser] by the system's `id`.
Future<String?> nameUserWithId(UserId user) async {
  final id = SystemProgram.id.find();
  if (id == null) return null;
  final name = (await stdoutOf(id, ['-nu', '${user.number}']))?.trim();
  return name == null || name.isEmpty ? null : name;
}

/// [ReadsMainPid] by the system's `systemctl show`, asked about one unit at
/// a time: asked about several, it puts an empty line between them.
Future<int?> readMainPidWithSystemctl(RunnerUnit unit) async {
  final systemctl = SystemProgram.systemctl.find();
  if (systemctl == null) return null;
  final stdout = await stdoutOf(systemctl, [
    'show',
    '--property=MainPID',
    '--value',
    unit.name,
  ]);
  return stdout == null ? null : mainPidFromSystemctl(stdout);
}

/// The `MainPID` in [stdout], what `systemctl show --property=MainPID
/// --value` prints for one unit: a number alone on its line. Null for
/// anything else, an answer about several units included.
int? mainPidFromSystemctl(String stdout) {
  final value = stdout.endsWith('\n')
      ? stdout.substring(0, stdout.length - 1)
      : stdout;
  return _digits.hasMatch(value) ? int.parse(value) : null;
}

final _digits = RegExp(r'^[0-9]{1,10}$');
