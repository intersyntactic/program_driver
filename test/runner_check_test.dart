import 'dart:async';
import 'dart:io';

import 'package:is_driver_version_check/is_driver_version_check.dart'
    show PeerPidfdOpened, PeerPidfdUnreadable, PeerPidfdUnsupported, Pidfd;
import 'package:is_pool_user_vocabulary/is_pool_user_vocabulary.dart' show Suit;
import 'package:is_program_driver/src/runner_check.dart';
import 'package:is_program_driver/src/unit_name_prefix.dart';
import 'package:is_unix_socket_user_check/is_unix_socket_user_check.dart';
import 'package:test/test.dart';

import 'decisions_for_tests.dart';

void main() {
  late Directory dir;
  late ServerSocket listener;
  late Socket connection;

  setUp(() async {
    dir = Directory('/tmp').createTempSync('rc');
    listener = await ServerSocket.bind(
      InternetAddress('${dir.path}/s', type: InternetAddressType.unix),
      0,
    );
    listener.listen((_) {});
    connection = await Socket.connect(listener.address, 0);
  });

  tearDown(() async {
    connection.destroy();
    await listener.close();
    dir.deleteSync(recursive: true);
  });

  Future<RunnerMeasurement> measure(RunnerCheck check) =>
      check.measure(connection);

  String whyOf(RunnerMeasurement m) => switch (m) {
    RunnerNotConfirmed(:final why) => why,
    RunnerConfirmed() => fail('confirmed: $m'),
  };

  group('measure', () {
    test('names the suit the listener runs as, once it is the main process '
        'of one of that suit\'s runner units', () async {
      final asked = <String>[];
      final m = await measure(
        RunnerCheck(
          unitNamePrefix: enspyr,
          nameUser: (_) async => 'suit-1',
          checkPeerProcess: (_, check) => check(7),
          readMainPid: (unit) async {
            asked.add(unit.name);
            return unit.worn == SuitWorn.open ? 7 : 0;
          },
        ),
      );
      expect((m as RunnerConfirmed).suit, suit1);
      // Only this stack's units: never Hart's bare names.
      expect(asked, [
        'intersyntactic-enspyr-program-contained@suit-1.service',
        'intersyntactic-enspyr-program-open@suit-1.service',
      ]);
    });

    test('refuses a listener that is not its unit\'s main process', () async {
      expect(
        whyOf(await measure(runnerCheckNaming(suit1, mainPids: [8, 0]))),
        contains('not the MainPID 8'),
      );
    });

    test(
      'refuses when both runner units, or neither, have a main process',
      () async {
        for (final pids in [
          [7, 7],
          [7, 9],
          [0, 0],
        ]) {
          expect(
            whyOf(await measure(runnerCheckNaming(suit1, mainPids: pids))),
            contains('not one'),
          );
        }
      },
    );

    test('refuses when MainPID can not be read', () async {
      expect(
        whyOf(
          await measure(
            RunnerCheck(
              unitNamePrefix: enspyr,
              nameUser: (_) async => 'suit-1',
              checkPeerProcess: (_, check) => check(7),
              readMainPid: (unit) async =>
                  unit.worn == SuitWorn.open ? null : 7,
            ),
          ),
        ),
        contains('could not be read'),
      );
    });

    test('refuses a listener whose process the kernel says ended', () async {
      expect(
        whyOf(
          await measure(
            RunnerCheck(
              unitNamePrefix: enspyr,
              nameUser: (_) async => 'suit-1',
              checkPeerProcess: (_, _) async => 'it ended during the check',
              readMainPid: (_) async => 7,
            ),
          ),
        ),
        'it ended during the check',
      );
    });

    test('refuses a listener running as no suit, or as no user', () async {
      for (final name in ['airlock', 'program-driver-suit-1', null]) {
        expect(
          whyOf(
            await measure(
              RunnerCheck(
                unitNamePrefix: enspyr,
                nameUser: (_) async => name,
                checkPeerProcess: (_, check) => check(7),
                readMainPid: (_) async => 7,
              ),
            ),
          ),
          anyOf(contains('no suit'), contains('names no user')),
        );
      }
    });
  });

  group('confirmsRunnerOf', () {
    test('passes the suit measured at start, and refuses another', () async {
      final runner = await runnerOf(suit1, File('${dir.path}/s'));
      expect(
        await runnerCheckNaming(suit1).confirmsRunnerOf(runner)(connection),
        isNull,
      );
      expect(
        await runnerCheckNaming(suit2).confirmsRunnerOf(runner)(connection),
        "it is suit-2's, not suit-1's",
      );
    });
  });

  group('whyNotNamed', () {
    test('passes the name of the measured suit\'s program driver', () async {
      final runner = await runnerOf(suit1, File('${dir.path}/s'));
      expect(
        runner.whyNotNamed('DRIVER_NAME', 'program-driver-suit-1'),
        isNull,
      );
    });

    test('refuses another suit\'s driver, another kind of driver, and a '
        'name that is no driver\'s', () async {
      final runner = await runnerOf(suit1, File('${dir.path}/s'));
      for (final name in [
        'program-driver-suit-2',
        'file-driver-suit-1',
        'suit-1',
        'two words',
      ]) {
        expect(
          runner.whyNotNamed('DRIVER_NAME', name),
          'DRIVER_NAME is $name, but the runner is suit-1\'s, whose driver '
          'is program-driver-suit-1',
        );
      }
    });
  });

  /// Whether this kernel hands out a peer's pidfd: Linux 6.5 or later.
  bool peerPidfdReadable() {
    switch (Pidfd.ofSocket(connection)) {
      case PeerPidfdOpened(:final pidfd):
        pidfd.close();
        return true;
      case PeerPidfdUnsupported() || PeerPidfdUnreadable():
        return false;
    }
  }

  test('checkPeerProcessByPidfd hands the check this process\'s own pid '
      'where a peer\'s pidfd can be read, and refuses elsewhere', () async {
    int? handed;
    final why = await checkPeerProcessByPidfd(connection, (pid) async {
      handed = pid;
      return null;
    });
    if (peerPidfdReadable()) {
      expect(why, isNull);
      expect(handed, pid);
    } else {
      expect(why, contains('can not read'));
      expect(handed, isNull);
    }
  });

  test('checkPeerProcessByPidfd passes on the check\'s refusal', () async {
    final why = await checkPeerProcessByPidfd(
      connection,
      (_) async => 'not MainPID',
    );
    expect(why, peerPidfdReadable() ? 'not MainPID' : contains('can not read'));
  });

  test('stdoutOf kills a helper that runs past its limit', () async {
    final started = DateTime.now();
    expect(
      await stdoutOf(File('/bin/sleep'), [
        '5',
      ], limit: const Duration(milliseconds: 200)),
      isNull,
    );
    expect(
      DateTime.now().difference(started),
      lessThan(const Duration(seconds: 3)),
    );
    expect(await stdoutOf(File('/bin/echo'), ['hi']), 'hi\n');
    expect(await stdoutOf(File('/bin/sh'), ['-c', 'exit 3']), isNull);
  });

  test('mainPidFromSystemctl reads one unit\'s answer, and refuses an answer '
      'about several, which systemctl separates with an empty line', () {
    expect(mainPidFromSystemctl('1234\n'), 1234);
    expect(mainPidFromSystemctl('0\n'), 0);
    for (final refused in [
      '1234\n\n0\n',
      '1234\n0\n',
      '',
      '\n',
      '-1\n',
      'MainPID=1234\n',
      ' 1234\n',
      '12345678901\n',
    ]) {
      expect(mainPidFromSystemctl(refused), isNull, reason: refused);
    }
  });

  test('RunnerUnit names both of a suit\'s runner units in its stack', () {
    final suit101 = Suit.parse('suit-101')!;
    expect(
      [for (final u in RunnerUnit.of(enspyr, suit101)) u.name],
      [
        'intersyntactic-enspyr-program-contained@suit-101.service',
        'intersyntactic-enspyr-program-open@suit-101.service',
      ],
    );
  });

  test('UnitNamePrefix takes systemd\'s name characters ending in -, '
      'and nothing else', () {
    for (final ok in ['intersyntactic-enspyr-', 'a.b_c:d-', '-']) {
      expect(UnitNamePrefix.parse(ok)?.text, ok, reason: ok);
    }
    for (final bad in [
      '',
      'intersyntactic-enspyr',
      'a@b-',
      'has space-',
      'tab\t-',
      'slash/-',
      'é-',
      'x-\n',
    ]) {
      expect(UnitNamePrefix.parse(bad), isNull, reason: bad);
    }
  });

  test('nameUserWithId names this process\'s own user', () async {
    final uid = int.parse(Process.runSync('id', ['-u']).stdout.toString());
    expect(
      await nameUserWithId(UserId.parse(uid)!),
      Process.runSync('id', ['-un']).stdout.toString().trim(),
    );
  });
}
