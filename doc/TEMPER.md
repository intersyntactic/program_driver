# TEMPER.md — one unit per program start

**Overall verdict:** RECAST (round 1)
**Struck:** dt-1797319465, families seated: Maxwell + Noether, Carnot, Tesla (Wu disabled). The bundle was the design, `program-driver-and-runner.md`, and infra's `program-contained@.service` and `program-driver@.service`.

> ⚠ The cited-but-not-sent check flagged `program-driver-and-runner.md`. It was sent: main's copy went into the bundle from a scratch folder, and it is the same file this branch has. No other cited path was missing.

## Per-family verdicts

| Family | Verdict | One-line |
|---|---|---|
| Maxwell (Claude) | RECAST | The agent's program must never hold the connection, which is now `program_start`'s stdio; three checks have deletable producers. |
| Carnot (GPT) | RECAST | Lifecycle steps aren't serialized; nothing starts the drivers; an ambiguous failure must not become `NothingRan`. |
| Noether (DeepSeek) | RECAST | Nothing starts the drivers; one way at a time can break during take-off; the driver may not be able to read the programs folder. |
| Tesla (Grok) | RECAST | Taking a suit off is two steps and the second can fail to arrive; a full socket burns allowed starts as `NothingRan`. |

No family voted DISSOLVE. All four say the core move holds: a root-owned socket in a root-owned folder deletes the takeover, and the pidfd/`MainPID` check goes with it for a real reason.

## Fatal flaws (deduped, most severe first)

