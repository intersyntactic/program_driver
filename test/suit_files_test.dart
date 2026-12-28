import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_program_driver/src/suit_files.dart';
import 'package:is_trajectory_os_user_vocabulary/is_trajectory_os_user_vocabulary.dart'
    show ProgramDriverUser;
import 'package:test/test.dart';

void main() {
  late Directory root;
  late SuitFiles files;
  final modes = <String, String>{};

  setUp(() {
    root = Directory.systemTemp.createTempSync('suit_files_');
    modes.clear();
    files = SuitFiles(
      fetched: Directory('${root.path}/fetched')..createSync(),
      built: Directory('${root.path}/built')..createSync(),
      mostFetchedBytes: 64,
      setMode: (file, mode) async => modes[file.path] = mode,
    );
  });
  tearDown(() => root.deleteSync(recursive: true));

  Uint8List bytesOf(String s) => Uint8List.fromList(utf8.encode(s));

  group('the folders', () {
    test('are named from the driver user alone', () {
      final user = ProgramDriverUser.parse('hart-program-driver-suit-3')!;
      final named = SuitFiles.of(user)!;
      expect(named.fetched.path, '/run/is-hart-fetched/hart-suit-3');
      expect(named.built.path, '/run/is-hart-built/hart-suit-3');
    });

    test('are none for root, whose folders outlive its trajectories', () {
      final root = ProgramDriverUser.parse('hart-program-driver-root')!;
      expect(SuitFiles.of(root), isNull);
    });
  });

  group('readFetched', () {
    test('gives the bytes when they hash to the name', () async {
      final bytes = bytesOf('a docx, say');
      final id = ObjectId.of(bytes);
      File('${files.fetched.path}/${id.hex}').writeAsBytesSync(bytes);
      final read = await files.readFetched(id);
      expect(read, isA<FetchedBytes>());
      expect((read as FetchedBytes).bytes, bytes);
    });

    test('refuses a file whose bytes hash otherwise', () async {
      final id = ObjectId.of(bytesOf('what was fetched'));
      File('${files.fetched.path}/${id.hex}').writeAsStringSync('swapped');
      expect(
        await files.readFetched(id),
        isA<FetchedRefused>().having((r) => r.why, 'why', contains('hash')),
      );
    });

    test('refuses a missing file', () async {
      expect(
        await files.readFetched(ObjectId.of(bytesOf('never fetched'))),
        isA<FetchedRefused>(),
      );
    });

    test('refuses a link, even to a file with the right bytes', () async {
      final bytes = bytesOf('elsewhere');
      final id = ObjectId.of(bytes);
      final target = File('${root.path}/elsewhere')..writeAsBytesSync(bytes);
      Link('${files.fetched.path}/${id.hex}').createSync(target.path);
      expect(await files.readFetched(id), isA<FetchedRefused>());
    });

    test('refuses a file over the cap', () async {
      final bytes = Uint8List(65);
      final id = ObjectId.of(bytes);
      File('${files.fetched.path}/${id.hex}').writeAsBytesSync(bytes);
      expect(
        await files.readFetched(id),
        isA<FetchedRefused>().having((r) => r.why, 'why', contains('over 64')),
      );
    });
  });

  group('saveBuilt', () {
    test(
      'saves the bytes under their hash, mode 0440, nothing else left',
      () async {
        final bytes = Uint8List.fromList([0x50, 0x4b, 3, 4, 0xff, 0]);
        final id = await files.saveBuilt(bytes);
        expect(id, ObjectId.of(bytes));
        final saved = File('${files.built.path}/${id.hex}');
        expect(saved.readAsBytesSync(), bytes);
        expect(files.built.listSync().map((e) => e.path), [saved.path]);
        expect(modes.values.single, '0440');
      },
    );

    test('leaves no temporary file when setting the mode fails', () async {
      final failing = SuitFiles(
        fetched: files.fetched,
        built: files.built,
        setMode: (file, mode) async =>
            throw FileSystemException('refused', file.path),
      );
      await expectLater(
        failing.saveBuilt(bytesOf('x')),
        throwsA(isA<FileSystemException>()),
      );
      expect(files.built.listSync(), isEmpty);
    });
  });
}
