import 'dart:io';

import 'package:is_driver_version_check/is_driver_version_check.dart'
    show Pidfd;
import 'package:is_program_driver/src/system_program.dart';
import 'package:test/test.dart';

/// `bin/driver.dart` run with [environment] and nothing else: its exit
/// code and what it wrote to stderr.
Future<({int code, String stderr})> startDriver(
  Map<String, String> environment,
) async {
  final r = await Process.run(
    Platform.resolvedExecutable,
    ['run', 'bin/driver.dart'],
    environment: {'PATH': Platform.environment['PATH']!, ...environment},
    includeParentEnvironment: false,
  );
  return (code: r.exitCode, stderr: '${r.stderr}');
}

void main() {
  late Directory dir;
  late Map<String, String> configured;

  setUp(() {
    dir = Directory('/tmp').createTempSync('ds');
    configured = {
      'HOME': Platform.environment['HOME']!,
      'DRIVER_NAME': 'program-driver-suit-1',
      'UNIT_NAME_PREFIX': 'intersyntactic-enspyr-',
      'INVOCATION_ID': '0123456789abcdef0123456789abcdef',
      'PROGRAM_RUNNER_SOCKET': '${dir.path}/run.sock',
      'LOGBOOK_READ_SOCKET': '${dir.path}/r.sock',
      'LOGBOOK_WRITE_SOCKET': '${dir.path}/w.sock',
    };
  });

  tearDown(() => dir.deleteSync(recursive: true));

  test('exits 78 without each setting it needs', () async {
    for (final name in [
      'DRIVER_NAME',
      'UNIT_NAME_PREFIX',
      'INVOCATION_ID',
      'PROGRAM_RUNNER_SOCKET',
      'LOGBOOK_READ_SOCKET',
      'LOGBOOK_WRITE_SOCKET',
    ]) {
      final r = await startDriver({...configured}..remove(name));
      expect(r.code, 78, reason: name);
      expect(r.stderr, contains(name));
    }
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('exits 78 for a unit name prefix that is empty or not one', () async {
    for (final bad in ['', 'intersyntactic-enspyr', 'a@b-', 'has space-']) {
      final r = await startDriver({...configured, 'UNIT_NAME_PREFIX': bad});
      expect(r.code, 78, reason: '"$bad"');
      expect(r.stderr, contains('UNIT_NAME_PREFIX'), reason: '"$bad"');
    }
  }, timeout: const Timeout(Duration(minutes: 2)));

  /// What the driver exits with on this machine when it can't confirm
  /// [otherwise]'s runner: 78 here if this machine can never confirm one.
  (int, String) exitHere((int, String) otherwise) => !Pidfd.isSupported
      ? (78, 'pidfd')
      : SystemProgram.systemctl.find() == null
      ? (78, 'no systemctl')
      : otherwise;

  test('no runner listening: exits 78 on a machine that can never confirm '
      'one, and 75 on one that can', () async {
    final r = await startDriver(configured);
    final (code, why) = exitHere((75, 'the runner on ${dir.path}/run.sock'));
    expect(r.code, code);
    expect(r.stderr, contains(why));
  }, timeout: const Timeout(Duration(minutes: 1)));

  test('a listener that is not a runner: exits 78 on a machine that can '
      'never confirm one, and 75 on one that can', () async {
    final listener = await ServerSocket.bind(
      InternetAddress('${dir.path}/run.sock', type: InternetAddressType.unix),
      0,
    );
    addTearDown(listener.close);
    listener.listen((s) => s.destroy());
    final r = await startDriver(configured);
    // This test's listener runs as the test's own user, which is no suit.
    final (code, why) = exitHere((75, 'not confirmed as a runner'));
    expect(r.code, code);
    expect(r.stderr, contains(why));
  }, timeout: const Timeout(Duration(minutes: 1)));
}
