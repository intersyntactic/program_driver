# One unit per program start: systemd as the runner

A design to replace the program runner, the long-lived service that runs
an agent's programs as its suit, with a systemd socket that starts a fresh
unit for every program. The program driver stays as it is: it takes
allowed starts from the logbook and writes their outcomes.

Status: proposed, folded after two cross-family strikes (`TEMPER.md`,
rounds 1 and 2: RECAST from all four families each time). A spike and six
tests on a VM (Ubuntu 24.04, systemd 255, `ptrace_scope` 1) showed each
claim marked **seen** below. Nothing else here has run yet. Brought up
after round 2 to r4's agency names, the driver's identity from its own user
(is_program_driver 0.10.0), runs routed through files (0.11.0) and the rule
for a program the runner interrupted (0.12.0, on `build/r5`). Three choices
that turned up are Nick's and are marked so under "Open".

## What's wrong with the runner

The driver and the runner are two users because the user the logbook
trusts must never run the agent's code (`program-driver-and-runner.md`,
"Why two"). That reason stands, and this design keeps two users.

Names below follow r4: `<agency>` is the stack's agency (`hart` in the
examples) and `N` the suit's number. The suit is the user
`<agency>-suit-N`, its program driver the user
`<agency>-program-driver-suit-N` in unit `<agency>-program-driver@N`. On a
one-user box the suit is `root` and the instance is `@root`; see "A
one-user box".

What goes wrong is where the runner's socket lives. The runner is
`<agency>-program-contained@N` or `<agency>-program-open@N`, running as
`<agency>-suit-N`. Its socket is in `/run/is-<agency>-program/<agency>-suit-N/`, a
folder the suit owns. The agent's code runs as the suit too, so it can
delete the socket and listen
in its place. Everything this package does to defend against that exists
only because of that folder:

- `lib/src/runner_check.dart` and `RunnerConfirmed`: the listener's pidfd
  compared with the runner unit's `MainPID`;
- `Pidfd` and `systemctl` reads, and the exits for a kernel or a machine
  that can't make them;
- the version-slice match the doc planned and never built;
- the driver's 30 s wait for the runner, its exit 75, and the start race
  infra saw on syd, where the driver starts before the runner listens;
- the driver's membership of group `<agency>-suit-N`, which it needs only
  to reach the socket;
- `PROGRAM_RUNNER_SOCKET`, a path infra writes into the driver's unit by
  hand. It repeats what the driver's own user already says.

