import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show max, min;
import 'dart:typed_data';

import 'package:checked_json/checked_json.dart';
import 'package:is_executor/is_executor.dart' as executor;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';
import 'package:is_program_request_vocabulary/is_program_request_vocabulary.dart';
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart' show UserId;
import 'package:is_unix_socket_user_check/is_unix_socket_user_check.dart';
import 'package:is_web_request_vocabulary/is_web_request_vocabulary.dart'
    show SavesBodyToFile, SendsBuiltFile;

import 'installed_programs.dart';
import 'routed_results.dart';
import 'runner_wire.dart';
import 'system_program.dart';

/// The program driver: a service on a Unix socket that starts programs under
/// its root, the suit's home, for the suit's program driver user alone.
///
/// A caller connects, sends one [RunnerRequest] as JSON (see
/// `runner_wire.dart`) and closes its side. For a file to run, which must
/// be one of its installed programs, the driver answers one line per
/// [RunnerReply]: a [Reported] for each piece the program prints, as it
/// prints it, then one [Finished]. Asked which programs are installed, it
/// answers one line, their folder and names. Then it closes. Who is calling is read from the socket as
/// the kernel reports it, never from the request.
///
/// It runs as the suit, so a program it starts can do what that suit can and
/// no more: that is the wall. Each program runs in the folder its
/// [Args.inFolder] names under the root, which must resolve inside it, leads
/// a process group of its own, and is killed with everything it started when
/// it runs past [timeout].
///
/// A run reaches it only once the flight director has decided and recorded
/// it, so it asks nobody.
/// One program started: what it prints on each channel as it prints it,
/// what became of it, and a kill of its group that completes once [result]
/// has.
typedef ProgramRun<O extends Object> = ({
  Stream<O> stdout,
  Stream<String> stderr,
  Future<executor.ExecStart<O>> result,
  Future<void> Function() kill,
});

/// Starts the program at [path] with [args]' arguments, in the folder they
/// name under [root], with [input] on stdin and stdout read as [stdoutAs];
/// killed with its group past [timeout], or past [quiet] without printing
/// once it has printed, or once it prints more than [maxOutputBytes] on
/// either channel.
typedef StartsProgram = ProgramRun<O> Function<O extends Object>(
  String path,
  Args args, {
  required executor.CommandInput input,
  required executor.StdoutAs<O> stdoutAs,
  required Directory root,
  required Duration timeout,
  required Duration? quiet,
  required int maxOutputBytes,
});

/// [StartsProgram] through the executor, whose consent is already given: a
/// run reaches the runner only once the flight director's decision is
/// recorded, and asking again would put a decided run to the person a
/// second time.
ProgramRun<O> startWithTheExecutor<O extends Object>(
  String path,
  Args args, {
  required executor.CommandInput input,
  required executor.StdoutAs<O> stdoutAs,
  required Directory root,
  required Duration timeout,
  required Duration? quiet,
  required int maxOutputBytes,
}) {
  final running =
      executor.Executor(
        root: root,
        consent: (_) async => true,
        timeout: timeout,
      ).start<O>(
        [path, ...args.args],
        input: input,
        stdoutAs: stdoutAs,
        workingSubdir: args.inFolder,
        quiet: quiet,
        maxOutputBytes: maxOutputBytes,
        taps: executor.ExecTaps.none,
      );
  return (
    stdout: running.stdout,
    stderr: running.stderr,
    result: running.result,
    kill: running.kill,
  );
}

final class ProgramDriver {
  ProgramDriver._(
    this.root,
    this.timeout,
    this.quiet,
    this.maxOutputBytes,
    this._programs,
    this._socketUserCheck,
    this._socket,
    this._server,
    this._startProgram,
  );

  final Directory root;

  /// The programs it runs: files in the box's programs folder, each started
  /// by its absolute path, never found on the PATH.
  final InstalledPrograms _programs;

  /// How long a program may run before its group is killed.
  final Duration timeout;

  /// When given, how long a program may print nothing once it has started
  /// printing.
  final Duration? quiet;

  /// The most a program may print on stdout, and on stderr, before its group
  /// is killed. Only that much is kept: what it printed past it is never
  /// reported or recorded.
  final int maxOutputBytes;

  final SocketUserCheck _socketUserCheck;
  final File _socket;
  final ServerSocket _server;

