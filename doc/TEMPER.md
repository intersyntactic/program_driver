# TEMPER.md — one unit per program start

**Overall verdict:** RECAST (round 1)
**Struck:** dt-1797319465, families seated: Maxwell + Noether, Carnot, Tesla (Wu disabled). The bundle was the design, `program-driver-and-runner.md`, and infra's `program-contained@.service` and `program-driver@.service`.

> ⚠ The cited-but-not-sent check flagged `program-driver-and-runner.md`. It was sent: main's copy went into the bundle from a scratch folder, and it is the same file this branch has. No other cited path was missing.

## Per-family verdicts

| Family | Verdict | One-line |
|---|---|---|
| Maxwell (Claude) | RECAST | The agent's program must never hold the connection, which is now `program_start`'s stdio; three checks have deletable producers. |
| Carnot (GPT) | RECAST | Lifecycle steps aren't serialized; nothing starts the drivers; an ambiguous failure must not become `NothingRan`. |
| Noether (DeepSeek) | RECAST | Nothing starts the drivers; one way at a time can break while a suit is being unassigned; the driver may not be able to read the programs folder. |
| Tesla (Grok) | RECAST | Unassigning a suit is two steps and the second can fail to arrive; a full socket burns allowed starts as `NothingRan`. |

No family voted DISSOLVE. All four say the core move holds: a root-owned socket in a root-owned folder deletes the takeover, and the pidfd/`MainPID` check goes with it for a real reason.

## Fatal flaws (deduped, most severe first)

