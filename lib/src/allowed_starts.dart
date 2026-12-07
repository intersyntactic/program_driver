import 'package:is_driver_unit_take_loop/is_driver_unit_take_loop.dart';
import 'package:is_program_request_vocabulary/is_program_request_vocabulary.dart';

/// The program driver's take loop: takes each start the airlock allows this
/// suit's program driver, has [runner] carry it out, and records the
/// outcome.
///
/// [entries] knows the decision, take, outcome and serving bodies. What the
/// program prints while it runs is dropped: the outcome carries all of it,
/// up to the runner's limit.
DriverUnitTakeLoop<RunProgramRequest, ExecResult> takeLoopOfAllowedStarts({
  required ReadsAndWritesTakeEntries<RunProgramRequest, ExecResult> entries,
  required SubscribesToEntries subscribe,
  required WritesEntry write,
  required RunsPrograms runner,
}) => DriverUnitTakeLoop(
  entries: entries,
  subscribe: subscribe,
  write: write,
  perform: (start) =>
      runner.runProgram(start.program, start.args, report: (_) {}),
);
