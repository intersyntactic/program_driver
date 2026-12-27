# Changelog

## 0.12.0

For r5.

- On is_flight_director_entries ^0.6.0 (its run allow is unchanged),
  is_program_request_vocabulary ^0.9.0, is_web_request_vocabulary
  ^0.15.0, is_driver_vocabulary ^0.1.0 (where the take loop's driver types
  now live), is_driver_unit_take_loop ^0.11.0, is_outcome_vocabulary ^0.6.0,
  is_logbook_vocabulary ^0.12.0, is_logbook_client ^0.17.0,
  is_unix_socket_user_check ^0.6.0 and is_driver_version_check ^0.11.0
  (and is_logbook_service ^0.18.0, which was is_logbook, for tests). The
  driver's journal now has a line when its logbook subscription ends, and
  `caught up after <hex>` once it has read its backlog again.
- **Breaking, outcomes:** a program killed because the runner stopped, or
  whose command parent was lost so nobody saw how it ended, is now
  `StoppedPartway` with what was done unknown, not `Ran(Killed)`. The
  driver already recorded a runner that died that way. A program that dies
  of a signal while the runner is stopping counts too, since systemd can
  signal both at once. What the program had printed is no longer in the
  outcome, and on a routed run its stderr is not journaled. The reason
  reads `killed as the program runner stopped`, where it said `program
  driver`.
- Unchanged: a program killed at a limit (its time, silence or output), or
  ended by a signal at any other time, is `Ran(Killed)` and keeps what it
  printed.

## 0.11.0

For r4.1: Word documents as files.

- **Breaking:** on is_program_request_vocabulary ^0.8.1, is_executor
  ^0.7.0, is_flight_director_entries ^0.5.0, is_driver_unit_take_loop
  ^0.9.1 and is_web_request_vocabulary ^0.14.0 (is_flight_rules ^0.33.1 for
  tests). It reads allows as is_flight_director_entries 0.5.0 writes them,
  with a stdout route and a time limit, so it deploys with a flight director
  on 0.5.0.
- Each run is routed by its allow. Stdin is none, text, or a fetched file;
  stdout goes to the outcome, to a built file of a stated content type, or
  to a text window.
- **A fetched file** is read by the driver alone, from
  `/run/is-<agency>-fetched/<suit>/<sha256>`, never by the suit. It must be a
  plain file (not a link), at most the web driver's largest save (16 MiB),
  and all its bytes must hash to its name; otherwise the run ends
  `NothingRan` and the program never starts. It is read once, at most one
  byte past the cap. The bytes reach the program on stdin.
- **A built file:** on exit 0 within the route's cap, stdout is saved as
  `/run/is-<agency>-built/<suit>/<sha256>`, mode 0440, through a temporary
  file that is flushed and renamed, and the outcome is `BuiltFileSaved`
  with its hash, size and content type. Past the cap, nothing is saved.
  The cap is not the program's output limit: stderr keeps the runner's,
  and stdout may go past the runner's up to 16 MiB, the most the web
  driver sends.
- **A text window:** on exit 0, stdout must be exactly one window line of
  at most the route's characters; the outcome is `TextWindowRead`.
- A routed run's other endings withhold what it printed: a non-zero exit
  whose stderr is one refusal line is `ProgramRefused`, and anything else
  keeps its exit or kill with no output. The raw stderr goes to the
  driver's journal, never to the logbook. A routed run reports nothing
  live.
- On a one-user box, root has no fetched or built folders, so such runs end
  `NothingRan`.
- A runner that refuses a routed request before starting it (unreadable,
  or too large) is recorded as `NothingRan`, not stopped partway.
- The allow's time limit applies, held to the runner's own timeout.
- **Breaking, runner wire:** a request carries fetched bytes, its route and
  its time limit, and a routed run's answer is its raw ending. The driver
  and runner in one install are the same version, as before.


## 0.10.0