  /// The runs not yet finished, each able to kill its program's group.
  final _running = <ProgramRun<Object>>{};

  final StartsProgram _startProgram;

  /// Set as [close] begins. A request still arriving then is answered
  /// without a start, so no program begins after [close] took its list.
  var _closing = false;

  /// A program to run is its name, its arguments and its stdin, which may be
  /// a whole fetched file as base64: at most the web driver's largest save,
  /// grown by a third, with 1 MiB for the rest.
  static const maxRequest =
      (SavesBodyToFile.largestCap + 2) ~/ 3 * 4 + (1 << 20);

  static const defaultMaxOutputBytes = 8 << 20;

  /// Listens on [socket] for the user [caller] alone, starting the
  /// [programs] installed, and no others, in folders under [root]. The
  /// socket is made readable and writable by its group, the suit's own,
  /// which is how the program driver's user reaches it; a socket file nothing
  /// listens on is replaced. A connection whose user [socketUserReader]
  /// cannot read is turned away. Each program is started by [startProgram].
  static Future<ProgramDriver> start({
    required Directory root,
    required InstalledPrograms programs,
    required UserId caller,
    required File socket,
    required Duration timeout,
    Duration? quiet,
    int maxOutputBytes = defaultMaxOutputBytes,
    SocketUserReader? socketUserReader,
    StartsProgram startProgram = startWithTheExecutor,
  }) async {
    final server = await _bind(socket);
    final chmodProgram = SystemProgram.chmod.find();
    if (chmodProgram == null) {
      await server.close();
      throw FileSystemException(SystemProgram.chmod.missing, socket.path);
    }
    final chmod = await Process.run(chmodProgram.path, ['0660', socket.path]);
    if (chmod.exitCode != 0) {
      await server.close();
      throw FileSystemException('chmod 0660: ${chmod.stderr}', socket.path);
    }
    final driver = ProgramDriver._(
      root,
      timeout,
      quiet,
      maxOutputBytes,
      programs,
      SocketUserCheck.only(caller, reader: socketUserReader),
      socket,
      server,
      startProgram,
    );
    driver._server.listen(driver._serve);
    return driver;
  }

  static Future<ServerSocket> _bind(File socket) async {
    final address = InternetAddress(
      socket.path,
      type: InternetAddressType.unix,
    );
    if (socket.existsSync()) {
      try {
        (await Socket.connect(address, 0)).destroy();
        throw StateError('a service is already listening on ${socket.path}');
      } on SocketException {
        socket.deleteSync();
      }
    }
    return ServerSocket.bind(address, 0);
  }

  /// Stops listening and kills the process group of every program still
  /// running, completing once each is gone, so none outlives the driver.
  Future<void> close() async {
    _closing = true;
    await _server.close();
    if (_socket.existsSync()) _socket.deleteSync();
    await Future.wait([for (final run in _running.toList()) run.kill()]);
  }

  Future<void> _serve(Socket socket) async {
    try {
      final verdict = _socketUserCheck.decide(socket);
      switch (verdict) {
        case Allowed():
          break;
        case NotAllowed() || Unread():
          stderr.writeln('refused a peer: $verdict');
          socket.destroy();
          return;
      }
      final request = BytesBuilder(copy: false);
      var tooLarge = false;
      await for (final chunk in socket) {
        if (request.length + chunk.length > maxRequest) {
          tooLarge = true;
          break;
        }
        request.add(chunk);
      }
      void send(Object? json) =>
          socket.add(utf8.encode('${jsonEncode(json)}\n'));
      void reply(RunnerReply r) {
        if (_writable(r) case final json?) send(json);
      }

      if (tooLarge) {
        reply(const Finished(NothingRan('request too large')));
      } else {
        await _answer(request.takeBytes(), send, reply);
      }
      await socket.close();
    } on SocketException {
      socket.destroy();
    } on Exception catch (e) {
      // The listen callback's future is dropped, so an exception leaving it
      // would end the runner and every program it is running. The caller
      // reads the closed connection as a run that stopped partway.
      stderr.writeln('ended a connection: $e');
      socket.destroy();
    }
  }

