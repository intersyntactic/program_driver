# One unit per program start: systemd as the runner

A design to replace the program runner, the long-lived service that runs
an agent's programs as its suit, with a systemd socket that starts a fresh
unit for every program. The program driver stays as it is: it takes
allowed starts from the logbook and writes their outcomes.

Status: proposed, folded after one cross-family strike (`TEMPER.md`,
round 1: RECAST from all four families). A spike on a VM (Ubuntu 24.04,
systemd 255) showed each claim marked **seen** below. Nothing else here
has run yet.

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
Wants=program-driver@suit-1.service file-driver@suit-1.service
[Socket]
ListenStream=/run/program-start/suit-1.sock
Accept=yes
MaxConnections=<the cap, see "How many runs at once">
SocketUser=root
SocketGroup=program-driver-suit-1
SocketMode=0660
DirectoryMode=0755
ExecStartPre=<the one-way-at-a-time guard, see "Wearing a suit">

# program-contained-suit-1@.service
[Unit]
Requires=program-contained-suit-1.socket
StopPropagatedFrom=program-contained-suit-1.socket
BindsTo=program-driver@suit-1.service
After=program-driver@suit-1.service
[Service]
User=suit-1
Group=suit-1
Slice=program-runs-suit-1.slice
StandardInput=socket
StandardOutput=socket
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
# file has today's program-open@.service network lines instead.
```

The run file has no `SupplementaryGroups=`: a run is never in `senders` or
`readers`, so it can't reach the logbook.

`Accept=yes` means systemd accepts each connection itself and starts a new
instance of the run template for it, with the connection as the
instance's stdin and stdout. One connection is one program start.

`program_start` is the runner's code cut down to one request. It reads the
request, runs the program through the executor, writes `Reported` lines and
then `Finished`, and exits. It takes the suit's home from its own uid, so
the suit is named once, in `User=`.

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

## The program never holds the connection

The connection is `program_start`'s fd 0 and fd 1, and stdio is never
close-on-exec. `program_start` and the agent's program run in the same
unit, as the same user. If the connection reached the program, the program
could write `Finished` with any outcome straight onto the driver's wire.
That's the forgery the two users exist to stop.

So the program's stdin, stdout and stderr are pipes `program_start` owns,
and every other fd is closed before the program starts (`close_range`). A
test runs a program that lists `/proc/self/fd` and fails if any socket is
there.

What stays is the same as today. A process of the same user could take an
fd from another with `pidfd_getfd`, and `kernel.yama.ptrace_scope` ≥ 1
refuses that from anything but an ancestor. The program is a descendant of
`program_start`, never its ancestor.

## A run lives only as long as its driver and its wearing

A run ends in three ways besides finishing, and each is an edge in the
unit files, not a check:

- **The driver hangs up.** The driver writes the request as one line and
  keeps its side of the connection open until `Finished`. (Today's caller
  closes its side after the request; that changes.) After the request,
  `program_start` treats end of file on its stdin as the driver gone, and
  stops the program.
- **The driver stops, restarts or dies.** `BindsTo=` the driver unit stops
  every run of that suit, whatever the connection is doing.
- **The wearing ends.** `StopPropagatedFrom=` the socket stops every run
  when the socket stops, in the same job.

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

- **Putting the suit on** starts `program-contained-suit-N.socket` or
  `program-open-suit-N.socket`. Its `Wants=` starts the program driver and
  the file driver. Its `ExecStartPre=` guard refuses loudly while the other
  mode's socket or `suit-wipe@suit-N` is active, activating or
  deactivating. It does not use `Conflicts=`, for the reason today's unit
  gives: a quiet stop of the other mode.
- **Taking it off** is one stop of the socket. `StopPropagatedFrom=` ends
  its runs in the same job, and the drivers' `PartOf=` stops them. No
  second step can fail to arrive.
- **Wiping** requires both sockets inactive, then stops
  `program-runs-suit-N.slice` itself as its first step, which ends a run
  left over from a failed stop. `CollectMode=inactive-or-failed` keeps a
  failed run from staying in the slice and blocking the next wipe.

`trajectory_runner` starts and stops the sockets as it does today's units,
under the same polkit rule, moved to the socket names.

The program driver's and the file driver's `PartOf=` and `After=` move from
today's runner units to the two sockets.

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
  group `suit-N`. The installed-programs request on the wire goes.
- It has nothing to wait for at start, because the socket exists before
  the driver does. Exit 75 for "runner not ready" goes.

## What the outcome means

The rule is today's: an outcome is `NothingRan` only when no byte of the
request reached the run.

- The connection is refused because the socket isn't listening (the suit
  is off): `NothingRan`.
- The connection or the write fails before the whole request is written:
  `NothingRan`.
- The connection closes after the request and before `Finished`:
  `StoppedPartway`, since the program may have run.

## How many runs at once

The take loop runs every take it is given at once, with no cap of its own.
A refused connection past the socket's `MaxConnections=` would otherwise
become `NothingRan`, a finished take, for a start that was allowed and only
had to wait.

So the driver holds as many connections at once as the socket accepts,
and no more: one number, written by infra into both the socket file and
the driver unit's environment. A start past it waits its turn. What the
number should be is infra's call. Each run is a Dart process, so 64,
systemd's default, is a lot of them.

## A release during a wearing

The run files name the release directory, not
`/opt/intersyntactic-suits/current`, so the driver's announced programs and
every run's binary come from one release. A deploy rewrites the files,
reloads systemd and restarts the driver. That ends the driver's runs
(`BindsTo=`) before the restarted driver connects, so a wire never spans
two releases.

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
  wearing; and a run of a wearing that has ended.
- **Unchanged:** the connected fd is kept from the program by `close_range`
  and `ptrace_scope`, as today.

The airlock's trust is unchanged: it never connects to this socket.

## Named tradeoffs

- **Runs of one suit share a uid.** One run can signal another run's
  processes, and end it as `StoppedPartway`. That's the same today, and
  it belongs to the suit design, not this one.
- **One socket path for both modes.** The driver doesn't choose the mode,
  and only one mode's socket can be live. A late allow from a previous
  wearing is the take loop's and the logbook's question, as today.

## Open

1. **syd's systemd version.** This design needs `Accept=yes`,
   `StopPropagatedFrom=` and `CollectMode=inactive-or-failed`. The spike
   ran 255; check syd's before building.
2. **Where `program_start` lives**, in this package or the executor's.
3. **The cap's number** ("How many runs at once").

## Who does what

- **Infra (infra-57):** generate the socket and run files per suit and
  mode from one template, naming the release directory; retire
  `program-contained@`/`program-open@` as services; move the wear and wipe
  guards; move the polkit rule to the socket names; change the drivers'
  `PartOf=`, `After=` and groups; restart the driver on deploy.
- **program_driver:** `bin/program_start.dart`; the driver's connect, its
  connection cap and its programs read; the request as one line with the
  connection held open; deleting the runner service, its check and its
  socket code. The planned rename of the runner to `program_runner` is then
  unnecessary: there is no runner to name.
- **One paired release**, with nothing kept for the old units.
