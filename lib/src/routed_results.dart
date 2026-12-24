import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_program_request_vocabulary/is_program_request_vocabulary.dart';

/// How a run whose stdout went to a built file or a text window ended, as
/// the runner saw it, before anything about it is put in a result.
///
/// Nothing in it reaches a result as text. The functions below read it only
/// into the shapes the vocabulary defines, and every other end becomes a
/// result with its output withheld, since a result does not record its
/// route and so can't say on its own that the output was never meant for it.
sealed class RoutedEnd {
  const RoutedEnd({required this.stderr});

  /// What it printed on stderr: read only as a [ProgramRefused], and
  /// otherwise written to the journal for a person.
  final String stderr;
}

/// It exited by itself with [exitCode], having printed [stdout].
final class RoutedExited extends RoutedEnd {
  const RoutedExited(this.exitCode, this.stdout, {required super.stderr});

  final int exitCode;
  final Uint8List stdout;
}

/// The runner killed it, because [why]. What it printed on stdout is
/// dropped: a killed run never has a file or a window.
final class RoutedKilled extends RoutedEnd {
  const RoutedKilled(this.why, {required super.stderr});

  final String why;
}

/// Writes a line to the journal, for a person reading the driver's log.
typedef WritesJournal = void Function(String line);

/// [WritesJournal] to the driver's own stderr, which systemd journals.
void writeToJournal(String line) => stderr.writeln(line);

/// The result of a run whose stdout went to a built file under [route].
///
/// On exit 0 within [StdoutToBuiltFile.mostBytes], stdout is saved by
/// [saveBuilt] and the result is [BuiltFileSaved]; a save that fails throws,
/// so the run's outcome says it stopped partway. Otherwise nothing is saved.
Future<RunResult> resultOfBuiltFileRun(
  RoutedEnd end,
  StdoutToBuiltFile route, {
  required Future<ObjectId> Function(Uint8List bytes) saveBuilt,
  WritesJournal journal = writeToJournal,
}) async {
  if (end case RoutedExited(exitCode: 0, :final stdout)) {
    if (stdout.length <= route.mostBytes) {
      final file = await saveBuilt(stdout);
      return BuiltFileSaved(
        file,
        byteCount: stdout.length,
        contentType: route.contentType,
      );
    }
    journal(
      'built file withheld: ${stdout.length} bytes, over ${route.mostBytes}',
    );
    return const Exited(0, output: null);
  }
  return _refusedOrWithheld(end, journal);
}

/// The result of a run whose stdout went to a text window under [route].
///
/// On exit 0, when stdout is exactly one window line of at most
/// [StdoutToTextWindow.mostChars] code points, the result is
/// [TextWindowRead]. Otherwise the output is withheld.
RunResult resultOfTextWindowRun(
  RoutedEnd end,
  StdoutToTextWindow route, {
  WritesJournal journal = writeToJournal,
}) {
  if (end case RoutedExited(exitCode: 0, :final stdout)) {
    final String text;
    try {
      text = utf8.decode(stdout);
    } on FormatException {
      journal('text window withheld: stdout is not UTF-8');
      return const Exited(0, output: null);
    }
    final read = TextWindowRead.readProgramLine(text);
    if (read == null) {
      journal('text window withheld: stdout is not one window line');
      return const Exited(0, output: null);
    }
    final length = read.window.end - read.window.start;
    if (length > route.mostChars) {
      journal(
        'text window withheld: $length code points, over '
        '${route.mostChars}',
      );
      return const Exited(0, output: null);
    }
    return read;
  }
  return _refusedOrWithheld(end, journal);
}

/// A [ProgramRefused] when [end] is a non-zero exit whose stderr is one
/// refusal line; otherwise [end] with its output withheld, and its stderr
/// in the journal.
RunResult _refusedOrWithheld(RoutedEnd end, WritesJournal journal) {
  switch (end) {
    case RoutedExited(:final exitCode, :final stderr) when exitCode != 0:
      if (ProgramRefused.readProgramLine(stderr) case final refused?) {
        return refused;
      }
      journal('exit $exitCode, output withheld; stderr: $stderr');
      return Exited(exitCode, output: null);
    case RoutedExited(:final exitCode, :final stderr):
      journal('exit $exitCode, output withheld; stderr: $stderr');
      return Exited(exitCode, output: null);
    case RoutedKilled(:final why, :final stderr):
      journal('killed ($why), output withheld; stderr: $stderr');
      return Killed(why, output: null);
  }
}
