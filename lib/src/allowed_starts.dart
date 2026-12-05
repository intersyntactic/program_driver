import 'package:is_allowed_action_taker/is_allowed_action_taker.dart';
import 'package:is_program_request_vocabulary/is_program_request_vocabulary.dart';

/// The program driver's taker: takes each start the airlock allows this
/// suit's pool, has [runner] carry it out, and records the outcome.
///
/// [entries] knows the decision, take and outcome bodies; it is passed in
/// until is_airlock_api publishes them. What the program prints while it
/// runs is dropped: the outcome carries all of it, up to the runner's limit.
AllowedActionTaker<RunProgramRequest, ExecResult> takerOfAllowedStarts({
  required ReadsAndWritesTakeEntries<RunProgramRequest, ExecResult> entries,
  required SubscribesToEntries subscribe,
  required WritesEntry write,
  required RunsPrograms runner,
}) => AllowedActionTaker(
  entries: entries,
  subscribe: subscribe,
  write: write,
  perform: (start) =>
      runner.runProgram(start.program, start.args, report: (_) {}),
);