1. **Nothing starts the program driver or the file driver** (Carnot, Noether, Tesla). Today's runner unit `Wants=` both, and the file driver stops with it. FOLD: each socket unit `Wants=` both drivers, and both drivers' `PartOf=` and `After=` move to the sockets.
2. **A run outliving its assignment** (Tesla, Carnot, Noether). Unassigning is "stop the socket, then stop the slice", so a stopped socket alone leaves runs going, and a late instance can bring the slice back. FOLD: a stop edge from the socket to its runs (`Requires=` and `StopPropagatedFrom=`, to be tested), so one stop ends both. The other mode's guard treats `activating` and `deactivating` as busy, and `CollectMode=inactive-or-failed` stops a failed run from blocking a wipe.
3. **A run outliving its driver** (all four). FOLD: `program_start` stops the program when its stdin reaches end of file after the request, which means the driver keeps its side open (today's wire has the caller close its side). And `BindsTo=` the driver unit, so a driver that stops or dies takes its runs with it. `RuntimeMaxSec=` is no longer the mechanism.
4. **The agent's program holding the driver's connection** (Maxwell, Tesla). The connection is `program_start`'s fds 0 and 1, which are not close-on-exec. FOLD: an invariant that the program's stdio are pipes and nothing on the connection reaches it (`close_range` before exec), with a test whose program lists `/proc/self/fd`. The residual (`pidfd_getfd`, refused by `ptrace_scope` ≥ 1) is today's, and is stated as such.
5. **A full socket burns allowed starts** (Noether, Tesla, Carnot). Past `MaxConnections=`, a refused connect became `NothingRan`, a finished take. FOLD: the driver bounds its concurrent connects to the socket's cap (one number), and a full suit waits. `NothingRan` is only for nothing written, and a run that ends without `Finished` after the request was written is `StoppedPartway`, as today.
6. **A deploy during an assignment** (Maxwell, Tesla, Carnot). The driver's announced programs and each run's binary are read through `current` at different times. FOLD: the per-suit files name the release directory, not `current`, and a deploy rewrites them and restarts the driver, which ends its runs (flaw 3), before new connections.
7. **The programs folder must be readable by the driver** (Noether). FOLD: state it (root-owned, `0755`), since the driver leaves group `suit-N`.
8. **Two sources of the suit** (Tesla): `User=` in the file and the suit in configuration. FOLD: `program_start` takes its home from its own uid.
9. **Wipe as a refusal** (Maxwell, Tesla). FOLD: the wipe requires the socket inactive, then stops the run slice itself.
10. **Unit lines easy to drop** (Tesla), and **executor overlap** (Maxwell). FOLD: list the non-sandbox lines the run file keeps (`UMask=0007`, `BindPaths`, `NoExecPaths`, `ProtectHome=tmpfs`, no `senders`/`readers` groups), state that `DirectoryMode=0755` with a root-owned parent is load-bearing, and say which executor mechanisms systemd makes unnecessary.

Named tradeoffs, not folds:
- **Concurrent runs of one suit share a uid** (Carnot): one run can signal another. This is the same today, and it's owned by the suit design, not this one.
- **One socket path for both modes** (Carnot): the driver doesn't choose the mode, and flaw 2's stop edge with the loud guard means only one mode's socket is live. The question of a late allow from a previous assignment is the take loop's and the logbook's, as today.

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
- **A check where a deletion fits: the wipe guard** ("Assigning a suit"). See Producer first.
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

**Producer first:** The socket and wipe guards exist to prevent a program from running in the wrong network mode or while its files are being wiped. Concurrent lifecycle requests are the trigger; our separate check-then-start and stop-socket-then-stop-slice steps produce the unsafe overlap because another operation can intervene between them. Make that overlap structurally impossible by giving one lifecycle authority exclusive control of the suit, its admission socket, active runs and wipe, with transitions serialized as one protocol. Then the proposed cross-unit active-state guards become unnecessary. Untrusted requests still cross the driver-to-program boundary, so program-name and working-directory validation must remain.

**Fatal flaws:**
- Make a run overlapping a wipe or a different assignment impossible: serialize admission, draining and wiping under one suit lifecycle authority; then the proposed independent active-state guards become unnecessary. The design provides no atomicity between checking the other units, accepting a connection, stopping the socket, stopping the slice and starting a wipe. A queued or newly activated instance can race teardown unless the transition explicitly closes admission and proves the run set has drained before ownership changes.
- The design removes the runner's Wants= relationship without saying what starts the program driver or file driver. Moving PartOf= and After= to the sockets supplies stop propagation and ordering, not activation. An assigned suit can therefore have a listening socket but no driver taking work.
- The shared socket path does not establish which sandbox handled a request. Both network modes use /run/program-start/suit-N.sock, while the driver checks only that root controls the path. A stale or incorrectly activated open socket could receive a start intended for contained execution. Bind the network-mode decision to the lifecycle authority and the actual admission endpoint, including transition and restart behavior.
- The outcome boundary is underspecified. A successful connect or request write does not prove whether the service started the program; connection limits, service startup failures, disconnects and teardown can all close the stream at different points. Reporting NothingRan after an ambiguous failure can falsely assert that no side effect occurred. Define the protocol's point of no return and conservatively report StoppedPartway when execution cannot be ruled out.
- A per-run cgroup does not by itself isolate concurrent runs sharing suit-N's UID. One program can send signals to another run's processes, including its program_start supervisor, causing lost output or an interrupted outcome. Decide whether concurrent runs are mutually trusted; otherwise remove concurrency or provide a stronger isolation boundary. The spike with one background sleep does not establish this property.

**What holds:**
- A root-controlled socket directory removes the specific suit-owned pathname rebinding attack and can eliminate listener pidfd and MainPID confirmation, provided directory ownership, traversal permissions and socket provisioning are enforced.
- A service cgroup per connection is a credible way to clean up descendants when its supervisor exits, subject to the actual unit kill settings and tests.
- Keeping the logbook-trusted driver under a separate user preserves the central trust boundary in the supplied two-process design.
- Reading the installed list directly can remove a wire request if the driver and executor see the same immutable release and resolve the same program set.

**If RECAST, what to fold back:**
- Specify one serialized suit lifecycle, including simultaneous assignment requests, socket activation already in flight, driver shutdown, draining, wipe, crashes and recovery. Test those interleavings before claiming that no process can outlive its run or overlap a wipe.
- Define explicit activation and stop dependencies for both drivers and both network modes; verify startup, restart and teardown on the deployed systemd version.
- Specify mode-specific endpoint identity and ensure the driver cannot send a contained start to an open service, including during a mode switch.
- Define request acceptance and outcome semantics for service start failure, connection saturation, partial writes, lost Finished, driver death and forced timeout; test that ambiguous execution never becomes NothingRan.
- Resolve shared-UID interference and bound concurrency as part of the design, rather than leaving the cap and failure semantics to deployment.
- Validate the installed-program directory and every path component against replacement, and pin the list and each run to the same release across upgrades. Define a paired-release rollout and rollback that cannot leave incompatible socket, service and executable versions active.
- Test disconnect detection without consuming request or protocol bytes, and establish timeout and cgroup cleanup behavior for blocked input, blocked output and programs holding inherited descriptors.


## NoetherNullPointer's Design Strike

**Verdict:** RECAST

**Summary:** The invariant at stake is that a suit is assigned in one network mode at a time and its driver is started exactly when the suit is assigned; the design breaks the ordering while the suit is being unassigned and omits the start dependency.

**Producer first:**  
- The new socket guard exists to prevent a suit being assigned in both network modes at once (contained and open), which would let a program run under the wrong sandbox. The trigger is `trajectory_runner` unassigning a suit by stopping the socket then the slice. The producer is the guard’s condition: it checks only the other socket and `suit-wipe`, not `program-runs-suit-N.slice`. Can be made unable: yes — make the guard also refuse while the slice has any unit, or make the socket stop and slice stop atomic. Then the guard is correct.  
- The `MaxConnections=` cap exists to prevent unbounded concurrent runs. The producer of the harm (allowed starts dropped) is the take loop submitting every take at once with no cap. Can be made unable: yes — cap or queue in the take loop; then the socket cap is only a backstop.  
- The proposed stdin-hangup watch / `RuntimeMaxSec=` exists to stop a program when the driver disconnects. The producer is `program_start` not treating EOF on stdin as a stop. Can be made unable: yes — have `program_start` watch stdin and kill the program; `RuntimeMaxSec` is then a backstop.  
- The removed `runner_check` existed to catch an impostor listener or a driver pointed at another suit’s socket. The producer was a `suit-N` process rebinding the socket, or a misconfigured driver unit. Can be made unable: yes — the new root-owned socket and group-gated access make both structurally impossible. Those checks are unnecessary.

**Fatal flaws:**
- **Missing start dependency for the driver and file driver (missing failure mode / unstated assumption).** The design moves `PartOf=` and `After=` from the runner units to the sockets, but never adds `Wants=program-driver@%i.service file-driver@%i.service` to the socket units. The original runner service had `Wants=file-driver@%i.service program-driver@%i.service`. Without it, assigning the suit starts the socket but not the driver (or file driver). The suit is assigned but no takes are taken, and file operations may break.
- **Unassign race breaks one-way-at-a-time (broken invariant / missing guard condition).** The socket guard refuses while the other socket or `suit-wipe` is active, but not while `program-runs-suit-N.slice` still has units. Unassigning stops the socket, then the slice. In the window, the other socket can start, so contained and open runs can coexist. This violates the suit’s containment/network invariant.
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
- Extend the socket guard to check `program-runs-suit-N.slice` for any units, or make stopping the socket also stop the slice atomically, so the other network mode cannot start until the slice is empty.
- Specify the programs folder permissions or the driver’s group so the driver can read `/opt/intersyntactic-suits/current/programs` after leaving group `suit-N`. If the folder is not world-readable, either keep the driver in a suitable group or change the folder mode.
- Make the take loop respect the socket’s `MaxConnections` (or a lower cap) instead of submitting all takes at once; define the cap and the behavior when it is reached.
- Commit to the stdin-hangup stop in `program_start` as part of the design, not an open item, and keep `RuntimeMaxSec` as a backstop.

## Tesla, the Arc-Prophet's Design Strike

**Verdict:** RECAST

**Summary:** The root-owned socket is the true note; the assignment is still two claps, and the second clap does not arrive, so the program finishes in the dark after the logbook has sealed the take.

Tesla: "If you want the secrets of the universe, think in energy, frequency and vibration."

**Producer first:** The rebinding harm (the next approved start, arguments and stdin, handed to a program that invents the outcome) is produced by the runner binding its socket in a directory `suit-N` can unlink. That producer is deleted: `ListenStream` sits in a root-owned directory (`DirectoryMode=0755`, `SocketUser=root`). The pidfd/`MainPID` check dies with it. Leave it dead.

1. **Effect after the seal.** Harm: the take is sealed `StoppedPartway` (unknown, never run again) while the program still completes the real effect. Trigger: the driver closes the connection. Producer: `program_start`, which keeps the child after the peer fd is dead. **Removable.** The process that holds the socket exits when a read on it returns EOF, and the program exists only as a descendant in that cgroup, so `KillMode=control-group` (systemd's default, and today's runner setting) ends it. `RuntimeMaxSec=` leaves this producer alive: any bound you can set is long enough for the effect to land. That timer is a second guard for Open item 1's "whose start never notices."

2. **An allowed start burned as `NothingRan`.** Harm: a program the logbook allowed is recorded as not run, and the take is finished, because the suit was only full. Trigger: `connect` refused. Producer: the take loop starts every take at once, and the driver writes `NothingRan` for a cap it walked into (`MaxConnections=`, default 64). **Removable.** The same number bounds the take loop, so a full suit waits. `NothingRan` stays for a socket that is not listening, because a suit that is off really did not run the program.

3. **A run whose assignment is over.** Harm: after unassigning, or into a wipe, a program still runs as `suit-N`, or a late `Accept=yes` instance pulls `program-runs-suit-N.slice` back up beside the other mode. Trigger: unassigning is two steps, and systemd may already have queued an instance. Producer: the per-connection service has no stop edge from the assignment's socket, and `Slice=` starts the slice whenever an instance starts. **Removable.** `Requires=` plus `StopPropagatedFrom=` the assignment's socket (both present in systemd 255, the spiked version) make an instance unable to remain, and unable to start, once that socket stops. Stopping the slice afterwards is then unnecessary as the kill, and on a mode swap it is the thing that kills the new mode's runs if they share that slice. The wipe's "refuse while the slice has any unit" stays for one case that cannot be removed: a process in uninterruptible sleep still holding the unit after the stop. The race "the check passed, then a new instance appeared" is our producer and is deleted by that stop edge, with wipe requiring the socket inactive. `CollectMode=inactive-or-failed` makes a finished failure unable to sit in the slice and block wipe forever.

4. **Both network modes at once.** Harm: one suit runs contained and open together. Producer: two socket units, either startable by trajectory_runner. **Cannot remove** while the wanted answer is a loud refusal. `Conflicts=` would stop the other mode's socket inside the start transaction; the current unit's comment already rejects that quiet stop, because `Restart=on-failure` turned it into a delayed start on 16 Nov. Keep the `ExecStartPre` guard and `Restart=no`. It only sees the other socket. Item 3 is what sees the runs.

5. **`InstalledPrograms.read` (relocated, not new).** Harm: the serving list or the executed bytes are not the release. Producer: whoever can write the programs directory. **Cannot remove.** That directory is a root-owned store, and its bytes are the input. `ProtectSystem=strict` makes `suit-N` unable to be the writer. The check still meets a store root can leave writable.

**Fatal flaws:**
- Make the effect-after-seal impossible: in the executor's command parent (the process that already `close_range`s), a read of EOF on the driver fd kills the child, and the service stays `Type=simple` with `program_start` in the foreground until that child is reaped. Open item 1's `RuntimeMaxSec=` then becomes unnecessary for hangup. "What this moves in trust" says a program process outliving its run is no longer possible; that claim is false for the ordinary driver crash, which seals every in-flight take as unknown and leaves the program running until something else notices.
- Make a run after its assignment impossible: each per-connection service `Requires=` and `StopPropagatedFrom=` its own socket, so stopping the assignment's socket stops the runs inside that one job. "Assigning a suit" currently stops the socket, then stops `program-runs-suit-N.slice`. The slice stop is a second clap. `systemctl stop` of the socket alone (a widened polkit rule, an old script, a human) drops the driver through `PartOf=` and leaves the programs. A late instance has `Slice=` and raises the slice again after the stop. The other mode's guard (`! is-active --quiet` on the socket) treats `deactivating` as clear, so a swap overlaps for a `TimeoutStopSec` while both modes share `/home/suit-N`. One failed instance left in the slice makes "wipe refuses while any unit is in it" stick for the rest of the night, unless `CollectMode=inactive-or-failed` is set.
- Make a self-refused start impossible: the take loop's concurrency and the socket's `MaxConnections=` are one number, owned in one place, and a full suit waits. Open item 4 plus "What the driver changes" map a refused connection to `NothingRan`, the same outcome as a down runner, and a `NothingRan` is a finished take. The default 64 is also 64 Dart VMs; a wide trajectory hits that frequency on the first bar and burns the takes past it.
- The file-driver edge is dropped. Today's `program-contained@.service` has `Wants=file-driver@%i.service` and the file driver stops with that unit. "Assigning a suit" and "Who does what" move only the program driver's `PartOf=` and `After=`. At the cutover nothing starts the file driver and nothing stops it.
- Suit identity comes back from configuration ("What the driver changes") while `User=` on the service is a second field. The peer on an `Accept=yes` socket is systemd, uid 0, so the old `SO_PEERCRED` read cannot name the suit; that part is heard correctly. A generated file can still run suit-1's approved start as `User=suit-2`. Derive the home inside `program_start` from `getpwuid(getuid())`, one source. The connected fd stays out of the program only through `close_range` and `ptrace_scope`; "What this moves in trust" should say that residual still covers this run's outcome bytes.
- A release that flips `/opt/intersyntactic-suits/current` during an assignment splits the wire. The old design's installed list stays coherent because a release restarts both long-lived processes together. Here the driver lives with the socket and `program_start` is a new VM per connection, so new starts speak the new binary while in-flight units keep the old inode. "One paired release" in "Who does what" covers the cutover only.

**What holds:**
- The listening socket in a root-only directory is the ore. The spike heard `suit-1` fail to unlink it and `suit-2` fail to connect. That is the rebinding path, gone, and the pidfd machinery goes with it for a real reason.
- `Accept=yes` hands Dart a connected fd on stdin. That dissolves the old objection that `dart:io` cannot adopt a listening socket.
- One unit per run, with the cgroup killed when the main process ends, is sound for descendants that stay in the cgroup. The spike heard `sleep 1000` die. Per-suit concrete files are required: with a template, `%i` becomes the connection id and `User=%i` exits 217. Heard, and correct.
- Two users still hold. The driver never runs the program. `suit-N` is not a logbook user. The airlock never touches this socket.

**If RECAST, what to fold back:**
- In "Assigning a suit", replace the two-step stop with one waited job: the per-connection service carries `Requires=` and `StopPropagatedFrom=` its socket, `Restart=no`, `KillMode=control-group`, `TimeoutStopSec=15`, and `CollectMode=inactive-or-failed`. The slice is an accounting group. It is not the kill switch. The other-mode `ExecStartPre` stays a loud refusal, `Restart=no`, and it treats `activating` and `deactivating` as busy. Wipe requires that socket inactive, then refuses only if a unit is still active or deactivating.
- In Open item 1, put hangup death in the executor's command parent, beside `close_range`. Delete `RuntimeMaxSec=` as the hangup mechanism. A timeout for a driver that is still reading is a separate product choice.
- In Open item 4, state that the take loop will not issue more concurrent connects than `MaxConnections=`, and that only "socket not listening" is `NothingRan`.
- In "The shape", write the unit lines that are not sandbox flags and will otherwise be dropped from today's `program-contained@.service`: `User`/`Group`, `UMask=0007`, `Environment=PROGRAM_DRIVER_ROOT` derived from the uid, `Environment=PROGRAM_DRIVER_PROGRAMS`, `BindPaths=/home/<suit>`, `NoExecPaths` on that home, `ProtectHome=tmpfs`, `ProtectSystem=strict`, `PrivateNetwork` only on the contained file. No `SupplementaryGroups=` of `senders` or `readers`. The socket unit `Wants=` both the program driver and `file-driver@suit-N`, and the file driver's `PartOf=` moves with the driver's.
- In "What this moves in trust", narrow the claim to: a program cannot take the listening socket; a descendant that remains in the run's cgroup dies with the unit; the connected fd is still kept from the program by `close_range` and `ptrace_scope`. State that `DirectoryMode=0755` and a root-owned parent are load-bearing, because a group-writable directory puts the rebinding producer back.
- In "Who does what", a deploy during an assignment restarts the driver and finishes or kills in-flight instances before new connections are accepted, so the wire never spans two inodes. Pin syd's systemd to a version that has `Accept=yes`, `StopPropagatedFrom=`, and `CollectMode=inactive-or-failed`, not only `Accept=yes`.

---

# Round 2

**Overall verdict:** RECAST (round 2 of at most 3)
**Struck:** dt-1797498107, families seated: Maxwell + Noether, Carnot, Tesla (Wu disabled). The bundle was the design (after round 1's folds), this file's round 1, main's `program-driver-and-runner.md`, and infra main's `program-contained@`, `program-driver@`, `program-open@` and `suit-wipe@` units.

> ⚠ The cited-but-not-sent check flagged `program-driver-and-runner.md`. It was sent: main's copy, which is newer than this branch's, since https://github.com/intersyntactic/program_driver/pull/49 merged. No other cited path was missing.

## Per-family verdicts

| Family | Verdict | One-line |
|---|---|---|
| Maxwell (Claude) | RECAST | systemd's socket brings a trigger limit that fails the whole assignment, a second cap that misreports a never-run start, and a sysctl as the only wall between sibling runs. |
| Carnot (GPT) | RECAST | The lifecycle is check-then-act across units, a deploy has a mixed-release window, the outcome rule contradicts itself, and same-uid sibling runs aren't covered. |
| Noether (DeepSeek) | RECAST | A new assignment or a wipe can overlap a run still stopping; the wipe can't stop the slice as written; the suit's own groups aren't proved free of `senders`/`readers`. |
| Tesla (Grok) | RECAST | A burst of short starts fails the socket and the stop edges turn that into a dropped assignment; `program_start`'s own stdout is the wire; deploy order is wrong. |

No family voted DISSOLVE. All four again say the core move holds (a root-owned socket in a root-owned folder deletes the takeover, and the pidfd/`MainPID` check goes with it), and that round 1's stop edges and per-suit files stand.

## Fatal flaws (deduped, most severe first)

1. **The socket can fail itself under a burst of short starts, and its stop ends the whole assignment** (Maxwell, Tesla). `Accept=yes` counts each connection against systemd's trigger limit (upstream default 200 in 2 s, to confirm on 255 and syd). Past it, the socket fails, `StopPropagatedFrom=` ends every run and `PartOf=` stops both drivers. FOLD: `TriggerLimitIntervalSec=0` on both socket units, since the driver is the only client and its cap is the limit; and a VM test that bursts short programs past the default and finds the socket still listening.
2. **A start that never ran can be recorded wrongly, and the two caps must agree** (all four). Past `MaxConnections=`, systemd accepts the connection and then closes it, so the driver's connect and write succeed and it reads `StoppedPartway` for a program that never started. A successful write proves only that the bytes reached the kernel; a short write of a long line has put bytes on the socket; and `ECONNREFUSED` can't tell "suit unassigned" from "full" from "a slot still held by a stopping run". FOLD (make it impossible): the socket's `MaxConnections=` is set well above the driver's cap and is never the limit, so "one number in two files" goes. While the driver runs, a failed connect is a wait, not an outcome; any byte written is `StoppedPartway`; `NothingRan` is only a request of which no byte was written while the suit is being unassigned, or one `program_start` itself answers `NothingRan`.
3. **Sibling runs of one suit, and `program_start`'s own stdout, can reach the wire** (Maxwell, Carnot, Tesla). Run A's program shares a uid with run B's `program_start` and isn't its descendant, so `ptrace_scope` alone guards `pidfd_getfd`, `ptrace` and `process_vm_writev` against it. And with `StandardOutput=socket`, any stray `print` or panic text from `program_start` is written onto the driver's wire. FOLD: `SystemCallFilter=~pidfd_getfd ptrace process_vm_readv process_vm_writev` in the run file, so no run holds the capability; `program_start` first moves the socket off fds 0 and 1 to a private fd, points its own stdio elsewhere, writes protocol only on the private fd, and `close_range` still drops it before the program. The `/proc/self/fd` test stays, plus one with two concurrent runs.
4. **The socket and wipe guards are check-then-act** (Carnot, Noether, Tesla). A socket can go inactive while its runs are still stopping, so the other mode can start beside them. The wipe checks "sockets inactive" and then acts, so a start can land in the gap. It runs as `User=%i`, so it can't stop the slice. And a run that survives a stop can outlive the wipe. FOLD: `suit-wipe@` has `Conflicts=` and `After=` on both sockets, so its own start transaction stops them, and the "inactive" check goes. Its slice stop is a root step (`+`), and it refuses if the slice still holds a unit after the stop. The socket guard also refuses while `program-runs-suit-N.slice` holds any unit.
5. **A deploy has a mixed-release window** (Carnot, Tesla). A reload makes the next run use the new template while the old driver still runs and announces the old list. FOLD: a deploy during an assignment stops the socket (one job: runs, then drivers), rewrites the files, reloads, and starts the socket again. Name the open unit's `resolv.conf` bind under the release directory, the third `current` that round 1 missed.
6. **A dead driver leaves the socket listening and the assignment looking live** (Tesla). `Wants=` starts the drivers but doesn't hold them, and a driver that exits 78 or hits its start limit leaves nobody taking. FOLD: decide one restart owner (the socket), and either `BindsTo=` from the socket to the driver or make the driver `Restart=no`. List the driver unit's surviving lines so generation can't drop them: `SupplementaryGroups=senders readers`, `ExecStopPost=` for `stopped`, `RestartPreventExitStatus=78`, the start limit, `TimeoutStopSec=60`, `UMask=0077`, `LimitCORE=0`.
7. **The suit's own groups aren't proved free of the logbook** (Noether). Leaving `SupplementaryGroups=` out doesn't drop groups `/etc/group` gives `suit-N`. FOLD: a deploy check that `suit-N` is in neither `senders` nor `readers`, and a run-side test that `id -G` names neither.
8. **The programs folder's mode is a new deploy requirement** (Noether). FOLD: infra's deploy checks the release's `programs` is root's and `0755`.
9. **`BindsTo=` also pulls the driver in** (Maxwell). FOLD: state that the driver is the only client, and keep `After=`.

Named tradeoff, not a fold:
- **A late allow across a mode change** (Carnot). An allow decided during a contained assignment could run under a later open one. Round 1 named this as the take loop's and the logbook's question; Carnot argues containment depends on it. Owner: airlock-39 (whether a decision binds to an assignment). Cost: an allowed start may run with more network than when it was decided. Mitigation: ask airlock-39 before round 3; until then it stays as today's behaviour.

## Disposition

RECAST: fold the nine into `one-unit-per-program-start.md`, run the three VM tests (a burst past the trigger limit, a deploy with a take in flight, a driver that exits 78 with the socket up), ask airlock-39 about the late allow, then re-strike for round 3, the last.

<!-- Each section below was written when that family returned. Arrival order, not a ranking. -->

## MaxwellMergeSlam's Design Strike

**Verdict:** RECAST

**Summary:** The core move holds, and round 1's folds hold. But the design now leans on systemd's socket machinery in three places it never priced: a rate limit that can fail the whole socket, a second cap that misreports a start that never ran as "may have run", and a kernel sysctl that's the only wall around the connection.

**Producer first:**
- *A forged `Finished` from the agent's program* (the `/proc/self/fd` test, plus `ptrace_scope` ≥ 1). The trigger is untrusted code running as the same uid as `program_start`. The producer is a capability the run is GRANTED: the syscalls that reach into another same-uid process (`pidfd_getfd`, `ptrace`, `process_vm_readv` and `process_vm_writev`). `program_start` needs none of them. Remove them structurally in the run template with `SystemCallFilter=~pidfd_getfd ptrace process_vm_readv process_vm_writev`. Then the design no longer rests on a sysctl nobody checks on syd. The `close_range` invariant and its test stay: they guard inheritance, which a filter doesn't cover.
- *A start that was allowed but refused for capacity, recorded wrongly* ("How many runs at once"). The design checks it by keeping two numbers equal, the socket's `MaxConnections=` and the driver's cap, "one number written into both files". The producer is the socket's own refusal. It can be deleted: make the socket's limit never the binding one. Set `MaxConnections=` comfortably above the driver's cap, so the driver's cap is the only limit. Then the two files no longer have to agree, and a deploy that changes one without the other can't burn starts.
- *A run outliving its driver or assignment*: deleted by edges (`BindsTo=`, `StopPropagatedFrom=`), not checked. Good, and already seen on the VM.
- *The socket guard and the wipe guard* (`ExecStartPre=`): their producer is trajectory_runner starting two modes or a wipe concurrently. That's an outside caller under polkit. It's the same as today, and it can't be restructured from this package.

**Fatal flaws:**
- **Make "allowed start refused for capacity" impossible, not checked** ("How many runs at once", wrong option-frame and a missing failure mode). The design believes a refusal past `MaxConnections=` shows up as a refused connect, so `NothingRan`. With `Accept=yes`, systemd ACCEPTS the connection and then closes it when it's over the limit ("Too many incoming connections"). The driver's `connect()` succeeds. Its one-line request write usually succeeds too, into the kernel buffer. Then it reads end of file before `Finished`, and by "What the outcome means" that's `StoppedPartway`: "the program may have run", for a program that never started. The outcome rule ("`NothingRan` only when no byte of the request reached the run") can't be checked from the driver's side, because a successful `write()` proves the bytes reached the kernel, not `program_start`. Fold: the socket's `MaxConnections=` is set well above the driver's cap and is never the limit. And the run template has a test that a connection closed by systemd without being handed over is never read as a run.
- **Under-counted blast radius: a burst of short runs can fail the socket, and the socket is now the whole assignment** ("Assigning a suit", "Unassigning it"). systemd rate-limits socket activations: `TriggerLimitIntervalSec=` and `TriggerLimitBurst=`, which I believe default to 2 s and 200 for `Accept=yes`; verify that on 255 and on syd. Past the limit, the socket unit goes into a failed state and stops listening. In this design the socket's stop deliberately ends the whole assignment: `StopPropagatedFrom=` ends every run, and the drivers' `PartOf=` stops them. So an agent that fires many short programs, such as a loop of `ls` or `git status` that the driver's cap lets through faster than it limits them, ends its own suit mid-trajectory. Nothing restarts it (`Restart=no` is right for the guard). The driver's cap bounds how many run at once, not how many start per second. Fold: set `TriggerLimitBurst=` and `TriggerLimitIntervalSec=` explicitly in the socket (or `TriggerLimitIntervalSec=0`, which turns the limit off), with a VM test that fires more than the default burst of zero-length runs and finds the socket still listening.
- **Unstated assumption: `kernel.yama.ptrace_scope` ≥ 1 on syd** ("The program never holds the connection", "What this moves in trust"). It's the only thing stopping run A's program (uid `suit-1`) from taking run B's connected fd with `pidfd_getfd`, or from writing into run B's `program_start` with `process_vm_writev`. Run B's `program_start` isn't an ancestor of run A's program, and the design's "the program is a descendant, never an ancestor" argument covers only a program's own run, not a sibling run of the same suit. Concurrent runs of one suit are normal here (the cap is 64). Fold: as in Producer first, take the syscalls away with `SystemCallFilter=` in the run file, and name sibling runs in "What stays".
- **Minor, a coupling to name: `BindsTo=` pulls the driver in.** `BindsTo=` has `Requires=` semantics, so starting a run instance starts the driver if it isn't running. Only the driver connects, so this stays latent. But say that the driver is the only client, and keep `After=` so a run never starts before its driver is active.

**What holds:**
- The core move: a root-owned socket in a root-owned `0755` folder deletes the takeover. With it go `runner_check.dart`, the pidfd/`MainPID` comparison, the `systemctl` read, exit 75, and the driver's membership of `suit-N`.
- Round 1's ten folds read as done: the stop edges are seen on the VM, the socket and wipe guards are reshaped, the release directory is named instead of `current`, the driver takes its suit from its own user, and the connection is kept from the program by pipes and `close_range` with a test.
- Unassigning the suit is one stop, and stop ordering comes out right: runs (`After=` the driver) stop before the driver, so the driver sees the closed connections as `StoppedPartway` and writes them before it stops.
- Per-suit files are justified by a real experiment (`User=%i` exited 217 under `Accept=yes`), not taste.

**If RECAST, what to fold back:**
- "How many runs at once": the socket's `MaxConnections=` is set above the driver's cap and is never the binding limit. Delete "one number in both files". Add: a connection systemd closes for capacity is accepted and then closed, so it must never happen.
- "Assigning a suit" or the socket listing: an explicit `TriggerLimitIntervalSec=` and `TriggerLimitBurst=`, with the reason (the socket failing ends the assignment), and a VM test with a burst past the default.
- The run file: `SystemCallFilter=~pidfd_getfd ptrace process_vm_readv process_vm_writev`. In "The program never holds the connection", replace the `ptrace_scope` reliance with it, and name sibling runs of one suit.
- "What the outcome means": state that a successful write doesn't prove the request reached `program_start`, so the only `NothingRan` after a connect is one `program_start` itself reports. Make `program_start` acknowledge nothing and rely only on the rules above, or have it send a first line on reading the request, so the driver can tell "never handed over" from "may have run".
- Open: add syd's `TriggerLimit` defaults and its `ptrace_scope` to item 1 (syd's systemd version).


## CarnotCodeCarver's Design Strike

**Verdict:** RECAST

**Summary:** The root-owned socket removes a real trust problem, and per-run cgroups are promising. The proposed lifecycle and release transitions still admit unsafe interleavings, and the outcome rule can falsely say nothing ran. No real engine matches the Carnot cycle; a reviewer's job is to say how far short we are. Dijkstra: "Simplicity is prerequisite for reliability."

**Producer first:** The socket and wipe guards exist because a program running during a wipe, or in the wrong network mode, can access a changing home or receive unintended network access. The trigger is concurrent lifecycle requests; the producer is our design allowing separate socket starts, stops and wipes to perform check-then-act transitions independently. Delete that producer: give each suit one serialized lifecycle authority that closes admission, drains runs, and completes the transition before admitting the next assignment or wipe. Then the cross-unit active-state guards are unnecessary. The driver-side concurrency limit exists because our take loop would otherwise turn socket saturation into finished, unexecuted takes. Bound admission in one place and retain the socket limit as a resource backstop; it cannot itself guarantee that every connection succeeds. Program names, working directories and request bytes still cross a trust boundary, so their validation cannot be deleted.

**Fatal flaws:**
- Make overlap between assignments and wipes impossible: serialize each suit's admission, drain, mode change and wipe under one lifecycle authority; then the independent active-state guards become unnecessary. Two simultaneous ExecStartPre checks can both pass, and a wipe's check can pass before a socket starts. Stop propagation for one observed running service does not establish atomicity across those transitions or prove that queued activations have drained. Do not wipe until the stop has completed and the run set is demonstrably empty, including after a timeout or failed stop.
- The release procedure has a mixed-version window. Rewriting unit files and reloading systemd while the socket is accepting allows a newly activated service to use the new template while the old driver still announces the old program list; the reverse mismatch is possible during rollback. Close admission and drain or stop the old driver and runs before switching the complete pinned release, then start the new lifecycle. Specify recovery from a failed deployment at each step.
- The outcome rule contradicts itself: it says NothingRan requires that no request byte reached the run, but also assigns NothingRan when a write fails before the whole request is written. A failed write can leave delivery uncertain, including when the complete request was delivered before an error was observed. Define a framing and execution point of no return; use StoppedPartway whenever execution cannot be ruled out. Test partial writes, write errors, service startup failure and a lost Finished.
- The fd-isolation claim is not established by testing only the program's initial descriptor list. The supervisor and all concurrent runs share suit-N's UID; the design relies on ptrace_scope and the actual process ancestry and dumpability rules to protect the connected fd and supervisor memory. Verify the deployed setting and adversarial cross-run access, including descendants and sibling runs, or put the protocol supervisor across a stronger user boundary. A successful ordinary /proc/self/fd test alone does not prove outcome integrity.
- A common socket path does not bind an allowed start to a particular assignment. Even after serialization prevents simultaneous modes, a late allow or an already queued connection can cross a mode transition and execute under the open sandbox. Define which assignment authorizes each start and reject or invalidate stale work as part of the lifecycle protocol; otherwise the claimed containment depends on an unstated logbook invariant.

**What holds:**
- A socket in a root-controlled directory removes the suit user's pathname-rebinding attack, provided ownership, permissions and provisioning remain enforced. The listener pidfd and MainPID confirmation can then go.
- An independent systemd cgroup per run can clean up descendants that remain in that cgroup. The spike supports the ordinary background-child case, not all teardown and activation races.
- Separating the logbook-trusted driver user from the suit user preserves the central trust boundary.
- Pinning the driver and run template to one immutable release can keep the advertised program list coherent once deployment transitions are serialized.
- Bounding concurrent work before connecting avoids intentionally burning allowed starts merely because the configured capacity is full.

**If RECAST, what to fold back:**
- Specify a single per-suit lifecycle state machine, its exclusive owner, crash recovery and the exact admission and drain barriers. Exercise simultaneous assignment, wipe, stop, queued activation, failed stop and restart on the deployed systemd version.
- Make deployment and rollback lifecycle transitions: stop admission, settle the old driver and runs, install and reload one pinned release, then reopen admission. Define what remains active after each failure.
- Specify request framing, write-error handling and the conservative outcome boundary. Include tests where delivery is ambiguous and where Finished is lost.
- Prove or strengthen protection of the connected fd and supervisor against same-UID adversarial processes; enforce the required kernel configuration and test concurrent runs.
- Bind work to an assignment generation or demonstrate an existing logbook guarantee that prevents stale allows from crossing assignments.
- Test saturation, disconnects and blocked input or output, and define what happens if a run cannot be drained. Resolve the capacity and verify the full sandbox and dependency set on syd before implementation.


## NoetherNullPointer's Design Strike

**Verdict:** RECAST

**Summary:** The conserved invariant is that a suit is assigned in one network mode at a time and a run lives only inside its assignment; the design still lets a run outlive its socket stop, and lets a wipe overlap a run that cannot be killed.

**Producer first:**  
- The `ExecStartPre` one-way guard exists to prevent both network modes’ runs from coexisting, which would run a program under the wrong sandbox. The producer is `trajectory_runner` starting the other socket while the first socket is deactivating and its run slice still has a unit. The guard checks only the other socket and `suit-wipe`, not `program-runs-suit-N.slice`. It can be made unable: make the guard also refuse while the slice has any active, activating or deactivating unit, or make the socket stop wait for the slice to drain.  
- The wipe’s slice stop exists to prevent deleting `/home/suit-N` under a live run. The producer is a run that survives the slice stop, e.g. a process in uninterruptible sleep, or a failed stop left in the slice. The design stops the slice but does not refuse if it remains active. A D-state process cannot be deleted, so the guard must refuse while the slice is still active after the stop.  
- The `MaxConnections=`/driver cap exists to prevent an allowed start being burned as `NothingRan` when the suit is full. The producer is the take loop submitting all takes at once and the driver writing `NothingRan` on a refused connect. It is removable: the driver queues and holds no more connections than the socket accepts. The design does this.  
- The `close_range`/`ptrace_scope` invariant exists to prevent the agent’s program forging an outcome on the driver’s wire. The producer is the program inheriting `program_start`’s socket fd. It is removable by pipes and `close_range`; the residual `pidfd_getfd` is blocked by `ptrace_scope` and cannot be removed without a third user. The design states it.  
- The `InstalledPrograms.read` check exists to prevent the driver announcing a program an untrusted user can modify. The producer is a writable programs folder. It is removable by making the folder root-owned and not writable; the check remains as defence in depth.

**Fatal flaws:**
- **Broken invariant: one network mode at a time** (`Assigning a suit`; `ExecStartPre` guard). The guard refuses while the other socket or `suit-wipe` is active, activating or deactivating, but not while `program-runs-suit-N.slice` still holds a run. When the old socket stops, `StopPropagatedFrom=` sends stop to its runs, but the socket can become inactive while a run is still deactivating, e.g. in uninterruptible sleep. The other mode’s socket can then start, and new runs can start in the same suit, so contained and open runs coexist. The sandbox mode is no longer unique.
- **Missing failure mode: wipe overlapping a run** (`Assigning a suit`; `Wiping`). Wiping stops `program-runs-suit-N.slice` as its first step, but does not refuse if the slice still has an active or deactivating unit. A run stuck in uninterruptible sleep can survive the stop; the wipe then deletes `/home/suit-N` while the run still uses it. `CollectMode=inactive-or-failed` only handles failed units, not active ones.
- **Under-specified privilege: wipe cannot stop the slice as written** (`Assigning a suit`; `suit-wipe@.service`). The current `suit-wipe@.service` runs as `User=%i`. Stopping a system slice needs root or polkit. The design does not show the privileged `ExecStartPre=+` step that actually stops the slice, so the claimed first step may fail.
- **Unstated assumption: the programs folder is readable by the driver** (`What the driver changes`). The driver leaves group `suit-N` and reads `.../programs`. If that folder is root:suit-N `0750`, the driver cannot read it. The design states it must be `0755`, but this is a new deploy requirement that must be enforced; otherwise the driver exits or announces no programs.
- **Configuration coupling: socket cap and driver cap** (`How many runs at once`). “One number, written by infra into both” is not a single source or runtime enforcement. If they drift, the driver connects past the socket cap and writes `NothingRan` for allowed starts. Generate both from one template value, or have the driver read the socket’s effective cap.
- **Unstated assumption: `suit-N` is not in `senders`/`readers`** (`The shape`). The run file has no `SupplementaryGroups=`, so the run inherits the user’s default supplementary groups. If `suit-N` is a member of `senders` or `readers` in `/etc/group`, the program can reach the logbook. Set `SupplementaryGroups=` explicitly to empty, and test it.

**What holds:**
- The core move: a root-owned socket in a root-owned `/run/program-start/` deletes the socket-rebinding producer. The pidfd/`MainPID` check, version-slice match, start race and the driver’s `suit-N` group membership go for a real reason.
- One unit per run with `KillMode=control-group` ends descendants that stay in the cgroup; the spike’s `sleep 1000` evidence supports it.
- `BindsTo=` the driver and `StopPropagatedFrom=` the socket give structural stop edges for the ordinary cases.
- The two-user boundary holds: the driver never runs agent code; the run never has the driver’s uid.
- The `close_range`/pipe invariant, with the `ptrace_scope` residual, is correctly stated and tested.

**If RECAST, what to fold back:**
- Extend the socket unit’s `ExecStartPre` guard to refuse while `program-runs-suit-N.slice` has any unit in active, activating or deactivating state; or make the socket stop job wait for the slice to drain before the socket is considered inactive.
- Keep/restore a wipe refusal: after stopping `program-runs-suit-N.slice`, refuse if any unit is still active or deactivating; do not delete the home until the slice is empty.
- Show the privileged step that lets `suit-wipe@` stop the run slice, e.g. `ExecStartPre=+/bin/systemctl stop program-runs-suit-N.slice`, or move that stop to `trajectory_runner`.
- Pin the programs folder to root:root `0755` (or a mode readable by `program-driver-suit-N`) and add it to infra’s deploy checks.
- Generate the socket `MaxConnections=` and the driver’s connection cap from one template value; add a startup check that the driver’s cap matches the socket’s effective cap, or have the driver read the socket unit’s value.
- Set `SupplementaryGroups=` explicitly to an empty value in the run template, and add a test that the run’s supplementary groups do not include `senders` or `readers`.

## Tesla, the Arc-Prophet's Design Strike

**Verdict:** RECAST

**Summary:** The root-owned socket is still the true note, and a burst of short programs is the frequency that shatters the assignment: each `Accept=yes` connection is a trigger, the new stop-edges turn that trip into a mass seal, and `NothingRan` then writes the lie into the logbook.

Tesla: "If you want the secrets of the universe, think in energy, frequency and vibration."

**Producer first:**
- *An allowed start sealed as never-run, or sealed as never-run after the bytes had already arrived* ("What the outcome means", "How many runs at once"). Harm: the take is finished and will not be run again, while the program only had to wait, or had already started. Trigger: `connect` or `write` fails. Producer: the driver's map from every pre-`Finished` failure onto `NothingRan`. **Removable.** While this driver is still up, a failed connect is a wait; a write that has put any byte on the socket is `StoppedPartway`. `NothingRan` remains only for a request of which this process wrote zero bytes while the suit is already being unassigned. The matched cap then stops being a correctness check.
- *The socket failing itself under a burst of short starts, and the stop-edges killing every run and both drivers* ("The shape", "A run lives only as long as its driver and its assignment"). Harm: a live assignment drops mid-effect and the logbook seals the takes. Trigger: connection rate. Producer: an `Accept=yes` socket left on systemd's per-connection trigger limit, whose failure state is a stop, which `StopPropagatedFrom=`, `PartOf=` and `BindsTo=` now follow. **Removable.** Pin `TriggerLimitIntervalSec=0` on both socket units. The driver's cap is the admission limit. This limiter is aimed at a stranger fork-bombing a machine through socket activation; the only client here is already our driver.
- *A program running in the wrong network mode, or during a wipe* ("Assigning a suit"). Harm: contained and open at once, or a delete of a home a run is still using. Trigger: a second start. Producer for two listeners: two socket units on one path. The second `bind` fails, so both listening is already impossible. The `ExecStartPre` guard **stays**, because the wanted answer is a loud refusal. `Conflicts=` between the two modes was measured, in today's `program-contained@.service` comment, to become a delayed start once a restart policy retried a refusal. Producer for a wipe overlapping a run: wipe is still "see the sockets inactive, then act", so a start in the gap is ours. **Removable.** `suit-wipe@` `Conflicts=` and `After=` both sockets, so the wipe's own start transaction stops them (and, through the stop-edges, their runs) before the delete. The inactive precondition goes.
- *A forged `Finished` from the child* ("The program never holds the connection"). Producer: the connected fd inherited across `exec`. **Removed** by `close_range` in the command parent, with the `/proc/self/fd` test as a witness. The parent's own stdout is a different producer and is still live (below).
- *The serving list or the executed bytes are not the release* ("What the driver changes"). Producer: whoever can write the programs directory. **Cannot remove.** That directory is the input. `ProtectSystem=strict` makes `suit-N` unable to be the writer. `InstalledPrograms.read` still meets a store root can leave writable.
- *A driver serving another suit's takes.* Producer: `DRIVER_NAME` and the logbook's `driver:` line, a second name that lives outside this unit. **Cannot remove.** A mismatch keeps exiting 78.

**Fatal flaws:**
- Make a false or merely-delayed `NothingRan` impossible ("What the outcome means"). The section states two rules that disagree: `NothingRan` only when no byte reached the run, and also `NothingRan` when the write fails before the whole request is written. A short write on a unix stream — the request is one line, and that line carries stdin, so it grows past `PIPE_BUF` — has already put bytes in the socket buffer. `program_start` can run them while the driver seals "did not run". Separately, `ECONNREFUSED` is one errno for three worlds: the socket unit is inactive, `MaxConnections=` is full, or a unit still `deactivating` (`TimeoutStopSec=15`, cgroup kill) is still holding a slot after the driver has already freed its own count. The two copies of the cap, written into the socket file and the driver environment ("How many runs at once"), are not one clock. A driver `Restart=on-failure` (today's `program-driver@.service`) makes the collision ordinary: `BindsTo=` is still killing the previous wave while the new life connects, and the refused takes are finished forever. While the driver is up, a connect that fails is a wait. Any byte written is `StoppedPartway`.
- Make a self-failing assignment impossible ("The shape"). On systemd 255, the version the spike ran, every `Accept=yes` connection is its own activation, and the manager's default trigger limit applies per connection (upstream `DefaultTriggerLimitBurst=200` in `2s`). This design never sets `TriggerLimitIntervalSec=`. The spike heard one `sleep 1000`, the one input that cannot strike this note. Short programs at the cap cross it: the socket enters the failed state, `StopPropagatedFrom=` ends the runs, `PartOf=` ends both drivers, and flaw 1 seals whatever connects afterwards. Pin `TriggerLimitIntervalSec=0` in the socket units so a later edit to the manager default cannot arm them. Confirm the live value on the VM with `systemctl show … -p TriggerLimitIntervalUSec -p TriggerLimitBurst` before calling the assignment survivable. I have not read this box's `systemd-system.conf` in this pass; the pin is the fix either way, and an upstream default of 200/2s is the blast.
- Make a two-release wire impossible ("A deploy during an assignment"). The sequence writes the files, `daemon-reload`s, then restarts the driver. A reload makes the next instance read the new template immediately; it does not bounce the listening fd, and it does not stop the old driver. Between those two steps the old driver is still the client and `program_start` is already the new binary: the claim that "a wire never spans two releases" is false for every start that lands in the gap, and `BindsTo=` then kills that chimera mid-effect. The open file still says it keeps today's network lines, and today's `program-open@.service` bind-mounts `/opt/intersyntactic-suits/current/units/open-resolv.conf`. That is a third `current` beside the two the fold thought it had named. Stop the socket first (one job: admission closes, runs die, `PartOf=` stops the drivers), then write, reload, and start the socket. A start that fails to arrive leaves the suit's socket stopped.
- Make a stray byte on the wire impossible ("The shape", "The program never holds the connection"). `StandardOutput=socket` means `program_start`'s stdout is the driver's connection. Today's runner held that fd privately and let stdio be the journal. Here a `print`, a panic formatter, or any library that writes stdout forges `Reported` / `Finished` from inside the trusted half of the split. The child invariant does not touch this. The first act of `program_start`, before the executor and before any log line: dup the socket to a private fd, move its own stdio off that fd, write protocol only on the private fd, and let `close_range` still drop the private fd before the program.
- Make a dead driver show the suit as unassigned, and write the driver unit's remaining lines ("Assigning a suit", "Who does what", today's `program-driver@.service`). `Wants=` starts the two drivers. It does not hold them. Exit 78 with `RestartPreventExitStatus=78`, or `StartLimitBurst`, leaves the socket listening and the assignment looking live while nobody takes. A two-way bond back onto a driver that also has `Restart=on-failure` fights itself (driver stop drops the socket, socket stop drops the driver, restart policy starts the driver again). One knob: the driver is `Restart=no`, and the unit an operator restarts is the socket. Spell the driver lines the run file already bothers to spell, or they will be dropped at generation: `SupplementaryGroups=senders readers` (leaving `suit-N` is the whole group change; without `senders` and `readers` the driver cannot reach the logbook), `ExecStopPost=` the `stopped` entry, `RestartPreventExitStatus=78`, `StartLimitIntervalSec=` / `StartLimitBurst=`, `TimeoutStopSec=60` (the `stopped` retries need it), `UMask=0077`, `LimitCORE=0`.
- Make the wipe's check unnecessary ("Assigning a suit"). "Requires both sockets inactive, then stops the slice" is still two claps. A start that arrives after the check and before `suit-wipe@` runs the program into the delete. `suit-wipe@` `Conflicts=` and `After=` both sockets, so stopping them is the wipe's start transaction; the slice stop stays for a unit still `deactivating`; the socket guard keeps treating `suit-wipe@` `activating` and `deactivating` as busy, so an assignment cannot start a socket back up under the wipe.

**What holds:**
- The listening socket in a root-owned `/run/program-start` (`DirectoryMode=0755`, `SocketUser=root`) deletes the rebinding producer. The spike heard `suit-1` fail to unlink it and `suit-2` fail to connect. The pidfd / `MainPID` check, the version-slice match, the 30s exit 75, and membership of group `suit-N` go with that producer for a real reason.
- One unit per connection, `KillMode=control-group`, and the spike's `sleep 1000` dying with the main process, is sound for descendants that stay in the cgroup. `Requires=` plus `StopPropagatedFrom=` was heard on 255: one socket stop ends the run. Per-suit files are required; `%i` on an `Accept=yes` instance is the connection id and `User=%i` exits 217.
- `program_start` taking its home from its own uid collapses `User=` and the home path to one source. The driver's suit comes from its own user name, and another suit's socket group refuses the connect.
- Two users still hold. No run is in `senders` or `readers`. The airlock never touches this socket. Shared-uid signals between runs of one suit remain the suit design's, as named.
- The programs directory stays a checked, root-owned store, and the executor's output caps and `NothingRan` / `StoppedPartway` split remain the mechanisms systemd does not replace.

**If RECAST, what to fold back:**
- In "What the outcome means": while the driver is running, a failed connect is a wait, not an outcome; any byte written is `StoppedPartway`; `NothingRan` is only a zero-byte request whose suit is already being unassigned. Say that `ECONNREFUSED` cannot separate "suit unassigned", "at cap", and "slot still held by a deactivating unit". The cap number stays infra's load call, open as it is, and it is no longer what keeps a take alive.
- In "The shape", on both socket units: `TriggerLimitIntervalSec=0`. Note the VM check of `TriggerLimitIntervalUSec` and `TriggerLimitBurst` on systemd 255, and that the spike's single long sleep did not exercise it.
- In "A deploy during an assignment": stop the socket, then rewrite, then reload, then start the socket. Name the open unit's `BindReadOnlyPaths` resolv.conf in the release directory, beside `ExecStart=` and `PROGRAM_START_PROGRAMS`.
- In "The program never holds the connection": `program_start` dups the socket off stdio before any other write, and protocol bytes go only on that private fd.
- In "Assigning a suit" / "Who does what": restarting the assignment means restarting the socket; the driver is `Restart=no`; list the driver lines above; `suit-wipe@` conflicts with both sockets and the inactive check goes.
- On the VM, one burst of short programs at the cap, one deploy while a take is in flight, and one driver process that exits 78 with the socket left behind. The single `sleep` did not hear any of these three.
## How round 2 was folded

Seven of the nine folds went in as the strike proposed them. Two went in
by a different mechanism, and round 3 should strike them as written:

- **Flaw 3, sibling runs.** In place of a `SystemCallFilter=` in the run
  file, `program_start` makes itself non-dumpable (`PR_SET_DUMPABLE` 0), so
  the kernel refuses `ptrace`, `pidfd_getfd` and `process_vm_*` into it
  from any same-uid process without `CAP_SYS_PTRACE`, whatever
  `ptrace_scope` says. The filter would also have taken `ptrace` from the
  agent's own programs. The stray-stdout half is folded as
  `StandardOutput=journal`, with protocol written on fd 0.
- **Flaw 4, the wipe.** The wipe keeps a loud refusal in place of
  `Conflicts=` on both sockets, which would quietly unassign an assigned suit.
  The check-then-act race is answered by the guards themselves: each unit
  is activating before its own `ExecStartPre=` runs and each guard counts
  the other's activating as busy, so at most one can pass (argued in
  "Assigning a suit", to be tested on the VM). The slice is added to both
  guards, and the wipe's slice stop runs as root.