A second problem is separate from the socket: a program's leftover
processes can outlive its run. The runner lives as long as the assignment,
and so can anything a program leaves behind. Infra saw
`program-open@suit-N` still running after its trajectory ended (18-24
Nov, before r4's names).

## The shape

Systemd holds the socket and runs each program in its own unit.

For each suit, and each network mode, infra installs a socket and a
run template. The contained pair for agency `hart`'s suit 1:

```ini
# hart-program-contained-1.socket
[Unit]
BindsTo=hart-program-driver@1.service hart-file-driver@1.service
[Socket]
ListenStream=/run/program-start/hart-suit-1.sock
Accept=yes
MaxConnections=<well above the driver's cap, see "How many runs at once">
TriggerLimitIntervalSec=0
SocketUser=root
SocketGroup=hart-program-driver-suit-1
SocketMode=0660
DirectoryMode=0755
ExecStartPre=<the one-way-at-a-time guard, see "Assigning a suit">

# hart-program-contained-1@.service
[Unit]
Requires=hart-program-contained-1.socket
StopPropagatedFrom=hart-program-contained-1.socket
After=hart-program-contained-1.socket
BindsTo=hart-program-driver@1.service
After=hart-program-driver@1.service
[Service]
User=hart-suit-1
Group=hart-suit-1
Slice=hart-program-runs-1.slice
StandardInput=socket
StandardOutput=journal
StandardError=journal
ExecStart=<this release's directory>/bin/program_start
Environment=PROGRAM_START_PROGRAMS=<this release's directory>/programs
Restart=no
KillMode=control-group
TimeoutStopSec=15
CollectMode=inactive-or-failed
UMask=0007
BindPaths=/home/hart-suit-1
NoExecPaths=/home/hart-suit-1
ProtectHome=tmpfs
ProtectSystem=strict
PrivateNetwork=true
RestrictAddressFamilies=AF_UNIX
# ...and the rest of today's <agency>-program-contained@.service sandbox.
# The open file has today's <agency>-program-open@.service network lines
# instead, with its resolv.conf bind naming this release's directory, not
# `current`.
```

The socket's path, its group and the run's user are all built from the
same agency and number, so infra's template fills in two values, not
five.

The run file has no `SupplementaryGroups=`, so a run gets only the groups
`/etc/group` gives the suit. Infra's deploy checks that the suit is in
neither `senders` nor `readers`, and a test run checks `id -G` names
neither, so a run can't reach the logbook.

`Accept=yes` means systemd accepts each connection itself and starts a new
instance of the run template for it, with the connection as the
instance's stdin. One connection is one program start.

`TriggerLimitIntervalSec=0` turns off systemd's limit on how fast a socket
may start units. On an `Accept=yes` socket every connection counts against
it. Past the limit the socket fails, and a failed socket accepts nothing
more, so an agent running many short programs (a loop of `git status`)
would end its own suit's programs. The limit exists to stop a stranger
flooding a machine through socket activation. The only client here is the
driver, whose cap is the limit that matters.

**Seen:** the default on 255 is 200 in 2 s
(`TriggerLimitIntervalUSec=2s`, `TriggerLimitBurst=200`). The VM's systemd
started only about 80 units a second even with 32 clients at once, so the
default wasn't reached there; a faster box may reach it. With the burst
set to 20, the socket failed after 20 connections
(`trigger-limit-hit`). With `TriggerLimitIntervalSec=0` and the same burst
of 20, 1000 connections from 32 clients all ran.

`program_start` is the runner's code cut down to one request. It reads the
request, runs the program through the executor, writes `Starting`, then
`Reported` lines, then `Finished`, and exits. A run whose stdout goes to a
file or a text window gets no `Reported` lines and ends with
`FinishedRouted`, as today (see "Files in and out"). It takes the suit's home from
its own uid, so the suit is named once, in `User=`.

**Seen** (the VM ran before r4, so its users are `suit-1` and
`program-driver-suit-1`, with no agency):

- The program ran as `suit-1`, with only `lo`, in its own unit
  (`program-start-suit-1@0-3325-1000.service`). The instance name holds the
  connection number, the caller's pid and the caller's uid.
- A program that started `sleep 1000` in the background left nothing
  behind: when the run's main process ended, systemd stopped the unit and
  killed its cgroup.
- `suit-1` could not delete the socket (`Permission denied`): it is
  root's, in a folder only root can write.
- `suit-2` could not connect (`Permission denied`): the socket's file mode
  lets only group `program-driver-suit-1` in.
- Stopping the socket stopped a run in progress only with the
  `Requires=` and `StopPropagatedFrom=` lines. Without them, the run and
  its `sleep` went on after the socket was gone.

**Load-bearing:** `/run/program-start/` is root's with mode `0755`, inside
a root-owned `/run`. A folder any suit can write puts the takeover back.

## Only `program_start` writes on the connection

The wire carries the outcome the logbook will record, so two things must
never write on it: the agent's program, and anything in `program_start`
other than its protocol code.

**The agent's program.** The connection is `program_start`'s fd 0, and
stdio is never close-on-exec. So the program's stdin, stdout and stderr
are pipes `program_start` owns, and every other fd is closed before the
program starts (`close_range`). A test runs a program that lists
`/proc/self/fd` and fails if any socket is there.

**`program_start`'s own stray output, and its own stdin.** The connection
is only its stdin: `StandardOutput=journal`, so a `print`, a panic or a
library that writes to stdout goes to the journal, not the wire. Before
anything else, `program_start` copies fd 0 to a private close-on-exec fd
(`fcntl(0, F_DUPFD_CLOEXEC, 3)`), points fd 0 at `/dev/null`, and reads
and writes the protocol only on the private fd, through `dart:ffi`. Dart's
`stdin` owns fd 0 and closes it when its subscription ends, so fd 0 can't
carry the protocol.

**Seen:** writing on fd 0 after reading the request with `stdin` failed
with `EBADF`. With the private fd, a compiled Dart `program_start` read
the request, wrote `Starting`, a `Reported` line and a 100,000-character
`Finished` line, and its `print` landed in the journal. A child it
started found no socket in `/proc/self/fd`.

FFI reads block, so watching the connection for the driver hanging up
while the program runs takes its own isolate.

**A sibling run of the same suit.** Two runs of one suit share a uid, and
run A's program is not a descendant of run B's `program_start`. With the
same uid, run A could take B's connection with `pidfd_getfd`, or write into
B's memory with `process_vm_writev`, and forge B's outcome. Today only
`kernel.yama.ptrace_scope` ≥ 1, unchecked on syd, stops that.
So `program_start`'s first act is `prctl(PR_SET_DUMPABLE, 0)`. The kernel
then refuses every same-uid reach into it (`ptrace`, `pidfd_getfd`,
`process_vm_readv` and `process_vm_writev`, and its `/proc/<pid>/fd`) to
anything without `CAP_SYS_PTRACE`, whatever `ptrace_scope` says. Being
non-dumpable resets at `exec`, so the agent's program is an ordinary
process.

**Seen:** with two runs of `suit-1` at once, one's program tried
`pidfd_getfd`, `PTRACE_ATTACH` and listing `/proc/<pid>/fd` on the other's
main process. At `ptrace_scope` 0 and dumpable, all three worked: it took
the other run's connection. Non-dumpable, all three were refused, at
`ptrace_scope` 0 and at 1.

Round 2 proposed a `SystemCallFilter=` against those four syscalls in the
run file. That would also take `ptrace` from the agent's programs, so no
`strace` or `gdb` in a suit, to protect one process. Making that one
process non-dumpable protects exactly it.

Signals between runs of one suit stay possible; see "Named tradeoffs".

## A run lives only as long as its driver and its assignment

A run ends in three ways besides finishing, and each is an edge in the
unit files, not a check:

- **The driver hangs up.** The driver writes the request as one line and
  keeps its side of the connection open until `Finished`. (Today's caller
  closes its side after the request; that changes.) After the request,
  `program_start` treats end of file on its stdin as the driver gone, and
  stops the program.
- **The driver stops, restarts or dies.** `BindsTo=` the driver unit stops
  every run of that suit, whatever the connection is doing. `BindsTo=`
  would also start the driver if a run started without one. Only the
  driver connects, so that can't happen, and `After=` keeps a run from
  starting before its driver is up.
- **The assignment ends.** `StopPropagatedFrom=` the socket stops every run
  when the socket stops, in the same job. `After=` the socket orders that
  job so the socket is inactive only once its runs have stopped.

`RuntimeMaxSec=` is not needed for any of these. A run's time limit is
`program_start`'s, through the executor, as it is the runner's today: the
allow's own limit when it has one, and never past the box's
(`PROGRAM_DRIVER_TIMEOUT`, 600 s unless set). The box's limits on time and on
output move into the run file as `program_start`'s settings.

The second edge changes something. Today a stop reaches the driver first,
and it waits for its running programs, up to its `TimeoutStopSec=60`,
before the runner stops. Here a run is ordered after its driver, so the
stop reaches the run first and a program that needed two more seconds is
cut off. Open question 5.

## What a stop or a kill records

0.12.0's rule: a program killed because its runner stopped is
`StoppedPartway` with what was done unknown, and one killed at a limit, or
by any other signal, is `Ran(Killed)` and keeps what it printed. The runner
needs care to tell these apart, because systemd signals the runner and the
program together and the program can die first. The same race is here, with
`program_start` in the runner's place.

- **A stop of the assignment or the driver.** Stopping runs in the reverse
  of starting, and a run is ordered `After=` both its driver and its socket.
  So the driver is still up when the run stops. It sees the connection end
  after `Starting` with no `Finished`, and records `StoppedPartway` itself.
  `program_start` has nothing to say about a stop, as long as it never
  reports the program's death by it. That depends on `KillMode=`:
  - `control-group`, as written above, signals the program and
    `program_start` together. The program can die first and be reported as
    `Ran(Killed("ended by signal 15"))`. `program_start` would need the
    runner's rule: once it is stopping, a program that died of SIGTERM was
    interrupted. That still misses a program that dies before
    `program_start` handles its own signal.
  - `mixed` sends SIGTERM to `program_start` alone, which handles no signal
    and dies. systemd then sends SIGKILL to what is left. The program can't
    die of the stop while `program_start` is there to report it, so the race
    is gone and a reported signal is always the program's own. The cost is
    that the program never gets a SIGTERM to clean up on. Today it gets one,
    but the runner kills it as soon as it handles its own.

  Open question 4.
- **The driver dies without a stop.** Nobody is left to record the end. If
  the driver starts again on the same trajectory, it finds its take with no
  outcome and records `StoppedPartway`, as today. Otherwise the take stays
  without one, and once the trajectory has closed `outcomeOfTake`
  (is_outcome_vocabulary 0.6.0) reads it as `StoppedPartway`.
- **Out of memory.** Today the runner and its programs share one
  `MemoryMax=1G`. A program that uses it up can take the runner with it, and
  since nothing restarts the runner, every later program in that suit fails.
  Here the limit is in the run file, so the kill ends one run and the next
  connection starts a fresh unit. The outcome is less clear. If the kernel
  kills only the program, `program_start` sees signal 9 and reports
  `Ran(Killed)`, but systemd's default `OOMPolicy=stop` is stopping the unit
  meanwhile, and if that wins the driver records `StoppedPartway`.
  `OOMPolicy=continue` leaves `program_start` to report it. Open question 6.

None of this section has been seen on a machine.

## Files in and out

Since 0.11.0 an allow can feed a program a fetched file and keep its stdout
as a built file or a text window. The driver holds both folders,
`/run/is-<agency>-fetched/<suit>` and `/run/is-<agency>-built/<suit>`, and
that stays: the program and `program_start` never learn a path.

- **In:** the driver reads the fetched file, checks its hash, and sends its
  bytes with the request. So the request, one line, can be about 22 MiB: a
  16 MiB file as base64, with 1 MiB for the rest. `program_start` refuses a
  longer line.
- **Out:** `program_start` answers with the raw ending, and the driver
  alone turns it into a built file, a window or a refusal by the route.
- **The run file** keeps today's `InaccessiblePaths=` on both folders.
- **The folders' unit**, `<agency>-suit-files@N`, is today required by the
  runner's units and stops with them (`PartOf=`). It moves to the sockets:
  each socket has `Requires=` and `After=` it, and it stops with
  `<agency>-program-contained-N.socket` and `<agency>-program-open-N.socket`.
  A socket that fails doesn't pass a stop through `PartOf=` (seen on the VM
  with the drivers), so the bond there has to be `BindsTo=` or the folders
  outlive the assignment until the next start empties them. `BindsTo=` both
  sockets can't hold, since only one runs, so the unit has to be written per
  mode, or the leftover accepted.

