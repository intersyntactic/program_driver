# The program driver as two processes: the driver and the runner

Part of "the airlock dispatches through the logbook", step C. The design is
`DESIGN.md` in the tool session's `design/airlock-dispatches-through-the-logbook/`
folder. It is cited below by section (§2, §4, §7) and by its 5 Dec
build-time folds. Nick chose this split, option (a), on 5 Dec 2026.

## Why two

Once the airlock dispatches through the logbook, a driver is a driver unit.
It takes an allowed action from the logbook, acts on it, and writes the
outcome. The logbook trusts a driver unit by its user and its unit. A
program the driver starts runs as the driver's user, in the driver's unit.
So if one process both took work and started programs, the agent's `sh`
would pass every check the logbook makes. It could write the outcome of a
take before the driver did, and it could read the driver units' chains, which
include starts from the suit's earlier assignments.

Under (a), the user the logbook trusts never runs the agent's code:

| | driver | runner |
|---|---|---|
| user | `<agency>-program-driver-suit-N` | `<agency>-suit-N` |
| unit | `<agency>-program-driver@N` (the `driver:` line maps the user to it) | `<agency>-program-contained@N` or `<agency>-program-open@N` |
| talks to | the logbook, and the runner's socket | nothing; it is called |
| runs agent code | never | always: that is its job |

The **runner** is today's service, unchanged. It listens on
`/run/is-<agency>-program/<agency>-suit-N/driver.sock`, accepts one user, runs the program it is
given from the programs folder, and streams `Reported` then `Finished`. Only
its caller changes: `PROGRAM_DRIVER_CALLER` goes from `airlock` to
`<agency>-program-driver-suit-N`.

The **driver** is new in this shape: a second executable in this package, built on
is_allowed_action_taker. Its `perform` is what the airlock's
`ProgramDriverSocket.runProgram` does today, moved here. The driver and the
runner ship from one release, so the wire between them never has to span two
versions.

## The runner's socket: a trust edge in both directions

### Who may call the runner

The runner checks the caller's user, as today: `SocketUserCheck.only`
reads the peer's uid from the kernel and accepts only
`<agency>-program-driver-suit-N`. A user check is enough here, and no unit check is
needed. The only process that runs as `<agency>-program-driver-suit-N` is the
driver, which never runs agent code, and no `<agency>-suit-N` process can take on
another uid. A unit check between two processes of the same user rests on
`kernel.yama.ptrace_scope`. A check between two different users rests on
nothing beyond the kernel's ordinary rule that one user cannot act as
another.

The driver's user joins group `<agency>-suit-N` so it can reach the socket
(`RuntimeDirectoryMode=0750`, socket `0660`), as the airlock's user does
today. That membership runs in one direction only: it lets the driver reach
`<agency>-suit-N`'s files, but gives `<agency>-suit-N` nothing over the driver.

### Is that really the runner on the other end?

This is the edge the split adds.

The socket's folder, `RuntimeDirectory=is-<agency>-program/<agency>-suit-%i`, is owned by `<agency>-suit-N`.
The agent's code runs as `<agency>-suit-N`, so it can delete `driver.sock` and listen
at that path itself. A program that did this would receive the next approved
start, with its arguments and stdin, and could answer with any outcome it
liked. Checking the user doesn't catch it, because the impostor is
`<agency>-suit-N` too. Checking the unit or the version slice doesn't catch it either: the
agent's programs are the runner's children, in the runner's own cgroup and
version slice.

What tells them apart is that **the runner is its unit's main process**, and
no agent program ever can be. After connecting, before it sends anything,
the driver:

1. reads the listener's pidfd from the connection (`SO_PEERPIDFD`), and
   the pid it names. For a connecting socket, the kernel reports the
   process that called `listen`. The read is is_driver_version_check's
   `Pidfd`;
2. reads `MainPID` of `<agency>-program-open@N` and
   `<agency>-program-contained@N` (`@root` on a one-user box) with
   `systemctl show`. Exactly one may be active, since a suit has one
   network mode at a time;
3. compares the two pids, and only **then** checks the pidfd is still
   alive. A pid can be reused, but a pidfd can't: if the listener died
   before `MainPID` was read, step 3's liveness check sees it dead;
4. may also require the runner's version slice to match its own, since the
   two always ship together. Not built yet. is_driver_version_check 0.5.0
   reads a version slice under `intersyntactic.slice`, where the runner
   units are, so nothing outside this package now stands in its way.

### Which suit the driver serves

The driver never reads its suit from configuration. Its own user, as the
kernel names it, is a `ProgramDriverUser`: `<agency>-program-driver-suit-N`,
or `<agency>-program-driver-root` on a one-user box. That gives its agency
and its suit, and any other user exits 78. At start it connects to
`PROGRAM_RUNNER_SOCKET`, reads the listener's user from the kernel
(`SO_PEERCRED`), and requires it to be that suit, and the listener to be
the main process of that suit's runner unit, as above. The unit's name is
built from the agency and the suit's number, so one agency's driver can't
name another's runner. Every later connection must pass the same check.