1. **Nothing starts the program driver or the file driver** (Carnot, Noether, Tesla). Today's runner unit `Wants=` both, and the file driver stops with it. FOLD: each socket unit `Wants=` both drivers, and both drivers' `PartOf=` and `After=` move to the sockets.
2. **A run outliving its wearing** (Tesla, Carnot, Noether). Taking off is "stop the socket, then stop the slice", so a stopped socket alone leaves runs going, and a late instance can bring the slice back. FOLD: a stop edge from the socket to its runs (`Requires=` and `StopPropagatedFrom=`, to be tested), so one stop ends both. The other mode's guard treats `activating` and `deactivating` as busy, and `CollectMode=inactive-or-failed` stops a failed run from blocking a wipe.
3. **A run outliving its driver** (all four). FOLD: `program_start` stops the program when its stdin reaches end of file after the request, which means the driver keeps its side open (today's wire has the caller close its side). And `BindsTo=` the driver unit, so a driver that stops or dies takes its runs with it. `RuntimeMaxSec=` is no longer the mechanism.
4. **The agent's program holding the driver's connection** (Maxwell, Tesla). The connection is `program_start`'s fds 0 and 1, which are not close-on-exec. FOLD: an invariant that the program's stdio are pipes and nothing on the connection reaches it (`close_range` before exec), with a test whose program lists `/proc/self/fd`. The residual (`pidfd_getfd`, refused by `ptrace_scope` ≥ 1) is today's, and is stated as such.
5. **A full socket burns allowed starts** (Noether, Tesla, Carnot). Past `MaxConnections=`, a refused connect became `NothingRan`, a finished take. FOLD: the driver bounds its concurrent connects to the socket's cap (one number), and a full suit waits. `NothingRan` is only for nothing written, and a run that ends without `Finished` after the request was written is `StoppedPartway`, as today.
6. **A release during a wearing** (Maxwell, Tesla, Carnot). The driver's announced programs and each run's binary are read through `current` at different times. FOLD: the per-suit files name the release directory, not `current`, and a deploy rewrites them and restarts the driver, which ends its runs (flaw 3), before new connections.
7. **The programs folder must be readable by the driver** (Noether). FOLD: state it (root-owned, `0755`), since the driver leaves group `suit-N`.
8. **Two sources of the suit** (Tesla): `User=` in the file and the suit in configuration. FOLD: `program_start` takes its home from its own uid.
9. **Wipe as a refusal** (Maxwell, Tesla). FOLD: the wipe requires the socket inactive, then stops the run slice itself.
10. **Unit lines easy to drop** (Tesla), and **executor overlap** (Maxwell). FOLD: list the non-sandbox lines the run file keeps (`UMask=0007`, `BindPaths`, `NoExecPaths`, `ProtectHome=tmpfs`, no `senders`/`readers` groups), state that `DirectoryMode=0755` with a root-owned parent is load-bearing, and say which executor mechanisms systemd makes unnecessary.

Named tradeoffs, not folds:
- **Concurrent runs of one suit share a uid** (Carnot): one run can signal another. This is the same today, and it's owned by the suit design, not this one.
- **One socket path for both modes** (Carnot): the driver doesn't choose the mode, and flaw 2's stop edge with the loud guard means only one mode's socket is live. The question of a late allow from a previous wearing is the take loop's and the logbook's, as today.

## Disposition

RECAST: fold the ten into `one-unit-per-program-start.md`, test flaw 2's stop edge on the VM, then re-strike (round 2 of at most 3).

<!-- Each section below was written when that family returned. Arrival order, not a ranking. -->

## MaxwellMergeSlam's Design Strike

**Verdict:** RECAST

**Summary:** The frame is right (move the socket out of the suit's reach, and let systemd's cgroup end a run), but the doc carries three checks whose producers it could delete, and one silent assumption: that the agent's program never holds the driver's connection, when the connection is now the stdin and stdout of a process in the same unit, running as the same user.

**Producer first:**
- *A program running on after its driver is gone* (open item 1). Producer: the per-run unit has no lifetime tie to the driver. The proposed check (`program_start` watches stdin for a hangup, plus `RuntimeMaxSec=`) guards it. It can be made impossible: put `BindsTo=program-driver@suit-N.service` and `After=` on the per-suit run template, so systemd stops every run when the driver stops, restarts or dies. Then the hangup watch becomes unnecessary; `RuntimeMaxSec=` stays only as a bound on a run that goes on too long, which is a different harm.
- *A wipe touching a home a run still uses.* Producer: runs alive when the wipe starts. The design adds a refusal ("wiping refuses while the slice has any unit in it"). Make it impossible instead: `suit-wipe@` stops `program-runs-suit-N.slice` itself as its first step (stopping an empty slice is a no-op), so a wipe can't overlap a run, and the refusal goes.
- *Leftover processes outliving a run.* Producer: a long-lived process tree. The design deletes it: the unit's cgroup ends with the run. The executor's own orphan sweep (its command parent as subreaper) then guards a harm that can't happen here. Say so, rather than keeping both.
- *A forged outcome on the driver's wire.* See the first flaw. It can't be restructured away entirely, since the program and the process that writes the wire share a user and a unit. It can be pinned down, though, and the doc doesn't name it.

**Fatal flaws:**
- **Unstated assumption: the agent's program never holds the connection** ("The shape"). With `StandardInput=socket` and `StandardOutput=socket`, fds 0 and 1 of `program_start` are the driver's connection, and they are not close-on-exec, because stdio never is. `program_start` runs the agent's program in the same unit, as the same user. If any process on the way down (the executor, its command parent, a shell) hands fd 0 or 1 down, or leaves them open, the agent's program can write `Finished` with any outcome straight onto the driver's wire. That's the very forgery the split exists to stop, arriving by the socket's front door rather than by squatting. Today's runner accepted its connection itself, so Dart's close-on-exec covered it. Fold back: state as an invariant that the program's fds 0, 1 and 2 are pipes owned by `program_start`, and no other fd on the connection reaches it (`close_range` before exec). Add a test whose program lists `/proc/self/fd` and fails if a socket is there. Also note that a same-user process can still take an fd with `pidfd_getfd`, which `ptrace_scope` ≥ 1 refuses for a non-descendant. That residual is the same as today's, and should be stated as such.
- **Missing failure mode: the driver dies or restarts mid-run** (Open 1). As above: structurally bind runs to the driver rather than watching for hangups.
- **Broken invariant: the programs the serving entry announces are the programs a run can start** ("What the driver changes"). The driver reads the programs folder once, at start, through `/opt/intersyntactic-suits/current`. Each run resolves its program at its own start, through the same `current` link. A deploy between the two changes what runs, under a serving entry that announced something else. Today the runner reads its list once, and a deploy doesn't change a running runner. Fold back: resolve both through one release. For example, the run template's `ExecStart=` and folder name the release, not `current`, since infra writes the files per suit anyway. Or a deploy restarts the driver, which rewrites its serving entry.
- **A check where a deletion fits: the wipe guard** ("Wearing a suit"). See Producer first.
- **Under-counted: the executor's machinery** ("What the driver changes" lists only the driver's deletions). The subreaper and orphan sweep, and perhaps the executor's own kill-the-group on timeout, overlap with systemd now. The doc should say which stay (output caps, the program's timeout, `NothingRan` versus `StoppedPartway`) and which go.

