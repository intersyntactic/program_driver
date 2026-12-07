import 'dart:io';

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

  test('exits 75 when no runner listens, before it writes anything', () async {
    final r = await startDriver(configured);
    expect(r.code, 75);
    expect(r.stderr, contains('the runner on ${dir.path}/run.sock'));
  }, timeout: const Timeout(Duration(minutes: 1)));

  test('exits 75 when the listener is not confirmed as a runner', () async {
    final listener = await ServerSocket.bind(
      InternetAddress('${dir.path}/run.sock', type: InternetAddressType.unix),
      0,
    );
    addTearDown(listener.close);
    listener.listen((s) => s.destroy());
    final r = await startDriver(configured);
    expect(r.code, 75);
    expect(r.stderr, contains('not confirmed as a runner'));
  }, timeout: const Timeout(Duration(minutes: 1)));
}
