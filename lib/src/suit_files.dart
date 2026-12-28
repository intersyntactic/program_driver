import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_web_request_vocabulary/is_web_request_vocabulary.dart'
    show SavesBodyToFile;
import 'package:is_trajectory_os_user_vocabulary/is_trajectory_os_user_vocabulary.dart'
    show NumberedSuit, OneUser, ProgramDriverUser;

import 'system_program.dart';

/// Sets a file's mode, as `chmod` does; throws a [FileSystemException] when
/// it can't.
typedef SetsFileMode = Future<void> Function(File file, String mode);

/// The two folders the program driver passes files through for its suit:
/// [fetched], where the web driver leaves files a run reads on stdin, and
/// [built], where the driver leaves the files runs print, for the web driver
/// to send. The suit itself can reach neither, so a program sees a file
/// only as the bytes the driver hands it.
final class SuitFiles {
  SuitFiles({
    required this.fetched,
    required this.built,
    this.mostFetchedBytes = SavesBodyToFile.largestCap,
    this.setMode = setModeWithChmod,
  });

  /// The folders of [user]'s suit, named from the user alone:
  /// `/run/is-<agency>-fetched/<suit>/` and `/run/is-<agency>-built/<suit>/`.
  ///
  /// Null for root on a one-user box: its folders are never emptied between
  /// trajectories, so one trajectory could read or send another's files. A
  /// driver with no folders starts no run that reads a fetched file or
  /// writes a built one.
  static SuitFiles? of(ProgramDriverUser user) => switch (user.suit) {
    NumberedSuit(:final name) => SuitFiles(
      fetched: Directory('/run/is-${user.agency.name}-fetched/$name'),
      built: Directory('/run/is-${user.agency.name}-built/$name'),
    ),
    OneUser() => null,
  };

  final Directory fetched;
  final Directory built;

  /// The largest fetched file read: its bytes are held in memory, then on
  /// the program's stdin. By default the most the web driver may save, so a
  /// larger file is one it never wrote.
  final int mostFetchedBytes;

  /// How a saved file is given its mode.
  final SetsFileMode setMode;

  /// The bytes of the fetched file named [id], once all of them hash to
  /// [id]. A name that isn't a plain file (a link included), a file larger
  /// than [mostFetchedBytes], or bytes with another hash are refused, and
  /// the program is never started.
  Future<FetchedRead> readFetched(ObjectId id) async {
    final file = File('${fetched.path}/${id.hex}');
    final type = await FileSystemEntity.type(file.path, followLinks: false);
    if (type != FileSystemEntityType.file) {
      return FetchedRefused('no fetched file ${id.hex}');
    }
    final Uint8List bytes;
    try {
      // One byte past the cap at most, so a name swapped for a link to an
      // endless device after the check above still reads a bounded amount.
      final open = await file.open();
      try {
        final read = BytesBuilder(copy: false);
        while (read.length <= mostFetchedBytes) {
          final piece = await open.read(mostFetchedBytes + 1 - read.length);
          if (piece.isEmpty) break;
          read.add(piece);
        }
        bytes = read.takeBytes();
      } finally {
        await open.close();
      }
    } on FileSystemException catch (e) {
      return FetchedRefused('fetched file ${id.hex}: ${e.message}');
    }
    if (bytes.length > mostFetchedBytes) {
      return FetchedRefused(
        'fetched file ${id.hex} is over $mostFetchedBytes bytes',
      );
    }
    if (ObjectId.of(bytes) != id) {
      return FetchedRefused('fetched file ${id.hex}: its bytes hash otherwise');
    }
    return FetchedBytes(bytes);
  }

  /// Saves [bytes] in [built] under their sha256, readable by the folder's
  /// group (the web driver) and written by no one: through a temporary file,
  /// flushed, then renamed, so the name never shows a partial file. The
  /// temporary file is deleted on any failure.
  Future<ObjectId> saveBuilt(Uint8List bytes) async {
    final id = ObjectId.of(bytes);
    final temporary = File('${built.path}/.${_randomHex()}.part');
    try {
      final open = await temporary.open(mode: FileMode.writeOnly);
      try {
        await open.writeFrom(bytes);
        await open.flush();
      } finally {
        await open.close();
      }
      await setMode(temporary, '0440');
      await temporary.rename('${built.path}/${id.hex}');
    } on Object {
      if (await temporary.exists()) await temporary.delete();
      rethrow;
    }
    return id;
  }

  static final _random = Random.secure();

  static String _randomHex() => [
    for (var i = 0; i < 8; i++)
      _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ].join();
}

/// [SetsFileMode] by the system's own `chmod`.
Future<void> setModeWithChmod(File file, String mode) async {
  final chmod = SystemProgram.chmod.find();
  if (chmod == null) {
    throw FileSystemException(SystemProgram.chmod.missing, file.path);
  }
  final r = await Process.run(chmod.path, [mode, file.path]);
  if (r.exitCode != 0) {
    throw FileSystemException('chmod $mode: ${r.stderr}', file.path);
  }
}

/// What reading a fetched file gave.
sealed class FetchedRead {
  const FetchedRead();
}

/// All of the file, hashed and matching its name.
final class FetchedBytes extends FetchedRead {
  const FetchedBytes(this.bytes);

  final Uint8List bytes;
}

/// The file was not read, because [why].
final class FetchedRefused extends FetchedRead {
  const FetchedRefused(this.why);

  final String why;
}
