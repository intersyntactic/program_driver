import 'dart:async';
import 'dart:io';

import 'package:is_airlock_api/is_airlock_api.dart' show ProgramDriver;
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
import 'package:is_logbook_format/is_logbook_format.dart' show DriverName;
import 'package:is_pool_user_vocabulary/is_pool_user_vocabulary.dart' show Suit;
import 'package:is_unix_socket_user_check/is_unix_socket_user_check.dart';

import 'program_runner_socket.dart' show ConfirmsRunner;
import 'system_program.dart';
import 'unit_name_prefix.dart';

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

/// How a suit is worn, which picks the one of its two runner units that
/// runs: with the network closed, or open.
enum SuitWorn { contained, open }

/// One of a suit's two runner units, as systemd names it in this stack.
/// Made only from a suit and the stack's prefix, so no other unit's name
/// can reach `systemctl`.
final class RunnerUnit {
  const RunnerUnit._(this.prefix, this.suit, this.worn);

  final UnitNamePrefix prefix;
  final Suit suit;
  final SuitWorn worn;

  /// Both of [suit]'s runner units in the stack named by [prefix]; exactly
  /// one runs while it is worn.
  static List<RunnerUnit> of(UnitNamePrefix prefix, Suit suit) => [
    for (final worn in SuitWorn.values) RunnerUnit._(prefix, suit, worn),
  ];

  String get name => '${prefix}program-${worn.name}@${suit.name}.service';

  @override
  String toString() => name;
}

/// What [RunnerCheck.measure] found on a connection to the runner's socket.
sealed class RunnerMeasurement {
  const RunnerMeasurement();
}

/// The listener is the main process of [suit]'s runner unit, running as
/// [suit]: the suit whose programs this driver may start. Made only by
/// [RunnerCheck.measure], so a driver's suit is always one the kernel named.
final class RunnerConfirmed extends RunnerMeasurement {
  const RunnerConfirmed._(this.suit);

  final Suit suit;

  /// The driver whose starts this runner runs: [suit]'s program driver.
  ProgramDriver get driver => ProgramDriver(suit);

  /// Why [name], which [setting] gave this driver unit, is not [driver]'s
  /// name; null when it is. A name never chooses the driver, it is only
  /// checked against the one the runner's suit gives.
  String? whyNotNamed(String setting, String name) =>
      DriverName.parse(name) == driver.name
      ? null
      : '$setting is $name, but the runner is $suit\'s, whose driver is '
            '$driver';

  @override
  String toString() => 'the runner of $suit';
}

/// The listener could not be confirmed as a runner, because [why]. Every
/// read that could not be made lands here, never as a pass.
final class RunnerNotConfirmed extends RunnerMeasurement {
  const RunnerNotConfirmed(this.why);

  final String why;

  @override
  String toString() => why;
}

/// Confirms the process listening on the runner's socket is the runner, and
/// says which suit it runs as, before anything is sent to it.
///
/// The socket's folder is the suit's own, so a program the runner started
/// can delete the socket and listen at its path; it would pass a check of
/// the user. It can never be its unit's main process, so the listener's pid
/// must be the `MainPID` of exactly one of the suit's two runner units,
/// read after the pid, and the listener must still be alive after that.
final class RunnerCheck {
  RunnerCheck({
    required this.unitNamePrefix,
    SocketUserReader? userReader,
    this.checkPeerProcess = checkPeerProcessByPidfd,
    this.nameUser = nameUserWithId,
    this.readMainPid = readMainPidWithSystemctl,
  }) : userReader = userReader ?? SocketUserReader();

  /// The stack's prefix: only its runner units are asked about.
  final UnitNamePrefix unitNamePrefix;
  final SocketUserReader userReader;
  final ChecksPeerProcess checkPeerProcess;
  final NamesUser nameUser;
  final ReadsMainPid readMainPid;

  /// The suit the listener on [connection] runs as, once it is confirmed as
  /// that suit's runner unit's main process.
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
    final suit = Suit.parse(name);
    if (suit == null) return RunnerNotConfirmed('it runs as $name, no suit');
    final units = RunnerUnit.of(unitNamePrefix, suit);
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
    return why == null ? RunnerConfirmed._(suit) : RunnerNotConfirmed(why);
  }

  /// A [ConfirmsRunner] that passes only [expected]'s runner: the suit this
  /// driver measured at its start, so the socket's path can't later lead it
  /// to another suit's runner.
  ConfirmsRunner confirmsRunnerOf(RunnerConfirmed expected) =>
      (connection) async => switch (await measure(connection)) {
        RunnerConfirmed(:final suit) when suit == expected.suit => null,
        RunnerConfirmed(:final suit) =>
          'it is $suit\'s, not ${expected.suit}\'s',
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
