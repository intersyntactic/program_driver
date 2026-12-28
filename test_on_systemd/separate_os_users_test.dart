/// The program driver as a box runs it: the released logbook, two suits'
/// runners and their drivers, each a systemd unit with an OS user of its
/// own, and every other entry written by the user that writes it on a box.
///
/// It runs as root, adds users and starts units, and removes none of them,
/// so it runs only on a machine made for it: `THROWAWAY_MACHINE=1` says so.
/// `EXECUTABLES` is the folder CI compiled the programs into.
@TestOn('linux')
library;

import 'dart:convert';
import 'dart:io';

import 'package:is_agent_loop_entries/is_agent_loop_entries.dart'
    show ActionProposedByAgentLoop;
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_driver_unit_take_loop/is_driver_unit_take_loop.dart'
    show ProgramDriver;
import 'package:is_driver_version_check/is_driver_version_check.dart'
    show DriverVersion, DriverVersionExpectedBody;
import 'package:is_logbook_client/is_logbook_client.dart';
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart'
    show Kind, TakeBody, TakeNonce, UserId;
import 'package:is_node_vocabulary/is_node_vocabulary.dart' show TrajectoryId;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';
import 'package:is_program_request_vocabulary/is_program_request_vocabulary.dart';
import 'package:is_trajectory_os_user_vocabulary/is_trajectory_os_user_vocabulary.dart'
    show NumberedSuit, ProgramDriverUser;
import 'package:test/test.dart';

import '../test/decisions_for_tests.dart';

const flightDirector = 'is-hart-flight-director';
const deckChief = 'is-hart-deck-chief';
const expectsVersions = 'is-hart-expects-versions';
const agentLoop = 'hart-loop-1';
const senders = 'is-hart-senders';

/// Under /var/lib, whose folders only root may write: the runner refuses a
/// programs folder below one that others may write.
const box = '/var/lib/hart-test';
const writeSocket = '/run/is-hart-logbook/logbook.sock';
const readSocket = '/run/is-hart-logbook-read/logbook.sock';

final sha = 'a' * 40;
final digest = 'c' * 12;
final trajectory = TrajectoryId.parse('a1' * 32)!;
final idProgram = ProgramName.parse('id')!;
final programsFolder = ProgramsFolder.parse('$box/programs')!;
const reader = LogbookReader(readSocket);

/// What [program] printed; the test fails when it exits other than 0.
String run(String program, List<String> arguments) {
  final r = Process.runSync(program, arguments);
  if (r.exitCode != 0) {
    fail('$program ${arguments.join(' ')}: ${r.stdout}${r.stderr}');
  }
  return '${r.stdout}'.trim();
}

/// What the logbook answered [user]'s entry of [kind]: the entry's id, or
/// why there is none.
Future<({ObjectId? entry, String said})> writeAs(
  String user,
  Kind kind,
  List<int> body, {
  ObjectId? after,
}) async {
  final process = await Process.start('runuser', [
    '-u', user, '--', //
    '$box/bin/write_entry', writeSocket, kind.name, after?.hex ?? '-',
  ]);
  process.stdin.add(body);
  await process.stdin.close();
  final (said, errors, code) = await (
    utf8.decodeStream(process.stdout),
    utf8.decodeStream(process.stderr),
    process.exitCode,
  ).wait;
  return (
    entry: code == 0 ? ObjectId.parse(said.trim()) : null,
    said: '$said$errors'.trim(),
  );
}

Future<ObjectId> mustWriteAs(
  String user,
  Kind kind,
  List<int> body, {
  ObjectId? after,
}) async {
  final written = await writeAs(user, kind, body, after: after);
  return written.entry ?? fail('$kind as $user: ${written.said}');
}

