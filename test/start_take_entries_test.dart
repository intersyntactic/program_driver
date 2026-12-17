import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_driver_unit_take_loop/is_driver_unit_take_loop.dart'
    show ProgramDriver, UnitRun;
import 'package:is_flight_rules/is_flight_rules.dart'
    show DenialReason, RefusedByRules;
import 'package:is_logbook_client/is_logbook_client.dart' show Entry;
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart'
    show Kind, TakeBody, TakeNonce, UserId;
import 'package:is_node_vocabulary/is_node_vocabulary.dart' show TrajectoryId;
import 'package:is_trajectory_os_user_vocabulary/is_trajectory_os_user_vocabulary.dart'
    show Suit;
import 'package:is_program_driver/src/allowed_starts.dart';
import 'package:is_program_request_vocabulary/is_program_request_vocabulary.dart';
import 'package:test/test.dart';

import 'decisions_for_tests.dart';

final sh = ProgramName.parse('sh')!;
final trajectory = TrajectoryId.parse('a1' * 32)!;
final run = UnitRun.parse('0123456789abcdef0123456789abcdef')!;
final me = UserId.parse(4001)!;

/// A root entry of [kind] holding [body], as the logbook records one.
Entry entryOf(Kind kind, Uint8List body) {
  final recorded = Uint8List.fromList([...utf8.encode('$kind\n-\n'), ...body]);
  return Entry(
    id: ObjectId.of(recorded),
    kind: kind,
    previous: null,
    trajectory: null,
    recorded: recorded,
  );
}

void main() {
  late Directory dir;
  late ServerSocket listener;
  late StartTakeEntries entries;

  /// The trajectory wearing suit-1 as the entries read; a test may change it.
  TrajectoryId? wornBy;

  setUp(() async {
    dir = Directory('/tmp').createTempSync('ste');
    wornBy = trajectory;
    listener = await ServerSocket.bind(
      InternetAddress('${dir.path}/s', type: InternetAddressType.unix),
      0,
    );
    listener.listen((_) {});
    entries = StartTakeEntries(
      runner: await runnerOf(suit1, File('${dir.path}/s')),
      run: run,
      user: me,
      programsFolder: testProgramsFolder,
      installedPrograms: [sh],
      wornBy: () => wornBy,
    );
  });

  tearDown(() async {
    await listener.close();
    dir.deleteSync(recursive: true);
  });

  Entry decision(Suit suit, {DenialReason? refused}) => entryOf(
    Kind.flightDirectorDecisionOnAction,
    decidedStart(
      sh,
      Args.parse(['-c', 'true'])!,
      trajectory: trajectory,
      suit: suit,
      refused: refused,
    ).body,
  );

  test('a run allowed to its suit\'s driver is one to take', () {
    final decided = decidedStart(
      sh,
      Args.parse(['-c', 'true'])!,
      trajectory: trajectory,
      suit: suit1,
    );
    final start = entries.allowed(
      entryOf(Kind.flightDirectorDecisionOnAction, decided.body),
    )!;
    expect(start.file, testProgramsFolder.fileFor(sh));
    expect(start.args.args, ['-c', 'true']);
    expect(start.proposed, decided.proposed);
  });

  test('a run allowed to another suit\'s driver, or denied, is not', () {
    expect(entries.allowed(decision(suit2)), isNull);
    expect(
      entries.allowed(
        decision(suit1, refused: const RefusedByRules('not this one')),
      ),
      isNull,
    );
  });

  test('a run allowed while another trajectory wore the suit is not', () {
    // The control: the same decision is one to take while its trajectory
    // wears the suit.
    expect(entries.allowed(decision(suit1)), isNotNull);
    wornBy = TrajectoryId.parse('a2' * 32)!;
    expect(entries.allowed(decision(suit1)), isNull);
  });

  test('a run allowed before anyone wears the suit is not', () {
    wornBy = null;
    expect(entries.allowed(decision(suit1)), isNull);
  });

  test('an entry of another kind is not', () {
    expect(entries.allowed(entryOf(Kind.take, decision(suit1).body)), isNull);
  });

  test('a decision that can not be read throws, so the loop skips it', () {
    expect(
      () => entries.allowed(
        entryOf(
          Kind.flightDirectorDecisionOnAction,
          utf8.encode('allow nonsense'),
        ),
      ),
      throwsFormatException,
    );
  });

  test('a take is its own when it names this user, in any process', () {
    final nonce = TakeNonce.generate();
    final (:kind, :body) = entries.take(nonce);
    expect(kind, Kind.take);
    expect(entries.readTake(entryOf(kind, body)), (
      byThisUnit: true,
      nonce: nonce,
    ));
    final other = TakeBody(UserId.parse(4002)!, nonce).encode();
    expect(entries.readTake(entryOf(Kind.take, other)), (
      byThisUnit: false,
      nonce: nonce,
    ));
    expect(
      entries.readTake(entryOf(Kind.flightDirectorDecisionOnAction, other)),
      isNull,
    );
  });

  test('a take that can not be read throws, so the loop reports it', () {
    expect(
      () => entries.readTake(entryOf(Kind.take, utf8.encode('x'))),
      throwsFormatException,
    );
  });

  test('the driver is built from the runner\'s suit', () {
    expect(entries.driver, ProgramDriver(suit1));
  });
}