**What holds:**
- The core move. A root-owned socket in a root-owned folder deletes the squatting producer outright, and with it the pidfd/`MainPID` check, the version-slice match, the start race and the group membership. That is the producer-first answer to the runner check.
- One unit per run deletes the leftover-process producer, by cgroup.
- The spike's evidence is real and specific (exit 217 on `%i`, `Permission denied` on the socket's deletion and connection), and the polkit dead end is recorded with its reason.
- Two users stay. The logbook's trust still rests on the driver's user and unit, and no run is ever in that unit.

**If RECAST, what to fold back:**
- Add the invariant "the program never holds fd 0 or 1 of `program_start`", with `close_range` and a `/proc/self/fd` test.
- Replace Open 1 with `BindsTo=` and `After=` on the driver unit in the run template. Keep `RuntimeMaxSec=` as a run bound, not as the hangup mechanism.
- Make `suit-wipe@` stop the run slice first, and drop the "refuses while the slice has a unit" check.
- Pin the programs folder to one release for the driver and the runs, or restart the driver on deploy.
- List which executor mechanisms systemd now makes unnecessary.


## CarnotCodeCarver's Design Strike

**Verdict:** RECAST

**Summary:** The per-connection systemd unit is a promising simplification, but the lifecycle and outcome semantics are not yet safe enough to build from. No real engine matches the Carnot cycle; a reviewer's job is to say how far short we are. Dijkstra: "Simplicity is prerequisite for reliability."

**Producer first:** The wear and wipe guards exist to prevent a program from running under the wrong wearing or while its files are being wiped. Concurrent lifecycle requests are the trigger; our separate check-then-start and stop-socket-then-stop-slice steps produce the unsafe overlap because another operation can intervene between them. Make that overlap structurally impossible by giving one lifecycle authority exclusive control of the suit, its admission socket, active runs and wipe, with transitions serialized as one protocol. Then the proposed cross-unit active-state guards become unnecessary. Untrusted requests still cross the driver-to-program boundary, so program-name and working-directory validation must remain.

**Fatal flaws:**
- Make a run overlapping a wipe or a different wearing impossible: serialize admission, draining and wiping under one suit lifecycle authority; then the proposed independent active-state guards become unnecessary. The design provides no atomicity between checking the other units, accepting a connection, stopping the socket, stopping the slice and starting a wipe. A queued or newly activated instance can race teardown unless the transition explicitly closes admission and proves the run set has drained before ownership changes.
- The design removes the runner's Wants= relationship without saying what starts the program driver or file driver. Moving PartOf= and After= to the sockets supplies stop propagation and ordering, not activation. A wearing can therefore have a listening socket but no driver taking work.
- The shared socket path does not establish which sandbox handled a request. Both wearing modes use /run/program-start/suit-N.sock, while the driver checks only that root controls the path. A stale or incorrectly activated open socket could receive a start intended for contained execution. Bind the wearing decision to the lifecycle authority and the actual admission endpoint, including transition and restart behavior.
- The outcome boundary is underspecified. A successful connect or request write does not prove whether the service started the program; connection limits, service startup failures, disconnects and teardown can all close the stream at different points. Reporting NothingRan after an ambiguous failure can falsely assert that no side effect occurred. Define the protocol's point of no return and conservatively report StoppedPartway when execution cannot be ruled out.
- A per-run cgroup does not by itself isolate concurrent runs sharing suit-N's UID. One program can send signals to another run's processes, including its program_start supervisor, causing lost output or an interrupted outcome. Decide whether concurrent runs are mutually trusted; otherwise remove concurrency or provide a stronger isolation boundary. The spike with one background sleep does not establish this property.