  /// [reply]'s JSON, or, when it can't be written, a reply that can: a
  /// piece of output is dropped, since the outcome carries all of it, and an
  /// outcome becomes one that says so.
  static JsonObject? _writable(RunnerReply reply) {
    try {
      return reply.toJson();
    } on FormatException catch (e) {
      return switch (reply) {
        Reported() => null,
        Finished() => Finished(
          StoppedPartway(
            why:
                'program runner: its outcome could not be written: '
                '${e.message}',
            done: null,
          ),
        ).toJson(),
        FinishedRouted() => FinishedRouted(
          StoppedPartway(
            why:
                'program runner: its outcome could not be written: '
                '${e.message}',
            done: null,
          ),
        ).toJson(),
      };
    }
  }

  /// Answers the request in [bytes]: a run with a line per reply through
  /// [reply], a list of the installed programs with one line through
  /// [send].
  Future<void> _answer(
    Uint8List bytes,
    void Function(Object? json) send,
    void Function(RunnerReply) reply,
  ) async {
    final RunnerRequest request;
    try {
      request = RunnerRequest.fromJson(JsonValue.decode(utf8.decode(bytes)));
    } on FormatException catch (e) {
      // Infra's deploy proof matches "not a start" on the box, so it changes
      // only together with that proof.
      reply(Finished(NothingRan('not a start: ${e.message}')));
      return;
    }
    switch (request) {
      case RunFileRequest(route: StdoutToOutcome()):
        reply(Finished(await _run(request, report: (p) => reply(Reported(p)))));
      case RunFileRequest(route: StdoutToBuiltFile() || StdoutToTextWindow()):
        reply(FinishedRouted(await _runRouted(request)));
      case ListInstalledRequest():
        send(
          installedToJson((
            folder: _programs.folder,
            programs: _programs.names,
          )),
        );
    }
  }

  /// Why [file] can't start now, or null when it can.
  String? _whyNotStart(AbsoluteProgramPath file) => !_programs.installs(file)
      ? '$file is not a program installed here'
      : _closing
      ? 'the program runner is stopping'
      : null;

  /// The run's time limit: the allow's, never past the runner's own.
  Duration _timeoutFor(RunTimeLimit? limit) => switch (limit) {
    final limit? when limit.duration < timeout => limit.duration,
    _ => timeout,
  };

  /// Keeps [running] until its result settles, so [close] can kill it.
  void _track(ProgramRun<Object> running) {
    _running.add(running);
    // A failed result is answered by the caller; this copy of it is only
    // bookkeeping, and left unhandled it would end the runner.
    running.result.whenComplete(() => _running.remove(running)).ignore();
  }

  /// Runs [request], whose stdout goes to the outcome: reports what the
  /// program prints as it prints it, and returns only once all of it has
  /// been reported, so nothing is reported after the outcome.
  ///
  /// Once it prints more than [maxOutputBytes] on either channel, the
  /// executor kills it with its group, and it ends [Killed], keeping what it
  /// printed up to that many bytes on each, cut where a character ends.
  Future<Outcome<RunResult>> _run(
    RunFileRequest request, {
    required void Function(Printed printed) report,
  }) async {
    // No await from here to _track, so close() either kills this run or
    // this run sees it closing and never starts.
    if (_whyNotStart(request.file) case final why?) return NothingRan(why);
    final timeout = _timeoutFor(request.timeLimit);
    final running = _startProgram<String>(
      request.file.value,
      request.args,
      input: request.input,
      stdoutAs: executor.StdoutAs.text,
      root: root,
      timeout: timeout,
      quiet: quiet,
      maxOutputBytes: maxOutputBytes,
    );
    _track(running);
    // Future.wait rethrows the first failure as it was thrown, so an
    // Exception reaches _serve's catch; a record's .wait wraps it in a
    // ParallelWaitError, an Error, which would end the runner.
    late final executor.ExecStart<String> start;
    await Future.wait<void>([
      running.result.then((s) => start = s),
      running.stdout.forEach((t) => report(_printed(Channel.stdout, t))),
      running.stderr.forEach((t) => report(_printed(Channel.stderr, t))),
    ]);
    switch (start) {
      case executor.ExecNotStarted(:final why):
        return NothingRan(replaceNonInterchangeCharacters(why));
      case executor.ExecStarted(:final result):
        // A program may print anything, so each character JSON can't hold
        // becomes U+FFFD.
        final output = (
          stdout: replaceNonInterchangeCharacters(result.stdout),
          stderr: replaceNonInterchangeCharacters(result.stderr),
        );
        return _outcomeOf(
          result,
          timeout,
          killed: (why) => Killed(why, output: output),
          exited: () => Exited(result.exitCode, output: output),
        );
    }
  }