For r4.

- **Breaking:** on is_trajectory_os_user_vocabulary ^0.4.0, where every
  user name starts with the agency, is_driver_unit_take_loop ^0.9.0 and
  is_flight_director_entries ^0.4.0, where a sign-in is an account
  (is_logbook ^0.17.2, is_action_vocabulary ^0.4.0, is_agent_loop_entries
  ^0.4.0 and is_flight_rules ^0.32.0 for tests). It reads
  `flight-director-decision-on-action` entries as 0.4.0 writes them, so it
  deploys with a flight director on 0.4.0.
- **Breaking:** the driver takes who it is from its own user, as the kernel
  names it: `<agency>-program-driver-suit-N`, or
  `<agency>-program-driver-root` on a one-user box. Any other user exits 78
  before it reaches the runner. It then requires the runner to run as that
  suit and to be the main process of `<agency>-program-contained@N` or
  `<agency>-program-open@N` (`@root` on a one-user box), built from the
  agency and the suit's number. Before, it took its suit from the runner's
  user and checked its own against it; root carries no agency, so a
  one-user box can't work that way round.
- A runner that runs as any user other than the driver's suit exits 78 at
  start, as a unit pointed at another suit's runner did before: a restart
  won't change it. Not listening yet, or not the unit's main process, still
  exits 75.
- **Breaking, settings:** `DRIVER_NAME` is gone. The driver's own user gives
  its name; a leftover value is ignored.

## 0.9.0

For r4.

- **Breaking:** on checked_json ^0.7.6, is_driver_unit_take_loop ^0.8.0,
  is_logbook_client ^0.16.0, is_logbook_vocabulary ^0.11.0 (replacing
  is_logbook_format), is_node_vocabulary ^0.1.0 (replacing is_shapes),
  is_outcome_vocabulary ^0.5.0, is_program_request_vocabulary ^0.7.1,
  is_trajectory_os_user_vocabulary ^0.3.0 (replacing is_pool_user_vocabulary),
  is_driver_version_check ^0.10.0, is_unix_socket_user_check ^0.5.0 and
  is_executor ^0.6.4.
- **Breaking:** the driver reads the flight director's decisions through
  is_flight_director_entries ^0.2.0, in place of is_airlock_api. It takes
  `flight-director-decision-on-action` entries (an `AllowedRun`), not
  `airlock-decision-on-action`, so it deploys with a flight director that
  writes them.
- **Breaking:** a run starts the file the allow names, its programs folder
  and the program's name, as the flight director built it. The runner
  starts it only if it is one of the programs it read, in the folder it
  read them from, and the runner's socket carries that file, not a name.
- **Breaking:** the serving entry names the programs folder, with its
  symlinks followed as the runner read it, so every allow names files of
  the release the runner started on, not whatever `current` points at
  later.
- **Breaking:** the driver takes every allow to its suit's driver,
  whichever trajectory it was decided on, and no longer reads
  `TRAJECTORY_WEARING_SUIT`. The logbook (is_logbook 0.17.1 and later)
  refuses a take once the allow's trajectory has closed, and a suit is
  assigned to another trajectory only after that.
- A program may print text JSON can't hold: a lone surrogate, or a
  noncharacter such as U+FDD0. The runner keeps it, with U+FFFD in place
  of each such character, in every piece of output it reports, in the
  outcome's stdout and stderr, and in why a program never started.
- The runner stays up whatever a reply holds. If a reply still can't be
  written, a piece of output is dropped (the outcome carries all of it) or
  the outcome becomes `StoppedPartway`, and no exception leaves a
  connection's handler, including one from a run's output or result,
  which reached it wrapped in an `Error`. One used to end the runner and
  every program it was running.
- **Wire:** the runner's socket writes JSON keys in sorted order, as
  checked_json 0.7 writes them. Both ends are this package's.
- `ExecResult` is `RunResult`, as is_program_request_vocabulary 0.6.0
  names it.

