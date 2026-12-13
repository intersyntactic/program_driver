import 'dart:convert';

import 'package:is_airlock_api/is_airlock_api.dart'
    show
        AirlockDecisionOnAction,
        AllowedStart,
        ForThisDriver,
        NotForThisDriver,
        ProgramDriver,
        ProgramDriverProcessServing,
        UnitRun,
        outcomeOfProposedActionToJson;
import 'package:is_driver_unit_take_loop/is_driver_unit_take_loop.dart';
import 'package:is_driver_version_check/is_driver_version_check.dart'
    show TakeBody, TakeNonce;
import 'package:is_logbook_client/is_logbook_client.dart' show Entry;
import 'package:is_logbook_format/is_logbook_format.dart' show Kind;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';
import 'package:is_program_request_vocabulary/is_program_request_vocabulary.dart';
import 'package:is_shapes/is_shapes.dart' show EntryId;
import 'package:is_unix_socket_user_check/is_unix_socket_user_check.dart'
    show UserId;

import 'runner_check.dart' show RunnerConfirmed;

/// A start the airlock allowed this driver, as its decision entry holds it:
/// exactly what runs, and the proposal its outcome answers.
final class StartToTake {
  const StartToTake._(this.proposed, this.allow);

  /// The proposal the decision answers, which the outcome names.
  final EntryId proposed;

  final AllowedStart allow;

  ProgramName get program => allow.program;
  Args get args => allow.args;
}

/// The decision, take, serving and outcome entries of one program driver
/// process: [run] of a unit of the program driver of the suit [runner]
/// measured, running as [user].
///
/// The driver is built from the runner the kernel named, never from a name
/// in configuration, so a unit can't be pointed at another suit's starts.
final class StartTakeEntries
    implements ReadsAndWritesTakeEntries<StartToTake, ExecResult> {
  StartTakeEntries({
    required RunnerConfirmed runner,
    required UnitRun run,
    required this.user,
    required Iterable<ProgramName> installedPrograms,
  }) : driver = runner.driver,
       _serving = ProgramDriverProcessServing(
         suit: runner.suit,
         run: run,
         installedPrograms: installedPrograms,
       );

  final ProgramDriver driver;

  /// The user this process runs as, which every take names.
  final UserId user;

  final ProgramDriverProcessServing _serving;

  @override
  EntryToWrite get serving =>
      (kind: Kind.driverProcessServing, body: _serving.toEntryBody());

  @override
  Set<Kind> get kinds => {
    Kind.airlockDecisionOnAction,
    Kind.take,
    Kind.outcomeOfProposedAction,
  };

  /// A [FormatException] for a decision that can't be read, or an allow to
  /// this driver that isn't a start, which the take loop reports and skips.
  @override
  StartToTake? allowed(Entry entry) {
    if (entry.kind != Kind.airlockDecisionOnAction) return null;
    return switch (AirlockDecisionOnAction.readForDriver(entry.body, driver)) {
      NotForThisDriver() => null,
      ForThisDriver(
        entry: AirlockDecisionOnAction(:final proposed),
        allow: final AllowedStart allow,
      ) =>
        StartToTake._(proposed, allow),
      ForThisDriver() => throw FormatException(
        'an allow to $driver that is not a start',
      ),
    };
  }

  /// A start can change anything, so one an earlier process took and never
  /// finished is recorded as perhaps run, never run again.
  @override
  bool onlyReads(StartToTake action) => false;

  @override
  EntryToWrite take(TakeNonce nonce) =>
      (kind: Kind.take, body: TakeBody(user, nonce).encode());

  /// A [FormatException] for a take whose body can't be read, so the loop
  /// reports it rather than reading it as no take.
  @override
  ({bool byThisUnit, TakeNonce nonce})? readTake(Entry entry) {
    if (entry.kind != Kind.take) return null;
    final take =
        TakeBody.parse(entry.body) ??
        (throw FormatException('take ${entry.id.hex}: not a take body'));
    return (byThisUnit: take.user == user, nonce: take.nonce);
  }

  @override
  EntryToWrite outcome(StartToTake action, Outcome<ExecResult> outcome) => (
    kind: Kind.outcomeOfProposedAction,
    body: utf8.encode(
      jsonEncode(
        outcomeOfProposedActionToJson(
          action.proposed,
          action.allow.outcomeToJson(outcome),
        ),
      ),
    ),
  );
}

/// The program driver's take loop: takes each start the airlock allows
/// [entries]' driver, has [runner] carry it out, and records the outcome.
///
/// What the program prints while it runs is dropped: the outcome carries
/// all of it, up to the runner's limit.
DriverUnitTakeLoop<StartToTake, ExecResult> takeLoopOfAllowedStarts({
  required StartTakeEntries entries,
  required SubscribesToEntries subscribe,
  required WritesEntry write,
  required RunsPrograms runner,
  void Function(TakeLoopProblem problem) onProblem = writeProblemToStderr,
}) => DriverUnitTakeLoop(
  entries: entries,
  subscribe: subscribe,
  write: write,
  perform: (start) =>
      runner.runProgram(start.program, start.args, report: (_) {}),
  onProblem: onProblem,
);