Flaw 2 also gained a `Starting` line on the wire, `program_start`'s point
of no return, so `NothingRan` no longer depends on what a `write` can
prove. Flaw 6 is folded as the socket `BindsTo=` both drivers, with the
drivers `Restart=no`.

The late allow across a change of assignment goes to airlock-39, which is
now designing a go ruling for every program run.

## What the VM tests changed

All six tests ran on 17 Dec and passed after two corrections to the fold:

- **The drivers `BindsTo=` the socket, in place of `PartOf=`.** A socket
  that fails (its trigger limit) doesn't propagate a stop through
  `PartOf=` or `StopPropagatedFrom=`. The driver and the run in flight
  went on with nothing listening. Bound to the socket, the driver stopped
  and took the run with it. So the bond between the socket and its drivers
  goes both ways.
- **The connection moves to a private fd before anything else.** Writing
  the protocol on fd 0 failed with `EBADF`, because Dart's `stdin` closes
  fd 0 when its subscription ends. `program_start` copies fd 0 to a
  close-on-exec fd and points fd 0 at `/dev/null`, as round 2's Tesla
  first proposed.

The trigger limit's default on 255 is confirmed (200 in 2 s). The VM's
systemd couldn't start units fast enough to reach it, so it was shown
with a burst of 20.

## Changed since round 2, for round 3 to strike

The design was brought up to is_program_driver 0.11.0 and 0.12.0. New and
never struck: "What a stop or a kill records", "Files in and out", open
questions 4 to 6, and VM tests 7 to 9, which haven't run. Corrected: the
logbook, not the driver, refuses an allow from another trajectory; the deck
chief starts the sockets; the drivers' groups have their r4 names.