## 0.8.0

Released only after the cutover: the cutover itself ships 0.7.2, on the
checked_json ^0.5 generation.

- **Breaking:** on checked_json ^0.6.0, is_airlock_api ^0.39.0,
  is_driver_unit_take_loop ^0.3.3, is_driver_version_check ^0.5.0,
  is_executor ^0.6.3, is_logbook_client ^0.12.0, is_outcome_vocabulary
  ^0.3.0, is_program_request_vocabulary ^0.4.0 and is_logbook_format
  ^0.5.2, and now is_shapes ^0.8.0 directly, since is_airlock_api
  re-exports nothing. `bin/stopped.dart`, the stop hook 0.7.2 added, is
  take loop 0.3.3's.
- **Breaking, wire:** the runner's socket writes a `StoppedPartway` whose
  finished steps aren't known with no `done` key, where it wrote
  `"done": null`. Its reader refuses a `done` written as null. Both ends
  are this package's, so the driver and the runner change together. The
  airlock stopped calling this socket at the cutover.
- Each line on the runner's socket is decoded once, as a `JsonValue`,
  which also refuses a key named twice. A refusal names the field's whole
  path, never the value refused; an unreadable runner line no longer goes
  into the outcome's `why`.
- The runner answers a request still arriving as it stops with
  `NothingRan("the program runner is stopping")`, so no program starts
  after its stop has killed the ones running.
- Outcomes in the logbook are is_outcome_vocabulary 0.3.0's too. This
  driver writes outcomes and the airlock reads them, so this release
  deploys before an airlock on the 0.3 reader.

## 0.7.2

- `bin/stopped.dart`, the driver unit's stop hook, is is_driver_unit_take_loop's
  `driver_process_stopped.dart`. Infra's unit runs it as `ExecStopPost=`,
  as the driver's user: it writes `driver-process-stopped` for
  `DRIVER_NAME`, the run in `INVOCATION_ID` and systemd's `SERVICE_RESULT`
  to `LOGBOOK_WRITE_SOCKET`. Exits 0 once recorded, 1 when not, 78 when a
  setting is missing or malformed.
- On is_driver_unit_take_loop ^0.2.3 and is_driver_version_check ^0.5.0,
  which 0.2.2 and later of the take loop need. The take loop no longer
  writes an exception's text into a "driver threw" outcome.
- On is_executor ^0.6.2. The runner builds under Dart 3.14.0 on arm64,
  where 0.6.0 crashed its AOT compiler. On a volume that folds case, a
  folder is no longer refused as moved for being spelled the way it is on
  disk: the command parent finds it by walking its path with no symlinks
  and comparing device and inode, not the name `getcwd` gives.

## 0.7.1

- The lock holds is_model_vocabulary 0.6.0 and is_web_address_vocabulary
  0.2.0, the cutover's versions, where 0.7.0's held 0.6.1 and 0.2.1. Both
  come in through other packages and this one reads neither. No range in
  the pubspec changed.

## 0.7.0

- `bin/driver.dart`, the program driver: a unit of the driver
  `program-driver-suit-N` that takes the starts the airlock allows that
  driver from the logbook, has the suit's runner carry each out, and
  records its outcome after its take. It is not in `executables:` and no
  unit starts it until the cutover. It needs `DRIVER_NAME`,
  `INVOCATION_ID`, `PROGRAM_RUNNER_SOCKET`, `LOGBOOK_READ_SOCKET` and
  `LOGBOOK_WRITE_SOCKET`.
- Its suit is measured, never configured: it confirms the listener on
  `PROGRAM_RUNNER_SOCKET` is the main process of `program-contained@suit-N`
  or `program-open@suit-N` (`SO_PEERPIDFD`, then `MainPID`, then the pidfd
  still alive), and reads the suit from the user the kernel names.
  `DRIVER_NAME` and its own user are only checked against that suit's
  driver; either naming another exits 78. Every later connection must be
  the same suit's runner, checked the same way.
