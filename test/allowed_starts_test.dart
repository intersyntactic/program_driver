import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:is_agent_loop_entries/is_agent_loop_entries.dart'
    show ActionProposedByAgentLoop;
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_driver_unit_take_loop/is_driver_unit_take_loop.dart'
    hide ProgramDriver;
import 'package:is_driver_unit_take_loop/is_driver_unit_take_loop.dart'
    as take_loop
    show ProgramDriver;
import 'package:is_driver_version_check/is_driver_version_check.dart'
    show DriverVersion, DriverVersionExpectedBody, UnitName;
import 'package:is_logbook/is_logbook.dart';
import 'package:is_logbook/service.dart';
import 'package:is_logbook_client/is_logbook_client.dart';
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart'
    show Kind, SenderWritableKind, TakeBody, TakeNonce, UserId;
import 'package:is_node_vocabulary/is_node_vocabulary.dart'
    show EntryId, TrajectoryId;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';
import 'package:is_program_driver/is_program_driver.dart';
import 'package:is_trajectory_os_user_vocabulary/is_trajectory_os_user_vocabulary.dart'
    show NumberedSuit;
import 'package:is_program_driver/src/allowed_starts.dart';
import 'package:is_program_driver/src/program_runner_socket.dart';
import 'package:is_program_request_vocabulary/is_program_request_vocabulary.dart';
import 'package:is_relative_path_vocabulary/is_relative_path_vocabulary.dart';
import 'package:test/test.dart';

import 'decisions_for_tests.dart';

final me = UserId.parse(
  int.parse(Process.runSync('id', ['-u']).stdout.toString().trim()),
)!;
final sh = ProgramName.parse('sh')!;
final trajectory = TrajectoryId.parse('a1' * 32)!;
final run = UnitRun.parse('0123456789abcdef0123456789abcdef')!;
final unit = UnitName.parse('hart-program-driver@1.service')!;

/// The version every connection reads as running, in [unit], and the one
/// the logbook is told to expect.
final version = DriverVersion.parse(
  '0::/intersyntactic.slice/intersyntactic-version_'
  '${'a' * 40}_${'c' * 12}.slice/${unit.value}',
)!;

/// This test's own process, which outlives every connection it makes.
final class _ThisProcess implements DriverProcess {
  const _ThisProcess();

  @override
  ProcessLife life() => Alive(pid);

  @override
  void close() {}
}

