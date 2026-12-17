# One unit per program start: systemd as the runner

A design to replace the program runner, the long-lived service that runs
an agent's programs as its suit, with a systemd socket that starts a fresh
unit for every program. The program driver stays as it is: it takes
allowed starts from the logbook and writes their outcomes.

Status: proposed, folded after two cross-family strikes (`TEMPER.md`,
rounds 1 and 2: RECAST from all four families each time). A spike on a VM
(Ubuntu 24.04, systemd 255) showed each claim marked **seen** below.
Claims marked **to test** are the VM tests round 3 waits on. Nothing else
here has run yet.

## What's wrong with the runner

The driver and the runner are two users because the user the logbook
trusts must never run the agent's code (`program-driver-and-runner.md`,
"Why two"). That reason stands, and this design keeps two users.

What goes wrong is where the runner's socket lives. The runner is
`program-contained@suit-N` or `program-open@suit-N`, running as `suit-N`.
Its socket is in `/run/program/suit-N/`, a folder `suit-N` owns. The
agent's code runs as `suit-N` too, so it can delete the socket and listen
in its place. Everything this package does to defend against that exists
only because of that folder:

- `lib/src/runner_check.dart` and `RunnerConfirmed`: the listener's pidfd
  compared with the runner unit's `MainPID`;
- `Pidfd` and `systemctl` reads, and the exits for a kernel or a machine
  that can't make them;
- the version-slice match the doc planned and never built;
- the driver's 30 s wait for the runner, its exit 75, and the start race
  infra saw on syd, where the driver starts before the runner listens;
- the driver's membership of group `suit-N`, which it needs only to reach
  the socket.

A second problem is separate from the socket: a program's leftover
processes can outlive its run. The runner lives as long as the wearing,
and so can anything a program leaves behind. Infra saw
`program-open@suit-N` still running after its trajectory ended (18-24
Nov).

## The shape

Systemd holds the socket and runs each program in its own unit.

For each suit, and each way of wearing it, infra installs a socket and a
run template. The contained pair for `suit-1`:

```ini
# program-contained-suit-1.socket
[Unit]
BindsTo=program-driver@suit-1.service file-driver@suit-1.service
[Socket]
ListenStream=/run/program-start/suit-1.sock
Accept=yes
MaxConnections=<well above the driver's cap, see "How many runs at once">
TriggerLimitIntervalSec=0
SocketUser=root
SocketGroup=program-driver-suit-1
SocketMode=0660
DirectoryMode=0755
ExecStartPre=<the one-way-at-a-time guard, see "Wearing a suit">

# program-contained-suit-1@.service
[Unit]
Requires=program-contained-suit-1.socket
StopPropagatedFrom=program-contained-suit-1.socket
After=program-contained-suit-1.socket
BindsTo=program-driver@suit-1.service
After=program-driver@suit-1.service
[Service]
User=suit-1
Group=suit-1
Slice=program-runs-suit-1.slice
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
BindPaths=/home/suit-1
NoExecPaths=/home/suit-1
ProtectHome=tmpfs
ProtectSystem=strict
PrivateNetwork=true
RestrictAddressFamilies=AF_UNIX
# ...and the rest of today's program-contained@.service sandbox. The open
# file has today's program-open@.service network lines instead, with its
# resolv.conf bind naming this release's directory, not `current`.
```

The run file has no `SupplementaryGroups=`, so a run gets only the groups
`/etc/group` gives `suit-N`. Infra's deploy checks that `suit-N` is in
neither `senders` nor `readers`, and a test run checks `id -G` names
neither, so a run can't reach the logbook.

`Accept=yes` means systemd accepts each connection itself and starts a new
instance of the run template for it, with the connection as the
instance's stdin. One connection is one program start.

