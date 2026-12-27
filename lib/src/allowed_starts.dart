import 'dart:convert';

import 'package:is_driver_unit_take_loop/is_driver_unit_take_loop.dart';
import 'package:is_driver_vocabulary/is_driver_vocabulary.dart'
    show ProgramDriver;
import 'package:is_flight_director_entries/is_flight_director_entries.dart'
    show
        AllowedRun,
        FlightDirectorDecisionOnAction,
        ForThisDriver,
        NotForThisDriver;
import 'package:is_logbook_client/is_logbook_client.dart' show Entry;
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart'
    show Kind, TakeBody, TakeNonce, UserId;
import 'package:is_node_vocabulary/is_node_vocabulary.dart' show EntryId;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';
import 'package:is_program_request_vocabulary/is_program_request_vocabulary.dart';

import 'runner_check.dart' show RunnerConfirmed;

/// Runs the file an allow names, as the allow gives it, its stdout going
/// where the allow's [StdoutRoute] says and stopped after its time limit.
/// Each [Printed] goes to [report] as the program prints it only when the
/// route is [StdoutToOutcome]; on any other route nothing is reported, and
/// the result holds no output but the route's own answer.
abstract interface class RunsAllowedFiles {
  Future<Outcome<RunResult>> runFile(
    AbsoluteProgramPath file,
    Args args, {
    required StdoutRoute route,
    required RunTimeLimit? timeLimit,
    required void Function(Printed printed) report,
  });
}

/// A run the flight director allowed this driver, as its decision entry
/// holds it: exactly what runs, and the proposal its outcome answers.
final class StartToTake {
  const StartToTake._(this.proposed, this.allow);

  /// The proposal the decision answers, which the outcome names.
  final EntryId proposed;

  final AllowedRun allow;

  /// The file to start: the announced programs folder and the program's
  /// name, as the flight director built it.
  AbsoluteProgramPath get file => allow.file;
  Args get args => allow.args;
}

/// The decision, take, serving and outcome entries of one program driver
/// process: [run] of a unit of the program driver whose suit's runner
/// [runner] confirmed, running as [user].
///
/// The driver is built from the users the kernel named for this process and
/// its runner, never from a name in configuration, so a unit can't be
/// pointed at another suit's starts.
final class StartTakeEntries
    implements ReadsAndWritesTakeEntries<StartToTake, RunResult> {
  StartTakeEntries({
    required RunnerConfirmed runner,
    required UnitRun run,
    required this.user,
    required ProgramsFolder programsFolder,
    required Iterable<ProgramName> installedPrograms,
  }) : driver = runner.driver,
       _serving = ProgramDriverProcessServing(
         user: runner.user,
         run: run,
         programsFolder: programsFolder,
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
    Kind.flightDirectorDecisionOnAction,
    Kind.take,
    Kind.outcomeOfProposedAction,
  };

  /// Every allow to this driver, whichever trajectory it was decided on:
  /// the logbook refuses a take once the allow's trajectory has closed, and
  /// the deck chief assigns this suit again only after that. A
  /// [FormatException] for a decision that can't be read, or an allow to
  /// this driver that isn't a run, which the take loop reports and skips.
  @override
  StartToTake? allowed(Entry entry) {
    if (entry.kind != Kind.flightDirectorDecisionOnAction) return null;
    return switch (FlightDirectorDecisionOnAction.readForDriver(
      entry.body,
      driver,
    )) {
      NotForThisDriver() => null,
      ForThisDriver(
        entry: FlightDirectorDecisionOnAction(:final proposed),
        allow: final AllowedRun allow,
      ) =>
        StartToTake._(proposed, allow),
      ForThisDriver() => throw FormatException(
        'an allow to $driver that is not a run',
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
  EntryToWrite outcome(StartToTake action, Outcome<RunResult> outcome) => (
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

/// The program driver's take loop: takes each run the flight director allows
/// [entries]' driver, has [runner] carry it out, and records the outcome.
///
/// What the program prints while it runs is dropped: when it ran to an end,
/// the outcome carries what its route keeps, up to the runner's limit.
DriverUnitTakeLoop<StartToTake, RunResult> takeLoopOfAllowedStarts({
  required StartTakeEntries entries,
  required SubscribesToEntries subscribe,
  required WritesEntry write,
  required RunsAllowedFiles runner,
  void Function(TakeLoopProblem problem) onProblem = writeProblemToStderr,
}) => DriverUnitTakeLoop(
  entries: entries,
  subscribe: subscribe,
  write: write,
  perform: (start) => runner.runFile(
    start.file,
    start.args,
    route: start.allow.stdout,
    timeLimit: start.allow.timeLimit,
    report: (_) {},
  ),
  onProblem: onProblem,
);