/// What [read] gives once it isn't null, asked for up to 30 seconds.
Future<T> eventually<T extends Object>(
  String what,
  Future<T?> Function() read,
) async {
  final until = DateTime.now().add(const Duration(seconds: 30));
  while (DateTime.now().isBefore(until)) {
    if (await read() case final value?) return value;
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  fail('never $what');
}

String driverUnit(NumberedSuit suit) => 'hart-program-driver@${suit.n}.service';
String runnerUnit(NumberedSuit suit) =>
    'hart-program-contained@${suit.n}.service';

String senderTable() {
  final drivers = [driver1, driver2];
  return [
    '$flightDirector flight-director-decision-on-action '
        'outcome-of-proposed-action',
    '$deckChief users-assigned-to-trajectory',
    '$expectsVersions driver-version-expected',
    '$agentLoop action-proposed-by-agent-loop',
    for (final driver in drivers) ...[
      '${driver.name} take outcome-of-proposed-action driver-process-serving '
          'driver-process-stopped',
      'driver: ${driver.name} ${driver.name}='
          'hart-program-driver@${driver.suit.name.split('-').last}.service',
      'suit-driver: ${driver.name}=${driver.suit.name}',
    ],
    'reads: root *',
    '',
  ].join('\n');
}

const logbookUnit =
    '''
[Service]
User=is-hart-logbook
Group=$senders
ExecStart=$box/bin/logbook_service
StateDirectory=is-hart-logbook
StateDirectoryMode=0700
RuntimeDirectory=is-hart-logbook is-hart-logbook-read
RuntimeDirectoryMode=0750
UMask=0007
Environment=LOGBOOK_DIR=/var/lib/is-hart-logbook
Environment=LOGBOOK_SOCKET=$writeSocket
Environment=LOGBOOK_READ_SOCKET=$readSocket
Environment=LOGBOOK_SENDERS=$box/senders
''';

const runnerUnitTemplate =
    '''
[Service]
User=hart-suit-%i
Group=hart-suit-%i
ExecStart=$box/bin/service
Environment=PROGRAM_DRIVER_SOCKET=/run/is-hart-program/hart-suit-%i/driver.sock
Environment=PROGRAM_DRIVER_CALLER=hart-program-driver-suit-%i
Environment=PROGRAM_DRIVER_ROOT=/home/hart-suit-%i
Environment=PROGRAM_DRIVER_PROGRAMS=$box/programs
RuntimeDirectory=is-hart-program/hart-suit-%i
RuntimeDirectoryMode=0750
UMask=0007
KillMode=control-group
TimeoutStopSec=15
NoNewPrivileges=true
''';

final driverUnitTemplate =
    '''
[Unit]
PartOf=hart-program-contained@%i.service
After=hart-program-contained@%i.service

[Service]
User=hart-program-driver-suit-%i
SupplementaryGroups=hart-suit-%i $senders
Slice=intersyntactic-version_${sha}_$digest.slice
ExecStartPre=/usr/bin/timeout 10 /bin/sh -c 'until [ -S /run/is-hart-program/hart-suit-%i/driver.sock ]; do sleep 0.1; done'
ExecStart=$box/bin/driver
ExecStopPost=$box/bin/stopped
Environment=DRIVER_NAME=hart-program-driver-suit-%i
Environment=PROGRAM_RUNNER_SOCKET=/run/is-hart-program/hart-suit-%i/driver.sock
Environment=LOGBOOK_READ_SOCKET=$readSocket
Environment=LOGBOOK_WRITE_SOCKET=$writeSocket
UMask=0077
KillMode=control-group
TimeoutStopSec=60
NoNewPrivileges=true
''';

/// Adds the box's users, installs its programs and units, and starts them.
Future<void> setUpBox(Directory executables) async {
  run('groupadd', [senders]);
  for (final user in [
    'is-hart-logbook',
    flightDirector,
    deckChief,
    expectsVersions,
    agentLoop,
    driver1.name,
    driver2.name,
  ]) {
    run('useradd', ['--system', '--user-group', '-G', senders, user]);
  }
  for (final suit in [suit1, suit2]) {
    run('useradd', ['--create-home', '--user-group', suit.name]);
  }

  for (final folder in ['bin', 'programs']) {
    Directory('$box/$folder').createSync(recursive: true);
  }
  for (final name in [
    'logbook_service',
    'write_entry',
    'service',
    'driver',
    'stopped',
  ]) {
    run('install', [
      '-m', '0755', //
      '${executables.path}/$name', '$box/bin/$name',
    ]);
  }
  Link('$box/programs/id').createSync('/usr/bin/id');
  File('$box/senders').writeAsStringSync(senderTable());
  run('chmod', ['-R', 'go-w,a+rX', box]);

  const units = '/run/systemd/system';
  Directory(units).createSync(recursive: true);
  File('$units/is-hart-logbook.service').writeAsStringSync(logbookUnit);
  File('$units/hart-program-contained@.service')
      .writeAsStringSync(runnerUnitTemplate);
  File('$units/hart-program-driver@.service')
      .writeAsStringSync(driverUnitTemplate);
  run('systemctl', ['daemon-reload']);

  run('systemctl', ['start', 'is-hart-logbook.service']);
  await eventually(
    'a logbook listening',
    () async =>
        FileSystemEntity.typeSync(readSocket) ==
            FileSystemEntityType.unixDomainSock
        ? true
        : null,
  );
  for (final driver in [driver1, driver2]) {
    await mustWriteAs(
      expectsVersions,
      Kind.driverVersionExpected,
      DriverVersionExpectedBody(
        ProgramDriver(driver).name,
        DriverVersion.parseExpected('$sha-$digest')!,
      ).encode(),
    );
  }
  for (final suit in [suit1, suit2]) {
    run('systemctl', ['start', runnerUnit(suit), driverUnit(suit)]);
  }
}

void main() {
  /// The last entry on the trajectory's path.
  late ObjectId pathTip;

  setUpAll(() async {
    final env = Platform.environment;
    if (!env.containsKey('THROWAWAY_MACHINE')) {
      fail('it adds users and units: set THROWAWAY_MACHINE=1 where it may');
    }
    await setUpBox(Directory(env['EXECUTABLES'] ?? fail('no EXECUTABLES')));
    pathTip = await mustWriteAs(
      deckChief,
      Kind.usersAssignedToTrajectory,
      utf8.encode(
        '{"trajectory":"${trajectory.hex}","mission":"${'b1' * 32}",'
        '"loopUser":"$agentLoop","suit":"${suit1.name}"}',
      ),
    );
  });

  /// The agent loop's next proposal, to run `id` on [args], and the flight
  /// director's allow of it to [suit]'s driver: the allow's id.
  Future<ObjectId> allow(List<String> args, NumberedSuit suit) async {
    final previous = pathTip;
    final decided = decidedStart(
      idProgram,
      Args.parse(args)!,
      trajectory: trajectory,
      suit: suit,
      previous: previous,
      programsIn: programsFolder,
    );
    pathTip = await mustWriteAs(
      agentLoop,
      ActionProposedByAgentLoop.kind,
      utf8.encode(decided.proposal),
      after: previous,
    );
    return mustWriteAs(
      flightDirector,
      Kind.flightDirectorDecisionOnAction,
      decided.body,
    );
  }

  /// The entries after [decision] on its chain, oldest first.
  Future<List<Entry>> chainAfter(ObjectId decision) async {
    final chain = <Entry>[];
    var at = await reader.tip(decision);
    while (at != null && at != decision) {
      switch (await reader.get(at)) {
        case GotEntry(:final entry):
          chain.insert(0, entry);
          at = entry.previous;
        case final GotEntryWithoutHeader other:
          fail('$at: $other');
        case final GotNone other:
          fail('$at: $other');
        case final GotUnreadable other:
          fail('$at: $other');
        case final GotFailed other:
          fail('$at: $other');
      }
    }
    return chain;
  }

  UserId userId(ProgramDriverUser user) =>
      UserId.parse(int.parse(run('id', ['-u', user.name])))!;

  test('a run the flight director allowed is taken by the suit\'s driver and '
      'run as the suit', () async {
    final decision = await allow(['-un'], suit1);
    final chain = await eventually('an outcome', () async {
      final chain = await chainAfter(decision);
      return chain.length >= 2 ? chain : null;
    });
    expect(chain.map((e) => e.kind), [Kind.take, Kind.outcomeOfProposedAction]);
    expect(TakeBody.parse(chain[0].body)!.user, userId(driver1));
    final read = readOutcomeOfProposedAction(utf8.decode(chain[1].body))!;
    final outcome = Outcome.fromJson(read.result, RunResult.fromJson);
    expect(
      outcome,
      isA<Ran<RunResult>>().having(
        (ran) => ran.output,
        'output',
        isA<Exited>()
            .having((e) => e.exitCode, 'exitCode', 0)
            .having((e) => e.output?.stdout, 'stdout', '${suit1.name}\n'),
      ),
    );
  });

  test('a run allowed to the driver of a suit the trajectory doesn\'t have is '
      'refused when that driver takes it', () async {
    final decision = await allow(['-u'], suit2);
    await eventually('a refused take in the journal', () async {
      final journal = run('journalctl', [
        '--no-pager', '-o', 'cat', '-u', driverUnit(suit2), //
      ]);
      return journal.contains(
            'take of decision ${decision.hex} refused: not-owner',
          )
          ? true
          : null;
    });
    expect(await chainAfter(decision), isEmpty);
  });

  test('only the driver a run is allowed to may take it', () async {
    // Stopped, so the allow is still untaken when the others try.
    run('systemctl', ['stop', driverUnit(suit1)]);
    final decision = await allow(['-g'], suit1);
    final byOtherDriver = await writeAs(
      driver2.name,
      Kind.take,
      TakeBody(userId(driver2), TakeNonce.generate()).encode(),
      after: decision,
    );
    expect(byOtherDriver.entry, isNull);
    expect(byOtherDriver.said, contains('not-a-user-of-the-driver'));
    // The right user, but outside its unit.
    final outsideTheUnit = await writeAs(
      driver1.name,
      Kind.take,
      TakeBody(userId(driver1), TakeNonce.generate()).encode(),
      after: decision,
    );
    expect(outsideTheUnit.entry, isNull);
    expect(outsideTheUnit.said, contains('not-in-the-driver-unit'));
    expect(await chainAfter(decision), isEmpty);
  });
}
