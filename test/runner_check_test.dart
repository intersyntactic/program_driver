import 'dart:async';
import 'dart:io';

import 'package:is_driver_version_check/is_driver_version_check.dart'
    show PeerPidfdOpened, PeerPidfdUnreadable, PeerPidfdUnsupported, Pidfd;
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart' show UserId;
import 'package:is_program_driver/src/runner_check.dart';
import 'package:is_trajectory_os_user_vocabulary/is_trajectory_os_user_vocabulary.dart'
    show OneUser, ProgramDriverUser;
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
    RunnerOfAnotherUser() || RunnerConfirmed() => fail('not a refusal: $m'),
  };

  group('measure', () {
    test(
      'confirms its driver\'s suit\'s runner once the listener runs as '
      'that suit and is the main process of one of its runner units',
      () async {
        final asked = <String>[];
        final m = await measure(
          RunnerCheck(
            driver1,
            nameUser: (_) async => 'hart-suit-1',
            checkPeerProcess: (_, check) => check(7),
            readMainPid: (unit) async {
              asked.add(unit.name);
              return unit.network == NetworkMode.open ? 7 : 0;
            },
          ),
        );
        expect((m as RunnerConfirmed).suit, suit1);
        expect(m.user, driver1);
        expect(asked, [
          'hart-program-contained@1.service',
          'hart-program-open@1.service',
        ]);
      },
    );

    test(
      'on a one-user box, confirms root\'s runner by its @root units',
      () async {
        final rootDriver = ProgramDriverUser.ofRoot(agency);
        final asked = <String>[];
        final m = await measure(
          RunnerCheck(
            rootDriver,
            nameUser: (_) async => 'root',
            checkPeerProcess: (_, check) => check(7),
            readMainPid: (unit) async {
              asked.add(unit.name);
              return unit.network == NetworkMode.contained ? 7 : 0;
            },
          ),
        );
        expect((m as RunnerConfirmed).suit, OneUser.root);
        expect(asked, [
          'hart-program-contained@root.service',
          'hart-program-open@root.service',
        ]);
      },
    );

    test('refuses a listener that is not its unit\'s main process', () async {
      expect(
        whyOf(await measure(runnerCheckOf(driver1, mainPids: [8, 0]))),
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
            whyOf(await measure(runnerCheckOf(driver1, mainPids: pids))),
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
              driver1,
              nameUser: (_) async => 'hart-suit-1',
              checkPeerProcess: (_, check) => check(7),
              readMainPid: (unit) async =>
                  unit.network == NetworkMode.open ? null : 7,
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
              driver1,
              nameUser: (_) async => 'hart-suit-1',
              checkPeerProcess: (_, _) async => 'it ended during the check',
              readMainPid: (_) async => 7,
            ),
          ),
        ),
        'it ended during the check',
      );
    });

    test('refuses a listener running as another suit, another agency\'s '
        'suit, no suit, or a driver, as another user\'s runner, before '
        'asking systemd anything', () async {
      for (final name in [
        'hart-suit-2',
        'acme-suit-1',
        'suit-1',
        'root',
        'hart-program-driver-suit-1',
        'airlock',
      ]) {
        var asked = false;
        final m = await measure(
          RunnerCheck(
            driver1,
            nameUser: (_) async => name,
            checkPeerProcess: (_, check) => check(7),
            readMainPid: (_) async {
              asked = true;
              return 7;
            },
          ),
        );
        expect(m, isA<RunnerOfAnotherUser>(), reason: name);
        expect(
          '$m',
          'it runs as $name, not hart-program-driver-suit-1\'s suit hart-suit-1',
          reason: name,
        );
        expect(asked, isFalse, reason: name);
      }
    });

    test('a listener whose uid names no user is not confirmed', () async {
      expect(
        whyOf(
          await measure(
            RunnerCheck(
              driver1,
              nameUser: (_) async => null,
              checkPeerProcess: (_, check) => check(7),
              readMainPid: (_) async => 7,
            ),
          ),
        ),
        contains('names no user'),
      );
    });
  });

  group('confirmsRunner', () {
    test('passes its own suit\'s runner, and refuses another\'s', () async {
      expect(await runnerCheckOf(driver1).confirmsRunner(connection), isNull);
      expect(
        await runnerCheckOf(
          driver1,
          runsAs: 'hart-suit-2',
        ).confirmsRunner(connection),
        "it runs as hart-suit-2, not hart-program-driver-suit-1's suit "
        'hart-suit-1',
      );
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

  test('RunnerUnit names both of a suit\'s runner units by its agency and '
      'number, or root', () {
    expect(
      [for (final u in RunnerUnit.of(driver2)) u.name],
      ['hart-program-contained@2.service', 'hart-program-open@2.service'],
    );
    expect(
      [for (final u in RunnerUnit.of(ProgramDriverUser.ofRoot(agency))) u.name],
      ['hart-program-contained@root.service', 'hart-program-open@root.service'],
    );
  });

  test('nameUserWithId names this process\'s own user', () async {
    final uid = int.parse(Process.runSync('id', ['-u']).stdout.toString());
    expect(
      await nameUserWithId(UserId.parse(uid)!),
      Process.runSync('id', ['-un']).stdout.toString().trim(),
    );
  });
}