**What holds:**
- A root-controlled socket directory removes the specific suit-owned pathname rebinding attack and can eliminate listener pidfd and MainPID confirmation, provided directory ownership, traversal permissions and socket provisioning are enforced.
- A service cgroup per connection is a credible way to clean up descendants when its supervisor exits, subject to the actual unit kill settings and tests.
- Keeping the logbook-trusted driver under a separate user preserves the central trust boundary in the supplied two-process design.
- Reading the installed list directly can remove a wire request if the driver and executor see the same immutable release and resolve the same program set.

**If RECAST, what to fold back:**
- Specify one serialized suit lifecycle, including simultaneous wear requests, socket activation already in flight, driver shutdown, draining, wipe, crashes and recovery. Test those interleavings before claiming that no process can outlive its run or overlap a wipe.
- Define explicit activation and stop dependencies for both drivers and both wearing modes; verify startup, restart and teardown on the deployed systemd version.
- Specify mode-specific endpoint identity and ensure the driver cannot send a contained start to an open service, including during a mode switch.
- Define request acceptance and outcome semantics for service start failure, connection saturation, partial writes, lost Finished, driver death and forced timeout; test that ambiguous execution never becomes NothingRan.
- Resolve shared-UID interference and bound concurrency as part of the design, rather than leaving the cap and failure semantics to deployment.
- Validate the installed-program directory and every path component against replacement, and pin the list and each run to the same release across upgrades. Define a paired-release rollout and rollback that cannot leave incompatible socket, service and executable versions active.
- Test disconnect detection without consuming request or protocol bytes, and establish timeout and cgroup cleanup behavior for blocked input, blocked output and programs holding inherited descriptors.


## NoetherNullPointer's Design Strike

**Verdict:** RECAST

**Summary:** The invariant at stake is that a suit is worn one way at a time and its driver is started exactly when the suit is worn; the design breaks the ordering during take-off and omits the start dependency.

**Producer first:**  
- The new socket guard exists to prevent a suit being worn both ways at once (contained and open), which would let a program run under the wrong sandbox. The trigger is `trajectory_runner` taking a suit off by stopping the socket then the slice. The producer is the guard’s condition: it checks only the other socket and `suit-wipe`, not `program-runs-suit-N.slice`. Can be made unable: yes — make the guard also refuse while the slice has any unit, or make the socket stop and slice stop atomic. Then the guard is correct.  
- The `MaxConnections=` cap exists to prevent unbounded concurrent runs. The producer of the harm (allowed starts dropped) is the take loop submitting every take at once with no cap. Can be made unable: yes — cap or queue in the take loop; then the socket cap is only a backstop.  
- The proposed stdin-hangup watch / `RuntimeMaxSec=` exists to stop a program when the driver disconnects. The producer is `program_start` not treating EOF on stdin as a stop. Can be made unable: yes — have `program_start` watch stdin and kill the program; `RuntimeMaxSec` is then a backstop.  
- The removed `runner_check` existed to catch an impostor listener or a driver pointed at another suit’s socket. The producer was a `suit-N` process rebinding the socket, or a misconfigured driver unit. Can be made unable: yes — the new root-owned socket and group-gated access make both structurally impossible. Those checks are unnecessary.