## Why the files are written per suit

Infra's units today are templates: one `<agency>-program-contained@.service`
serves every suit through `%i`, the suit's number. That can't carry over.
With `Accept=yes`, the per-connection unit's instance name is the
connection's (`0-1668-1000`), not the suit's. **Seen:** a templated
`prog-contained@suit-1.socket` started `prog-contained@0-1668-1000.service`,
whose `User=%i` named no user and failed with exit 217.

So infra's deploy writes a socket and a run template for each suit and
each network mode, from one template of its own. It already fills in
per-box values (the open units' own public address walls), and the suits
are a fixed list on each box.

## Assigning a suit

The socket is the assignment. It holds its drivers, and they hold it.

- **Assigning the suit** starts `<agency>-program-contained-N.socket` or
  `<agency>-program-open-N.socket`. Its `BindsTo=` starts the program driver
  and the file driver. Its `ExecStartPre=` guard refuses loudly while any
  of these is active, activating or deactivating: the other mode's socket,
  `<agency>-suit-wipe@N`, or any unit in `<agency>-program-runs-N.slice`. The last
  one catches a run of the old assignment that is still stopping, such as one
  stuck in uninterruptible sleep past its stop timeout.
- **Unassigning it** is one stop of the socket. `StopPropagatedFrom=` ends
  its runs in the same job, and the drivers' `BindsTo=` the socket stops
  them. No second step can fail to arrive.
- **A socket that fails** (a trigger limit, a lost listening fd) stops both
  drivers, through their `BindsTo=` the socket, and the drivers' stop ends
  every run. `PartOf=` and `StopPropagatedFrom=` follow only a stop job,
  not a failure.
- **A driver that exits** takes the socket down with it, through
  `BindsTo=`, so an assignment whose driver died (exit 78, or a crash) shows as
  stopped rather than as a socket nobody takes from. The drivers are
  `Restart=no`: the one thing restarted is the assignment, by starting the
  socket again. A driver that also restarted itself would fight the
  socket's bond to it.
- **Wiping** keeps its loud refusal. `<agency>-suit-wipe@N` refuses while
  either socket is active, activating or deactivating. Then, as root
  (`ExecStartPre=+/usr/bin/systemctl stop <agency>-program-runs-N.slice`), it
  stops the run slice, and refuses if any unit is still in it. A run that
  survives a stop holds the home, and a wipe under it would delete files a
  process still uses. `CollectMode=inactive-or-failed` keeps a failed run
  from staying in the slice and blocking the next wipe.

The socket and wipe guards can't both pass. Each unit is activating before
its own `ExecStartPre=` runs, and each guard counts the other as busy
while it's activating. If the socket's guard runs first and sees the wipe
inactive, the wipe isn't activating yet. Its guard runs later and sees the
socket activating or active, so it refuses. The same holds the other way
round. If both checks run after both units are activating, both refuse:
loud, and nothing overlaps.

**Seen:** a socket and a wipe started together 100 times, each guarding
against the other with `systemctl is-active`: the wipe alone ran 92 times,
the socket alone 2, both refused 6, both ran 0. The six double refusals
are the interleaving the argument predicts, so the race really happened.

Round 2 proposed `Conflicts=` from the wipe to both sockets instead. That
would make a wipe quietly unassign an assigned suit, which is the quiet stop
today's unit comment rejects for the two modes. A wipe during an assignment is
a caller's mistake, and a loud refusal says so.

The deck chief starts and stops the sockets as it does today's units,
under the same polkit rule, moved to the socket names.

The program driver's and the file driver's `PartOf=` on today's runner
units becomes `BindsTo=` and `After=` the two sockets; a unit bound to a
socket that isn't running stays down. The driver unit keeps these
lines, listed here so generating the files can't drop them:

- `SupplementaryGroups=is-<agency>-senders is-<agency>-readers`: the driver
  leaves group
  `<agency>-suit-N`, and these two are how it reaches the logbook;
- `ExecStopPost=` writing the `stopped` entry, with its `DRIVER_NAME`, and
  `TimeoutStopSec=60` for its retries;
- `Requires=` and `After=` `<agency>-suit-files@N`, with its
  `ReadOnlyPaths=` and `ReadWritePaths=` on the two folders;
- `StartLimitIntervalSec=` and `StartLimitBurst=` as today;
- `UMask=0077` and `LimitCORE=0`.

`RestartPreventExitStatus=78` goes: under `Restart=no` there is no restart
to prevent.

**Seen:**

- A driver that exited 78 three seconds into a run stopped its socket,
  and the run in flight died with it, leaving no process.
- A socket that failed on its trigger limit, with the driver only
  `PartOf=` it, left the driver and the run in flight still going, with
  nothing listening. With the driver `BindsTo=` the socket, the driver
  stopped and the run died.

## What the driver changes

Since 0.10.0 the driver already takes its identity from its own user: it
parses the user the kernel reports for it as a `ProgramDriverUser`, which
gives its agency and its suit, and any other user exits 78. Only the stop
hook, `bin/stopped`, still reads `DRIVER_NAME`. This design keeps that and
builds on it.

- **It builds the socket's path from its own user**:
  `/run/program-start/<agency>-suit-N.sock`, or
  `/run/program-start/<agency>-root.sock` on a one-user box.
  `PROGRAM_RUNNER_SOCKET` goes, so no unit file can point a driver at
  another suit's socket. A wrong path could only come from a wrong user,
  and the user is the one thing the driver doesn't read from
  configuration.
- It checks nothing about the listener: only root can have put that
  socket there. `runner_check.dart`, `RunnerConfirmed`, the `Pidfd` use,
  the `systemctl` read and the `SO_PEERCRED` check that the listener is
  its suit all go. If a driver ever did connect to another suit's socket,
  the socket's group (that suit's driver user) refuses it.
