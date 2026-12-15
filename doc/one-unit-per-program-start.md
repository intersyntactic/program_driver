# One unit per program start: systemd as the runner

A design to replace the program runner, the long-lived service that runs
an agent's programs as its suit, with a systemd socket that starts a fresh
unit for every program. The program driver stays as it is: it takes
allowed starts from the logbook and writes their outcomes.

Status: proposed. A spike on a VM (Ubuntu 24.04, systemd 255) showed each
claim marked **seen** below. Nothing else here has run yet.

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

For each suit, and each way of wearing it, infra installs two files:

```ini
# program-contained-suit-1.socket
[Socket]
ListenStream=/run/program-start/suit-1.sock
Accept=yes
SocketUser=root
SocketGroup=program-driver-suit-1
SocketMode=0660
DirectoryMode=0755

# program-contained-suit-1@.service
[Service]
User=suit-1
Group=suit-1
Slice=program-runs-suit-1.slice
StandardInput=socket
StandardOutput=socket
StandardError=journal
ExecStart=/opt/intersyntactic-suits/current/bin/program_start
PrivateNetwork=true
# ...and the rest of today's program-contained@.service sandbox.
```

`Accept=yes` means systemd accepts each connection itself and starts a new
instance of the service for it, with the connection as the instance's
stdin and stdout. One connection is one program start. The driver connects,
writes the request, and reads `Reported` lines, then `Finished`, as it does
today. `program_start` is the runner's code cut down to one request: read
it, run the program through the executor, write what it prints and how it
ended, and exit.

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

## Why the files are written per suit

Infra's units today are templates: one `program-contained@.service` serves
every suit through `%i`. That can't carry over. With `Accept=yes`, the
per-connection unit's instance name is the connection's
(`0-1668-1000`), not the suit's. **Seen:** a templated
`prog-contained@suit-1.socket` started `prog-contained@0-1668-1000.service`,
whose `User=%i` named no user and failed with exit 217.

So infra's deploy writes one socket and one service file for each suit and
each way of wearing it, from one template of its own. It already fills in
per-box values (the open units' own public address walls), and the suits
are a fixed list on each box.

## Wearing a suit

Today, wearing a suit means starting `program-contained@suit-N` or
`program-open@suit-N`, and ending the wearing means stopping it. Stopping
it kills everything in its cgroup.

In this design:

- **Putting the suit on** starts `program-contained-suit-N.socket` or
  `program-open-suit-N.socket`. The same guard as today's `ExecStartPre`
  (socket units have one too) refuses while the other socket or
  `suit-wipe@suit-N` is active.
- **Taking it off** stops the socket, then stops
  `program-runs-suit-N.slice`. Stopping the socket ends new connections,
  but not runs already started, so the slice stop is what kills those.
- **Wiping** also refuses while the slice has any unit in it.

`trajectory_runner` starts and stops these as it does today's units, under
the same polkit rule, widened to the socket and slice names.

The driver unit's `PartOf=` and `After=` move from the runner units to
the two sockets.

## What the driver changes

- It connects to `/run/program-start/suit-N.sock` for each start, and
  checks nothing about the listener: only root can have put that socket
  there. `runner_check.dart`, `RunnerConfirmed`, the `Pidfd` use and the
  `systemctl` read go.
- **Its suit comes from configuration again, with no check against the
  kernel.** Today it reads the suit from the listener's user. A unit given
  another suit's socket can't reach it, since the socket's group is that
  suit's driver user. So the driver takes its suit from its own user name
  (`program-driver-suit-N`), which it already checks against
  `DRIVER_NAME`.
- It reads the installed programs from the programs folder itself, with
  `InstalledPrograms.read`, which already checks each file is root's and
  not writable by anyone else. The folder is under
  `/opt/intersyntactic-suits/current/programs`, readable by the driver.
  The installed-programs request on the wire goes.
- It leaves group `suit-N`.
- It has nothing to wait for at start, because the socket exists from
  boot, or from the wearing. Exit 75 for "runner not ready" goes.

## What this moves in trust

- **Now possible:** systemd accepts the connection and starts the run, so
  the units' sandbox and user settings are now part of what keeps a
  program in its suit, where today the runner process's own settings are.
  The settings are the same ones, moved into the per-connection service.
- **No longer possible:** a program taking over the socket, and any
  program process outliving its run.

The airlock's trust is unchanged: it never connects to this socket.

## Open

1. **The driver hangs up partway.** If the driver's connection closes
   mid-run, the program should stop. Not tested. Proposed: `program_start`
   watches its stdin for a hangup and stops the program, and
   `RuntimeMaxSec=` on the service bounds a run whose start never notices.
2. **syd's systemd version.** `Accept=yes` has been in systemd since its
   first releases, so this is unlikely to bite, but the spike ran 255.
3. **The executor's wire.** `program_start` speaks today's runner wire on
   stdin and stdout. Whether it lives in this package or the executor's is
   open.
4. **How many runs at once.** The take loop runs every take it is given
   at once, with no cap of its own. `MaxConnections=` on the socket caps a
   suit's runs (systemd's default is 64); past it, systemd refuses the
   connection, which the driver reports as `NothingRan`. What the cap
   should be is infra's call.

## Who does what

- **Infra (infra-57):** generate the socket, service and slice files per
  suit, retire `program-contained@`/`program-open@` as services, move the
  wear and wipe guards, widen the polkit rule, and change the driver unit's
  `PartOf=`, `After=`, socket variable and groups.
- **program_driver:** `bin/program_start.dart`, the driver's connect and
  programs read, and deleting the runner service, its check and its
  socket code. The planned rename of the runner to `program_runner` is
  then unnecessary: there is no runner to name.
- **One paired release**, with nothing kept for the old units.
