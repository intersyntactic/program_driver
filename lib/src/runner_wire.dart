/// The program runner's socket: one JSON value per line. Both ends are this
/// package, the program driver calling and the runner answering, and they
/// ship in one release.
///
/// The caller sends one request:
///
///     {"kind":"run","programToRun":{"file":…,"args":…}}
///     {"kind":"list"}
///
/// The runner answers a run with a [Reported] line for each piece the program
/// prints, then one [Finished]; it answers a list with one line, its
/// programs folder and the sorted names:
///
///     {"folder":…,"programs":[…]}
///
/// The pieces inside (`AbsoluteProgramPath`, `ProgramsFolder`,
/// `ProgramName`, `Args`, `RunResult`, `Outcome`) carry their own JSON; this
/// file holds only what frames them.
library;

import 'package:checked_json/checked_json.dart';
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';
import 'package:is_program_request_vocabulary/is_program_request_vocabulary.dart';

/// What the program driver asks the runner.
sealed class RunnerRequest {
  const RunnerRequest();

  JsonObject toJson() => switch (this) {
    RunFileRequest(:final file, :final args) => .of({
      'kind': _RequestKind.run.name,
      'programToRun': JsonObject.of({
        'file': file.toJson(),
        'args': args.toJson(),
      }),
    }),
    ListInstalledRequest() => .of({'kind': _RequestKind.list.name}),
  };

  /// The request [json] holds. A [FormatException] when it is not one,
  /// including one with a field a request doesn't have.
  factory RunnerRequest.fromJson(JsonValue json) => json.asObject().strictly(
    (r) => switch (r.oneOf('kind', _RequestKind.values, (k) => k.name)) {
      _RequestKind.run => r.decoded(
        'programToRun',
        (o) => o.strictly(
          (p) => RunFileRequest(
            AbsoluteProgramPath.fromJson(p.value('file')),
            Args.fromJson(p.value('args')),
          ),
        ),
      ),
      _RequestKind.list => const ListInstalledRequest(),
    },
  );
}

/// Run [file], the one the flight director allowed, with [args].
final class RunFileRequest extends RunnerRequest {
  const RunFileRequest(this.file, this.args);

  final AbsoluteProgramPath file;
  final Args args;
}

/// Say which programs are installed, and in which folder.
final class ListInstalledRequest extends RunnerRequest {
  const ListInstalledRequest();
}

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

/// The programs a runner has: the folder it read and the names in it.
typedef Installed = ({ProgramsFolder folder, Set<ProgramName> programs});

/// [installed] with its names sorted, so one set always answers with the
/// same bytes.
JsonObject installedToJson(Installed installed) => JsonObject.of({
  'folder': installed.folder.toJson(),
  'programs': [for (final name in installed.programs) name.toJson()]..sort(),
});

/// The programs [json] lists. A [FormatException] for anything but a folder
/// and a list of distinct program names.
Installed installedFromJson(JsonValue json) => json.asObject().strictly((r) {
  final folder = ProgramsFolder.fromJson(r.value('folder'));
  final names = <ProgramName>{};
  for (final item in r.value('programs').asList()) {
    final name = ProgramName.fromJson(item);
    if (!names.add(name)) {
      throw JsonFieldException.at(
        item.path,
        WantedPhrase('a program not listed before'),
      );
    }
  }
  return (folder: folder, programs: names);
});