- Its serving entry is `driver-process-serving` with the programs the
  runner says it has installed. A take is `TakeBody(own uid, nonce)`, and
  an outcome is the body the airlock writes for the proposal it answers.
- Exits 75 when the runner can't be reached, confirmed, or asked for its
  programs within 30 seconds at start, or when the take loop stops on an
  error. Exits 78 on a machine that can never confirm a runner (no peer
  pidfd, no `systemctl`), and when the logbook refuses its serving entry
  or its subscription.
- `MainPID` is read with one `systemctl show` per unit: asked about
  several, systemd separates them with an empty line.
- A take or outcome refused `taking-driver-process-alive` is sent again
  after a wait (is_driver_unit_take_loop `^0.2.1`). A refusal the logbook
  gives as final, such as `take-user-not-sender`, is read as one and not
  retried (is_logbook_format `^0.5.2`).
- Requires is_airlock_api `^0.34.0`, is_logbook_format `^0.5.2`,
  is_driver_unit_take_loop `^0.2.1`, is_driver_version_check `^0.4.0` and
  is_pool_user_vocabulary `^0.2.0`.

## 0.6.0

- The socket's format is this package's own, since is_program_request_vocabulary
  0.2 and is_outcome_vocabulary 0.2 dropped it. It writes the same bytes as
  0.1 did, so the airlock, still on 0.1, reads it unchanged; a test holds
  it to lines printed by 0.1's own encoders.
- A request is read strictly: a field it doesn't have, a name written twice
  in one object, or an `inFolder` not in normal form is answered
  `NothingRan("not a start: …")` and starts nothing.
- Requires is_executor `^0.6.0`, is_program_request_vocabulary `^0.3.0`,
  is_outcome_vocabulary `^0.2.0` and checked_json `^0.5.0`. The executor no
  longer searches PATH or the folder a command runs in, and tells a program
  its file as its name. This driver always started each program by its
  entry's path in the programs folder, so what runs, and the name it sees
  (`…/programs/git`, so busybox still picks `git`), are unchanged.

## 0.5.3

- Requires is_executor `^0.4.0`: every program starts under its command
  parent, so if the driver dies, the program and what it started die too.
  On a platform without a command parent build (anything but Linux and
  macOS on x64 or arm64), or where the temp folder is mounted noexec,
  every start ends `NothingRan` with the reason.
- A program ended by a signal the driver did not send ends
  `Killed('ended by signal N')`, not `Exited` with a negative code. One
  whose command parent was lost ends `Killed`, saying how it ended is not
  known.

## 0.5.2

- `PROGRAM_DRIVER_ALLOW_OWN_PROGRAMS=1` lets the programs folder be owned
  by the driver's own user, so the driver can run as root on a box one
  person uses alone. `InstalledPrograms.read` takes it as `driverOwned`
  (`DriverOwnedPrograms`), refused unless given.

## 0.5.1

- Published on pub.dev. `dart pub global activate is_program_driver`
  installs a `program_driver` command that runs the service.

## 0.5.0

- BREAKING for Dart callers: depends on is_program_request_vocabulary
  `^0.1.0` and is_outcome_vocabulary `^0.1.0` in place of is_effects, so
  `ProgramName` and the other types it takes and returns come from those
  packages. A report is a `Printed` and a message is
  `ProgramMessage<Printed, ExecResult>`.
- The wire is unchanged: every key and `kind` is the same, so a 0.5.0
  driver can run beside an airlock still on is_effects.

## 0.4.1

- Requires is_effects `^0.17.0`. Its wire is the same as 0.15's, so a
  0.4.0 and a 0.4.1 driver answer byte for byte alike, and either can run
  beside an airlock on 0.15 or 0.17.

## 0.4.0