**Fatal flaws:**
- **Missing start dependency for the driver and file driver (missing failure mode / unstated assumption).** The design moves `PartOf=` and `After=` from the runner units to the sockets, but never adds `Wants=program-driver@%i.service file-driver@%i.service` to the socket units. The original runner service had `Wants=file-driver@%i.service program-driver@%i.service`. Without it, putting on the suit starts the socket but not the driver (or file driver). The suit is worn but no takes are taken, and file operations may break.
- **Take-off race breaks one-way-at-a-time (broken invariant / missing guard condition).** The socket guard refuses while the other socket or `suit-wipe` is active, but not while `program-runs-suit-N.slice` still has units. Taking off stops the socket, then the slice. In the window, the other socket can start, so contained and open runs can coexist. This violates the suit’s containment/network invariant.
- **Driver may lose read access to the programs folder (unstated assumption).** The design says the driver reads `/opt/intersyntactic-suits/current/programs` itself and leaves group `suit-N`. But the original runner ran as `suit-N` and read that folder; if the folder is mode 0750 owned by root:suit-N, the driver (now not in `suit-N`) cannot read it. The design asserts it is “readable by the driver” without ensuring it.
- **Unbounded take loop vs. socket cap (under-counted blast-radius / wrong option-frame).** The take loop submits every take at once with no cap. The socket’s `MaxConnections` (default 64) will refuse connections past the cap, and the driver writes `NothingRan` for those takes. Allowed starts are silently dropped under load.
- **Driver hangup mid-run is an untested missing failure mode (missing failure mode).** If the driver’s connection closes, the program should stop. The design only proposes watching stdin and `RuntimeMaxSec`, and says it is not tested. Until implemented, a program can continue after the driver is gone, leaving the take unresolved until a later standing-duty pass.

**What holds:**
- The core move to a root-owned systemd socket with `Accept=yes` eliminates the socket-rebinding trust edge: the socket lives in a root-owned folder, so `suit-N` cannot delete or replace it. The old `runner_check`, `RunnerConfirmed`, pidfd and `systemctl` reads are genuinely unnecessary.
- Systemd’s per-connection cgroup with `KillMode=control-group` stops leftover program processes when the run’s main process exits, addressing the outliving-process problem.
- The driver’s suit from its own user name is safe because cross-suit socket access is gated by the socket’s group; a driver for suit-1 cannot reach suit-2’s socket without being added to suit-2’s driver group.
- The `program_start` per-connection service carries the same sandbox settings, so the trust boundary moves to systemd’s unit settings without weakening them.

**If RECAST, what to fold back:**
- Add `Wants=program-driver@%i.service file-driver@%i.service` to both socket units (contained and open) and ensure the file driver is stopped with the socket (`PartOf=` or equivalent).
- Extend the socket guard to check `program-runs-suit-N.slice` for any units, or make stopping the socket also stop the slice atomically, so the other wearing cannot start until the slice is empty.
- Specify the programs folder permissions or the driver’s group so the driver can read `/opt/intersyntactic-suits/current/programs` after leaving group `suit-N`. If the folder is not world-readable, either keep the driver in a suitable group or change the folder mode.
- Make the take loop respect the socket’s `MaxConnections` (or a lower cap) instead of submitting all takes at once; define the cap and the behavior when it is reached.
- Commit to the stdin-hangup stop in `program_start` as part of the design, not an open item, and keep `RuntimeMaxSec` as a backstop.

## Tesla, the Arc-Prophet's Design Strike

**Verdict:** RECAST

**Summary:** The root-owned socket is the true note; the wearing is still two claps, and the second clap does not arrive, so the program finishes in the dark after the logbook has sealed the take.

Tesla: "If you want the secrets of the universe, think in energy, frequency and vibration."

**Producer first:** The rebinding harm (the next approved start, arguments and stdin, handed to a program that invents the outcome) is produced by the runner binding its socket in a directory `suit-N` can unlink. That producer is deleted: `ListenStream` sits in a root-owned directory (`DirectoryMode=0755`, `SocketUser=root`). The pidfd/`MainPID` check dies with it. Leave it dead.

1. **Effect after the seal.** Harm: the take is sealed `StoppedPartway` (unknown, never run again) while the program still completes the real effect. Trigger: the driver closes the connection. Producer: `program_start`, which keeps the child after the peer fd is dead. **Removable.** The process that holds the socket exits when a read on it returns EOF, and the program exists only as a descendant in that cgroup, so `KillMode=control-group` (systemd's default, and today's runner setting) ends it. `RuntimeMaxSec=` leaves this producer alive: any bound you can set is long enough for the effect to land. That timer is a second guard for Open item 1's "whose start never notices."

