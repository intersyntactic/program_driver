import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_driver_unit_take_loop/is_driver_unit_take_loop.dart';
import 'package:is_driver_version_check/is_driver_version_check.dart'
    show TakeNonce;
import 'package:is_logbook/is_logbook.dart';
import 'package:is_logbook/service.dart';
import 'package:is_logbook_client/is_logbook_client.dart';
import 'package:is_logbook_format/is_logbook_format.dart' show Kind;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';
import 'package:is_program_driver/is_program_driver.dart';
import 'package:is_program_driver/src/allowed_starts.dart';
import 'package:is_program_driver/src/program_runner_socket.dart';
import 'package:is_program_driver/src/runner_wire.dart';
import 'package:is_program_request_vocabulary/is_program_request_vocabulary.dart';
import 'package:is_unix_socket_user_check/is_unix_socket_user_check.dart';
import 'package:test/test.dart';

final me = UserId.parse(
  int.parse(Process.runSync('id', ['-u']).stdout.toString().trim()),
)!;
final sh = ProgramName.parse('sh')!;
final decisionKind = Kind.parse('decision')!;
final takeKind = Kind.parse('take')!;
final outcomeKind = Kind.parse('outcome')!;
final servingKind = Kind.parse('serving')!;

Uint8List bytesOf(String s) => utf8.encode(s);

/// Stand-in bodies on made-up kinds: a decision is
/// `allow <driver> <request JSON>`, a take is `<unit> <nonce>`, an outcome
/// is its JSON, and serving is `<unit> serves <driver>`. The real airlock kinds can't be modelled by
/// one test user: only the airlock's user may extend a real decision chain.
final class StandInEntries
    implements ReadsAndWritesTakeEntries<RunProgramRequest, ExecResult> {
  StandInEntries(this.unit, {this.driver = 'program-driver-suit-1'});

  final String unit;
  final String driver;

  @override
  Set<Kind> get kinds => {decisionKind, takeKind, outcomeKind};

  @override
  EntryToWrite get serving =>
      (kind: servingKind, body: bytesOf('$unit serves $driver'));

  @override
  RunProgramRequest? allowed(Entry entry) {
    if (entry.kind != decisionKind) return null;
    final text = utf8.decode(entry.body);
    final prefix = 'allow $driver ';
    if (!text.startsWith(prefix)) return null;
    return switch (programRequestFromJson(
      jsonDecode(text.substring(prefix.length)),
    )) {
      final RunProgramRequest run => run,
      ListInstalledProgramsRequest() => null,
    };
  }

  @override
  bool onlyReads(RunProgramRequest action) => false;

  @override
  EntryToWrite take(TakeNonce nonce) =>
      (kind: takeKind, body: bytesOf('$unit ${nonce.hex}'));

  @override
  ({bool byThisUnit, TakeNonce nonce})? readTake(Entry entry) {
    if (entry.kind != takeKind) return null;
    return switch (utf8.decode(entry.body).split(' ')) {
      [final who, final hex] when TakeNonce.parse(hex) != null => (
        byThisUnit: who == unit,
        nonce: TakeNonce.parse(hex)!,
      ),
      _ => null,
    };
  }

  @override
  EntryToWrite outcome(RunProgramRequest action, Outcome<ExecResult> outcome) =>
      (
        kind: outcomeKind,
        body: bytesOf(jsonEncode(outcome.toJson((r) => r.toJson()))),
      );
}