- BREAKING: a program that never started (a request too large, not a
  start, a program not installed, or one the executor could not start)
  ends `NothingRan(why)`, not `Refused(why)`. On the wire the outcome's
  kind is `"nothingRan"`; each `why` is unchanged. A reader on is_effects
  0.14 cannot decode it, so the airlock must run is_effects 0.15 first.
- Requires is_effects `^0.15.0`.

## 0.3.1

- `close()` and the output limit kill a run through is_executor's
  `Running.kill()`: the group and the process itself, then the group again
  until it is empty. 0.3.0 sent one signal to the group, and only once the
  program had reported its pid, so a program started just before `close()`
  ran on; `close()` now also waits until every run is gone.
- A run killed by `close()` ends `Killed("killed as the program driver
  stopped")`.
- The output limit is is_executor's (`maxOutputBytes` on `start`, each
  channel on its own): the driver no longer counts or cuts what a program
  prints itself. What it keeps, reports and answers is unchanged.
- Requires is_executor `^0.3.0`.

## 0.3.0

- BREAKING: `ProgramDriverSocket`, `OutcomeUnknown` and
  `InstalledProgramsUnknown` are gone; the airlock writes its own caller.
  The request is is_effects' `ProgramRequest` (`RunProgramRequest`,
  `ListInstalledProgramsRequest`, `encodeProgramRequest`,
  `decodeProgramRequest`). The wire is unchanged.
- Finds `stat`, `chmod` and `id` in `/usr/bin` or `/bin` only, never on the
  PATH, so a `stat` placed earlier on the PATH can no longer vouch for a
  programs folder; without one of them the service exits 78.
- Says on stderr why it turned a peer away (`refused a peer: …`).
- Requires is_effects `^0.14.4` and is_unix_socket_user_check `^0.2.1`.

## 0.2.2

- The service exits 78, not 255, when the programs folder cannot be listed
  or a path's owner cannot be read: `InstalledPrograms.read` throws
  `UnsafeProgramsFolder` for both, so a restart policy that skips 78 leaves
  them stopped.
- Requires is_effects `^0.14.3`.

## 0.2.1

- Kills a program's group by sending the signal itself
  (`Process.killPid` on the negated pid) instead of running the `kill`
  program, which a box without procps does not have. On such a box 0.2.0
  could not kill a program past its output limit, and `close()` threw.
- Requires is_effects `^0.14.2`.

## 0.2.0

- BREAKING: runs only the programs in the box's programs folder
  (`PROGRAM_DRIVER_PROGRAMS`, read once into `InstalledPrograms`), never one
  found on the PATH; any other name is `Refused`. It will not start with a
  folder its own user could change.
- BREAKING: requests are tagged. `{"kind": "run", "programToRun": …}` runs
  a program; `{"kind": "list"}` answers the installed programs' names.
- `ProgramDriverSocket` implements is_effects' `ListsInstalledPrograms`:
  `installedPrograms()` is the programs the driver runs.
- Requires is_effects `^0.13.0`.
- A program that prints more than `maxOutputBytes` on stdout or stderr
  (`PROGRAM_DRIVER_MAX_OUTPUT_BYTES`, 8 MiB unless set) is killed with its
  group and ends `Killed`, keeping that much, cut where a character ends.

## 0.1.0

- `ProgramDriver`: a service on a Unix socket, answering only its caller's
  user, that starts programs under one root and streams a run's
  `ProgramMessage`s. Closing it kills every program still running.
- `ProgramDriverSocket`: the airlock's side of that socket, its
  `RunsPrograms`.
- `ProgramDriver.start` takes its caller as a `UserId` from
  is_unix_socket_user_check, and a connection whose user the kernel can't
  name is turned away. The service exits 78 when `PROGRAM_DRIVER_CALLER`
  resolves to a uid that names no one user (65534, 4294967294, 4294967295).
- Requires is_effects `^0.12.0`, the version the airlock depends on.