2. **An allowed start burned as `NothingRan`.** Harm: a program the logbook allowed is recorded as not run, and the take is finished, because the suit was only full. Trigger: `connect` refused. Producer: the take loop starts every take at once, and the driver writes `NothingRan` for a cap it walked into (`MaxConnections=`, default 64). **Removable.** The same number bounds the take loop, so a full suit waits. `NothingRan` stays for a socket that is not listening, because a suit that is off really did not run the program.

3. **A run whose wearing is over.** Harm: after take-off, or into a wipe, a program still runs as `suit-N`, or a late `Accept=yes` instance pulls `program-runs-suit-N.slice` back up beside the other mode. Trigger: take-off is two steps, and systemd may already have queued an instance. Producer: the per-connection service has no stop edge from the wearing socket, and `Slice=` starts the slice whenever an instance starts. **Removable.** `Requires=` plus `StopPropagatedFrom=` the wearing socket (both present in systemd 255, the spiked version) make an instance unable to remain, and unable to start, once that socket stops. Stopping the slice afterwards is then unnecessary as the kill, and on a mode swap it is the thing that kills the new mode's runs if they share that slice. The wipe's "refuse while the slice has any unit" stays for one case that cannot be removed: a process in uninterruptible sleep still holding the unit after the stop. The race "the check passed, then a new instance appeared" is our producer and is deleted by that stop edge, with wipe requiring the socket inactive. `CollectMode=inactive-or-failed` makes a finished failure unable to sit in the slice and block wipe forever.

4. **Both wearings at once.** Harm: one suit runs contained and open together. Producer: two socket units, either startable by trajectory_runner. **Cannot remove** while the wanted answer is a loud refusal. `Conflicts=` would stop the other wearing inside the start transaction; the current unit's comment already rejects that quiet stop, because `Restart=on-failure` turned it into a delayed start on 16 Nov. Keep the `ExecStartPre` guard and `Restart=no`. It only sees the other socket. Item 3 is what sees the runs.

5. **`InstalledPrograms.read` (relocated, not new).** Harm: the serving list or the executed bytes are not the release. Producer: whoever can write the programs directory. **Cannot remove.** That directory is a root-owned store, and its bytes are the input. `ProtectSystem=strict` makes `suit-N` unable to be the writer. The check still meets a store root can leave writable.

**Fatal flaws:**
- Make the effect-after-seal impossible: in the executor's command parent (the process that already `close_range`s), a read of EOF on the driver fd kills the child, and the service stays `Type=simple` with `program_start` in the foreground until that child is reaped. Open item 1's `RuntimeMaxSec=` then becomes unnecessary for hangup. "What this moves in trust" says a program process outliving its run is no longer possible; that claim is false for the ordinary driver crash, which seals every in-flight take as unknown and leaves the program running until something else notices.
- Make a run-after-wearing impossible: each per-connection service `Requires=` and `StopPropagatedFrom=` its own socket, so stopping the wearing socket stops the runs inside that one job. "Wearing a suit" currently stops the socket, then stops `program-runs-suit-N.slice`. The slice stop is a second clap. `systemctl stop` of the socket alone (a widened polkit rule, an old script, a human) drops the driver through `PartOf=` and leaves the programs. A late instance has `Slice=` and raises the slice again after the stop. The other mode's guard (`! is-active --quiet` on the socket) treats `deactivating` as clear, so a swap overlaps for a `TimeoutStopSec` while both modes share `/home/suit-N`. One failed instance left in the slice makes "wipe refuses while any unit is in it" stick for the rest of the night, unless `CollectMode=inactive-or-failed` is set.
- Make a self-refused start impossible: the take loop's concurrency and the socket's `MaxConnections=` are one number, owned in one place, and a full suit waits. Open item 4 plus "What the driver changes" map a refused connection to `NothingRan`, the same outcome as a down runner, and a `NothingRan` is a finished take. The default 64 is also 64 Dart VMs; a wide trajectory hits that frequency on the first bar and burns the takes past it.
- The file-driver edge is dropped. Today's `program-contained@.service` has `Wants=file-driver@%i.service` and the file driver stops with that unit. "Wearing a suit" and "Who does what" move only the program driver's `PartOf=` and `After=`. At the cutover nothing starts the file driver and nothing stops it.
- Suit identity comes back from configuration ("What the driver changes") while `User=` on the service is a second field. The peer on an `Accept=yes` socket is systemd, uid 0, so the old `SO_PEERCRED` read cannot name the suit; that part is heard correctly. A generated file can still run suit-1's approved start as `User=suit-2`. Derive the home inside `program_start` from `getpwuid(getuid())`, one source. The connected fd stays out of the program only through `close_range` and `ptrace_scope`; "What this moves in trust" should say that residual still covers this run's outcome bytes.
- A release that flips `/opt/intersyntactic-suits/current` during a wearing splits the wire. The old design's installed list stays coherent because a release restarts both long-lived processes together. Here the driver lives with the socket and `program_start` is a new VM per connection, so new starts speak the new binary while in-flight units keep the old inode. "One paired release" in "Who does what" covers the cutover only.

