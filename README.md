# is_program_driver

intersyntactic's program driver: it runs the programs the flight director
has allowed, such as `git` or `dart`, and records how each ended.

It is two programs, shipped in one release:

- **The program driver**, `bin/driver.dart`, takes the starts allowed to it
  from the logbook, hands each to the runner, and records its outcome. It
  runs as a user of its own, `<agency>-program-driver-suit-N`, and never runs
  a program itself. Its settings are in the comment at the top of that file.
- **The program runner**, `bin/service.dart`, starts the programs and reports
  what each prints while it runs, then how it ended. It runs as a suit
  (`<agency>-suit-N`): an OS user and its home folder. In the code it is the
  class `ProgramDriver`.

The deck chief assigns each of a trajectory's programs its own OS user: the
agent loop runs as `loop-N`, and the programs started for the trajectory run
as its suit, so they can do what that user can and no more. A suit serves one
trajectory at a time, and its home is wiped between assignments. The network
mode is fixed when the suit is assigned: a contained trajectory's runner
starts from `<agency>-program-contained@.service`, which cuts the network
off, and an open trajectory's from `<agency>-program-open@.service`. Infra
keeps the pool of suits. Each runner is a wall of its own: it answers only
its suit's program driver, whose user it reads from the socket as the kernel
reports it, never from the request.

## The wire

One connection per request, one JSON value per line. The format is this
package's own, and so are both of its ends: the program driver calls and the
runner answers. The caller sends one request and closes its side:

- `{"kind": "run", "programToRun": {"file": …, "args": …}, "route": …,
  "timeLimit": …, "fetchedFile": …}`, with the program's absolute path, its
  `Args`, and where its stdout goes. The last two are there only when the run
  has a time limit of its own or reads a fetched file. When stdout goes to
  the outcome, the runner answers a `{"kind": "reported", "progress":
  {"kind": "printed", "channel": …, "text": …}}` for each piece the program
  prints, as it prints it, then one `{"kind": "finished", "outcome": …}`, and
  closes. When stdout goes to a built file or a text window, it answers only
  one `{"kind": "finishedRouted", "outcome": …}`;
- `{"kind": "list"}`: the runner answers one line, `{"folder": …,
  "programs": […]}`, with its programs folder and the sorted names of the
  programs in it, and closes.

`lib/src/runner_wire.dart` has the whole format. A request with a field it
doesn't have, or a name written twice, is not a request, and is answered with
a `finished` whose outcome is `NothingRan("not a start: …")`. A peer that is
not the caller is hung up on unanswered, and the runner says why on stderr
(`refused a peer: …`).

## The programs it runs

The runner runs only the programs in the box's programs folder, never one found on
the PATH. Each entry is named after its program and is that program or a
symlink to it: `ln -s /usr/bin/git programs/git`, or a binary put there
whole. The folder is read once, as the runner starts, so the list it
answers `list` with is the list it keeps to for its whole life.

It will not start if its own user could change what runs: if that user
owns, or anyone besides the owner may write, the folder, an entry's
program, or any folder above either. A suit's home is the suit's, so no
entry may lead there.

The helpers it runs for itself, `stat` to read who owns each of those
paths, `id` to look up the caller and `chmod` for its socket, are found
only in `/usr/bin` or `/bin`, never on the PATH; without one it exits 78.

A program may print at most `PROGRAM_DRIVER_MAX_OUTPUT_BYTES` on stdout, and
as much on stderr. The first time it prints past that, its group is killed
and it ends `Killed("printed more than N bytes on stdout")`, keeping what it
printed up to N bytes, cut where a character ends; nothing past that is
reported or recorded. It is `Killed`, not `NothingRan`, because the program
ran and may already have done something.

The list says what the flight director may allow; it confines nothing. The suit
is the wall: a listed `sh`, `dart` or `git` can do anything the suit can.

## Files in and out

An allow can route a run through files, so a program like `docx_to_text`
or `markdown_to_docx` handles a Word document without ever learning a path
or a hash. Bytes go in on stdin and come out on stdout; the program driver,
whose user never runs agent code, holds the folders:

- **In:** a fetched file is read from `/run/is-<agency>-fetched/<suit>/<sha256>`,
  where the web driver left it. It must be a plain file of at most 16 MiB
  whose bytes hash to its name, or the program never starts.
- **Out to a file:** on exit 0, stdout is saved as
  `/run/is-<agency>-built/<suit>/<sha256>`, mode 0440, for the web driver to
  send, and the outcome names its hash, size and content type.
- **Out to a window:** on exit 0, stdout must be one text window line, which
  becomes the outcome.

Every other ending keeps nothing a routed program printed: a refusal line
on stderr becomes `ProgramRefused`, and the raw stderr goes to the
driver's journal, never to the logbook. Root on a one-user box has no such
folders, so these runs end `NothingRan` there.

## Install

With the Dart SDK:

```sh
dart pub global activate is_program_driver
```

That puts a `program_driver` command on your PATH (in `~/.pub-cache/bin`).
It is the runner, and reads its settings from the environment, below.

## Running it

systemd starts the runner once per suit, from `<agency>-program-contained@.service`
and `<agency>-program-open@.service` (infra's, instanced by the suit's
number), which set:

- `PROGRAM_DRIVER_SOCKET`: where it listens, inside its `RuntimeDirectory`;
  it makes the socket `0660`, so the suit's group, which the
  program driver's user is in, can reach it;
- `PROGRAM_DRIVER_CALLER`: the one user, by name or id, whose starts it
  carries out: `<agency>-program-driver-suit-%i`;
- `PROGRAM_DRIVER_ROOT`: the suit's home, `/home/<agency>-suit-%i`; every
  run's folder must resolve inside it;
- `PROGRAM_DRIVER_PROGRAMS`: the box's programs folder, which the box's
  install fills. It is required: without it, or with a folder it will not
  start with, it exits 78;
- `PROGRAM_DRIVER_TIMEOUT`, optional: how many seconds a program may run
  before its group is killed, 600 unless set. A run's own time limit can only
  shorten it;
- `PROGRAM_DRIVER_MAX_OUTPUT_BYTES`, optional: the most a program may print
  on each of stdout and stderr, 8 MiB unless set;
- `PROGRAM_DRIVER_ALLOW_OWN_PROGRAMS`, optional: `1` lets the programs
  folder, its programs and the folders above them be owned by the runner's
  own user. It is for a box where one person runs everything as one user,
  root included: as root the runner owns `/`, so without it the runner
  never starts. A folder its group or everyone may write is still refused.
  Unset or `0` refuses it, which is right wherever each suit is a user of
  its own.
