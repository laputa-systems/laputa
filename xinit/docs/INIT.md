# XSH Init

`xinit` is a pure XSH init and service supervisor script, installed as
`/usr/bin/xinit` with `/init` linking to it. Inittab commands, boot and
shutdown hooks, and service modules are ordinary XSH or executable commands.
PID 1 mechanics live in `xinit.xsh` and the XSH `unix` and `linux` module
APIs it calls; `xsh --pid1` is not supported.

This is the contract for inittab authors and service authors. The
[supervision model](SUPERVISION.md) explains the design behind the scanner, and the
[boot chain](../../docs/BOOT.md) shows what runs before and after it on an installed system.
The command list is in the [README](../README.md); `xinit help` prints it.

## Paths

With no argument, `xinit` runs as PID 1 on the inittab named by
`XSH_INIT_INITTAB`, default `/etc/inittab`. It refuses to run unless
`getpid() == 1`. The typed inittab execution policy accepts `--respawn-delay-ms N` (default 1000)
and `--launch-limit N` (default 0, unlimited). Both are `UInt` values. They apply
to respawn entries; the inittab line format is unchanged. Legacy
`XSH_INIT_TEST_MAX_RESPAWNS` and `XSH_INIT_TEST_RESPAWN_DELAY_MS` are ignored.

- `XINIT_SERVICE_DIR`, default `/usr/lib/xinit/services`.
- `XINIT_RUN_DIR`, default `/run/xinit`.
- `XINIT_LOG_ROOT`, default `/var/log`.

## Inittab

Each non-empty line is `id:runlevels:action:command`. `runlevels` is parsed
for compatibility and ignored. `command` is split with XSH argv parsing, so
quotes and escaped spaces work.

- `sysinit`: run synchronously before services.
- `wait`: run synchronously after `sysinit`.
- `once`: start once and do not restart.
- `respawn`: supervise with a flat launch delay.
- `poweroff`: start once; when it exits, stop owned process groups and power off.
- `restart`: exec on the restart lifecycle.
- `shutdown`: run synchronously on halt, poweroff and reboot, after every other process has stopped.

Lifecycle signals: `SIGHUP` restarts, `SIGUSR1` halts, `SIGUSR2` and `SIGINT`
power off, `SIGTERM` reboots. Child exits are drained before lifecycle signals.
On Linux `xinit` becomes the child subreaper. Halt, poweroff, and reboot stop the
owned process groups, then send `TERM` and, to what is left after at most 2 seconds,
`KILL` to every remaining process. Only then do the `shutdown` entries run, so no
process, such as the shell of a user who is logged in, holds a filesystem they
unmount.

```text
::sysinit:/usr/lib/init/rc.boot
::restart:/usr/bin/xinit /etc/inittab
::shutdown:/usr/lib/init/rc.shutdown
ttyAMA0::poweroff:/bin/xshi --no-config
tty1::respawn:/bin/getty 38400 tty1
```

The serial console is `ttyAMA0` on aarch64 `virt` (PL011) and `ttyS0` on
x86_64. Example hooks: [boot](minimal-rc.boot.xsh),
[shutdown](../../packages/baselayout/files/rootfs/usr/lib/init/rc.shutdown).

A failing `sysinit` or `wait` entry ends PID 1, so the kernel panics instead of
starting sessions on a system that did not finish booting. After those phases PID 1
logs a failure as `xinit-failure: step=STEP MESSAGE` and goes on: an entry that
cannot be started is tried again after the respawn delay, and a failing `shutdown`
entry does not stop the later entries or the final halt, poweroff or reboot. If no
`restart` entry can be executed, PID 1 starts its entries again. `rc.shutdown` runs every
hook, unmount and sync whatever an earlier hook returned, then exits with status 1 if
a hook failed.

## Services

`xinit start demo` and `xinit supervise demo` load
`${XINIT_SERVICE_DIR}/demo.xsh`. Each file exports one `service` record; see
[demo-service.xsh](demo-service.xsh), and `packages/*/service.xsh` for the
installed ones. `xinit check` validates the files and the dependency graph.