  /// Runs [request], whose stdout goes to a built file or a text window:
  /// reports nothing as it runs, on either stream, and ends with what it
  /// printed as raw bytes, for the driver to shape by the route. The
  /// executor caps stdout and stderr with one number, so a built file's cap
  /// only raises it, as far as the largest file the web driver sends; the
  /// driver withholds a built file past its own cap.
  Future<Outcome<RoutedEnd>> _runRouted(RunFileRequest request) async {
    if (_whyNotStart(request.file) case final why?) return NothingRan(why);
    final timeout = _timeoutFor(request.timeLimit);
    final running = _startProgram<Uint8List>(
      request.file.value,
      request.args,
      input: request.input,
      stdoutAs: executor.StdoutAs.bytes,
      root: root,
      timeout: timeout,
      quiet: quiet,
      maxOutputBytes: switch (request.route) {
        StdoutToBuiltFile(:final mostBytes) => max(
          maxOutputBytes,
          min(mostBytes, SendsBuiltFile.largestCap),
        ),
        StdoutToTextWindow() || StdoutToOutcome() => maxOutputBytes,
      },
    );
    _track(running);
    // Drained, never reported: the result holds all of it.
    late final executor.ExecStart<Uint8List> start;
    await Future.wait<void>([
      running.result.then((s) => start = s),
      running.stdout.drain<void>(),
      running.stderr.drain<void>(),
    ]);
    switch (start) {
      case executor.ExecNotStarted(:final why):
        return NothingRan(replaceNonInterchangeCharacters(why));
      case executor.ExecStarted(:final result):
        final stderr = replaceNonInterchangeCharacters(result.stderr);
        return _outcomeOf(
          result,
          timeout,
          killed: (why) => RoutedKilled(why, stderr: stderr),
          exited: () =>
              RoutedExited(result.exitCode, result.stdout, stderr: stderr),
        );
    }
  }

  /// A piece of what the program printed, kept as text JSON can hold.
  static Printed _printed(Channel channel, String text) =>
      Printed(channel, replaceNonInterchangeCharacters(text));

  /// The outcome of a run that started, given its [timeout].
  ///
  /// A program that ended by itself [exited]; one stopped at a limit, or by
  /// a signal, was [killed], and the outcome keeps what it printed. One the
  /// runner interrupted, or whose end nobody saw, is [StoppedPartway] with
  /// what was done unknown, as the driver records a runner that died.
  ///
  /// A SIGTERM while the runner is stopping is an interruption too: systemd
  /// may send it to the unit's every process at once, so the program can die
  /// of the stop before [close] kills it. Any other signal is the program's
  /// own end, such as a crash.
  Outcome<O> _outcomeOf<O extends Object>(
    executor.ExecResult<Object> result,
    Duration timeout, {
    required O Function(String why) killed,
    required O Function() exited,
  }) => switch (result.whyKilled) {
    executor.KilledForSilence(:final quiet) => Ran(
      killed('printed nothing for ${quiet.inSeconds}s'),
    ),
    executor.KilledForTimeout() => Ran(
      killed('timed out after ${timeout.inSeconds}s'),
    ),
    executor.KilledForOutput(:final channel, :final limit) => Ran(
      killed('printed more than $limit bytes on ${_channel(channel).name}'),
    ),
    // Only close() asks for a kill.
    executor.KilledOnRequest() => _interrupted,
    null => switch (result.termination) {
      executor.Signalled(:final signal)
          when _closing && signal == ProcessSignal.sigterm.signalNumber =>
        _interrupted,
      executor.Signalled(:final signal) => Ran(
        killed('ended by signal $signal'),
      ),
      executor.TerminationUnknown() => const StoppedPartway(
        why: 'its command parent was lost, so how it ended is not known',
        done: null,
      ),
      executor.Exited() || null => Ran(exited()),
    },
  };

  static const _interrupted = StoppedPartway<Never>(
    why: 'killed as the program runner stopped',
    done: null,
  );

  static Channel _channel(executor.OutputChannel channel) => switch (channel) {
    executor.OutputChannel.stdout => Channel.stdout,
    executor.OutputChannel.stderr => Channel.stderr,
  };
}