/// The take loop against a real logbook service and a real runner, every
/// entry written as one test user: the loop's trajectory and proposal, the
/// airlock's allow built as the airlock builds one, then the driver's
/// serving entry, take and outcome.
void main() {
  final myName = Process.runSync('id', ['-un']).stdout.toString().trim();
  late Directory dir;
  late Directory root;
  late File runnerSocket;
  late ProgramsFolder programsFolder;
  late LogbookService logbook;
  late LogbookWriter writer;
  late LogbookReader reader;

  /// The last entry on the trajectory's path, once it is assigned.
  ObjectId? pathTip;

  setUp(() async {
    // Unix socket paths are short (about 104 bytes on macOS).
    dir = Directory('/tmp').createTempSync('as');
    pathTip = null;
    root = Directory('${dir.path}/home')..createSync();
    runnerSocket = File('${dir.path}/run.sock');
    Link('${dir.path}/programs/sh').createSync('/bin/sh', recursive: true);
    // A test's folders are its own user's, under a /tmp anyone may write,
    // so the folder is read as if root had installed it.
    final installed = InstalledPrograms.read(
      Directory('${dir.path}/programs'),
      driverUser: me.number,
      stat: (_) => (owner: 0, mode: 493), // 0755
    );
    programsFolder = installed.folder;
    final runner = await ProgramDriver.start(
      root: root,
      programs: installed,
      caller: me,
      socket: runnerSocket,
      timeout: const Duration(seconds: 30),
    );
    addTearDown(runner.close);
    logbook = await LogbookService.start(
      Logbook.open(Directory('${dir.path}/j')..createSync())!,
      SenderTable.parse(
        utf8.encode(
          '$myName users-assigned-to-trajectory action-proposed-by-agent-loop '
          'flight-director-decision-on-action take outcome-of-proposed-action '
          'driver-process-serving driver-version-expected\n'
          'reads: $myName *\n'
          'driver: ${driver1.name} $myName=${unit.value}\n',
        ),
      ),
      File('${dir.path}/w.sock'),
      readSocket: File('${dir.path}/r.sock'),
      // A test runs in no systemd unit, so every connection reads as the
      // driver's unit, in a version slice, and alive.
      readDriverProcess: (_) =>
          DriverProcessRead.of(const _ThisProcess(), version)!,
    );
    writer = LogbookWriter('${dir.path}/w.sock');
    reader = LogbookReader('${dir.path}/r.sock');
    expect(
      await writer.write(
        Kind.driverVersionExpected,
        DriverVersionExpectedBody(
          take_loop.ProgramDriver(driver1).name,
          version,
        ).encode(),
      ),
      isA<Written>(),
    );
  });

  tearDown(() async {
    await logbook.close();
    dir.deleteSync(recursive: true);
  });

  Future<ObjectId> write(
    SenderWritableKind kind,
    List<int> body, {
    ObjectId? after,
  }) async => switch (await writer.write(kind, body, previous: after)) {
    Written(:final entry) || AlreadyRecorded(:final entry) => entry,
    WriteRefused(:final why) => throw StateError('$kind refused: $why'),
    final other => throw StateError('$kind: $other'),
  };

  /// The loop's next proposal on the trajectory, to start `sh` on [args]
  /// as [suit], and the flight director's decision on it: the decision's id
  /// and the proposal's.
  Future<({ObjectId decision, EntryId proposed})> propose(
    Args args, {
    NumberedSuit? suit,
  }) async {
    final previous = pathTip ??= await write(
      Kind.usersAssignedToTrajectory,
      utf8.encode(
        '{"trajectory":"${trajectory.hex}","mission":"${'b1' * 32}",'
        '"loopUser":"${me.number}","suit":"5001"}',
      ),
    );
    final decided = decidedStart(
      sh,
      args,
      trajectory: trajectory,
      suit: suit ?? suit1,
      previous: previous,
      programsIn: programsFolder,
    );
    final proposal = pathTip = await write(
      ActionProposedByAgentLoop.kind,
      utf8.encode(decided.proposal),
      after: previous,
    );
    expect(EntryId.parse(proposal.hex), decided.proposed);
    return (
      decision: await write(Kind.flightDirectorDecisionOnAction, decided.body),
      proposed: decided.proposed,
    );
  }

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

  ({EntryId proposed, Outcome<RunResult> outcome}) outcomeOf(Entry entry) {
    final read = readOutcomeOfProposedAction(utf8.decode(entry.body))!;
    return (
      proposed: read.proposed,
      outcome: Outcome.fromJson(read.result, RunResult.fromJson),
    );
  }

  Future<DriverUnitTakeLoop<StartToTake, RunResult>> startTakeLoop(
    ConfirmsRunner confirmRunner, {
    List<TakeLoopProblem>? problems,
  }) async {
    final loop = takeLoopOfAllowedStarts(
      entries: StartTakeEntries(
        runner: await runnerOf(suit1, runnerSocket),
        run: run,
        user: me,
        programsFolder: programsFolder,
        installedPrograms: [sh],
      ),
      subscribe: reader.subscribe,
      write: writer.write,
      runner: ProgramRunnerSocket(
        runnerSocket,
        confirmRunner: confirmRunner,
        files: null,
      ),
      onProblem: problems?.add ?? (p) => fail('$p'),
    );
    addTearDown(loop.close);
    unawaited(loop.run());
    return loop;
  }

  test(
    'the driver is served by a root entry naming its suit\'s driver, '
    'this run and the runner\'s programs, before any start is taken',
    () async {
      final (:decision, proposed: _) = await propose(
        Args.parse(['-c', 'true'])!,
      );
      await startTakeLoop((_) async => null);
      await chainAfter(decision, 2);
      final served = await reader
          .subscribe(kinds: {Kind.driverProcessServing})
          .expand((s) => [if (s case final Entry entry) entry])
          .first;
      expect(served.previous, isNull);
      final serving = DriverProcessServing.fromEntryBody(served.body);
      expect(serving, isA<ProgramDriverProcessServing>());
      serving as ProgramDriverProcessServing;
      expect(serving.driver, take_loop.ProgramDriver(driver1).name);
      expect(serving.run, run);
      expect(serving.installedPrograms, [sh]);
      expect(serving.programsFolder, programsFolder);
    },
  );

  test('an allowed start is taken, run once, and its outcome recorded after '
      'its take, answering its proposal', () async {
    await startTakeLoop((_) async => null);
    final (:decision, :proposed) = await propose(
      Args.parse(['-c', 'echo hi; echo x >> ran'])!,
    );
    final chain = await chainAfter(decision, 2);
    expect(chain.map((e) => e.kind), [Kind.take, Kind.outcomeOfProposedAction]);
    expect(TakeBody.parse(chain[0].body)!.user, me);
    final read = outcomeOf(chain[1]);
    expect(read.proposed, proposed);
    final exited = (read.outcome as Ran<RunResult>).output as Exited;
    expect(exited.exitCode, 0);
    expect(exited.output!.stdout, 'hi\n');
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(File('${root.path}/ran').readAsStringSync(), 'x\n');
  });

  test(
    'a start runs with the stdin and in the folder its allow holds',
    () async {
      Directory('${root.path}/sub').createSync();
      await startTakeLoop((_) async => null);
      final (:decision, proposed: _) = await propose(
        Args.parse(
          ['-c', 'cat > got; pwd'],
          stdin: TextStdin.parse('from the allow')!,
          inFolder: RelativePath('sub'),
        )!,
      );
      final chain = await chainAfter(decision, 2);
      final exited =
          (outcomeOf(chain[1]).outcome as Ran<RunResult>).output as Exited;
      expect(exited.exitCode, 0);
      expect(
        File(exited.output!.stdout.trim()).resolveSymbolicLinksSync(),
        Directory('${root.path}/sub').resolveSymbolicLinksSync(),
      );
      expect(File('${root.path}/sub/got').readAsStringSync(), 'from the allow');
    },
  );

  test('a start allowed to another suit\'s driver is never taken', () async {
    final (:decision, proposed: _) = await propose(
      Args.parse(['-c', 'touch ran'])!,
      suit: suit2,
    );
    await startTakeLoop((_) async => null);
    // One of this driver's own, allowed after, shows the loop caught up.
    final (decision: mine, proposed: _) = await propose(
      Args.parse(['-c', 'true'])!,
    );
    await chainAfter(mine, 2);
    expect(await reader.tip(decision), decision);
    expect(File('${root.path}/ran').existsSync(), isFalse);
  });

  test('a start an earlier process took and never finished is recorded as '
      'perhaps run, and never run again', () async {
    final (:decision, :proposed) = await propose(
      Args.parse(['-c', 'touch ran'])!,
    );
    final earlier = await write(
      Kind.take,
      TakeBody(me, TakeNonce.generate()).encode(),
      after: decision,
    );
    await startTakeLoop((_) async => null);
    final chain = await chainAfter(decision, 2);
    expect(chain[0].id, earlier);
    expect(chain[1].previous, earlier);
    final read = outcomeOf(chain[1]);
    expect(read.proposed, proposed);
    expect(read.outcome, isA<StoppedPartway<RunResult>>());
    expect((read.outcome as StoppedPartway<RunResult>).done, isNull);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(File('${root.path}/ran').existsSync(), isFalse);
  });

  test(
    'a runner it can not confirm: taken, nothing ran, recorded so',
    () async {
      await startTakeLoop((_) async => 'its pid is not MainPID');
      final (:decision, proposed: _) = await propose(
        Args.parse(['-c', 'touch ran'])!,
      );
      final chain = await chainAfter(decision, 2);
      expect(
        (outcomeOf(chain[1]).outcome as NothingRan).why,
        contains('not the runner'),
      );
      expect(File('${root.path}/ran').existsSync(), isFalse);
    },
  );
}