- It reads the installed programs itself, with `InstalledPrograms.read`,
  which already checks that the driver's user owns none of them and that
  only their owner may write them.
  It reads them from the release directory the run files name, so the
  programs it announces are the ones a run can start. That folder must be
  root's and readable by the driver (mode `0755`), since the driver leaves
  group `<agency>-suit-N`. Infra's deploy checks both. The installed-programs
  request on the wire goes.
- It has nothing to wait for at start, because the driver starts with the
  socket. Exit 75 for "runner not ready" goes.

## What the outcome means

The driver can't see whether its request reached `program_start`. A
successful `write` means the bytes reached the kernel's buffer. And a
connection can be accepted by systemd and then closed without being
handed to anyone. So `program_start` says when the point of no return
comes: it writes `Starting` after it has read and checked the request,
just before it starts the program. Nothing runs before `Starting`.

- **No `Starting`, then the connection ends:** `NothingRan`. This covers a
  connection systemd closed without handing it over, and a request
  `program_start` read but couldn't start.
- **`Starting`, then the connection ends before `Finished`:**
  `StoppedPartway`, since the program may have run.
- **A failed connect, while the driver is running:** a wait, not an
  outcome. `ECONNREFUSED` can't tell a suit that is off from one at its
  cap, or from one whose slot is still held by a stopping run. The driver
  tries again. When the driver itself is stopping, every start it hasn't
  had `Starting` for is `NothingRan`.

