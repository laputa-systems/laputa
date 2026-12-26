# Supervision Model

This describes how xinit keeps services running and why it is shaped this way.
[INIT.md](INIT.md) is the contract (commands, service fields, defaults); this
is the design behind the scanner, its state, and its control plane.

## The idea borrowed from s6

A pidfile written by a process that has already exited cannot be trusted. If
the daemon dies and the kernel recycles its pid, a reader reports a healthy
service that is gone, and `stop` signals whatever now owns that pid. At PID 1
that is a real hazard.

In s6 and runit, the supervisor process is the source of truth, not a pidfile.
The entity that knows whether a service is alive is always running and is the
same entity that owns and reaps the child, so state cannot go stale. xinit
takes that one idea and keeps the rest small.

## The scanner

`xinit supervise SERVICE` and `xinit scan [SERVICE|TARGET]` are one scanner.
It holds a set of `ServiceUnit`s (one for `supervise`; a target's services, or
a service plus its dependencies, for `scan`) and on every wakeup reconciles
each unit toward its desired state:

- A unit whose desired state is `up`, whose process is not running, and whose
  backoff gate has elapsed is (re)spawned.
- A service leader exit stops and reaps the remaining owned process group,
  then runs `finish()` and schedules a respawn or marks the unit stopped.
- Group cleanup can reap other units' children. The scanner reconciles those
  exits before starting replacements, so no sibling exit is lost.
- On `SIGTERM` or `SIGINT` the scanner stops its units in reverse dependency
  order, reaps the owned groups, and exits.

The stop timeout is a maximum TERM grace period. A service that exits promptly
is reaped before `finish()` without waiting for the whole allowance. Group
cleanup returns other child exits it consumed. A control request reconciles
those exits against sibling units before starting replacements. Whole-scanner
shutdown first marks every unit as wanted down, so it cannot schedule a
replacement, and then stops the last unit in start order that is still up.

Every unit reconciles against one start-of-pass snapshot, so gating reads
consistent dependency states regardless of iteration order. The scanner is
the only writer of the status JSON for the units it owns.

### Unit states

```text
pending -> starting -> running -> dead -> running ...
                   \-> stopping -> finishing -> stopped
pending -> failed -> running ...
```

- `pending`: not yet started; the first start waits for the dependency gate.
- `starting`: a oneshot's command or `start()` hook is running, or the service is
  spawned and waits for a `readiness: "notify"` byte or for its `ready()` hook to
  answer true.