`TriggerLimitIntervalSec=0` turns off systemd's limit on how fast a socket
may start units. On an `Accept=yes` socket every connection counts against
it (upstream's default is 200 in 2 s; **to test** on 255, and to read on
syd). Past the limit the socket fails, and here the socket's stop is the
whole wearing: every run and both drivers stop with it. So an agent
running many short programs (a loop of `git status`) would end its own
suit. The limit exists to stop a stranger flooding a machine through
socket activation. The only client here is the driver, whose cap is the
limit that matters. **To test:** a burst of short programs past 200 in
2 s, and the socket still listening.

`program_start` is the runner's code cut down to one request. It reads the
request, runs the program through the executor, writes `Starting`, then
`Reported` lines, then `Finished`, and exits. It takes the suit's home from
its own uid, so the suit is named once, in `User=`.

**Seen:**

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

**`program_start`'s own stray output.** The connection is only its stdin:
`StandardOutput=journal`, so a `print`, a panic or a library that writes
to stdout goes to the journal, not the wire. `program_start` writes its
protocol lines to fd 0 itself, since a connected socket is both
directions. (Dart's `stdout` can't be pointed at fd 0, so the write goes
through `dart:ffi`; **to test** in the spike's `program_start`.)

**A sibling run of the same suit.** Two runs of `suit-1` share a uid, and
run A's program is not a descendant of run B's `program_start`. With the
same uid, run A could take B's connection with `pidfd_getfd`, or write into
B's memory with `process_vm_writev`, and forge B's outcome. Today only
`kernel.yama.ptrace_scope` ≥ 1, unchecked on syd, stops that.
So `program_start`'s first act is `prctl(PR_SET_DUMPABLE, 0)`. The kernel
then refuses every same-uid reach into it (`ptrace`, `pidfd_getfd`,
`process_vm_readv` and `process_vm_writev`, and its `/proc/<pid>/fd`) to
anything without `CAP_SYS_PTRACE`, whatever `ptrace_scope` says. Being
non-dumpable resets at `exec`, so the agent's program is an ordinary
process. **To test:** two concurrent runs, where one's program tries
`pidfd_getfd` on the other's `program_start` and gets `EPERM`.

Round 2 proposed a `SystemCallFilter=` against those four syscalls in the
run file. That would also take `ptrace` from the agent's programs, so no
`strace` or `gdb` in a suit, to protect one process. Making that one
process non-dumpable protects exactly it.

Signals between runs of one suit stay possible; see "Named tradeoffs".

## A run lives only as long as its driver and its wearing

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
- **The wearing ends.** `StopPropagatedFrom=` the socket stops every run
  when the socket stops, in the same job. `After=` the socket orders that
  job so the socket is inactive only once its runs have stopped.

`RuntimeMaxSec=` is not needed for any of these. Whether a run should have
a time limit while its driver is still reading is a separate product
question.

## Why the files are written per suit

Infra's units today are templates: one `program-contained@.service` serves
every suit through `%i`. That can't carry over. With `Accept=yes`, the
per-connection unit's instance name is the connection's
(`0-1668-1000`), not the suit's. **Seen:** a templated
`prog-contained@suit-1.socket` started `prog-contained@0-1668-1000.service`,
whose `User=%i` named no user and failed with exit 217.

So infra's deploy writes a socket and a run template for each suit and
each way of wearing it, from one template of its own. It already fills in
per-box values (the open units' own public address walls), and the suits
are a fixed list on each box.

## Wearing a suit

The socket is the wearing. It holds its drivers, and they hold it.

- **Putting the suit on** starts `program-contained-suit-N.socket` or
  `program-open-suit-N.socket`. Its `BindsTo=` starts the program driver
  and the file driver. Its `ExecStartPre=` guard refuses loudly while any
  of these is active, activating or deactivating: the other mode's socket,
  `suit-wipe@suit-N`, or any unit in `program-runs-suit-N.slice`. The last
  one catches a run of the old wearing that is still stopping, such as one
  stuck in uninterruptible sleep past its stop timeout.
- **Taking it off** is one stop of the socket. `StopPropagatedFrom=` ends
  its runs in the same job, and the drivers' `PartOf=` stops them. No
  second step can fail to arrive.
- **A driver that exits** takes the socket down with it, through
  `BindsTo=`, so a wearing whose driver died (exit 78, or a crash) shows as
  off rather than as a socket nobody takes from. The drivers are
  `Restart=no`: the one thing restarted is the wearing, by starting the
  socket again. A driver that also restarted itself would fight the
  socket's bond to it.
- **Wiping** keeps its loud refusal. `suit-wipe@` refuses while either
  socket is active, activating or deactivating. Then, as root
  (`ExecStartPre=+/usr/bin/systemctl stop program-runs-suit-N.slice`), it
  stops the run slice, and refuses if any unit is still in it. A run that
  survives a stop holds the home, and a wipe under it would delete files a
  process still uses. `CollectMode=inactive-or-failed` keeps a failed run
  from staying in the slice and blocking the next wipe.

The wear and wipe guards can't both pass. Each unit is activating before
its own `ExecStartPre=` runs, and each guard counts the other as busy
while it's activating. If the socket's guard runs first and sees the wipe
inactive, the wipe isn't activating yet. Its guard runs later and sees the
socket activating or active, so it refuses. The same holds the other way
round. If both checks run after both units are activating, both refuse:
loud, and nothing overlaps. **To test:** start a socket and a wipe
together many times, and find no run of both.

Round 2 proposed `Conflicts=` from the wipe to both sockets instead. That
would make a wipe quietly take off a worn suit, which is the quiet stop
today's unit comment rejects for the two modes. A wipe during a wearing is
a caller's mistake, and a loud refusal says so.

`trajectory_runner` starts and stops the sockets as it does today's units,
under the same polkit rule, moved to the socket names.

The program driver's and the file driver's `PartOf=` and `After=` move from
today's runner units to the two sockets. The driver unit keeps these
lines, listed here so generating the files can't drop them:

- `SupplementaryGroups=senders readers`: the driver leaves group `suit-N`,
  and these two are how it reaches the logbook;
- `ExecStopPost=` writing the `stopped` entry, with `TimeoutStopSec=60` for
  its retries;
- `StartLimitIntervalSec=` and `StartLimitBurst=` as today;
- `UMask=0077` and `LimitCORE=0`.

`RestartPreventExitStatus=78` goes: under `Restart=no` there is no restart
to prevent.

**To test:** a driver that exits 78 with its socket up, and the socket
stopping with it.

## What the driver changes

- It connects to `/run/program-start/suit-N.sock` for each start, and
  checks nothing about the listener: only root can have put that socket
  there. `runner_check.dart`, `RunnerConfirmed`, the `Pidfd` use and the
  `systemctl` read go.
- **It takes its suit from its own user name** (`program-driver-suit-N`),
  which it already checks against `DRIVER_NAME`. Today it reads the suit
  from the listener's user, which is now root. A unit pointed at another
  suit's socket can't connect: the socket's group is that suit's driver
  user.
- It reads the installed programs itself, with `InstalledPrograms.read`,
  which already checks each file is root's and writable by no one else.
  It reads them from the release directory the run files name, so the
  programs it announces are the ones a run can start. That folder must be
  root's and readable by the driver (mode `0755`), since the driver leaves
  group `suit-N`. Infra's deploy checks both. The installed-programs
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

## A release during a wearing

The run files name the release directory, not
`/opt/intersyntactic-suits/current`, in three places: `ExecStart=`,
`PROGRAM_START_PROGRAMS`, and the open file's `resolv.conf` bind. So the
driver's announced programs and every run's binary come from one release.

A deploy during a wearing stops the socket first. That one job closes
admission, ends the runs and stops both drivers. Then it rewrites the
files, reloads systemd and starts the socket again. A reload before the
stop would let the next run use the new files while the old driver still
announced the old programs. If the start fails, the suit is left off,
loudly. **To test:** a deploy with a take in flight. That take ends
`StoppedPartway`, and the next one runs on the new release.

## What the executor no longer does here

systemd now ends every process of a run when the run ends. The executor's
orphan sweep (its command parent as a subreaper) and its kill of the
process group on timeout overlap with that. They can stay as they are,
since the executor serves other callers, but this design doesn't rely on
them. What it does rely on: output caps, `NothingRan` versus
`StoppedPartway`, and the program's stdio being pipes.

## What this moves in trust

- **Now possible:** systemd accepts the connection and starts the run, so
  the unit files' user and sandbox settings are what keep a program in its
  suit, where today the runner process's own settings are. The settings
  are the same ones, moved into the run template, and listed above.
- **No longer possible:** a program taking over the socket; a descendant
  that stays in the run's cgroup outliving its run, its driver or its
  wearing; a run of a wearing that has ended; a sibling run reaching into
  `program_start` through `ptrace`, `pidfd_getfd` or `process_vm_*`;
  `program_start`'s stray output reaching the wire.
- **Unchanged:** the connected fd is kept from the program by pipes and
  `close_range`, as today.

The airlock's trust is unchanged: it never connects to this socket.

## Named tradeoffs

- **Runs of one suit share a uid.** One run can signal another run's
  processes, and end it as `StoppedPartway`. That's the same today, and
  it belongs to the suit design, not this one. A signal can end a run,
  but it can't forge its outcome.
- **A late allow across a change of wearing.** An allow decided during a
  contained wearing could run under a later open one, with more network
  than when it was decided. Whether a decision is tied to a wearing is
  the flight director's question. It is designing a go ruling for every
  program run now (with the exact program path, arguments and folder), so
  the question goes to airlock-39 before round 3. Until it answers, this
  stays as today's behaviour.
- **The drivers don't restart themselves.** A driver crash ends the
  wearing, and `trajectory_runner` puts the suit on again. Today's
  `Restart=on-failure` hid a crash from the wearing. Here the crash shows.

## Open

1. **syd's systemd version.** This design needs `Accept=yes`,
   `StopPropagatedFrom=`, `CollectMode=inactive-or-failed` and
   `TriggerLimitIntervalSec=`. The spike ran 255; check syd's, and its
   trigger-limit defaults, before building.
2. **Where `program_start` lives**, in this package or the executor's.
3. **The cap's number** ("How many runs at once").

## Who does what

- **Infra (infra-57):** generate the socket and run files per suit and
  mode from one template, naming the release directory in all three
  places; retire `program-contained@`/`program-open@` as services; move
  the wear and wipe guards and add the slice to both; make the drivers
  `Restart=no`, bound to the socket; move the polkit rule to the socket
  names; change the drivers' `PartOf=`, `After=` and groups; deploy by
  stopping, rewriting, reloading and starting the socket; check at deploy
  that `programs` is root's and `0755` and that no suit is in `senders` or
  `readers`.
- **program_driver:** `bin/program_start.dart`, non-dumpable, writing its
  protocol on fd 0 and `Starting` before the program; the driver's
  connect, its connection cap, its retry on a failed connect and its
  programs read; the request as one line with the connection held open;
  deleting the runner service, its check and its socket code. The planned
  rename of the runner to `program_runner` is then unnecessary: there is
  no runner to name.
- **One paired release**, with nothing kept for the old units.

## Tests on the VM before round 3

1. A burst of short programs past 200 in 2 s, with the socket still
   listening.
2. A deploy with a take in flight.
3. A driver that exits 78 with its socket up.
4. Two concurrent runs, where one's program's `pidfd_getfd` on the other's
   `program_start` gets `EPERM`.
5. A socket and a wipe started together, repeatedly, never both running.
6. `program_start` writing protocol on fd 0 through `dart:ffi`, with a
   `print` landing in the journal.