`program_start` may also answer `Finished` with `NothingRan` itself, as
the runner does today for a request it refuses.

The wire is this package's own format, so `Starting` is a new line kind in
it, with nothing kept for the old form.

## How many runs at once

The take loop runs every take it is given at once, with no cap of its
own. So the driver holds at most a cap of connections at once, and a
start past it waits its turn. What the number should be is infra's call.
Each run is a Dart process, so it is a smaller number than systemd's
default 64.

The socket's `MaxConnections=` is set well above the driver's cap, so the
socket is never the limit. Past `MaxConnections=`, systemd accepts the
connection and closes it straight away. With `Starting` that's an honest
`NothingRan`, but it would still burn a start that only had to wait. With
the socket's limit out of reach, the two numbers never have to agree.

## A deploy during an assignment

The run files name the release directory, not
`/opt/is-<agency>-suits/current`, in three places: `ExecStart=`,
`PROGRAM_START_PROGRAMS`, and the open file's `resolv.conf` bind. So the
driver's announced programs and every run's binary come from one release.

A deploy during an assignment stops the socket first. That one job closes
admission, ends the runs and stops both drivers. Then it rewrites the
files, reloads systemd and starts the socket again. A reload before the
stop would let the next run use the new files while the old driver still
announced the old programs. If the start fails, the suit's socket is left stopped,
loudly.

