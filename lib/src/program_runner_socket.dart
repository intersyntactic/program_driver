import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:checked_json/checked_json.dart' show JsonValue;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';
import 'package:is_program_request_vocabulary/is_program_request_vocabulary.dart';

import 'allowed_starts.dart' show RunsAllowedFiles;
import 'runner_wire.dart';

/// Looks at a connection to the runner's socket before anything is sent on
/// it, and says why it is not the runner, or null when it is.
typedef ConfirmsRunner = Future<String?> Function(Socket connection);

/// The program runner, reached over its socket: what the program driver
/// hands each allowed start to.
///
/// Every connection is put to [confirmRunner] before a request is sent, so
/// a process that took the socket's path never sees one.
final class ProgramRunnerSocket implements RunsAllowedFiles {
  ProgramRunnerSocket(this.socket, {required this.confirmRunner});

  final File socket;
  final ConfirmsRunner confirmRunner;

  /// [NothingRan] when the runner could not be reached or confirmed, since
  /// then nothing was sent. Once the request is sent, a run that ends
  /// without its [Finished] is [StoppedPartway] with what was done unknown:
  /// the program may have started and may still be running.
  @override
  Future<Outcome<RunResult>> runFile(
    AbsoluteProgramPath file,
    Args args, {
    required void Function(Printed printed) report,
  }) async {
    final Socket s;
    switch (await _connect()) {
      case _Confirmed(:final socket):
        s = socket;
      case _NotConfirmed(:final why):
        return NothingRan('program runner: $why');
    }
    try {
      s.add(utf8.encode(jsonEncode(RunFileRequest(file, args).toJson())));
      await s.close();
      await for (final line
          in utf8.decoder.bind(s).transform(const LineSplitter())) {
        switch (RunnerReply.fromJson(JsonValue.decode(line))) {
          case Reported(:final printed):
            report(printed);
          case Finished(:final outcome):
            return outcome;
        }
      }
      return const StoppedPartway(
        why: 'program runner: the connection closed before it finished',
        done: null,
      );
    } on SocketException catch (e) {
      return StoppedPartway(why: 'program runner: ${e.message}', done: null);
    } on FormatException catch (e) {
      // The refusal names where the line went wrong, never the line: a
      // program's output rides in it, and this outcome goes to the logbook.
      return StoppedPartway(
        why: 'program runner: unreadable answer: ${e.message}',
        done: null,
      );
    } finally {
      s.destroy();
    }
  }

  /// The programs the runner loaded as it started, and the folder it read
  /// them from. Throws [InstalledProgramsUnknown] when it can't be reached
  /// or confirmed, or doesn't answer with them.
  Future<Installed> installed() async {
    final Socket s;
    switch (await _connect()) {
      case _Confirmed(:final socket):
        s = socket;
      case _NotConfirmed(:final why):
        throw InstalledProgramsUnknown(why);
    }
    try {
      s.add(
        utf8.encode(jsonEncode(const ListInstalledRequest().toJson())),
      );
      await s.close();
      final answer = await utf8.decoder.bind(s).join();
      if (answer.isEmpty) {
        throw const InstalledProgramsUnknown('the runner refused this caller');
      }
      return installedFromJson(JsonValue.decode(answer));
    } on SocketException catch (e) {
      throw InstalledProgramsUnknown(e.message);
    } on FormatException catch (e) {
      throw InstalledProgramsUnknown('unreadable answer: ${e.message}');
    } finally {
      s.destroy();
    }
  }

  /// A connection [confirmRunner] accepts, or why there is none. Any
  /// failure to confirm is a refusal, never a pass.
  Future<_Connection> _connect() async {
    final Socket s;
    try {
      s = await Socket.connect(
        InternetAddress(socket.path, type: InternetAddressType.unix),
        0,
      );
    } on SocketException catch (e) {
      return _NotConfirmed(e.message);
    }
    final String? refused;
    try {
      refused = await confirmRunner(s);
    } on Exception catch (e) {
      s.destroy();
      return _NotConfirmed('could not be confirmed: $e');
    }
    if (refused != null) {
      s.destroy();
      return _NotConfirmed('not the runner: $refused');
    }
    return _Confirmed(s);
  }
}

sealed class _Connection {
  const _Connection();
}

final class _Confirmed extends _Connection {
  const _Confirmed(this.socket);

  final Socket socket;
}

final class _NotConfirmed extends _Connection {
  const _NotConfirmed(this.why);

  final String why;
}

/// The runner was asked which programs it runs and did not say, because
/// [why].
final class InstalledProgramsUnknown implements Exception {
  const InstalledProgramsUnknown(this.why);

  final String why;

  @override
  String toString() => 'installed programs unknown: $why';
}
