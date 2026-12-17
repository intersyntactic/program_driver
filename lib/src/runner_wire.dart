/// The program runner's socket: one JSON value per line. Both ends are this
/// package, the program driver calling and the runner answering, and they
/// ship in one release.
///
/// The caller sends one request:
///
///     {"kind":"run","programToRun":{"program":…,"args":…}}
///     {"kind":"list"}
///
/// The runner answers a run with a [Reported] line for each piece the program
/// prints, then one [Finished]; it answers a list with one line, the sorted
/// names. The pieces inside (`ProgramName`, `Args`, `RunResult`, `Outcome`)
/// carry their own JSON; this file holds only what frames them.
library;

import 'package:checked_json/checked_json.dart';
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';
import 'package:is_program_request_vocabulary/is_program_request_vocabulary.dart';

/// A request's JSON.
extension ProgramRequestJson on ProgramRequest {
  JsonObject toJson() => switch (this) {
    RunProgramRequest(:final program, :final args) => .of({
      'kind': _RequestKind.run.name,
      'programToRun': JsonObject.of({
        'program': program.toJson(),
        'args': args.toJson(),
      }),
    }),
    ListInstalledProgramsRequest() => .of({'kind': _RequestKind.list.name}),
  };
}

/// The request [json] holds. A [FormatException] when it is not one,
/// including one with a field a request doesn't have.
ProgramRequest programRequestFromJson(JsonValue json) =>
    json.asObject().strictly(
      (r) => switch (r.oneOf('kind', _RequestKind.values, (k) => k.name)) {
        _RequestKind.run => r.decoded(
          'programToRun',
          (o) => o.strictly(
            (p) => RunProgramRequest(
              ProgramName.fromJson(p.value('program')),
              Args.fromJson(p.value('args')),
            ),
          ),
        ),
        _RequestKind.list => const ListInstalledProgramsRequest(),
      },
    );

enum _RequestKind { run, list }

/// One line the runner answers a run with.
sealed class RunnerReply {
  const RunnerReply();

  JsonObject toJson() => switch (this) {
    Reported(:final printed) => .of({
      'kind': _ReplyKind.reported.name,
      'progress': JsonObject.of({
        'kind': 'printed',
        'channel': printed.channel.name,
        'text': printed.text,
      }),
    }),
    Finished(:final outcome) => .of({
      'kind': _ReplyKind.finished.name,
      'outcome': outcome.toJson((result) => result.toJson()),
    }),
  };

  /// The line [json] holds. A [FormatException] when it is not one.
  factory RunnerReply.fromJson(JsonValue json) => json.asObject().strictly(
    (r) => switch (r.oneOf('kind', _ReplyKind.values, (k) => k.name)) {
      _ReplyKind.reported => Reported(r.decoded('progress', _printedFromJson)),
      _ReplyKind.finished => Finished(
        Outcome.fromJson(r.value('outcome'), RunResult.fromJson),
      ),
    },
  );
}

/// The program printed [printed] while it ran.
final class Reported extends RunnerReply {
  const Reported(this.printed);

  final Printed printed;
}

/// The run is over, with [outcome]; nothing follows it.
final class Finished extends RunnerReply {
  const Finished(this.outcome);

  final Outcome<RunResult> outcome;
}

enum _ReplyKind { reported, finished }

Printed _printedFromJson(JsonObject json) => json.strictly((r) {
  r.oneOf('kind', const ['printed'], (k) => k);
  return Printed(
    r.oneOf('channel', Channel.values, (c) => c.name),
    r.string('text'),
  );
});

/// [names] sorted, so one set always answers with the same bytes.
List<String> programNamesToJson(Set<ProgramName> names) =>
    [for (final name in names) name.toJson()]..sort();

/// The names [json] lists. A [FormatException] for anything but a list of
/// distinct program names.
Set<ProgramName> programNamesFromJson(JsonValue json) {
  final names = <ProgramName>{};
  for (final item in json.asList()) {
    final name = ProgramName.fromJson(item);
    if (!names.add(name)) {
      throw JsonFieldException.at(
        item.path,
        WantedPhrase('a program not listed before'),
      );
    }
  }
  return names;
}
