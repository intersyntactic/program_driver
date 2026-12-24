import 'dart:convert';
import 'dart:typed_data';

import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_program_driver/src/routed_results.dart';
import 'package:is_program_request_vocabulary/is_program_request_vocabulary.dart';
import 'package:test/test.dart';

void main() {
  final release = ProgramRelease.parse('is_docx_reader', '0.3.0')!;
  final refusalLine = ProgramRefused(
    RefusalIdentifier.parse('notWordDocument')!,
    line: null,
    release: release,
  ).toProgramLine();
  String windowLine(String text) => TextWindowRead(
    TextWindow.parse(text: text, start: 0, end: text.runes.length, total: 100)!,
    release: release,
  ).toProgramLine();
  Uint8List bytes(String s) => Uint8List.fromList(utf8.encode(s));

  final docx = MediaType.parse(
    'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  )!;
  final builtRoute = StdoutToBuiltFile.upTo(16, docx)!;
  final windowRoute = StdoutToTextWindow.upTo(10)!;
  late List<String> journal;
  late List<Uint8List> saved;

  setUp(() {
    journal = [];
    saved = [];
  });

  Future<ObjectId> save(Uint8List b) async {
    saved.add(b);
    return ObjectId.of(b);
  }

  Future<RunResult> built(RoutedEnd end) => resultOfBuiltFileRun(
    end,
    builtRoute,
    saveBuilt: save,
    journal: journal.add,
  );
  RunResult window(RoutedEnd end) =>
      resultOfTextWindowRun(end, windowRoute, journal: journal.add);

  group('a built-file run', () {
    test('saves stdout on exit 0 within the cap', () async {
      final out = Uint8List.fromList([0x50, 0x4b, 3, 4, 0xff]);
      final r = await built(RoutedExited(0, out, stderr: ''));
      expect(
        r,
        isA<BuiltFileSaved>()
            .having((s) => s.file, 'file', ObjectId.of(out))
            .having((s) => s.byteCount, 'byteCount', 5)
            .having(
              (s) => s.contentType,
              'contentType',
              builtRoute.contentType,
            ),
      );
      expect(saved.single, out);
    });

    test('saves nothing past the cap', () async {
      final r = await built(RoutedExited(0, Uint8List(17), stderr: ''));
      expect(r, isA<Exited>().having((e) => e.output, 'output', isNull));
      expect(saved, isEmpty);
    });

    test(
      'reads a refusal from stderr on a non-zero exit, saving nothing',
      () async {
        final r = await built(
          RoutedExited(1, Uint8List(0), stderr: '$refusalLine\n'),
        );
        expect(r, isA<ProgramRefused>());
        expect(saved, isEmpty);
      },
    );

    test(
      'a failed save throws, so the outcome says it stopped partway',
      () async {
        await expectLater(
          resultOfBuiltFileRun(
            RoutedExited(0, bytes('x'), stderr: ''),
            builtRoute,
            saveBuilt: (_) async => throw const FormatException('disk full'),
          ),
          throwsA(isA<FormatException>()),
        );
      },
    );
  });

  group('a text-window run', () {
    test('answers with the window on exit 0', () {
      final r = window(RoutedExited(0, bytes(windowLine('héllo')), stderr: ''));
      expect(
        r,
        isA<TextWindowRead>().having((w) => w.window.text, 'text', 'héllo'),
      );
    });

    test('withholds a window over its cap', () {
      final r = window(
        RoutedExited(0, bytes(windowLine('eleven char')), stderr: ''),
      );
      expect(r, isA<Exited>().having((e) => e.output, 'output', isNull));
    });

    test('withholds stdout that is not UTF-8', () {
      final r = window(RoutedExited(0, Uint8List.fromList([0xff]), stderr: ''));
      expect(r, isA<Exited>().having((e) => e.output, 'output', isNull));
    });
  });

  // The security review's note: a result does not record its route, so
  // every end that isn't the route's own answer or a refusal must withhold.
  group('every other end withholds its output', () {
    const document = 'Dear Sir, the secret is 42';
    final ends = <String, RoutedEnd>{
      'exit 0, stdout not the answer': RoutedExited(
        0,
        bytes(document),
        stderr: document,
      ),
      'exit 1, stderr not a refusal': RoutedExited(
        1,
        bytes(document),
        stderr: 'Unhandled exception: $document',
      ),
      'exit 1, two refusal lines': RoutedExited(
        1,
        Uint8List(0),
        stderr: '$refusalLine\n$refusalLine\n',
      ),
      'exit 0 with a refusal on stderr': RoutedExited(
        0,
        bytes(document),
        stderr: refusalLine,
      ),
      'killed': RoutedKilled('timed out after 600s', stderr: document),
    };
    for (final MapEntry(key: name, value: end) in ends.entries) {
      test('$name, built file', () async {
        final r = await built(end);
        expect(_output(r), isNull, reason: '$r');
        expect(r, isNot(isA<BuiltFileSaved>()));
        expect(jsonEncode(r.toJson()), isNot(contains('secret')));
      });
      test('$name, text window', () {
        final r = window(end);
        expect(_output(r), isNull, reason: '$r');
        expect(jsonEncode(r.toJson()), isNot(contains('secret')));
      });
    }

    test('what was withheld goes to the journal for a person', () async {
      await built(RoutedExited(1, Uint8List(0), stderr: 'boom: $document'));
      expect(journal.single, contains('boom'));
    });
  });
}

/// The output a result carries, or null when it carries none.
Object? _output(RunResult r) => switch (r) {
  Exited(:final output) || Killed(:final output) => output,
  BuiltFileSaved() || TextWindowRead() || ProgramRefused() => null,
};