**Seen:** with a run in flight on release r1, a stop, rewrite, reload and
start of the socket ended that run's connection after `Starting` (so
`StoppedPartway`), and the next run and the restarted driver were r2.

## What the executor no longer does here

systemd now ends every process of a run when the run ends. The executor's
orphan sweep (its command parent as a subreaper) and its kill of the
process group on timeout overlap with that. They can stay as they are,
since the executor serves other callers, but this design doesn't rely on
them. What it does rely on: output caps, `NothingRan` versus
`StoppedPartway`, and the program's stdio being pipes.

## What this moves in trust

This is for numbered suits; for `root`, see "A one-user box".

- **Now possible:** systemd accepts the connection and starts the run, so
  the unit files' user and sandbox settings are what keep a program in its
  suit, where today the runner process's own settings are. The settings
  are the same ones, moved into the run template, and listed above.
- **No longer possible:** a program taking over the socket; a descendant
  that stays in the run's cgroup outliving its run, its driver or its
  assignment; a run of an assignment that has ended; a sibling run reaching into
  `program_start` through `ptrace`, `pidfd_getfd` or `process_vm_*`;
  `program_start`'s stray output reaching the wire.
- **Unchanged:** the connected fd is kept from the program by pipes and
  `close_range`, as today.

The flight director's trust is unchanged: it never connects to this socket.