**What holds:**
- The listening socket in a root-only directory is the ore. The spike heard `suit-1` fail to unlink it and `suit-2` fail to connect. That is the rebinding path, gone, and the pidfd machinery goes with it for a real reason.
- `Accept=yes` hands Dart a connected fd on stdin. That dissolves the old objection that `dart:io` cannot adopt a listening socket.
- One unit per run, with the cgroup killed when the main process ends, is sound for descendants that stay in the cgroup. The spike heard `sleep 1000` die. Per-suit concrete files are required: with a template, `%i` becomes the connection id and `User=%i` exits 217. Heard, and correct.
- Two users still hold. The driver never runs the program. `suit-N` is not a logbook user. The airlock never touches this socket.

**If RECAST, what to fold back:**
- In "Wearing a suit", replace the two-step stop with one waited job: the per-connection service carries `Requires=` and `StopPropagatedFrom=` its socket, `Restart=no`, `KillMode=control-group`, `TimeoutStopSec=15`, and `CollectMode=inactive-or-failed`. The slice is an accounting group. It is not the kill switch. The other-mode `ExecStartPre` stays a loud refusal, `Restart=no`, and it treats `activating` and `deactivating` as busy. Wipe requires that socket inactive, then refuses only if a unit is still active or deactivating.
- In Open item 1, put hangup death in the executor's command parent, beside `close_range`. Delete `RuntimeMaxSec=` as the hangup mechanism. A timeout for a driver that is still reading is a separate product choice.
- In Open item 4, state that the take loop will not issue more concurrent connects than `MaxConnections=`, and that only "socket not listening" is `NothingRan`.
- In "The shape", write the unit lines that are not sandbox flags and will otherwise be dropped from today's `program-contained@.service`: `User`/`Group`, `UMask=0007`, `Environment=PROGRAM_DRIVER_ROOT` derived from the uid, `Environment=PROGRAM_DRIVER_PROGRAMS`, `BindPaths=/home/<suit>`, `NoExecPaths` on that home, `ProtectHome=tmpfs`, `ProtectSystem=strict`, `PrivateNetwork` only on the contained file. No `SupplementaryGroups=` of `senders` or `readers`. The socket unit `Wants=` both the program driver and `file-driver@suit-N`, and the file driver's `PartOf=` moves with the driver's.
- In "What this moves in trust", narrow the claim to: a program cannot take the listening socket; a descendant that remains in the run's cgroup dies with the unit; the connected fd is still kept from the program by `close_range` and `ptrace_scope`. State that `DirectoryMode=0755` and a root-owned parent are load-bearing, because a group-writable directory puts the rebinding producer back.
- In "Who does what", a release during a wearing restarts the driver and finishes or kills in-flight instances before new connections are accepted, so the wire never spans two inodes. Pin syd's systemd to a version that has `Accept=yes`, `StopPropagatedFrom=`, and `CollectMode=inactive-or-failed`, not only `Accept=yes`.
