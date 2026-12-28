/// The program runner's socket: one JSON value per line. Both ends are this
/// package, the program driver calling and the runner answering, and they
/// ship in one release.
///
/// The caller sends one request:
///
///     {"kind":"run","programToRun":{"file":…,"args":…},"route":…,
///      "timeLimit":…,"fetchedFile":"<base64>"}
///     {"kind":"list"}
///
/// The runner answers a run with a [Reported] line for each piece the program
/// prints, then one [Finished]. A run whose route is a built file or a text
/// window gets no [Reported] and ends with one [FinishedRouted]. It answers a
/// list with one line, its programs folder and the sorted names:
///
///     {"folder":…,"programs":[…]}
///
/// The pieces inside (`AbsoluteProgramPath`, `ProgramsFolder`,
/// `ProgramName`, `Args`, `RunResult`, `Outcome`) carry their own JSON; this
/// file holds only what frames them.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:checked_json/checked_json.dart';
import 'package:is_executor/is_executor.dart' as executor;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';
import 'package:is_program_request_vocabulary/is_program_request_vocabulary.dart';

import 'routed_results.dart';

/// What the program driver asks the runner.
sealed class RunnerRequest {
  const RunnerRequest();

  JsonObject toJson() => switch (this) {
    RunFileRequest(
      :final file,
      :final args,
      :final input,
      :final route,
      :final timeLimit,
    ) =>
      .of({
        'kind': _RequestKind.run.name,
        'programToRun': JsonObject.of({
          'file': file.toJson(),
          'args': args.toJson(),
        }),
        'route': route.toJson(),
        'timeLimit': ?timeLimit?.toJson(),
        'fetchedFile': ?switch (input) {
          executor.ByteInput(:final bytes) => base64Encode(bytes),
          executor.NoInput() || executor.TextInput() => null,
        },
      }),
    ListInstalledRequest() => .of({'kind': _RequestKind.list.name}),
  };

  /// The request [json] holds. A [FormatException] when it is not one,
  /// including one with a field a request doesn't have, and a run whose
  /// fetched file's bytes are there without a fetched-file stdin, or missing
  /// with one.
  factory RunnerRequest.fromJson(JsonValue json) => json.asObject().strictly(
    (r) => switch (r.oneOf('kind', _RequestKind.values, (k) => k.name)) {
      _RequestKind.run => _runFromJson(r),
      _RequestKind.list => const ListInstalledRequest(),
    },
  );
}

RunFileRequest _runFromJson(RecordingJsonReader r) {
  final (file, args) = r.decoded(
    'programToRun',
    (o) => o.strictly(
      (p) => (
        AbsoluteProgramPath.fromJson(p.value('file')),
        Args.fromJson(p.value('args')),
      ),
    ),
  );
  final timeLimit = switch (r.valueOrNull('timeLimit')) {
    final seconds? => RunTimeLimit.of(Duration(seconds: seconds.asInteger())),
    null => null,
  };
  if (r.valueOrNull('timeLimit') != null && timeLimit == null) {
    throw const FormatException('timeLimit: not a positive whole second');
  }
  return RunFileRequest.of(
        file,
        args,
        fetched: switch (r.valueOrNull('fetchedFile')) {
          final b64? => base64Decode(b64.asString()),
          null => null,
        },
        route: StdoutRoute.fromJson(r.value('route')),
        timeLimit: timeLimit,
      ) ??
      (throw const FormatException(
        'fetchedFile: present exactly when stdin is a fetched file',
      ));
}

/// Run [file], the one the flight director allowed, with [args], its stdout
/// going where [route] says, stopped after [timeLimit] (or the runner's own
/// limit when null, and never later than it).
///
/// [input] is what the program reads on stdin, built from [args]' stdin: a
/// fetched file's bytes travel with the request, since the runner can't
/// reach the fetched folder; the driver read them and checked their hash.
final class RunFileRequest extends RunnerRequest {
  const RunFileRequest._(
    this.file,
    this.args,
    this.input, {
    required this.route,
    required this.timeLimit,
  });

  /// A run of [file] with [args]; null unless [fetched] is given exactly
  /// when [args]' stdin is a fetched file.
  static RunFileRequest? of(
    AbsoluteProgramPath file,
    Args args, {
    required Uint8List? fetched,
    required StdoutRoute route,
    required RunTimeLimit? timeLimit,
  }) {
    final executor.CommandInput? input = switch ((args.stdin, fetched)) {
      (NoStdin(), null) => const executor.NoInput(),
      (TextStdin(:final text), null) => executor.TextInput(text),
      (FetchedFileStdin(), final bytes?) => executor.ByteInput(bytes),
      _ => null,
    };
    return input == null
        ? null
        : RunFileRequest._(
            file,
            args,
            input,
            route: route,
            timeLimit: timeLimit,
          );
  }

  final AbsoluteProgramPath file;
  final Args args;
  final executor.CommandInput input;
  final StdoutRoute route;
  final RunTimeLimit? timeLimit;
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
    FinishedRouted(:final outcome) => .of({
      'kind': _ReplyKind.finishedRouted.name,
      'outcome': outcome.toJson(_routedEndToJson),
    }),
  };

  /// The line [json] holds. A [FormatException] when it is not one.
  factory RunnerReply.fromJson(JsonValue json) => json.asObject().strictly(
    (r) => switch (r.oneOf('kind', _ReplyKind.values, (k) => k.name)) {
      _ReplyKind.reported => Reported(r.decoded('progress', _printedFromJson)),
      _ReplyKind.finished => Finished(
        Outcome.fromJson(r.value('outcome'), RunResult.fromJson),
      ),
      _ReplyKind.finishedRouted => FinishedRouted(
        Outcome.fromJson(r.value('outcome'), _routedEndFromJson),
      ),
    },
  );
}

/// The run whose stdout went to a built file or a text window is over, with
/// [outcome]; nothing follows it. Its ending is raw: only the driver turns it
/// into a result, by its route.
final class FinishedRouted extends RunnerReply {
  const FinishedRouted(this.outcome);

  final Outcome<RoutedEnd> outcome;
}

enum _RoutedEndKind { exited, killed }

JsonObject _routedEndToJson(RoutedEnd end) => switch (end) {
  RoutedExited(:final exitCode, :final stdout, :final stderr) => .of({
    'kind': _RoutedEndKind.exited.name,
    'exitCode': exitCode,
    'stdout': base64Encode(stdout),
    'stderr': stderr,
  }),
  RoutedKilled(:final why, :final stderr) => .of({
    'kind': _RoutedEndKind.killed.name,
    'why': why,
    'stderr': stderr,
  }),
};

RoutedEnd _routedEndFromJson(JsonValue json) => json.asObject().strictly(
  (r) => switch (r.oneOf('kind', _RoutedEndKind.values, (k) => k.name)) {
    _RoutedEndKind.exited => RoutedExited(
      r.integer('exitCode'),
      base64Decode(r.string('stdout')),
      stderr: r.string('stderr'),
    ),
    _RoutedEndKind.killed => RoutedKilled(
      r.string('why'),
      stderr: r.string('stderr'),
    ),
  },
);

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

enum _ReplyKind { reported, finished, finishedRouted }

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