## A one-user box

On a box one person owns and trusts the agent with, r4's suit is `root`
itself (`OneUser.root`): the socket is `<agency>-program-contained-root.socket`
and so on, and the driver is `<agency>-program-driver-root`. The shape
carries over: one socket and run template for `root`, the same edges,
the driver reading its suit from its user.

The defences don't. A run there runs as root, so:

- it can delete or replace `/run/program-start/<agency>-root.sock`;
- being non-dumpable doesn't stop a sibling run, since root has
  `CAP_SYS_PTRACE`;
- it can write to the logbook's sockets, whatever its groups.

The owner has chosen to trust the agent with the whole machine, so this
is the box's premise, not a hole. But on a one-user box this design buys
the unit edges (no leftover processes, no run outliving its driver or
assignment) and nothing in trust. Every "no longer possible" in "What
this moves in trust" is for numbered suits only.

Today's units have no `root` case to carry over. In infra's r4 units
(https://github.com/intersyntactic/infra/pull/103) only the agent loop
has `@root`. `<agency>-program-contained@root` would run as
`<agency>-suit-root`, a user that doesn't exist. Generating the files per
suit, as this design does, removes that trap: the generator writes
`User=root` for `OneUser.root`, and never builds the name from a string.

## Named tradeoffs

- **Runs of one suit share a uid.** One run can signal another run's
  processes, and end it as `StoppedPartway`. That's the same today, and
  it belongs to the suit design, not this one. A signal can end a run,
  but it can't forge its outcome.
- **A go is used only by the trajectory it was decided for.** An allow
  decided during a contained assignment could otherwise run under a later
  open one, with more network than when it was decided. The logbook refuses
  that: it accepts a suit driver's take only while the allow's trajectory is
  open and its suit is that driver's, and no later trajectory has the suit.
  The driver doesn't check it. A trajectory never changes its network mode (Nick, 17
  Dec), so one trajectory is one network mode. The cost is that a go left
  untaken when its trajectory ends never runs.