void main() {
  final myName = Process.runSync('id', ['-un']).stdout.toString().trim();
  late Directory dir;
  late Directory root;
  late File runnerSocket;
  late LogbookService logbook;
  late LogbookWriter writer;
  late LogbookReader reader;

  setUp(() async {
    // Unix socket paths are short (about 104 bytes on macOS).
    dir = Directory('/tmp').createTempSync('as');
    root = Directory('${dir.path}/home')..createSync();
    runnerSocket = File('${dir.path}/run.sock');
    Link('${dir.path}/programs/sh').createSync('/bin/sh', recursive: true);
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
      socket: runnerSocket,
      timeout: const Duration(seconds: 30),
    );
    addTearDown(runner.close);
    logbook = await LogbookService.start(
      Logbook.open(Directory('${dir.path}/j')..createSync())!,
      SenderTable.parse(
        bytesOf(
          '$myName decision take outcome serving\n'
          'extends: take decision\n'
          'extends: outcome take\n'
          'reads: $myName *\n',
        ),
      ),
      File('${dir.path}/w.sock'),
      readSocket: File('${dir.path}/r.sock'),
    );
    writer = LogbookWriter('${dir.path}/w.sock');
    reader = LogbookReader('${dir.path}/r.sock');
  });

  tearDown(() async {
    await logbook.close();
    dir.deleteSync(recursive: true);
  });

  Future<ObjectId> allow(RunProgramRequest start) async =>
      switch (await writer.write(
        decisionKind,
        bytesOf('allow program-driver-suit-1 ${jsonEncode(start.toJson())}'),
      )) {
        Written(:final entry) => entry,
        final other => throw StateError('$other'),
      };

  /// The entries after [decision] on its chain once there are [length].
  Future<List<Entry>> chainAfter(ObjectId decision, int length) async {
    final until = DateTime.now().add(const Duration(seconds: 10));
    while (true) {
      final chain = <Entry>[];
      var at = await reader.tip(decision);
      while (at != null && at != decision) {
        final entry = (await reader.get(at) as GotEntry).entry;
        chain.insert(0, entry);
        at = entry.previous;
      }
      if (chain.length >= length) return chain;
      if (DateTime.now().isAfter(until)) fail('never $length after $decision');
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  Outcome<ExecResult> outcomeOf(Entry entry) => Outcome.fromJson(
    jsonDecode(utf8.decode(entry.body)),
    ExecResult.fromJson,
  );

  DriverUnitTakeLoop<RunProgramRequest, ExecResult> startTakeLoop(
    ConfirmsRunner confirmRunner,
  ) {
    final loop = takeLoopOfAllowedStarts(
      entries: StandInEntries('program-driver-suit-1'),
      subscribe: reader.subscribe,
      write: writer.write,
      runner: ProgramRunnerSocket(runnerSocket, confirmRunner: confirmRunner),
    );
    addTearDown(loop.close);
    unawaited(loop.run());
    return loop;
  }

  test(
    'the driver is served by a root entry before any start is taken',
    () async {
      final decision = await allow(RunProgramRequest(sh, Args(['-c', 'true'])));
      startTakeLoop((_) async => null);
      await chainAfter(decision, 2);
      final served = await reader
          .subscribe(kinds: {servingKind})
          .expand((s) => [if (s case final Entry entry) entry])
          .first;
      expect(served.previous, isNull);
      expect(
        utf8.decode(served.body),
        'program-driver-suit-1 serves program-driver-suit-1',
      );
    },
  );

  test(
    'an allowed start is taken, run once, and its outcome recorded',
    () async {
      startTakeLoop((_) async => null);
      final decision = await allow(
        RunProgramRequest(sh, Args(['-c', 'echo hi; echo x >> ran'])),
      );
      final chain = await chainAfter(decision, 2);
      expect(chain.map((e) => e.kind), [takeKind, outcomeKind]);
      final exited = (outcomeOf(chain[1]) as Ran<ExecResult>).output as Exited;
      expect(exited.exitCode, 0);
      expect(exited.stdout, 'hi\n');
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(File('${root.path}/ran').readAsStringSync(), 'x\n');
    },
  );

  test(
    'a runner it can not confirm: taken, nothing ran, recorded so',
    () async {
      startTakeLoop((_) async => 'its pid is not MainPID');
      final decision = await allow(
        RunProgramRequest(sh, Args(['-c', 'touch ran'])),
      );
      final chain = await chainAfter(decision, 2);
      expect(
        (outcomeOf(chain[1]) as NothingRan).why,
        contains('not the runner'),
      );
      expect(File('${root.path}/ran').existsSync(), isFalse);
    },
  );
}