`service_from_record` in `xinit.xsh` constructs the normalized `Service` used
by validation, planning, and execution. Unknown fields are errors at the top
level and inside `dependencies`, `restart`, `log`, `resources`, `run_as`, and `confine`. Supplying
both `logging` and `log` is an error. A present field must have its declared
type. Explicit `null` never selects a default.

`name` and `command` are required. Names, targets, and dependency names must
match `[A-Za-z0-9][A-Za-z0-9_.-]*`. A service cannot depend on itself. Duplicate
names within a list, duplicate service identities, and dependencies appearing
in both `need` and `uses` are errors. All entry points reject invalid service
values before application. `check` also rejects missing dependencies and cycles.

| Field | Meaning |
|---|---|
| `name`, `command` | Required service name and typed `Command`. A `start()` hook still requires a command declaration. |
| `kind` | `longrun` (default), `oneshot`, or `scripted`. Other values are errors. |
| `targets` | Targets selected by `boot [TARGET]`; defaults to `[]`. The boot command defaults to target `boot`. |
| `dependencies` | `need`, `uses`, `after`, `before`. |
| `restart` | `mode`: `always`, `on_failure`, `never`; default `on_failure` for `longrun`, `never` otherwise. `delay_ms`, `max_delay_ms`, `stable_after_ms`. |
| `readiness` | `"auto"` (default), or `"notify"` for a longrun. |
| `ready_timeout_ms`, `stop_timeout_ms` | Defaults 5000 and 200. |
| `stop_scope` | `"tree"` (default) or `"group"`: [what a stop ends](#process-ownership). |
| `hook_timeout_ms` | How long a `stop()`, `finish()` or `reload()` hook may run. Default 10000. |
| `logging` | `"append"` (default) or `"off"`. |
| `log` | `{mode, max_size, keep}`; `mode` is required and must be `"append"` or `"off"`. Conflicts with `logging`. |
| `resources` | `{cpu_max: N}`. |
| `run_as` | `{user, group, supplementary_groups}`: the [identity](#identity) `command` runs under. Default: xinit's own, root. |
| `confine` | `{read, write, network}`: the only paths [`command` can reach](#confinement). Default: no limit. |

Timing values, log size and retention, and CPU percentages must be nonnegative.
`restart.max_delay_ms` must be zero or at least `restart.delay_ms`. Zero retains
its documented meaning for uncapped backoff, immediate restart, and disabled
rotation. Defaults apply only when a field is absent.

`xinit inspect SERVICE` prints normalized JSON with the module's source path.
The entire command, including argv and environment, is replaced by `"redacted"`.
`xinit start-plan SERVICE` prints the same records in dependency start order.
These commands and `check` do not launch services or write runtime state.
Executable availability, log permissions, and cgroup permissions remain
execution preconditions checked when a service starts.
Service modules are trusted executable XSH: loading them can run module-level
effects. Inspection does not confine or make module evaluation inert. There is
one module per service and no additional configuration layering or merge order.

A module may also export lifecycle procs. `start()` and `stop()` replace the
default spawn and stop, `reload()` replaces the `SIGHUP`, `ready()` gates
dependents, `status()` appends text to the `status` line (a failing hook appends
`status-error=MESSAGE` and the command still succeeds), and `finish()` runs after the
instance exits, on a clean stop or a crash, while the unit reports
`finishing`. The scanner does not call stop or finish for a pending unit that
never started, or repeat finish after an already processed crash. A completed
oneshot remains a running logical unit until stopped. Signatures are in
`ServiceFile` in `xinit.xsh`.

Every hook except `status()` runs in its own process, which xinit starts as `xinit hook STEP
SERVICE_FILE` in its own process group. It writes to the console of the scanner or command that
started it. `XINIT_SERVICE_PID` holds the PID of the service's process, or `0` when it has none. A
service's process is not a child of its hooks.

The scanner keeps working while a hook runs. `stop()`, `finish()` and `reload()` each have
`hook_timeout_ms` to end; after that they get `TERM`, which also ends the program a hook waits for, and
`KILL` after `stop_timeout_ms`. `start()` and the command of a oneshot have no
limit: the unit stays `starting`, and `xinit stop` ends it. A oneshot therefore starts beside
others, and only `need`, `uses`, `after` and `before` order it.

### Test controls

`XINIT_TEST_ALLOW_NON_PID1=1` is the only non-PID1 test opt-in. It enables test
controls only when the process is not PID 1. Actual PID 1 ignores every test
control, even when that opt-in is set. Control-plane authorization is always
root:`xinit-admin` for a process running as root, including the non-PID1
production scanner, whatever the opt-in says. Only an unprivileged fixture
process with the opt-in owns its control plane by its own euid and the run
directory's group, because it cannot create root-owned directories. No environment variable installs XSH's
native Unix or Linux fake providers.

The remaining explicitly controlled fields are:

- `XINIT_TEST_FAKE_PIDS`: preserves fake saved PIDs, bypasses live scanner
  detection, skips the session sweep and the scanner wake, and selects a
  synthetic cgroup label for native fixtures.
- `XINIT_CGROUP_ROOT`: the directory for service cgroups, in place of `/sys/fs/cgroup/xinit`. Under
  `XINIT_TEST_ALLOW_NON_PID1`, services get cgroups only when it is set.
- `XINIT_TEST_MAX_EVENTS`: bounds scanner events for native fixtures.
- `XINIT_TEST_XSH`, `XINIT_TEST_SCRIPT`: name the interpreter and the xinit script that run hooks, for a
  fixture whose own process is neither.
- `XINIT_TEST_EXIT_WHEN_IDLE`: returns when a bounded inittab fixture is idle.
- `XINIT_TEST_FAST_SHUTDOWN`: skips the owned-group TERM grace in an inittab fixture.
- `XINIT_TEST_SKIP_FINAL_CLEANUP`: omits the Linux-wide cleanup in an inittab fixture.
- `XINIT_TEST_ACTION_LOG`: records the selected final action instead of invoking it.

Those fields are inert without the opt-in. The old `XSH_UNIX_DRY_RUN`,
`XSH_INIT_TEST_ALLOW_NON_PID1`, `XSH_INIT_FAST_SHUTDOWN`,
`XSH_INIT_FINAL_CLEANUP`, and other `XSH_INIT_TEST_*` controls are ignored.
The production `XSH_INIT_INITTAB` path setting remains supported.

The explicit fake-PID adapter remains necessary because the qualified XSH fake
provider cannot supply fake-aware `process.kill(..., signal: "0")`, process
start identities, or scanner liveness. Its `test.mock` dispatcher currently
supports DNS and networking, not those process operations. Removing that adapter
requires a qualified XSH observation primitive; it is not a production fallback.

### Dependencies

- `need`: required; `start SERVICE` starts them first and aborts on failure.
- `uses`: optional; a start failure is tolerated. Named `uses` because `use`
  is an XSH keyword.
- `after`, `before`: ordering only.

The built-in facility names `coldplug`, `logger`, `net`, `dns`, and `firewall` need no
service file. Any other dependency must resolve to a service file. `check`, `start`
and `boot` refuse a graph with a missing dependency or a cycle; `scan` starts it
without the services at fault (see [Restart](#restart)). `boot` starts all services declaring the
target. `stop` refuses while running services `need` the target, unless a
scanner owns the run directory.

### Scanner and control

`supervise SERVICE` and `scan [SERVICE|TARGET]` are one scanner. `supervise`
holds one unit; `scan` holds a target's services, or a service and its
dependencies. The scanner owns and reaps its children, writes their status
JSON, and on `SIGTERM` or `SIGINT` stops them in reverse dependency order.
When a service leader exits, the scanner stops [what the service still
owns](#process-ownership) before `finish()` and respawn. Scanner shutdown does the same before
returning. Cleanup allows up to `stop_timeout_ms` for TERM, then up to 2 seconds after KILL. The unit moves on
as soon as everything ended. What survives that bound produces an `XinitError.Cleanup` error, which ends the scanner.

The scanner never waits in place for this. Until everything has ended the unit reports `stopping`, also after a
crash, and the scanner keeps answering requests and restarting other units. A child exit or the deadline wakes it. A
request for a `stopping` unit is applied once the stop is over.

PID 1 starts every `respawn` inittab entry, gettys included, as the leader of
a new session. When that leader exits, PID 1 sends TERM to every live process
group in its session, waits up to two seconds while TERMing groups that appear
meanwhile, and then KILLs and reaps what remains, in at most ten rounds. It
sweeps before it respawns the entry, so a SIGKILLed scanner's workers stop
before a new scanner starts them again. The session ID needs no record, so a
worker spawned just before the scanner died is found too. Shutdown sweeps each
respawn session after stopping the inittab groups. Three limits remain. A
process that calls `setsid` leaves the session and escapes the sweep, unless it
belongs to a service, whose cgroup the next scanner ends. Services
that a console login starts directly with `xinit start` share that getty's
session, so they are stopped when the getty respawns. On Linux, a process
group number can be reused between listing and signalling once PIDs wrap;
Asterinas never reuses PIDs.

While a live `${XINIT_RUN_DIR}/scanner.json` marks a scanner,
`start`/`stop`/`restart`/`reload SERVICE` post a request to
`${XINIT_RUN_DIR}/inbox/SERVICE` instead of acting, and the scanner applies it
on its next pass. A root-owned `${XINIT_RUN_DIR}/wake` FIFO, mode `0660` and
group `xinit-admin`, wakes that pass when the client queues a request. The
scanner owns its nonblocking descriptor and removes the FIFO on exit. Wake
bytes carry no authority; the opened request file supplies the credential.
Without a scanner, `start` and `stop` act directly.

The scanner creates and owns the control plane. `${XINIT_RUN_DIR}` is owned by
root and is not group or world writable. `${XINIT_RUN_DIR}/inbox` is created at
mode `0700` beneath the run directory descriptor, given the `xinit-admin` group,
and only then widened to mode `0770`. `xinit-admin` is a reserved group defined
by baselayout. A request is a regular single-link file of at most 64 bytes,
owned by the requester and carrying exactly one of `up`, `down`, `restart`, or
`reload`; `down owner=TOKEN` and `up if-owner=TOKEN` are the only qualified
forms ([supervision](SUPERVISION.md)). The client creates it with mode `0770` and group `xinit-admin` through
a hidden temporary name, then renames it into place.

The scanner accepts a request only when the file owner uid is 0 or a current
member of `xinit-admin` (primary or supplementary group), resolved from the
account database at scan time. The content never supplies an identity. A
request from anyone else is refused with the typed `xinit-control-refused`
error, logged, and removed; the scanner keeps running. Every accepted request is
logged as `xinit-control accepted service=SERVICE uid=UID verb=VERB`; every
refusal is logged as `xinit-control-refused ... uid=UID reason=...`. A planted
symlink or FIFO is refused from its `lstat` as a non-regular entry and is not
followed or opened. The bounded request read and credential metadata come from
the same opened file through `FsRoot.read_regular`, so replacing its name
cannot substitute the authorized object. The
scanner marker records its pid and kernel start time, so a non-root operator
detects a live scanner from `/proc` rather than by signalling a root process.
Status, list, logs, and inspect reads do not require control authority and are
unchanged.

A scanner gates each unit's first start. A `need` dependency must be
`running`; `uses` and `after` dependencies may also be `stopped` or `failed`. Dependencies
outside the scanned set impose no gate. Respawns are not re-gated, and a
dependency crashing does not stop a running dependent.

### Restart

A start that fails, such as a oneshot that exits nonzero or a command that does not
exist, makes the unit `failed`. The scanner prints
`xinit-start-failed: service=NAME MESSAGE` and keeps running the other units; only
units that `need` this one stay `pending`. The start is retried with the delays
below when `restart.mode` is `on_failure` or `always`. Otherwise the unit stays
`failed` until `xinit start` or `xinit restart`.

A broken module or hook is contained to its own unit in the same way. The scanner prints
`xinit-STEP-failed: service=NAME MESSAGE` and keeps every other unit running:

| `STEP` | What failed | The unit afterwards |
|---|---|---|
| `load` | The module does not load, or its declaration is invalid | `failed`. Its targets are unknown, so every `scan TARGET` reports it. `xinit start` loads it again. |
| `load` | The service names an unknown dependency, or is part of a dependency cycle | `failed`, without its dependencies: services ordered after it still start, and services that `need` it stay `pending`. `xinit start` checks it again. |
| `finish` | `finish()` after an exit | `failed`, and retried like a failed start; after `xinit restart` it starts again. |
| `stop` | `stop()` | The service is stopped as if there were no hook. `failed` after `xinit stop`; `xinit restart` starts it again. |
| `reload` | `reload()` | Still `running` with the same process. |

A hook fails when it returns an error, exits with a nonzero status, ends with a runtime error or
exceeds its limit. A `ready()` that returns an error counts as not ready yet. One that ends its process is
reported as `xinit-ready-failed` and is not asked again, so the unit runs into its readiness timeout.
A hook that is no longer wanted gets `TERM`, and `KILL` after `stop_timeout_ms`. An owned process that survives
cleanup ends the scanner.

After a crash the scanner waits `delay_ms`, doubles the delay on each further
crash up to `max_delay_ms` (`0` is uncapped), and resets it to `delay_ms` after a
run of at least `stable_after_ms`. `delay_ms: 0` restarts immediately. A unit
awaiting respawn reports `dead`.

Elapsed readiness, backoff, and inittab gates use monotonic milliseconds from
the current process. XSH supplies process-local monotonic nanoseconds, converted
once at the private clock boundary. No deadline or elapsed origin is persisted.
A new scanner initializes fresh gates from its command and inbox rather than
reusing an old process's deadlines. Saved process-start identity remains a
separate kernel observation.

After a VM pause, reconciliation follows the guest monotonic clock. An expired
gate is due on resume; a clock that excludes the pause retains its remaining
budget. No host-duration accounting is assumed. The qualified x86_64 KVM guest
excludes a three-second host QMP pause from its observed elapsed clock delta.

### Readiness

By default a longrun is ready once spawned, or, if it exports `ready()`, when
that returns true within `ready_timeout_ms`. One process per start asks `ready()`
every 100 ms until it answers true, so a hook that stays false or hangs never
stalls the scanner, rescue or login. `xinit start` without a scanner waits for
that process. With `readiness: "notify"` the scanner passes a pipe whose fd
number is in `NOTIFY_FD`; the unit is `starting` until the service writes any
byte to it. A service that closes the pipe without writing counts as silent. On
timeout the unit becomes `running` with `ready` false and the scanner prints
`xinit-readiness-timeout: service=NAME timeout_ms=MS`. `status` and `list`
report readiness.

Four levels stay distinct, and only the first three are ever reported:

| Level | Where it shows | Meaning |
|---|---|---|
| Process running | `state`, `pid` | The leader was spawned and has not exited. |
| Ready | `ready` | The notify byte arrived or `ready()` returned true: the service says it can serve, for example that its socket is bound. |
| Configured | `status()` text such as `lease=bound` | The service's own state, read by its `status()` hook. |
| Reachable | never | Nothing here checks that the Internet or a remote host is up. |

`need` waits until the provider is `running` and ready. A provider whose
readiness timed out does not satisfy `need`, so a dependent that has not
started stays pending; `uses` and `after` wait only for `running`, `stopped` or `failed`. A
service file named `coldplug`, `logger`, `net`, `dns` or `firewall` is an ordinary service
and takes precedence over the built-in facility of that name; without such a
file the name resolves to nothing and gates nothing.

### Process ownership

Each longrun starts inside its own cgroup, `/sys/fs/cgroup/xinit/SERVICE`, which `status` reports. The
process joins it before the program runs, so every descendant is in it, whatever session or process
group it moves to. When the service stops or its leader exits, xinit sends `TERM` to all of them, kills
what is left after `stop_timeout_ms` and removes the cgroup. A scanner also ends the cgroups its own
services left behind when an earlier scanner was killed.

`stop_scope: "group"` limits all of this to the leader's process group. A login server needs it: the
sessions it started must outlive its restart. Its cgroup stays until the last of them ends.

`rc.boot` mounts the cgroup v2 hierarchy. Where there is none, or it is read-only, the service owns only
its process group, a descendant that leaves the group escapes, and each start prints
`xinit-cgroup-unavailable: service=NAME REASON`. Hooks and oneshots own their process group only.

### Stop and reload

Without a `stop()` hook, stop sends `TERM` to [what the service owns](#process-ownership), then
`KILL` after `stop_timeout_ms`. What a `stop()` hook leaves running in the service's cgroup ends the same way. `reload` runs `reload()` if exported, otherwise
sends `SIGHUP` to the saved process group; it does not change state.

### Logs

Append logging is owned by `xinit`: stdout and stderr go as raw combined bytes
to `${XINIT_LOG_ROOT}/SERVICE/current` (directory `0755`, file `0600`). `logging: "off"`
disables capture and shows as `log=none` in status.

A log never keeps a service from starting. If the file cannot be created or
opened, or its filesystem has less than 64 KiB free, the service runs with
`/dev/null` as its output until its next start, because many programs end over a
message they cannot write. `xinit` then writes `xinit-log-unavailable:
service=NAME REASON` to its own output, or to the kernel's log if it has none, where
`dmesg` shows it. A disk that fills up while a service runs can still end the
service, which then starts again without its log.

Stdout is the only channel a service has: it should write one line per record
and never send its own diagnostics to a syslog socket. The file is opened
`O_APPEND` before the spawn, so each write lands at the current end. Rotation is
copy-then-truncate, at service start and on every scanner pass once the file
reaches `log.max_size` (default 1 MiB, `log.keep` copies, default 3): the
content is copied to `current.1`, older copies shift up, and `current` is
truncated in place. The service keeps writing to the same inode, which is why a
live writer is undisturbed. A removed `current` is not noticed by `xinit`: the
service keeps writing to an unlinked inode without an error, so a service that
cares must watch its own output (`syslogd` does, and exits so the supervisor
reopens the file). The reference modules [syslog-service.xsh](syslog-service.xsh)
(service `logger`) and [dhcp-service.xsh](dhcp-service.xsh) (service
`dhcp-IFACE`) show a longrun with `readiness: "notify"`, `restart.mode:
"always"`, a `stop_timeout_ms` of 2000 and a `status()` hook.

`current` rotates to `current.1` and shifts older copies up to
`current.<keep>` when it reaches `max_size` bytes; defaults are 1 MiB and 3.
`max_size: 0` disables rotation. Rotation runs before each start and, under a
scanner, each pass by copy-truncate, so a write between copy and truncate may
be lost. There is no compression or timestamping. A failed rotation degrades
instead of failing its caller: the current file stays in place, a partial copy is removed, a service
still starts, and the scanner stays alive to retry on the next pass. Log
pressure itself stays visible at the writers (a syslog receiver counts its
blocked and failed sinks) rather than in the supervisor.
`tests/integration/log_pressure.xsh` proves this on Linux with an unprivileged user namespace: it fills a tmpfs log volume, shows the service starting degraded with the log intact, kills the writer so scanner passes re-enforce the cap, and shows rotation resuming after space is freed.

### Event log

The scanner appends one JSON object per line to `${XINIT_LOG_ROOT}/xinit/current` when a service changes,
so `xinit logs xinit` answers why. It is separate from what services print. It rotates at 256 KiB with
three copies, so it never takes more than about 1 MiB. No service can be called `xinit`.

| Field | Value |
| --- | --- |
| `format` | `xinit-event-1` |
| `boot_id`, `scanner_pid` | which boot and which scanner |
| `monotonic_ms`, `wall_ms` | time since the kernel started, and the wall clock, which can step |
| `service` | the service, or `""` for `scan` and `shutdown` |
| `event` | see below |
| `detail` | the verb of `requested`, the `status N` or `signal N` of `exited`, the step of `failed` |
| `state`, `pid`, `restarts` | the service after the change |
| `retry_ms` | the wait before the next start, or `null` when there is none |

| Event | Meaning |
| --- | --- |
| `scan`, `shutdown` | the scanner started, or was told to stop everything |
| `requested` | an accepted control request, before it is carried out |
| `started` | the command or the start hook runs; `state` is `starting` while readiness is awaited |
| `ready`, `readiness-timeout` | the service is ready, or counts as running without having said so |
| `exited` | the command ended by itself |
| `failed` | the start or a hook failed |
| `stopping`, `stopped` | xinit ends the service, and nothing of it is left |

- Lines are in the order the scanner acted. Compare `monotonic_ms` only within one `boot_id`.
- Error messages are left out because they can quote a command. They are on the console.
- A line is not synced to disk, so a power cut can lose the last ones. When a line can't be written it is
  dropped, and no service waits for it.
- `xinit start` without a scanner records nothing.

What failed, restarted or was slow, across the boots the log still holds:

```sh
xinit logs xinit | jaq -r 'select(.event == "failed" or .event == "exited" or .event == "readiness-timeout")
  | [.boot_id[:8], .monotonic_ms, .service, .event, .detail, .retry_ms] | @tsv'
```

### Resources

`resources: {cpu_max: N}` limits the whole tree of a longrun to N percent of one CPU, through
`cpu.max` in the service's cgroup. A host that cannot apply the limit fails the start. No other
resource policy exists.

### Identity

`run_as: {user: "NAME"}` starts `command` with that account's user ID and primary group and no
supplementary groups. `group` names another primary group, and `supplementary_groups: true` adds the
groups the account is a member of. [unprivileged-service.xsh](unprivileged-service.xsh) is a complete example.

- Names are looked up at each start. An unknown user or group fails that start with
  `xinit-run-as`, and the command does not run. `check` does not look names up.
- Only the IDs change. `HOME`, `USER` and the working directory are what `command` sets.
- xinit opens the log and the readiness pipe itself, so the account needs no access to `/var/log`.
- `stop()`, `ready()`, `status()`, `reload()` and `finish()` still run as root. A `start()` hook
  replaces `command`, so declaring both it and `run_as` is an error.

A service that must prepare a session as root first, such as Tinyland, keeps its launcher.

### Confinement

`confine: {read: ["/usr"], write: ["/run/NAME"]}` limits `command` and everything it starts to those
paths. Both fields take absolute paths, and each covers what is below it. `read` also allows running
programs. Without `network: true` it can open no socket except Unix ones.

- The kernel enforces it (Landlock), root included. A kernel that cannot fails the start of that service
  with the kind `confinement`; the command never runs unconfined, and other services start normally.
- A listed path must exist at each start. xinit creates a missing `write` directory below `/run`, owned
  by root, because `/run` is empty at every boot.
- Descriptors the service inherits still work: its log, its readiness pipe and `/dev/null`.
- Hooks are not limited. A `start()` hook replaces `command`, so declaring both it and `confine` is an error.
- It can signal only its own processes, and cannot reach the abstract Unix sockets of others.
- It gains no privileges from a program it runs, so `sudo` and `ping` don't work in it.
- Not limited: Unix sockets with a path, and system calls other than those above.

`tests/system/maintained_services.xsh` names every packaged longrun that starts without `confine`, with
its reason. A new one must be confined or added there.

### Status

```text
demo running pid=1000 ready=true log=append desired=up restarts=0
```

`supervisor=PID` and `cgroup=PATH` are appended when set. Saved status is
reconciled against the kernel on every read: a vanished or recycled pid
becomes `dead` with the pid cleared, and completed `oneshot`/`scripted`
services with pid 0 stay `running`. See the
[control plane](SUPERVISION.md#control-plane) for the liveness check.
