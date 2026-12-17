import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:is_action_vocabulary/is_action_vocabulary.dart' show RunAction;
import 'package:is_agent_loop_entries/is_agent_loop_entries.dart'
    show ActionProposedByAgentLoop, ProposalOfAction, ProposedForTheModelCall;
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_flight_director_entries/is_flight_director_entries.dart';
import 'package:is_flight_rules/is_flight_rules.dart'
    show AllowedByMakeup, DenialReason;
import 'package:is_node_vocabulary/is_node_vocabulary.dart'
    show EntryId, TrajectoryId;
import 'package:is_trajectory_os_user_vocabulary/is_trajectory_os_user_vocabulary.dart'
    show Suit;
import 'package:is_driver_unit_take_loop/is_driver_unit_take_loop.dart'
    show ProgramDriver;
import 'package:is_program_driver/src/runner_check.dart';
import 'package:is_program_request_vocabulary/is_program_request_vocabulary.dart';
import 'package:test/test.dart';

final suit1 = Suit.parse('suit-1')!;
final suit2 = Suit.parse('suit-2')!;

/// The folder the tests' allows name, unless a test gives its own.
final testProgramsFolder = ProgramsFolder.parse('/opt/programs')!;

/// The flight director's decision on a proposal to run [program] on
/// [args], on [trajectory] worn as [suit], built with the factories the
/// flight director uses: the proposal stored after [previous], then
/// answered. Allowed, naming [programsIn] and the program, unless
/// [refused] is given. `proposal` is the proposal's body, `proposed` its
/// entry id.
({Uint8List body, String proposal, EntryId proposed}) decidedStart(
  ProgramName program,
  Args args, {
  required TrajectoryId trajectory,
  required Suit suit,
  DenialReason? refused,
  ObjectId? previous,
  ProgramsFolder? programsIn,
}) {
  final action = RunAction(program, args);
  final proposal = action.proposal(at: ProposedForTheModelCall.at(0));
  final stored = utf8.encode(
    '${ActionProposedByAgentLoop.kind}\n${previous?.hex ?? '-'}\n$proposal',
  );
  final Decision decision = switch (refused) {
    final reason? => Deny.of(action, reason, const []),
    null => AllowedRun.of(
      program,
      args,
      programsIn: programsIn ?? testProgramsFolder,
      by: AllowedByMakeup(admission: EntryId.parse('c1' * 32)!),
      driver: ProgramDriver(suit),
      validUntil: DateTime.utc(2099),
      reliedOn: const [],
    ),
  };
  final entry = FlightDirectorDecisionOnAction.answering(
    stored,
    trajectory: trajectory,
    place: ProposedForTheModelCall.at(0),
    decision: decision,
  );
  return (
    body: entry.toEntryBody(),
    proposal: proposal,
    proposed: entry.proposed,
  );
}

/// A [RunnerCheck] that names [suit] for any user and finds the listener
/// is the main process of [suit]'s runner unit, for a test whose runner is
/// its own process: the kernel's reads are a box's, not a test's. Its
/// listener is pid 7; [mainPids] are the units' `MainPID`s, contained first.
RunnerCheck runnerCheckNaming(Suit suit, {List<int> mainPids = const [7, 0]}) =>
    RunnerCheck(
      nameUser: (_) async => suit.name,
      checkPeerProcess: (_, check) => check(7),
      readMainPid: (unit) async => mainPids[unit.worn.index],
    );

/// [suit]'s runner, as [RunnerCheck.measure] confirms one on a connection
/// to [socket].
Future<RunnerConfirmed> runnerOf(Suit suit, File socket) async {
  final connection = await Socket.connect(
    InternetAddress(socket.path, type: InternetAddressType.unix),
    0,
  );
  try {
    return switch (await runnerCheckNaming(suit).measure(connection)) {
      final RunnerConfirmed runner => runner,
      RunnerNotConfirmed(:final why) => fail('not confirmed: $why'),
    };
  } finally {
    connection.destroy();
  }
}