- **The drivers don't restart themselves.** A driver crash ends the
  assignment, and the deck chief has to start the suit's socket again, which
  it doesn't do by itself today. Today's
  `Restart=on-failure` hid a crash from the assignment. Here the crash shows.

## Open

1. **syd's systemd version.** This design needs `Accept=yes`,
   `StopPropagatedFrom=`, `CollectMode=inactive-or-failed` and
   `TriggerLimitIntervalSec=`. The spike ran 255; check syd's, and its
   trigger-limit defaults, before building.
2. **Where `program_start` lives**, in this package or the executor's.
3. **The cap's number** ("How many runs at once").

Nick's to decide:

4. **How a stop ends a program** ("What a stop or a kill records").
   Recommended: `KillMode=mixed`, which removes the race instead of
   narrowing it.
5. **Whether a stop waits for running programs.** Today it waits up to 60 s.
   As designed, it doesn't. Keeping the wait means the driver finishes its
   runs before its unit counts as stopping, which the edges above don't
   allow, so it would need another shape. Recommended: don't wait. The
   assignment is over, and the logbook says the program was cut off.
6. **Memory: per run or per suit.** 1 GiB in the run file lets each run use
   that much, so a suit at its cap of N runs can use N GiB of the 10 GiB all
   the suits share. A limit on `<agency>-program-runs-N.slice` as well keeps
   a suit where it is today. Recommended: both, with `OOMPolicy=continue`.

## Who does what

- **Infra (infra-57):** generate the socket and run files per suit and
  mode from one template, naming the release directory in all three
  places, with `User=root` for a one-user box; retire
  `<agency>-program-contained@`/`<agency>-program-open@` as services; drop
  `PROGRAM_RUNNER_SOCKET` and the suit's group from the driver unit; move
  the socket and wipe guards and add the slice to both; make the drivers
  `Restart=no`, bound to the socket and it to them; move the polkit rule
  to the socket names; change the drivers' groups; deploy by
  stopping, rewriting, reloading and starting the socket; check at deploy
  that `programs` is root's and `0755` and that no suit is in `senders` or
  `readers`; move `<agency>-suit-files@N` to the sockets; set the memory
  limits.
- **program_driver:** `bin/program_start.dart`, non-dumpable, with the
  connection on a private fd and `Starting` before the program; the driver's
  connect, its connection cap, its retry on a failed connect, its programs read, and the socket's path
  built from its `ProgramDriverUser`; the request as one line with the connection held open;
  the routed ending and the fetched bytes on the new connection; deleting
  the runner service, its check and its socket code.
- **deck_chief:** start and stop the sockets in place of the runner units,
  and decide what to do when an assignment's socket stops by itself.
- **One paired release**, with nothing kept for the old units.

## Tests on the VM

All six ran on `polkit-spike` (17 Dec), with shell and Python stand-ins
for the driver and `program_start`, and a compiled Dart stand-in for
test 6. Each result is under **Seen** in its section.

1. A burst of connections against the trigger limit.
2. A deploy with a run in flight.
3. A driver that exits 78 with its socket up, and a socket that fails
   under its driver.
4. Two concurrent runs, one reaching into the other's `program_start`.
5. A socket and a wipe started together, 100 times.
6. A Dart `program_start` keeping the protocol off stdio.

Not run yet, for the parts added after round 2:

7. A socket stopped with a program running: the run stops before the driver,
   the driver records `StoppedPartway`, and a program that dies fast on
   SIGTERM is never recorded as `Ran(Killed)`. Under both `KillMode=`s.
8. A program that runs out of memory: what is recorded, and that the next
   run works. Under both `OOMPolicy=`s.
9. A 16 MiB fetched file through the connection, and a built file back.
