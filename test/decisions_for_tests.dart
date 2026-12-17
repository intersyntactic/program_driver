import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:is_action_vocabulary/is_action_vocabulary.dart' show RunAction;
import 'package:is_agent_loop_entries/is_agent_loop_entries.dart'
    show ActionProposedByAgentLoop, ProposalOfAction, ProposedForTheModelCall;
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_flight_director_entries/is_flight_director_entries.dart';
import 'package:is_flight_rules/is_flight_rules.dart'
    show AllowedByMakeup, DenialReason, RefusedByRules;
import 'package:is_node_vocabulary/is_node_vocabulary.dart'
    show EntryId, TrajectoryId;
import 'package:is_pool_user_vocabulary/is_pool_user_vocabulary.dart' show Suit;
import 'package:is_program_driver/src/runner_check.dart';
import 'package:is_program_request_vocabulary/is_program_request_vocabulary.dart';
import 'package:test/test.dart';

final suit1 = Suit.parse('suit-1')!;
final suit2 = Suit.parse('suit-2')!;

/// The flight director's decision on a proposal to run [program] on
/// [args], on [trajectory] worn as [suit], made as the flight director
/// makes it: the proposal read from the bytes the logbook stores, after
/// [previous], then decided. Allowed unless [refused] is given. `proposal`
/// is the proposal's body, `proposed` its entry id.
({Uint8List body, String proposal, EntryId proposed}) decidedStart(
  ProgramName program,
  Args args, {
  required TrajectoryId trajectory,
  required Suit suit,
  DenialReason? refused,
  ObjectId? previous,
}) {
  final proposal = RunAction(
    program,
    args,
  ).proposal(at: ProposedForTheModelCall.at(0));
  final stored = utf8.encode(
    '${ActionProposedByAgentLoop.kind}\n${previous?.hex ?? '-'}\n$proposal',
  );
  final read = switch (ProposalToDecide.read(stored, (
    id: trajectory,
    suit: suit,
    post: null,
  ))) {
    final ProposalToDecide p => p,
    NotAProposalToDecide(:final why) => fail('not a proposal: $why'),
  };
  const notHere = Refuse(RefusedByRules('not in these tests'));
  final decision = read.decided(
    validUntil: DateTime.utc(2099),
    blocked: <BlockingEntry>{},
    modelDriverOf: (_) => fail('no model calls here'),
    onRead: (_) => notHere,
    onWrite: (_) => notHere,
    onRun: (_) => switch (refused) {
      final reason? => Refuse(reason),
      null => GrantRun(
        by: AllowedByMakeup(admission: EntryId.parse('c1' * 32)!),
      ),
    },
    onWebRequests: (_) => notHere,
    onFetch: (_) => notHere,
    onModelCall: (_) => notHere,
    onPost: (_) => notHere,
  );
  return (body: decision.toEntryBody(), proposal: proposal, proposed: read.id);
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