- `running`: up (and ready, unless a readiness timeout promoted it; a promoted
  unit does not satisfy a dependent's `need`).
- `failed`: the last start did not succeed, the module does not load, the
  service has an unknown dependency or is part of a dependency cycle, or a
  `stop()` or `finish()` hook failed. It is retried on the restart policy's
  backoff, or waits for an operator when the policy declines or the unit was
  stopped.
- `dead`: the child exited and a backoff respawn is scheduled. Callers see
  `dead` so they can tell a unit awaiting respawn from one that is up.
- `stopping`: the service's `stop()` hook is running.
- `finishing`: the service's `finish()` hook is running after its child
  exited.
- `stopped`: down, either requested or because the restart policy declined.

### Backoff without blocking

Backoff is a per-unit `next_ms` gate checked on each pass, not a sleep. The
scanner sleeps in `unix.wait_pid1_event(timeout:, wake_fd:)` until the soonest gate and
wakes early on a signal, child exit, or control FIFO byte, so an idle tree does not spin and
backing one unit off never delays stopping or starting another. Units blocked
on the dependency gate are left out of that deadline. A unit that waits for a notify byte is
checked every 100 ms. A running hook wakes the scanner by exiting, and its limit is a deadline like
any other. The restart fields are in
[INIT.md](INIT.md#restart).

### Dependency gating and readiness

The gate and the readiness contract are in [INIT.md](INIT.md#scanner-and-control).
A gated unit stays `pending` and its wakeup comes from the dependency's own
transition, not from a timer.

## Control plane

While a scanner owns a run directory, `start`, `stop`, `restart`, and
`reload` post requests to its inbox instead of acting on the process
([INIT.md](INIT.md#scanner-and-control)). Without a scanner, the one-shot
`start` path records the child's kernel start time when available. Every status
read compares any recorded start time against the kernel: a pid that is gone,
or alive with a different start time (recycled), reconciles to `dead`. The
kernel start time is preferred over a signal probe, so an unprivileged operator
reads the same state as root and pid reuse is not mistaken for the service. A
signal probe is the fallback only when no start time is recorded, and it counts
`EPERM` as alive: a non-root reader cannot signal a root-owned service, and
that refusal is not evidence the service is gone. The scanner does not need
that check, because it clears a unit's pid the instant its child exits.

### Control ownership

A stop can carry an owner token (`xinit stop --owner TOKEN SERVICE`, request
text `down owner=TOKEN`), and a start can be conditional on it (`xinit start
--if-owner TOKEN SERVICE`, `up if-owner=TOKEN`). Tokens match
`[A-Za-z0-9_.-]{1,32}`. The scanner records the owner in
`${XINIT_RUN_DIR}/SERVICE.control` when it applies the stop. Every
unqualified `up`, `down`, or `restart` clears it, so a later operator command
always supersedes an earlier owned stop; `reload` leaves it. A conditional
start is checked and applied in the same scanner pass: if the recorded owner is
not the token, the scanner logs `xinit-control-skipped` and changes nothing.
A conditional start that applies also clears the owner, so repeating it is a
no-op. Qualified requests are created without replacing a queued request, and
fail with `xinit-control-busy` when one is pending, so they cannot erase an
operator command that has not been applied yet. Qualifiers need a running
scanner, and a new scanner clears every owner record. The client reports a
queued request, not its outcome; callers observe `SERVICE.json` and
`SERVICE.control`.

### Request credentials

The control path is a directory inbox, not a socket, so the request credential
is the inode owner the kernel records when the request is created. XSH exposes
`unix.connect_stream` for Unix socket clients but no server-side
bind/listen/accept primitive that reports `SO_PEERCRED`, so a socket control
plane cannot verify a peer without a new XSH primitive.

`${XINIT_RUN_DIR}` is root-owned and not group or world writable. The scanner
creates `${XINIT_RUN_DIR}/inbox` at mode `0700` beneath the run directory
descriptor, sets its group to `xinit-admin`, and only then widens it to `0770`;
an existing inbox is retightened the same way before it is widened. A newly
created inbox is therefore never writable by the group that owned its
umask-derived mode. The kernel
therefore permits creation only by root or a member of `xinit-admin`; a
non-member cannot place a request at all. The scanner opens each entry through `FsRoot.read_regular`, which refuses
symlinks in every path component and opens without blocking. It requires a
regular single-link file of at most 64 bytes and accepts it
only when the owner uid is 0 or resolves through the account database to a
current `xinit-admin` member. The file content is a verb with at most one ownership
qualifier; no field in it names a requester. The client writes through a hidden temporary name with mode
`0770`, group `xinit-admin`, then renames it, so a scanner pass never reads a
partial request.

The scanner creates a root-owned `wake` FIFO beside the inbox at mode `0600`,
sets its group to `xinit-admin`, then widens it to `0660`. Its parent directory
prevents group members from replacing it. Scanner and clients open it without
following symlinks, nonblocking and read/write, which keeps an idle FIFO from
reporting EOF. A client writes one byte after publishing its request; a full
FIFO already carries a wakeup. Each scanner pass drains one bounded chunk
before reading the inbox. The descriptor participates in the lifecycle wait,
so a group member needs no permission to signal the root scanner. Wake bytes
never select a service, verb, or identity. The scanner closes its descriptor
and removes its FIFO on return or error.

`chown` requires `CAP_CHOWN`, so a member cannot create a file owned by another
uid, and an unprivileged process cannot make a request appear to come from
root. Symlinks, directories, hard-linked files, oversized files, and unknown
verbs that are present when the entry is observed are refused rather than
followed. A refusal uses the typed
`xinit-control-refused` error, is logged with the observed uid; the root scanner stays alive. Accepted and refused requests
are logged to stdout and stderr respectively. Status, list, logs, and inspect
reads stay unauthenticated and unchanged.

The scanner atomically moves each request into a private processing directory
under the run directory before opening it. A replacement remains in the inbox
for a later pass. Retained claims are processed before new inbox entries after
an interruption, so an applied request may be replayed. A claimed directory is
refused and restored without replacement when possible; if its inbox name is
occupied, the directory is retained under a private hidden refusal name for
administrator attention, and the newer request can proceed. Other refused
entries are unlinked without following symlinks or traversing directories.

The request bytes and credential metadata come from the same open descriptor.
Replacing the directory entry after it is opened cannot change either the
verb being authorized or its owner. The read is bounded to 64 bytes even if
another process grows the file. A refused open uses a separate no-follow stat
only for diagnostics and deciding whether the entry can be removed; that
observation never authorizes a request.

Group members share write permission on the inbox. One member can therefore
unlink or replace another member's still-queued request, which is a denial or a
replay within the same four-verb service-control authority; it cannot change
which uid the scanner observes. Root's own requests, and requests from any
current member, carry that member's kernel identity rather than a claimed one.

The Linux x86_64 disposable control-wakeup fixture passes root and nonroot
member restarts of a steady service, member stop/start, a full wake FIFO,
nonmember refusal, and TERM cleanup across two scanner generations sharing a
run directory. Its signal-only counterfactual accepts root's restart but
leaves the nonroot member's restart queued beyond the four-second observation
bound. The native regression checks the client's wake byte, empty-channel draining,
FIFO permissions, and descriptor/path cleanup.

## The inittab engine

The PID 1 inittab engine (`spawn_entries` and `run_pid1`) is a second,
specialized scanner. It shares the backoff and respawn timing gate
(`spawn_due`) with the service scanner and keeps its own policy: ttys,
poweroff on exit, launch limits, flat respawn delay, the
`sysinit`/`wait`/`shutdown` phases, restart by exec, and
halt/poweroff/reboot.

Inittab entries are deliberately not synthetic `ServiceUnit`s. XSH has no
first-class closures, so a shared reconcile could not take the spawn mechanism
as a strategy; it would branch on inittab-only fields while the two engines
gate differently (raw-pid tracking versus a desired-state machine). Merging
them would complicate the service model and the boot-critical PID 1 tests for
deduplication alone.

## Lifecycle qualification

The [disposable guest driver](../tests/README.md) exposed two ownership failures
on Laputa `4af7664`. Killing a service leader left its descendant alive, so
replacement instances collided with the descendant's exclusive lock. Normal
scanner shutdown left exited leaders as zombies after the scanner returned.
The scanner now reaps those groups before discarding their ownership.

The reduced `crash` guest replay and
`test_crashed_leader_group_cleanup_precedes_finish_and_respawn` both reject the
original implementation. Both also reject a repair that invokes group cleanup
with an empty group list. The native replay uses installed Unix fakes and has
no fallback to live host operations.

The XSH-only replay also passes inside the actual x86_64 KVM self-hosting VM.
The canonical scanner reaps the same-group descendant before finish and respawn.
A private runtime copy with exactly one cleanup call changed to an empty group
list exposes `surviving-owned-descendant` for the same `crash` prefix. The VM
emits `LAP34_VM_OK` only after both cases clean up their owned groups. The
canonical source remains read-only throughout the negative qualification.

On Linux x86_64 in the existing `xsh-test` Docker image, the repaired scanner
passes seeds 1, 7, and 43 with six actions each under both SIGTERM and SIGINT.
The reduced `crash` and `restart` replays also pass both signals. The guest
checks real descendants, service exclusivity, a foreign process's identity,
readiness success and failure, restart count, finish hooks, reverse shutdown,
and absence of surviving groups or zombies.

These checks use the supplied fixed XSH tools from `xinit-optional-condition`,
whose source base is `7261b04208fb16bb061c346c47259c8d0de76712`. Unfixed
`f286c59e4` and pre-Deser `7577228454b70be816066fe20d97443dd05dae11` fail
compiling unchanged xinit before any guest lifecycle assertion.

Further qualification below covers namespaced PID 1 dispatch, controlled
startup and finish interruptions, bounded reduction, and test-switch separation.
SIGKILL of the scanner, disk power loss, and other targets retain independent
limitations.

## Service configuration qualification

`service_from_record` remains the single normalization boundary. It rejects
unknown fields, conflicting log declarations, missing required fields, explicit
null, invalid names or variants, negative ranges, and invalid dependency lists.
The graph check rejects duplicate identities, missing dependencies, and cycles.
`inspect` and `start-plan` render that same normalized `Service`; they never
render the command's argv or environment.

The pre-change implementation accepts the malformed `typo: true` declaration.
The kept regression rejects it before creating runtime state. Native coverage
includes malformed shapes and values, graph failures, normalized defaults,
and read-only output.
All six installed service modules and `docs/demo-service.xsh` pass production
`xinit check` without declaration changes.

The Linux x86_64 disposable guest's seed 1 passes six lifecycle actions under
both SIGTERM and SIGINT after checking malformed declarations, redacted
inspection, and ordered planning. Those read-only commands leave runtime paths
and worker events absent. The proof uses the same supplied fixed XSH tools as
the lifecycle qualification above. Executable service modules retain their
trusted module-level effects; no inert external-data format is introduced.

## Test-control qualification

Inittab launch delay and launch limit now enter through one typed
`InittabPolicy`, using nonnegative CLI values rather than test environment
variables. Test controls require the single non-PID1 opt-in and are disabled
for actual PID 1. Native regressions cover policy range rejection, retired environment overrides, inert fake-PID
controls, and rejection of the retired non-PID1 alias.

The production scanner passes guest seed 7 under SIGTERM and SIGINT with
`XSH_UNIX_DRY_RUN=1`, `XINIT_TEST_FAKE_PIDS=1`, and `XINIT_TEST_MAX_EVENTS=0`
present but no opt-in. It stays alive, and control requests queue to the live
scanner rather than taking the direct process path.

The fake-PID adapter remains explicitly test-controlled. A minimal native
probe confirms that installing `test.mock` for `process.kill` does not dispatch
that mock: signal 0 on an absent PID still returns an error and records no call.
The adapter is confined to explicitly opted-in native fixtures.
No XSH source or runtime provider was changed.

## Pure restart policy qualification

The existing spawn, dependency, deadline, and delay helpers retain one owner.
A private pure `restart_delay` selects the stable-after delay from immutable
service settings and explicit current-delay and time observations. It reads no
clock. Backward observations preserve the current delay rather than resetting it.

Capped delay escalation now checks the cap before multiplication. The old
helper overflows for the valid delay 4611686018427387904 and cap
9223372036854775807 instead of saturating. The retained regression fails on
that implementation and passes with the cap-first calculation. Uncapped integer
overflow continues to fail explicitly.

Native tables cover the stable-after boundary, retry saturation, zero delay,
required and optional dependency gates, first-start-only gating, backward time
observations, and invalid input. A compile-negative probe rejects a hidden
`time.now()` in the pure selector. Test-owned source renames the CLI entry before
calling the actual private helpers, with an exact-entry assertion that fails
before execution if the entry changes. There are no new exports, policy types,
callbacks, or production test switches.

Production guest seed 1 passes six actions under both SIGTERM and SIGINT with
the existing ownership and poisoned-environment checks. Clock-source
qualification follows below.

## Elapsed clock qualification

XSH's authored `time.monotonic` contract specifies nanoseconds, a process-local
opaque origin, and non-backward progress. Its native implementation uses a
process-local `OnceLock<Instant>`. xinit now converts those samples to milliseconds
at one private boundary for all six former elapsed wall-clock reads. Calendar
state and saved kernel process-start identity remain separate.

Native conversion and sampler-bracketing tests reject a mutation that returns
wall epoch milliseconds. Explicit observations cover readiness timeout, restart
deadlines, and fresh zero-origin state. Production Docker replay
`crash,scanner-restart,timeout-ready` passes both shutdown signals, including
replacement of the scanner while retaining its run directory. No process-local
deadline is serialized. The guarded fixture passes in the actual x86_64 KVM
self-hosting VM: forward and backward wall steps preserve readiness, restart,
and forced stop budgets; cleanup restores the guest wall clock. The supervisor
acknowledges QMP stop before the resume marker, pauses three host seconds, and
acknowledges continue. Around the fixture's two-second sleep, the guest reports
2001 monotonic milliseconds and 2000 wall milliseconds. This backend excludes
the host pause from those guest clock deltas; other backends remain unqualified.

## Controlled interruption qualification

A startup interruption exposed another lifecycle defect: shutdown called stop
and finish for a dependent that never started. `kill_unit` now skips units with
no owned PID and no active logical state. The kept native regression fails on
the previous implementation and passes with that guard. It preserves cleanup
for running oneshots whose process has already exited.

The full native suite passes 35 tests without skips. Real Docker cases pass
SIGTERM and SIGINT at the scanner ownership/startup barrier and while a finish
hook is held. The hook returns before shutdown completes. Namespace census
rejects surviving tasks and zombies, including children without birth records.
Fixed seeds 1, 7, and 43 pass six actions each with both shutdown signals.
The descendant now closes its inherited readiness notifier, so the explicit
`close-ready` replay exercises genuine pipe closure.

Actual namespaced PID 1 passes HUP, USR1, USR2, INT, and TERM dispatch. HUP execs
the restart hook as PID 1. The other signals reach the correct halt, poweroff,
or reboot syscall and return its distinct EPERM diagnostic. Containers have
zero effective capabilities. Lifecycle hooks independently verify that owned
leaders and descendants were reaped first. Actual PID 1 ignores poisoned test
overrides and never writes the forbidden action-log file.

With an intentionally broken empty-group cleanup, the automatic reducer starts
from `restart,crash,stop-start`, observes prefix `restart,crash`, and reduces it
to `crash` in two trials. The empty replay passes. Phase `term` and invariant
`duplicate-service` remain identical. Reduction permits at most eight trials
within a shared 120-second trial budget and rejects infrastructure failures.
The candidate is restored after this negative qualification. No production
manager, service schema, dependency, or XSH runtime change is introduced.

## Open work

- Notify readiness is polled on a bounded 100 ms cadence; surfacing it as a
  `wait_pid1_event` event would remove the poll.
- Dependency-triggered restart (restarting a dependent when a `need`
  dependency goes down) is not done, matching first-start-only gating.

## Non-goals

Deliberately not borrowed, to keep xinit small and inspectable:

- **s6-rc offline compilation.** xinit resolves dependencies at runtime from
  service files, which is more inspectable for a small system.
- **execline.** XSH already gives structured, no-shell-string execution at
  PID 1.
- **A separate logging service layer (runit-style `log/` dirs).** xinit owns
  log capture in-process. Rotation and retention extend the built-in log path
  rather than adding a per-service logger to wire by hand.
- **Socket activation.** A systemd concept, not an s6 one, and out of scope.