So a unit pointed at another suit's socket refuses to start: the runner
there runs as a suit that isn't its own. Its user isn't in that suit's
group either, so it can't reach that socket at all. After logbook step B part 3, the logbook also refuses
a take whose writer isn't a user of the allow's driver
(`not-a-user-of-the-driver`). The driver's own check stays the first
line of defence.

The runner not yet listening, or not confirmed, at start exits 75, so
systemd's restart policy can try again once the runner is up.

The pid read and the liveness check come from is_driver_version_check,
not a copy here. That is where getting them right was hard: an unreadable
fdinfo must never read as "reaped", and a pid of -1 must never pass.

**Every read the driver can't make is a refusal.** That covers an
unreadable fdinfo, a pid of -1 or 0, `systemctl` failing, a `MainPID` of
0, and both units or neither active. Nothing is sent, so the outcome is
`NothingRan('the program runner could not be confirmed: …')`, which is
true.

`MainPID` is the listener only when the unit runs the runner itself: its
`ExecStart` names the Dart binary, with `Type=simple` or `Type=exec`, and
no shell or launcher in between. On syd both runner units are like this
(infra-a5, 5 Dec): `Type=simple`, with `ExecStart` pointing at the
compiled binary, and no `.socket` unit. The only shell is a root
`ExecStartPre` guard, which exits before the main process starts.
**Infra must keep it that way.** A wrapper added later would make every
start refused. That fails closed, but it looks like a broken driver
rather than a broken unit. So infra's unit test should assert that
`ExecStart` points at the binary.

**What this rests on.** An impostor that wanted to pass the check would
have to accept connections on the runner's own listening socket, which
means getting hold of that socket's file descriptor:
- by inheriting it: the executor's command parent calls `close_range`
  before it starts a program (`native/command_parent.c`), so no program
  gets it;
- by taking it from the runner (`ptrace`, `pidfd_getfd`, `/proc/<pid>/fd`):
  that needs ptrace rights over the runner. With `ptrace_scope` set to 1
  or higher, a process may only trace its own descendants, and the runner
  is the agent's ancestor. On syd `ptrace_scope` is 1 (infra-a5, 5 Dec).

So this one edge does rest on a kernel setting. It can't be avoided: the
runner has to be `<agency>-suit-N` to start programs as `<agency>-suit-N`, without root or
transient units, which Nick turned down as too complex. But only the
**content of a start's own outcome** rests on it. The takes, the other
outcomes and the reads all sit behind a user boundary.

Systemd socket activation was also considered: a root-owned folder, with
the socket's group set to `<agency>-program-driver-suit-N`. It would remove the
rebinding path outright, but `dart:io` can't adopt a listening socket it is
handed: `ResourceHandle` turns into a file, a socket, a datagram socket or
a pipe, never a `ServerSocket`, and has no way to wrap a raw descriptor.
So the runner would need its own FFI accept loop. If `dart:io` ever gains
this, socket activation is the stronger shape. The `MainPID`
check gets the same result with code that already exists.

## What the driver does with one allowed start

The allow's body is the approved form (fold "the decision IS the approved
form"): program name, arguments, folder and stdin. The driver acts on that
alone and never reads the proposal.

| what happens | outcome written |
|---|---|
| runner unreachable, or fails the check above | `NothingRan(why)` |
| request sent, `Finished(o)` arrives | `o` |
| request sent, stream ends without `Finished` | `StoppedPartway`, what was done unknown |
| the runner stops and kills the program, or the program's command parent is lost | `StoppedPartway`, what was done unknown, on every route |
| a `perform` that throws | `StoppedPartway`, what was done unknown (is_driver_unit_take_loop's rule) |

An unknown `done` is written with no `done` key (is_outcome_vocabulary
0.3.0).

**Routed runs** (0.11.0). The allow also names where stdin comes from and
where stdout goes. The driver, not the suit, holds the two folders, so the
program only ever sees bytes:

| route | what the driver does | outcome on exit 0 |
|---|---|---|
| stdin from a fetched file | reads `/run/is-<agency>-fetched/<suit>/<sha256>` (a plain file, at most 16 MiB, every byte hashed against the name), sends the bytes to the runner on the request | (stdin only) |
| stdout to a built file | runner returns the raw ending; driver saves stdout as `/run/is-<agency>-built/<suit>/<sha256>`, 0440, temp file then rename | `BuiltFileSaved(sha256, size, content type)` |
| stdout to a text window | runner returns the raw ending; driver reads one window line within the route's cap | `TextWindowRead` |

A fetched file that fails a check ends `NothingRan` before the runner is
asked. Any other ending of a routed run withholds what it printed: a
refusal line on stderr becomes `ProgramRefused`, anything else keeps its
exit or kill with no output, and the raw stderr goes to the journal. Root
has no folders, so its routed runs end `NothingRan`. The allow's time
limit applies, held to the runner's own timeout.

The program is still checked where it is today. The runner refuses a name
that isn't in its programs folder, and a folder outside `/home/<agency>-suit-N`.

**The standing duty** (§2). A start is never a read. So every take this
user left behind from an earlier life gets a `StoppedPartway` with what
was done unknown, and is never run again, and its program is then sealed (§2's seals).

**Live output.** For a run whose stdout goes to the outcome, the runner
still streams `Reported` pieces to the driver; a routed run streams none.
For now the driver drops them, and the outcome carries the full output up
to the byte limit. Whether pieces reach anyone live is Nick's open call
("live progress" in the build-time folds). If he wants them, they need a
channel, and the logbook is not that channel.

## The installed list

The driver's serving entry (`driver-process-serving`, the take loop's
`ProgramDriverProcessServing`) carries the programs the runner has
installed, which the take loop requires of a program driver. The
driver asks the runner once, as it starts, over the same checked socket,
and a runner that doesn't answer exits it 75. The reader planned is
trajectory_runner's task 74, a check at a trajectory's start against the
installed programs; it can't dial the runner, which answers only the
driver. The list can't go stale: the runner reads its programs folder
once, at its own start, and the folder changes only with a release,
which restarts both processes.

## Lifecycle

The driver should run only while the suit is assigned. Otherwise it could take
an allow when no runner is up and could only answer `NothingRan`. Infra
starts it from both runner units (`Wants=`) and stops it with them
(`PartOf=`), as `file-driver@` is already tied in. Its serving entry is
written as it starts, and its stopped entry from `ExecStopPost`.

## The switch, and what changes before the cutover

Nothing changes in production until the cutover (step D):
- the runner needs no code change for the cutover (0.8.0, after it,
  changes the runner's bytes for an unknown `done`, together with the
  driver);
- the driver ships in this package and is not started by any unit;
- at the cutover, infra adds the driver's unit and user, puts
  `<agency>-program-driver-suit-N` in the `driver:` line and in group `<agency>-suit-N`, and
  sets the runner's `PROGRAM_DRIVER_CALLER` to `<agency>-program-driver-suit-N`.
  That one setting turns the airlock's old path off.

## Names

The new process is **the program driver**. Its user
(`<agency>-program-driver-suit-N`), its unit and its `driver:` line already call it
that, and in the dispatch design a driver is the driver unit: it takes
from the logbook and records the outcome. Today's service becomes **the
program runner**, because running programs as the suit is now all it does.

So the executable `program_driver` changes meaning, and so do the
runner's settings: they become `PROGRAM_RUNNER_*`. To keep any deployed
name from meaning two things at once, all of it lands in the one cutover
deploy. The runner's binary becomes `program_runner` in infra's
`ExecStart` in the same release that first starts the new
`program_driver`. Until then, the driver is `bin/driver.dart`, which isn't
in `pubspec.yaml`'s `executables:`, and no unit starts it.

## Consequences outside this repo

- **Task 27's premise flips.** The runner's socket and its codec outlive
  the cutover. The codec that is_program_request_vocabulary 0.3 dropped
  should therefore live in this package, where both of its ends are.
  That unblocks is_executor ^0.5.0 and the newest vocabularies.
- **The airlock no longer connects to `driver.sock`.** It had the same
  rebinding gap while it called the service directly, and closed it with
  the same `MainPID` check
  (https://github.com/intersyntactic/airlock/pull/96). Since the cutover it
  writes decisions to the logbook and the driver takes them, so the
  driver is the only process that checks who listens on that socket.

## For tool-7a's review

- The `driver:` line maps `<agency>-program-driver-suit-N` to the driver's unit. No
  `driver:` or `reads:` line names `<agency>-suit-N`.
- An outcome on a take is accepted only from the live taker. The runner
  never writes to the logbook.
- Driver-unit reads are checked by unit. Only the driver reads; the runner
  has no logbook connection at all.
- The runner's socket: callers are checked by user (`<agency>-program-driver-suit-N`
  only); the runner itself is checked by `MainPID` through the listener's
  pidfd; the residual is fd theft, closed by `close_range` and
  `ptrace_scope` ≥ 1.

## Open

- Does a program's leftover descendant outlive a run that ends normally?
  No program has run on syd under the driver yet. Before it, a
  `program-open@suit-N` was seen still running after its trajectory
  ended, so assume one may.
- Live output (Nick).

Settled: syd's kernel (6.17) names the listener through `SO_PEERPIDFD`,
since `program-driver@suit-1` logs that it is taking starts only after
confirming its runner by `MainPID`. The pid and liveness reads passed their
third review round in is_driver_version_check. The serving entry carries the
installed programs (`ProgramDriverProcessServing.installedPrograms` in
is_driver_unit_take_loop).
