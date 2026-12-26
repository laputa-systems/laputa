#!/bin/xsh --
error XinitError = Failed(kind: Str, message: Str) | Cleanup(message: Str)

const control_group_name = "xinit-admin"
const control_request_limit = 64
const control_token_re = rx"^[A-Za-z0-9_.-]{1,32}$"
const signal_permission_denied = 1
const log_chunk_bytes = 65536
const log_line_bytes = 16384
const log_partial_wait = 1s
const log_drain_ns = 1500000000
const log_record_re = rx"^([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z) (out|err|xinit) ([FP]) $"

type InittabEntry = {key: Str, id: Str, action: Str, command: Str, argv: List[Str]}

type RuntimeEntry = {key: Str, pid: Int, launches: Int, next_ms: Int, action: Str}

type Service = {
  name: Str,
  path: Path,
  kind: Str,
  command: Command,
  restart_mode: Str,
  targets: List[Str],
  need: List[Str],
  uses: List[Str],
  after: List[Str],
  before: List[Str],
  delay_ms: Int,
  max_delay_ms: Int,
  stable_after_ms: Int,
  stop_timeout_ms: Int,
  hook_timeout_ms: Int,
  log: Str,
  log_max_size: Int,
  log_keep: Int,
  cpu_max: Int,
  ready_timeout_ms: Int,
  readiness: Str,
  stop_scope: Str,
  run_as: RunAs?,
  confine: Confine?,
  hooks: List[Str],
}

type ServiceIdentity = {name: Str}

type LogPolicy = {mode: Str}

type RunAs = {user: Str, group: Str, supplementary_groups: Bool}

type Confine = {read: List[Str], write: List[Str], network: Bool}

type ServiceFile = module {
  export let service: Record
  export optional proc start() [fs, process, env, error] -> Result[Unit, Error]
  export optional proc stop() [fs, process, env, time, error] -> Result[Unit, Error]
  export optional proc reload() [fs, process, env, error] -> Result[Unit, Error]
  export optional proc finish() [fs, process, env, error] -> Result[Unit, Error]
  export optional proc ready() [fs, process, env, time, error] -> Result[Bool, Error]
  export optional proc status() [fs, process, env, error] -> Result[Str, Error]
}

type DeadMark = {runtime: List[RuntimeEntry], event: Str}

type InittabPolicy = {delay_ms: UInt, launch_limit: UInt}
type InitArguments = {command: Str, action: Str, args: List[Str]}

type ControlRequest = {verb: Str, owner: Str, if_owner: Str}

type StartPlan = {done: List[Str], out: List[Str]}

type SavedStatus = {
  name: Str,
  desired: Str,
  state: Str,
  pid: Int,
  supervisor_pid: Int,
  log: Str,
  restarts: Int,
  ready: Bool,
  cgroup_path: Str,
  start_time_ms: Int,
}


type SpawnResult = {status: SavedStatus, notify_fd: Int}

type ChildExit = {pid: Int, status: Status}

type HookRun = {step: Str, pid: Int, deadline: Int}

const idle_hook = HookRun(step: "", pid: 0, deadline: 0)

const hook_reported = 70

## What a unit has asked to end: process groups and, with `tree`, the cgroup of its service. At `deadline` xinit kills
## what is left or, once it is `killed`, gives up. `next` is the step that waits for the end.
type Ending = {groups: List[Int], tree: Bool, deadline: Int, killed: Bool, next: Str}

const no_ending = Ending(groups: [], tree: false, deadline: 0, killed: false, next: "")

const kill_grace_ms = 2000

const cgroup_check_ms = 50

type ServiceUnit = {
  service: Service,
  desired: Str,
  state: Str,
  pid: Int,
  restarts: Int,
  ready: Bool,
  cgroup_path: Str,
  next_ms: Int,
  current_delay: Int,
  started_at: Int,
  notify_fd: Int,
  hook: HookRun,
  ending: Ending,
  settled: Str,
  log: ServiceLog,
}

## The logger of a unit and the scanner's own ends of its two FIFOs. While they are open the FIFOs outlive the logger, so one that dies loses no output that it had not read. They stay open until `notify_fd` says that the logger has opened the FIFOs too.
type ServiceLog = {pid: Int, out_fd: Int, err_fd: Int, notify_fd: Int, next_ms: Int}

type LogRecord = {time: Str, channel: Str, partial: Bool, body: Bytes}

type LogStream = {name: Str, fd: Int, pending: Bytes}

type LogCut = {channel: LogStream, records: List[Bytes]}

type LogDrops = {records: Int, bytes: Int, reason: Str}

type OpenLog = {file: FsFile, inode: Int}

type LogFiles = {files: List[OpenLog], found: Bool}

type LogView = {follow: Bool, lines: Int?, since: Duration?, timestamps: Bool}

pure usage_text() -> Str {
  """xinit 0.0.1

Usage:
  xinit [INITTAB] [--respawn-delay-ms N] [--launch-limit N]
  xinit boot [TARGET]
  xinit scan [SERVICE|TARGET]
  xinit <start|up|stop|down|restart|reload|status|supervise> SERVICE
  xinit logs [-f] [-n LINES] [--since DURATION] [-t] SERVICE
  xinit <list|graph> [SERVICE|TARGET]
  xinit check [SERVICE|PATH]
  xinit inspect SERVICE
  xinit start-plan SERVICE
"""
}

proc env_value(name: Str, fallback: Str) -> Str {
  if let Ok(value) = env.get(name) {
    guard value.trim() == "" else {
      return value
    }
  }

  fallback
}

proc env_enabled(name: Str) -> Bool {
  let value = env_value(name, "")
  value == "1" or value == "true" or value == "yes" or value == "on"
}

proc env_int(name: Str, fallback: Int) -> Result[Int] {
  let value = env_value(name, "")

  return fallback when value == ""

  value as Int
}

pure clock_millis(nanoseconds: UInt) -> Int {
  nanoseconds / 1000000
}

proc elapsed_now_ms() -> Result[Int] {
  clock_millis(time.monotonic()?.require()?)
}

proc test_mode() -> Result[Bool] {
  env_enabled("XINIT_TEST_ALLOW_NON_PID1") and process.current_pid()? != 1
}

proc test_flag(name: Str) -> Result[Bool] {
  test_mode()? and env_enabled(name)
}

proc fake_pids() -> Result[Bool] {
  test_flag("XINIT_TEST_FAKE_PIDS")?
}

proc inittab_policy(parsed: Record) -> Result[InittabPolicy] {
  {
    delay_ms: parsed.get("respawn_delay_ms")?.require()?,
    launch_limit: parsed.get("launch_limit")?.require()?,
  }
}

proc service_dir() [env, error] -> Result[Path] {
  fp"{env_value("XINIT_SERVICE_DIR", "/usr/lib/xinit/services")}"
}

proc run_dir() [env, error] -> Result[Path] {
  fp"{env_value("XINIT_RUN_DIR", "/run/xinit")}"
}

proc log_root() [env, error] -> Result[Path] {
  fp"{env_value("XINIT_LOG_ROOT", "/var/log")}"
}

proc inbox_dir() -> Result[Path] {
  fp"{run_dir()?.display()}/inbox"
}

proc control_owner_path(name: Str) -> Result[Path] {
  fp"{run_dir()?.display()}/{name}.control"
}

proc scanner_marker_path() -> Result[Path] {
  fp"{run_dir()?.display()}/scanner.json"
}

proc live_session_groups(session: Int) -> Result[List[Int]] {
  var groups = []
  for entry in process.list()? {
    let pgrp = entry.pgrp ?? 0
    if (entry.session ?? 0) == session and entry.status != "Z" and pgrp > 0 and ! (pgrp in groups) {
      groups += [pgrp]
    }
  }
  groups
}

## Terminates what a dead respawn entry left in its session. PID 1 starts each respawn entry as a
## session leader, and descendants keep that session unless they call setsid, so the session ID
## finds workers no record could name, including one started just before the leader died.
proc sweep_session(session: Int) -> Result[List[ChildExit]] {
  return [] when fake_pids()
  var groups = live_session_groups(session)?
  return [] when groups.is_empty()
  for pgrp in groups { unix.kill_process_group(pgrp, "TERM") }
  let deadline = elapsed_now_ms()? + 2000
  while ! groups.is_empty() and elapsed_now_ms()? < deadline {
    time.sleep(25ms)
    let current = live_session_groups(session)?
    for pgrp in current {
      if ! (pgrp in groups) { unix.kill_process_group(pgrp, "TERM") }
    }
    groups = current
  }
  var reaped: List[ChildExit] = []
  var rounds = 0
  while ! groups.is_empty() {
    guard rounds < 10 else {
      return Err(XinitError.Cleanup(message: f"session {session} kept starting process groups"))
    }
    let cleanup = unix.shutdown_process_groups(groups, 0ms, 100ms)?
    guard cleanup.remaining.is_empty() else {
      return Err(XinitError.Cleanup(message: f"session {session} retained {cleanup.remaining.len()} process groups"))
    }
    reaped += cleanup.reaped
    groups = live_session_groups(session)?
    rounds += 1
  }
  reaped
}

proc cgroup_busy(cgroup: Path) -> Result[Bool] {
  let events = fp"{cgroup}/cgroup.events"
  events.exists()? and "populated 1" in events.read_lines()?
}

proc remove_cgroup(cgroup: Path) {
  for {path, kind} in fs.children(cgroup)? {
    if kind == "dir" { remove_cgroup(path) }
  }
  cgroup.remove_dir()
}

## Kills every process a cgroup still holds and removes it with the cgroups below it.
proc end_cgroup(cgroup: Path) {
  return unless cgroup.exists()

  if cgroup_busy(cgroup)? {
    fp"{cgroup}/cgroup.kill".write("1")

    if try { wait until ! cgroup_busy(cgroup)? within 2s every 5ms } is Err(_) {
      return Err(XinitError.Cleanup(message: f"{cgroup} still holds processes after a kill"))
    }
  }

  remove_cgroup(cgroup)
}

## The cgroup that owns a service's processes, or null where xinit was not given a hierarchy.
proc service_cgroup(service: Service) -> Result[Path?] {
  let root = env_value("XINIT_CGROUP_ROOT", "")
  return null when service.kind != "longrun" or fake_pids() or (root == "" and test_mode())
  fp"{if root == "" { "/sys/fs/cgroup/xinit" } else { root }}/{service.name}"
}

## Ends what an earlier scanner or start left of a service that owns its whole tree.
proc end_leftovers(service: Service) {
  let cgroup = service_cgroup(service)?
  end_cgroup(cgroup) when cgroup != null and service.stop_scope == "tree"
}

## Whether a cgroup, and not just the process group, decides what a stop of the service ends.
proc owns_tree(service: Service, cgroup_path: Str) -> Result[Bool] {
  cgroup_path != "" and ! fake_pids()? and service.stop_scope == "tree"
}

## Gives up the cgroup of a service whose process group is gone: a tree ends with it, while a service that owns only
## its group leaves the rest running and the cgroup with them.
proc release_cgroup(service: Service, cgroup_path: Str) {
  return when cgroup_path == "" or fake_pids()

  if service.stop_scope == "tree" {
    end_cgroup(Path(cgroup_path))
  } else {
    let _ = Path(cgroup_path).remove_dir()
  }
}

## Asks what a service started outside the process groups given to end.
proc terminate_strays(service: Service, cgroup_path: Str, groups: List[Int]) {
  return unless owns_tree(service, cgroup_path)?
  let members = fp"{cgroup_path}/cgroup.procs".read_lines() ?? []

  for member in members {
    let pid = member.parse_int()?
    let group = process.group_id(pid) ?? 0
    if group not in groups { let _ = process.kill(pid, signal: "TERM") }
  }
}

proc make_cgroup(cgroup: Path, cpu_max: Int) {
  let hierarchy = cgroup.parent.parent
  guard fp"{hierarchy}/cgroup.controllers".exists() else { fail f"no cgroup v2 hierarchy at {hierarchy}" }
  cgroup.mkdir()

  if cpu_max > 0 {
    fp"{hierarchy}/cgroup.subtree_control".write("+cpu")
    fp"{cgroup.parent}/cgroup.subtree_control".write("+cpu")
    fp"{cgroup}/cpu.max".write(f"{cpu_max * 1000} 100000")
  }
}

## Makes the cgroup a new process of the service starts in. Without one, the service owns only its process group, and
## the console says so.
proc prepare_cgroup(service: Service) -> Result[Path?] {
  let cgroup = service_cgroup(service)?
  return null when cgroup == null
  end_leftovers(service)

  if let Err(problem) = make_cgroup(cgroup, service.cpu_max) {
    if service.cpu_max > 0 {
      return Err(XinitError.Failed(kind: "xinit-cgroup", message: f"{service.name}: cannot apply resources.cpu_max: {problem.message}"))
    }
    eprint --flush f"xinit-cgroup-unavailable: service={service.name} {problem.message}"
    return null
  }

  cgroup
}

proc scanner_wake_path() -> Result[Path] {
  fp"{run_dir()?.display()}/wake"
}

proc prepare_scanner_wake() -> Result[Int] {
  let path_value = scanner_wake_path()?
  path_value.remove()
  fs.mkfifo(path_value, mode: 0o600)
  fs.set_owner(path_value, gid: control_group_gid()?)
  path_value.chmod(0o660)
  unix.open_fd(path_value, write: true, nonblock: true, flags: ["nofollow"])?
}

proc drain_scanner_wake(fd: Int) {
  match unix.read_fd(fd, 4096) {
    Ok(_) => {}
    Err(failure) => {
      return Err(failure) unless failure.errno == 11 or failure.errno == 35
    }
  }
}

pure control_permitted(uid: Int, primary_gid: Int, member_gids: List[Int], group_gid: Int) -> Bool {
  uid == 0 or primary_gid == group_gid or group_gid in member_gids
}

proc unprivileged_fixture() -> Result[Bool] {
  test_mode()? and applet.current_euid() != 0
}

proc control_group_gid() -> Result[Int] {
  if unprivileged_fixture() {
    let dir = run_dir()?
    return dir.metadata()?.gid
  }

  group.lookup(control_group_name)?.gid
}

proc control_owner_uid() -> Result[Int] {
  return applet.current_euid() when unprivileged_fixture()

  0
}

proc control_sender_permitted(uid: Int) -> Result[Bool] {
  return true when uid == 0

  return applet.current_euid() == uid when unprivileged_fixture()

  let account = user.by_uid(uid)?
  control_permitted(uid, account.gid, user.groups(account.name)?, control_group_gid()?)
}

proc authorize_control(uid: Int) {
  guard control_sender_permitted(uid) else {
    return Err(
      XinitError.Failed(
        kind: "xinit-control-refused",
        message: f"uid {uid} is not root or a member of {control_group_name}",
      ),
    )
  }
}

proc prepare_control_inbox() {
  let owner = control_owner_uid()?
  let dir = run_dir()?
  if ! dir.exists() {
    dir.parent.mkdir()
    let leaf: RelPath = fp"{dir.name()}".require()?
    with parent_root = fs.open_root(dir.parent)? {
      parent_root.mkdir(leaf, mode: 0o755)
    }
  }
  let run_info = dir.metadata()?
  let group_gid = control_group_gid()?
  guard run_info.kind == "dir" else {
    return Err(XinitError.Failed(kind: "xinit-control", message: f"run directory is not a directory: {dir}"))
  }
  guard run_info.uid == owner else {
    return Err(XinitError.Failed(kind: "xinit-control", message: f"run directory is not owned by uid {owner}: {dir}"))
  }
  guard run_info.mode.bit_and(0o022) == 0 else {
    return Err(XinitError.Failed(kind: "xinit-control", message: f"run directory is group or world writable: {dir}"))
  }
  let inbox = inbox_dir()?
  if ! inbox.exists() {
    let leaf: RelPath = fp"{inbox.name()}".require()?
    with parent_root = fs.open_root(dir)? {
      parent_root.mkdir(leaf, mode: 0o700)
    }
  }
  var info = inbox.metadata()?
  guard info.kind == "dir" else {
    return Err(XinitError.Failed(kind: "xinit-control", message: f"control inbox is not a directory: {inbox}"))
  }
  guard info.uid == owner else {
    return Err(XinitError.Failed(kind: "xinit-control", message: f"control inbox is not owned by uid {owner}: {inbox}"))
  }
  if info.gid != group_gid or info.mode.bit_and(0o7777) != 0o770 {
    fs.set_owner(inbox, gid: group_gid)
    inbox.chmod(0o770)
    info = inbox.metadata()?
  }
  guard info.gid == group_gid and info.mode.bit_and(0o7777) == 0o770 else {
    return Err(
      XinitError.Failed(
        kind: "xinit-control",
        message: f"control inbox must be mode 0770 owned by root:{control_group_name}: {inbox}",
      ),
    )
  }
}

pure command_from_argv(argv: List[Str]) -> Command {
  process.command_argv(argv[0], argv)
}

pure entry_spawns(entry: InittabEntry) -> Bool {
  entry.action == "once" or entry.action == "respawn" or entry.action == "poweroff"
}

proc parse_inittab_line(line: Str, index: Int) [process, error] -> Result[InittabEntry] {
  let trimmed = line.split("#")[0].trim()

  return {key: "", id: "", action: "", command: "", argv: [""]} when trimmed == ""

  let fields = trimmed.split(":")

  if fields.len() < 2 {
    return Err(XinitError.Failed(kind: "init-inittab", message: f"line {index}: missing runlevels"))
  }

  if fields.len() < 3 {
    return Err(XinitError.Failed(kind: "init-inittab", message: f"line {index}: missing action"))
  }

  if fields.len() < 4 {
    return Err(XinitError.Failed(kind: "init-inittab", message: f"line {index}: missing command"))
  }

  let action = fields[2].trim()

  if ! (action == "sysinit" or action == "wait" or action == "once" or action == "restart" or action == "shutdown" or action == "respawn" or action == "poweroff") {
    return Err(XinitError.Failed(kind: "init-inittab", message: f"line {index}: unsupported action '{action}'"))
  }

  let command = fields |> drop(3).join(":").trim()

  if command == "" {
    return Err(XinitError.Failed(kind: "init-inittab", message: f"line {index}: missing command"))
  }

  let argv = process.argv_words(command)?

  if argv.is_empty() or argv[0] == "" {
    return Err(XinitError.Failed(kind: "init-inittab", message: f"line {index}: missing command"))
  }

  {key: f"{index}:{fields[0].trim()}", id: fields[0].trim(), action, command, argv}
}

proc parse_inittab(path_value: Path) -> Result[List[InittabEntry]] {
  var index = 1

  let entries: List[InittabEntry] = collect {
    for line in path_value.lines()? {
      let entry = parse_inittab_line(line, index)?

      yield entry when entry.action != ""

      index += 1
    }
  }

  entries
}

# PID 1 has nobody to return an error to, and a console that refuses the message must not end it either.
proc report_init_failure(step: Str, problem: Error) {
  let _ = try { eprint --flush f"xinit-failure: step={step} {problem.message}" }
}

proc run_phase(entries: List[InittabEntry], action: Str) {
  for entry in entries {
    if entry.action == action {
      let status = process.run(command_from_argv(entry.argv))?

      return Err(XinitError.Failed(kind: "init-entry-failed", message: entry.command)) unless status.ok
    }
  }
}

proc run_shutdown_entries(entries: List[InittabEntry]) {
  for entry in entries {
    if entry.action == "shutdown" {
      match process.run(command_from_argv(entry.argv)) {
        Ok(status) => {
          if ! status.ok { report_init_failure("shutdown", XinitError.Failed(kind: "init-entry-failed", message: entry.command)) }
        }
        Err(problem) => report_init_failure("shutdown", problem)
      }
    }
  }
}

pure respawn_pid(runtime: List[RuntimeEntry], pid: Int) -> Bool {
  for current in runtime {
    return true when current.pid == pid and current.action == "respawn"
  }
  false
}

pure runtime_get(runtime: List[RuntimeEntry], key: Str) -> RuntimeEntry {
  for item in runtime {
    return item when item.key == key
  }

  {key, pid: -1, launches: 0, next_ms: 0, action: ""}
}

proc runtime_set(runtime: List[RuntimeEntry], value: RuntimeEntry) [error] -> List[RuntimeEntry] {
  var found = false

  let out: List[RuntimeEntry] = collect {
    for item in runtime {
      if item.key == value.key {
        yield value
        found = true
      } else {
        yield item
      }
    }

    yield value unless found
  }

  out
}

pure spawn_due(pid: Int, now: Int, next_ms: Int) -> Bool {
  pid <= 0 and now >= next_ms
}

proc spawn_entries(
  entries: List[InittabEntry],
  runtime: List[RuntimeEntry],
  policy: InittabPolicy,
) -> Result[List[RuntimeEntry]] {
  var out = runtime
  let now = elapsed_now_ms()?

  for entry in entries {
    if entry_spawns(entry) {
      let current = runtime_get(out, entry.key)

      let launch_allowed = if entry.action == "respawn" {
        policy.launch_limit == 0 or current.launches < policy.launch_limit
      } else {
        current.launches == 0
      }

      if spawn_due(current.pid, now, current.next_ms) and launch_allowed {
        let command = command_from_argv(entry.argv)

        let spawned = if entry.id == "" {
          unix.spawn_process_group(command, new_session: entry.action == "respawn")
        } else {
          unix.spawn_with_tty(command, tty: entry.id)
        }
        let pid = match spawned {
          Ok(child) => child.pid
          Err(problem) => {
            report_init_failure(f"spawn {entry.key}", problem)
            -1
          }
        }

        out = runtime_set(
          out,
          {
            key: entry.key,
            pid,
            launches: if pid > 0 { current.launches + 1 } else { current.launches },
            next_ms: now + policy.delay_ms,
            action: entry.action,
          },
        )
      }
    }
  }

  out
}

proc mark_dead(entries: List[InittabEntry], runtime: List[RuntimeEntry], pid: Int) -> DeadMark {
  var out = runtime
  var event = ""

  for entry in entries {
    if entry_spawns(entry) {
      let current = runtime_get(out, entry.key)

      if current.pid == pid {
        out = runtime_set(
          out,
          {key: entry.key, pid: -1, launches: current.launches, next_ms: current.next_ms, action: entry.action},
        )

        if entry.action == "poweroff" {
          event = "poweroff"
        }
      }
    }
  }

  {runtime: out, event}
}

pure should_exit_idle(
  entries: List[InittabEntry],
  runtime: List[RuntimeEntry],
  exit_when_idle: Bool,
  launch_limit: Int,
) -> Bool {
  guard exit_when_idle else {
    return false
  }

  for entry in entries {
    if entry.action == "respawn" {
      let current = runtime_get(runtime, entry.key)

      return false when current.pid > 0

      return false when launch_limit == 0 or current.launches < launch_limit
    }
  }

  true
}

proc shutdown_runtime(entries: List[InittabEntry], runtime: List[RuntimeEntry], fast: Bool) {
  let groups = collect {
    for entry in entries {
      if entry_spawns(entry) {
        let current = runtime_get(runtime, entry.key)

        yield current.pid when current.pid > 0
      }
    }
  }

  if ! groups.is_empty() {
    let timeout = if fast { 0ms } else { 2s }
    if let Err(problem) = unix.shutdown_process_groups(groups, timeout) { report_init_failure("stop", problem) }
  }

  for current in runtime {
    if current.pid > 0 and current.action == "respawn" {
      if let Err(problem) = sweep_session(current.pid) { report_init_failure("sweep", problem) }
    }
  }
}

# Reap children until no process other than this one has memory, which leaves out kernel threads and zombies. A process that is gone no longer holds a filesystem.
proc await_no_processes(limit_ms: Int) {
  let deadline = elapsed_now_ms()? + limit_ms
  while elapsed_now_ms()? < deadline {
    let left = [entry.pid for entry in process.list()? if entry.pid != 1 and (entry.vsize_bytes ?? 0) > 0]
    return when left.is_empty()
    let _ = unix.wait_pid1_event(timeout: 50ms)?
  }
}

# Stop what no inittab entry owns, such as the sessions of users who are logged in.
proc stop_every_process() {
  linux.kill_all(signal: "TERM", except_pid1: true)
  await_no_processes(2000)
  linux.kill_all(signal: "KILL", except_pid1: true)
  await_no_processes(1000)
}

proc finalize(kind: Str) {
  let action_log = if test_mode() { env_value("XINIT_TEST_ACTION_LOG", "") } else { "" }

  if action_log != "" {
    fp"{action_log}".write(f"""{kind}
""")

    return
  }

  if kind == "halt" {
    linux.halt()
  } else if kind == "poweroff" {
    linux.poweroff()
  } else if kind == "reboot" {
    linux.reboot()
  }
}

pure signal_event(signal: Str) -> Str {
  match signal {
    "HUP" => "restart",
    "USR1" => "halt",
    "USR2" | "INT" => "poweroff",
    "TERM" => "reboot",
    else => "",
  }
}

# One wait for a child exit or a lifecycle signal, and what it changes.
proc next_init_state(entries: List[InittabEntry], runtime: List[RuntimeEntry], policy: InittabPolicy) -> Result[DeadMark] {
  var out = runtime
  var event = ""
  let pid_event = unix.wait_pid1_event()?

  if pid_event.kind == "signal" {
    event = signal_event(pid_event.signal)
  } else if pid_event.kind == "children" {
    var pending = pid_event.children
    var index = 0
    while index < pending.len() {
      let child = pending[index]
      index += 1
      if respawn_pid(out, child.pid) {
        match sweep_session(child.pid) {
          Ok(reaped) => pending += reaped
          Err(problem) => report_init_failure("sweep", problem)
        }
        match unix.wait_pid1_event(timeout: 0ms) {
          Ok(drained) => {
            if drained.kind == "children" {
              pending += drained.children
            } else if drained.kind == "signal" and signal_event(drained.signal) != "" {
              event = signal_event(drained.signal)
            }
          }
          Err(problem) => report_init_failure("reap", problem)
        }
      }
      let marked = mark_dead(entries, out, child.pid)
      out = marked.runtime

      if marked.event != "" {
        event = marked.event
      }
    }
  }

  if event == "" {
    match spawn_entries(entries, out, policy) {
      Ok(started) => out = started
      Err(problem) => report_init_failure("spawn", problem)
    }
  }

  {runtime: out, event}
}

proc run_pid1(inittab: Path, policy: InittabPolicy) {
  let allow = test_mode()?
  unix.pid1_setup(["HUP", "TERM", "USR1", "USR2", "INT"], subreaper: true, allow_non_pid1: allow)
  let entries = parse_inittab(inittab)?
  let exit_when_idle = test_flag("XINIT_TEST_EXIT_WHEN_IDLE")?
  let fast = test_flag("XINIT_TEST_FAST_SHUTDOWN")?
  var runtime: List[RuntimeEntry] = []
  var event = ""
  run_phase(entries, "sysinit")
  run_phase(entries, "wait")
  runtime = spawn_entries(entries, runtime, policy)?

  return when should_exit_idle(entries, runtime, exit_when_idle, policy.launch_limit)

  while true {
    event = ""

    while event == "" {
      match next_init_state(entries, runtime, policy) {
        Ok(next) => {
          runtime = next.runtime
          event = next.event
        }
        Err(problem) => {
          report_init_failure("supervise", problem)
          time.sleep(100ms)
        }
      }

      return when event == "" and should_exit_idle(entries, runtime, exit_when_idle, policy.launch_limit)
    }

    if let Err(problem) = shutdown_runtime(entries, runtime, fast) { report_init_failure("stop", problem) }

    break when event != "restart"

    for entry in entries {
      if entry.action == "restart" {
        match unix.exec(command_from_argv(entry.argv)) {
          Ok(_) => return
          Err(problem) => report_init_failure("restart", problem)
        }
      }
    }

    runtime = []
  }

  if ! test_flag("XINIT_TEST_SKIP_FINAL_CLEANUP") {
    if let Err(problem) = stop_every_process() { report_init_failure("stop", problem) }
  }

  run_shutdown_entries(entries)
  finalize(event)
}

proc service_path(target: Str) -> Result[Path] {
  return fp"{target}" when "/" in target or target.ends_with(".xsh")

  fp"{service_dir()?.display()}/{target}.xsh"
}

pure builtin_facilities() -> List[Str] {
  ["coldplug", "logger", "net", "dns", "firewall"]
}

proc require_service_file(path_value: Path) {
  guard path_value.exists() else {
    return Err(
      XinitError.Failed(
        kind: "xinit-service",
        message: f"failed to read service file '{path_value}': No such file or directory",
      ),
    )
  }
}

pure field_context(source: Path, field: Str) -> Str {
  f"{source}: field `{field}`"
}

proc field_str(raw: Record, field: Str, fallback: Str, source: Path, scope = "") -> Result[Str] {
  return fallback when field not in raw

  raw.get(field)?.require(Str).context("xinit-service", field_context(source, if scope == "" { field } else { f"{scope}.{field}" }))?
}

proc field_int(raw: Record, field: Str, fallback: Int, source: Path, scope = "") -> Result[Int] {
  return fallback when field not in raw

  raw.get(field)?.require(Int).context("xinit-service", field_context(source, if scope == "" { field } else { f"{scope}.{field}" }))?
}

proc field_str_list(raw: Record, field: Str, source: Path, scope = "") -> Result[List[Str]] {
  return [] when field not in raw

  raw.get(field)?.require(List[Str]).context("xinit-service", field_context(source, if scope == "" { field } else { f"{scope}.{field}" }))?
}

proc field_record(raw: Record, field: Str, source: Path, scope = "") -> Result[Record] {
  if field not in raw {
    let empty: Record = {}
    return empty
  }

  raw.get(field)?.require(Record).context("xinit-service", field_context(source, if scope == "" { field } else { f"{scope}.{field}" }))?
}

proc service_field_error(source: Path, field: Str, message: Str) [error] {
  Err(XinitError.Failed(kind: "xinit-service", message: f"{field_context(source, field)}: {message}"))
}

proc check_service_fields(raw: Record, fields: List[Str], source: Path, scope = "") {
  for field in raw.keys() {
    if field not in fields {
      service_field_error(source, if scope == "" { field } else { f"{scope}.{field}" }, "unknown field")
    }
  }
}

proc check_service_name(value: Str, source: Path, field: Str) {
  let pattern = rx"^[A-Za-z0-9][A-Za-z0-9_.-]*$"

  if ! pattern.matches(value) {
    service_field_error(source, field, "must match [A-Za-z0-9][A-Za-z0-9_.-]*")
  }
}

proc check_service_names(values: List[Str], source: Path, field: Str) {
  var seen = []

  for value in values {
    check_service_name(value, source, field)

    if value in seen {
      service_field_error(source, field, f"duplicate name '{value}'")
    }

    seen += [value]
  }
}

proc check_service_values(service: Service) {
  let source = service.path
  check_service_name(service.name, source, "name")

  if service.kind not in ["longrun", "oneshot", "scripted"] {
    service_field_error(source, "kind", "must be longrun, oneshot, or scripted")
  }

  if service.restart_mode not in ["always", "on_failure", "never"] {
    service_field_error(source, "restart.mode", "must be always, on_failure, or never")
  }

  if service.readiness not in ["auto", "notify"] or (service.readiness == "notify" and service.kind != "longrun") {
    service_field_error(source, "readiness", "must be auto, or notify for a longrun")
  }

  if service.stop_scope not in ["tree", "group"] {
    service_field_error(source, "stop_scope", "must be tree or group")
  }

  for range in [
    {field: "restart.delay_ms", value: service.delay_ms},
    {field: "restart.max_delay_ms", value: service.max_delay_ms},
    {field: "restart.stable_after_ms", value: service.stable_after_ms},
    {field: "ready_timeout_ms", value: service.ready_timeout_ms},
    {field: "stop_timeout_ms", value: service.stop_timeout_ms},
    {field: "hook_timeout_ms", value: service.hook_timeout_ms},
    {field: "log.max_size", value: service.log_max_size},
    {field: "log.keep", value: service.log_keep},
    {field: "resources.cpu_max", value: service.cpu_max},
  ] {
    if range.value < 0 {
      service_field_error(source, range.field, "must be nonnegative")
    }
  }

  if service.max_delay_ms > 0 and service.max_delay_ms < service.delay_ms {
    service_field_error(source, "restart.max_delay_ms", "must be zero or at least restart.delay_ms")
  }

  check_service_names(service.targets, source, "targets")

  for edge in [
    {field: "dependencies.need", names: service.need},
    {field: "dependencies.uses", names: service.uses},
    {field: "dependencies.after", names: service.after},
    {field: "dependencies.before", names: service.before},
  ] {
    check_service_names(edge.names, source, edge.field)

    if service.name in edge.names {
      service_field_error(source, edge.field, "service cannot depend on itself")
    }
  }

  for dep in service.uses {
    if dep in service.need {
      service_field_error(source, "dependencies.uses", f"'{dep}' is already required by dependencies.need")
    }
  }
}

proc run_as_from_record(raw: Record, path_value: Path) [process, error] -> Result[RunAs?] {
  return null unless "run_as" in raw

  let run_as = field_record(raw, "run_as", path_value)?
  check_service_fields(run_as, ["user", "group", "supplementary_groups"], path_value, scope: "run_as")
  let account = field_str(run_as, "user", "", path_value, scope: "run_as")?
  let group_name = field_str(run_as, "group", "", path_value, scope: "run_as")?

  if account == "" {
    service_field_error(path_value, "run_as.user", "must name an account")
  }

  if "group" in run_as and group_name == "" {
    service_field_error(path_value, "run_as.group", "must name a group")
  }

  let supplementary_groups = json.get(run_as, ["supplementary_groups"], false)
    .require(Bool)
    .context("xinit-service", field_context(path_value, "run_as.supplementary_groups"))?
  RunAs(user: account, group: group_name, supplementary_groups:)
}

proc confine_from_record(raw: Record, path_value: Path) -> Result[Confine?] {
  return null unless "confine" in raw

  let confine = field_record(raw, "confine", path_value)?
  check_service_fields(confine, ["read", "write", "network"], path_value, scope: "confine")

  for field in ["read", "write"] {
    for item in field_str_list(confine, field, path_value, scope: "confine")? {
      if ! item.starts_with("/") {
        service_field_error(path_value, f"confine.{field}", f"'{item}' is not an absolute path")
      }
    }
  }

  Confine(
    read: field_str_list(confine, "read", path_value, scope: "confine")?,
    write: field_str_list(confine, "write", path_value, scope: "confine")?,
    network: json.get(confine, ["network"], false).require(Bool).context("xinit-service", field_context(path_value, "confine.network"))?,
  )
}

proc service_from_record(path_value: Path, raw: Record) [process, error] -> Result[Service] {
  check_service_fields(raw, ["name", "command", "kind", "targets", "dependencies", "restart", "readiness", "ready_timeout_ms", "stop_timeout_ms", "stop_scope", "hook_timeout_ms", "logging", "log", "resources", "run_as", "confine"], path_value)
  let identity = raw.require(ServiceIdentity).context("xinit-service", field_context(path_value, "name"))?
  let kind = field_str(raw, "kind", "longrun", path_value)?

  if "command" not in raw {
    service_field_error(path_value, "command", "required field is missing")
  }

  let command = raw.get("command")?.require(Command).context("xinit-service", field_context(path_value, "command"))?

  let restart = field_record(raw, "restart", path_value)?
  check_service_fields(restart, ["mode", "delay_ms", "max_delay_ms", "stable_after_ms"], path_value, scope: "restart")
  let restart_mode = field_str(restart, "mode", if kind == "longrun" { "on_failure" } else { "never" }, path_value, scope: "restart")?
  let delay_ms = field_int(restart, "delay_ms", 1000, path_value, scope: "restart")?
  let max_delay_ms = field_int(restart, "max_delay_ms", 30000, path_value, scope: "restart")?
  let stable_after_ms = field_int(restart, "stable_after_ms", 10000, path_value, scope: "restart")?
  if "logging" in raw and "log" in raw {
    service_field_error(path_value, "logging", "conflicts with log")
  }

  let logging = field_str(raw, "logging", "", path_value)?
  let log = field_record(raw, "log", path_value)?
  check_service_fields(log, ["mode", "max_size", "keep"], path_value, scope: "log")
  var log_mode = "append"

  var log_max_size = 1048576
  var log_keep = 3

  if "logging" in raw {
    log_mode = logging
  } else if "log" in raw {
    log_mode = log.require(LogPolicy).context("xinit-service", field_context(path_value, "log.mode"))?.mode

    log_max_size = field_int(log, "max_size", log_max_size, path_value, scope: "log")?
    log_keep = field_int(log, "keep", log_keep, path_value, scope: "log")?
  }

  if log_mode not in ["append", "off"] {
    service_field_error(path_value, if "logging" in raw { "logging" } else { "log.mode" }, "must be append or off")
  }

  if log_mode == "off" {
    log_mode = "none"
  }

  let targets = field_str_list(raw, "targets", path_value)?
  let deps = field_record(raw, "dependencies", path_value)?
  check_service_fields(deps, ["need", "uses", "after", "before"], path_value, scope: "dependencies")
  let need = field_str_list(deps, "need", path_value, scope: "dependencies")?
  let uses = field_str_list(deps, "uses", path_value, scope: "dependencies")?
  let after = field_str_list(deps, "after", path_value, scope: "dependencies")?
  let before = field_str_list(deps, "before", path_value, scope: "dependencies")?
  let resources = field_record(raw, "resources", path_value)?
  check_service_fields(resources, ["cpu_max"], path_value, scope: "resources")
  let cpu_max = field_int(resources, "cpu_max", 0, path_value, scope: "resources")?
  let ready_timeout_ms = field_int(raw, "ready_timeout_ms", 5000, path_value)?
  let stop_timeout_ms = field_int(raw, "stop_timeout_ms", 200, path_value)?
  let hook_timeout_ms = field_int(raw, "hook_timeout_ms", 10000, path_value)?
  let readiness = field_str(raw, "readiness", "auto", path_value)?
  let stop_scope = field_str(raw, "stop_scope", "tree", path_value)?
  let run_as = run_as_from_record(raw, path_value)?
  let confine = confine_from_record(raw, path_value)?

  let service: Service = Service(
    name: identity.name,
    path: path_value,
    kind:,
    command:,
    restart_mode:,
    targets:,
    need:,
    uses:,
    after:,
    before:,
    delay_ms:,
    max_delay_ms:,
    stable_after_ms:,
    stop_timeout_ms:,
    hook_timeout_ms:,
    log: log_mode,
    log_max_size:,
    log_keep:,
    cpu_max:,
    ready_timeout_ms:,
    readiness:,
    stop_scope:,
    run_as:,
    confine:,
    hooks: [],
  )

  check_service_values(service)
  service
}

proc load_service_path(path_value: Path) [fs, process, env, error] -> Result[Service] {
  require_service_file(path_value)
  let loaded = module.load(path_value)?.require(ServiceFile)?
  let service = service_from_record(path_value, loaded.service)?

  let hooks = [step for step in ["start", "ready", "reload", "stop", "finish"] if step in loaded.keys()]

  for {field, set} in [{field: "run_as", set: service.run_as != null}, {field: "confine", set: service.confine != null}] {
    if set and "start" in hooks {
      service_field_error(path_value, field, "conflicts with a start() hook, which replaces the command it applies to")
    }
  }

  {...service, hooks}
}

proc load_service(target: Str) -> Result[Service] {
  let path_value = service_path(target)?
  let service = load_service_path(path_value)?

  return service when "/" in target or target.ends_with(".xsh") or service.name == target

  Err(
    XinitError.Failed(
      kind: "xinit-service",
      message: f"service file '{path_value}' defines '{service.name}', not '{target}'",
    ),
  )
}

proc all_services() -> Result[List[Service]] {
  let dir = service_dir()?

  return [] unless dir.exists()

  [load_service_path(entry.path)? for entry in fs.children(dir)?
    |> where .kind == "file" and .name.ends_with(".xsh")
    |> sort-by .name]
}

proc scan_services() -> Result[List[Service]] {
  let dir = service_dir()?

  return [] unless dir.exists()

  let services: List[Service] = collect {
    for entry in fs.children(dir)? |> where .kind == "file" and .name.ends_with(".xsh") |> sort-by .name {
      let name = entry.name.byte_slice(0, entry.name.byte_len() - 4)

      match load_service(name) {
        Ok(service) => { yield service }
        Err(problem) => {
          if let Ok(service) = unloaded_service(entry.path, name, []) {
            yield service
          } else {
            report_unit_failure(name, "load", problem)
          }
        }
      }
    }
  }

  services
}

proc unloaded_service(path_value: Path, name: Str, targets: List[Str]) -> Result[Service] {
  let service = service_from_record(
    path_value,
    {name, targets, command: process.command_argv(name, [name]), restart: {mode: "never"}, logging: "off"},
  )?
  {...service, kind: "unloaded"}
}

pure service_names(services: List[Service]) -> List[Str] {
  [service.name for service in services]
}

pure contains_name(services: List[Service], name: Str) -> Bool {
  for service in services {
    return true when service.name == name
  }

  false
}

pure find_loaded_service(services: List[Service], name: Str) -> Result[Service] {
  for service in services {
    return service when service.name == name
  }

  Err(XinitError.Failed(kind: "xinit-service", message: f"unknown service '{name}'"))
}

pure required_dependencies(service: Service) -> List[Str] {
  service.need.extend(service.uses)
}

pure dependency_edges(service: Service) -> List[Str] {
  [@service.need, @service.uses, @service.after]
}

pure preceding_services(services: List[Service], name: Str) -> Result[List[Str]] {
  let deps = [dep for dep in dependency_edges(find_loaded_service(services, name)?) if contains_name(services, dep)]
  deps.extend([service.name for service in services if name in service.before])
}

pure all_preceding_services(services: List[Service], name: Str) -> Result[List[Str]] {
  var found = preceding_services(services, name)?
  var next = 0

  while next < found.len() {
    found = found.extend([dep for dep in preceding_services(services, found[next])? if dep not in found])
    next += 1
  }

  found
}

pure dependency_cycle(services: List[Service], name: Str) -> Result[List[Str]] {
  let preceding = all_preceding_services(services, name)?

  return [] when name not in preceding

  [other for other in service_names(services) if other in preceding and name in all_preceding_services(services, other)?]
}

proc check_service_edges(services: List[Service], service: Service) {
  let known = service_names(services).extend(builtin_facilities())

  for dep in dependency_edges(service).extend(service.before) {
    if dep not in known {
      return Err(XinitError.Failed(kind: "xinit-deps", message: f"{field_context(service.path, "dependencies")}: unknown dependency '{dep}'"))
    }
  }

  let cycle = dependency_cycle(services, service.name)?

  if ! cycle.is_empty() {
    return Err(XinitError.Failed(kind: "xinit-deps", message: f"{field_context(service.path, "dependencies")}: dependency cycle between {cycle.join(", ")}"))
  }
}

proc contain_service_graph(services: List[Service]) -> Result[List[Service]] {
  [match check_service_edges(services, service) {
    Ok(_) => service
    Err(_) => unloaded_service(service.path, service.name, service.targets)?
  } for service in services]
}

proc load_contained_service(name: Str) -> Result[Service] {
  let service = load_service(name)?
  check_service_edges([service, @[other for other in scan_services()? if other.name != name]], service)
  service
}

proc check_service_graph(services: List[Service]) {
  var seen = []

  for service in services {
    if service.name in seen {
      service_field_error(service.path, "name", f"duplicate service name '{service.name}'")
    }

    seen += [service.name]
    check_service_edges(services, service)
  }
}

pure visit_plan(
  services: List[Service],
  name: Str,
  stack: List[Str],
  done: List[Str],
  out: List[Str],
) -> Result[StartPlan] {
  return {done, out} when name in done

  if name in stack {
    return Err(XinitError.Failed(kind: "xinit-deps", message: f"dependency cycle: {stack.push(name).join(" -> ")}"))
  }

  var next_done = done
  var next_out = out

  for dep in preceding_services(services, name)? {
    let planned = visit_plan(services, dep, stack.push(name), next_done, next_out)?
    next_done = planned.done
    next_out = planned.out
  }

  next_done += [name]
  next_out += [name]
  {done: next_done, out: next_out}
}

pure required_closure(services: List[Service], name: Str, out: List[Str]) -> Result[List[Str]] {
  return out when name in out

  var next = out.push(name)
  let service = find_loaded_service(services, name)?

  for dep in service.need {
    if contains_name(services, dep) {
      next = required_closure(services, dep, next)?
    }
  }

  next
}

proc required_names(name: Str) -> Result[List[Str]] {
  var services = all_services()?

  if ! contains_name(services, name) {
    services += [load_service(name)?]
  }

  required_closure(services, name, [])?
}

proc plan_service_start(name: Str) -> Result[List[Str]] {
  var services = all_services()?

  if ! contains_name(services, name) {
    services += [load_service(name)?]
  }

  check_service_graph(services)
  let planned = visit_plan(services, name, [], [], [])?
  planned.out
}

proc plan_target_start(target: Str) -> Result[List[Str]] {
  let services = all_services()?
  check_service_graph(services)
  plan_target(services, target)?
}

pure plan_target(services: List[Service], target: Str) -> Result[List[Str]] {
  var out = []
  var done = []

  for service in services {
    if target in service.targets or (service.kind == "unloaded" and service.targets.is_empty()) {
      let planned = visit_plan(services, service.name, [], done, out)?
      done = planned.done
      out = planned.out
    }
  }

  out
}

proc state_path(name: Str) -> Result[Path] {
  fp"{run_dir()?.display()}/{name}.json"
}

pure default_status(name: Str) -> SavedStatus {
  {
    name,
    desired: "down",
    state: "down",
    pid: 0,
    supervisor_pid: 0,
    log: "append",
    restarts: 0,
    ready: false,
    cgroup_path: "",
    start_time_ms: 0,
  }
}

pure pid_identity_matches(recorded_start_ms: Int, observed_start_ms: Int) -> Bool {
  recorded_start_ms <= 0 or observed_start_ms == recorded_start_ms
}

pure pid_live(observed_start_ms: Int, recorded_start_ms: Int, signal_says_alive: Bool) -> Bool {
  if observed_start_ms > 0 {
    return pid_identity_matches(recorded_start_ms, observed_start_ms)
  }

  signal_says_alive
}

proc signal_alive(pid: Int) -> Bool {
  guard pid > 0 else {
    return false
  }

  match process.kill(pid, "0") {
    Ok(_) => true
    Err(failure) => (failure.errno ?? 0) == signal_permission_denied
  }
}

proc pid_start_time(pid: Int) -> Result[Int] {
  guard pid > 0 else {
    return 0
  }

  for entry in process.list()? {
    return entry.start_time_ms when entry.pid == pid
  }

  0
}

proc pid_live_and_ours(pid: Int, start_time_ms: Int) -> Result[Bool] {
  guard pid > 0 else {
    return false
  }

  pid_live(pid_start_time(pid)?, start_time_ms, signal_alive(pid))
}

proc read_status(name: Str) -> Result[SavedStatus] {
  let path_value = state_path(name)?

  return default_status(name) unless path_value.exists()

  let raw = json.read(path_value)?
  let status_name = json.get(raw, ["name"], name).require(Str)?
  let desired = json.get(raw, ["desired"], "down").require(Str)?
  let state = json.get(raw, ["state"], "down").require(Str)?
  let pid = json.get(raw, ["pid"], 0).require(Int)?
  let supervisor_pid = json.get(raw, ["supervisor_pid"], 0).require(Int)?
  let log = json.get(raw, ["log"], "append").require(Str)?
  let restarts = json.get(raw, ["restarts"], 0).require(Int)?
  let ready = json.get(raw, ["ready"], state == "running").require(Bool)?
  let cgroup_path = json.get(raw, ["cgroup_path"], "").require(Str)?
  let start_time_ms = json.get(raw, ["start_time_ms"], 0).require(Int)?

  let status: SavedStatus = SavedStatus(
    name: status_name,
    desired:,
    state:,
    pid:,
    supervisor_pid:,
    log:,
    restarts:,
    ready:,
    cgroup_path:,
    start_time_ms:,
  )

  if status.state == "running" and status.pid > 0 and ! fake_pids() and ! pid_live_and_ours(
    status.pid,
    status.start_time_ms,
  ) {
    return {
      name: status.name,
      desired: status.desired,
      state: "dead",
      pid: 0,
      supervisor_pid: status.supervisor_pid,
      log: status.log,
      restarts: status.restarts,
      ready: false,
      cgroup_path: status.cgroup_path,
      start_time_ms: 0,
    }
  }

  status
}

proc write_status(status: SavedStatus) [fs, process, env, error] {
  let dir = run_dir()?
  dir.mkdir()
  state_path(status.name)?.write_atomic(json.encode(status)?)
}

proc status_line(status: SavedStatus) [error] -> Str {
  var line = f"{status.name} {status.state} pid={status.pid} ready={status.ready} log={status.log} desired={status.desired} restarts={status.restarts}"

  if status.supervisor_pid > 0 {
    line = f"{line} supervisor={status.supervisor_pid}"
  }

  if status.cgroup_path != "" {
    line = f"{line} cgroup={status.cgroup_path}"
  }

  line
}

proc log_path(name: Str) -> Result[Path] {
  fp"{log_root()?.display()}/{name}/current"
}

proc rotated_log_path(current: Path, index: Int) [error] -> Result[Path] {
  fp"{current}.{index}"
}

## Move the current file and every older copy up by one name. Nothing is copied, so this also works on a full disk.
proc rotate_log(name: Str, keep: Int) {
  let current = log_path(name)?
  var index = keep - 1

  while index >= 1 {
    let older = rotated_log_path(current, index)?

    if older.exists() {
      older.rename(to: rotated_log_path(current, index + 1)?, overwrite: true)
    }

    index -= 1
  }

  current.rename(to: rotated_log_path(current, 1)?, overwrite: true)
}

pure no_log() -> ServiceLog {
  ServiceLog(pid: 0, out_fd: -1, err_fd: -1, notify_fd: -1, next_ms: 0)
}

proc log_fifo(name: Str, channel: Str) -> Result[Path] {
  fp"{run_dir()?}/log/{name}.{channel}"
}

proc prepare_log_dir(name: Str) -> Result[Path] {
  let current = log_path(name)?

  match current.parent.mkdir() {
    Ok(_) => current
    Err(problem) => Err(XinitError.Failed(kind: "xinit-log", message: problem.message))
  }
}

## Open a FIFO on a high descriptor. A service gets the lowest free one as NOTIFY_FD, and many shells cannot redirect to one above 9.
proc hold_fifo(fifo: Path) -> Result[Int] {
  let low = unix.open_fd(fifo, write: true, nonblock: true, flags: ["nofollow"])?
  defer unix.close_fd(low)
  unix.duplicate_fd(low, min_fd: 64)?
}

## Create the FIFOs of one service and hold them open. Earlier FIFOs of that name keep belonging to the logger that has them open.
proc open_log(name: Str) -> Result[ServiceLog] {
  # The logger tries again before each record, so a full disk does not stop the service.
  let _ = prepare_log_dir(name)
  let dir = fp"{run_dir()?}/log"
  dir.mkdir()
  dir.chmod(0o700)

  for channel in ["out", "err"] {
    let fifo = log_fifo(name, channel)?
    fifo.remove(missing_ok: true)
    fs.mkfifo(fifo, 0o600)
  }

  let out_fd = hold_fifo(log_fifo(name, "out")?)?
  let err_fd = match hold_fifo(log_fifo(name, "err")?) {
    Ok(fd) => fd
    Err(problem) => {
      unix.close_fd(out_fd)
      return Err(problem)
    }
  }
  ServiceLog(pid: 0, out_fd:, err_fd:, notify_fd: -1, next_ms: 0)
}

## Close the scanner's ends. The logger ends once the service's own ends are closed too.
proc close_log(log: ServiceLog) -> Result[ServiceLog] {
  if log.out_fd >= 0 {
    unix.close_fd(log.out_fd)
    unix.close_fd(log.err_fd)
  }

  {...log, out_fd: -1, err_fd: -1}
}

proc end_notify(log: ServiceLog) -> Result[ServiceLog] {
  if log.notify_fd > 0 {
    unix.notify_close(log.notify_fd)
  }

  {...log, notify_fd: -1}
}

proc spawn_logger(service: Service) {
  let argv = [
    "xsh", "--", process.script_path()?.display(), "log-writer", service.name,
    "--max-size", f"{service.log_max_size}", "--keep", f"{service.log_keep}",
  ]
  unix.spawn_process_group(process.command_argv(applet.current_exe()?, argv), notify: true)?
}

## A log with a logger, started or restarted when it has none.
proc ensure_log(service: Service, log: ServiceLog) -> Result[ServiceLog] {
  return log when service.log == "none" or service.kind != "longrun" or fake_pids()

  let opened = if log.out_fd < 0 { open_log(service.name)? } else { log }

  let now = elapsed_now_ms()?

  return opened when opened.pid > 0 or now < opened.next_ms

  match spawn_logger(service) {
    Ok(child) => {...opened, pid: child.pid, notify_fd: child.notify_fd, next_ms: now + 1000}
    Err(problem) => {
      if log.out_fd < 0 {
        let _ = close_log(opened)
      }
      Err(problem)
    }
  }
}

pure log_record(time: Str, channel: Str, partial: Bool, body: Bytes) -> Bytes {
  bytes.concat([bytes.from_text(f"{time} {channel} {if partial { "P" } else { "F" }} "), body, b"\n"])
}

## Cut a chunk into records. Text after the last newline waits in `pending` until it is a full line, too long, or flushed.
pure log_records(channel: LogStream, chunk: Bytes, time: Str, flush: Bool) -> LogCut {
  let parts = bytes.concat([channel.pending, chunk]).split(b"\n")
  var rest = b""
  let records = collect {
    for index, part in parts {
      let complete = index < parts.len() - 1
      var at = 0
      while part.len() - at > log_line_bytes {
        yield log_record(time, channel.name, true, part[at..at + log_line_bytes])
        at += log_line_bytes
      }
      let tail = part[at..]
      if complete {
        yield log_record(time, channel.name, false, tail)
      } else if flush and ! tail.is_empty() {
        yield log_record(time, channel.name, true, tail)
      } else {
        rest = tail
      }
    }
  }
  {channel: {...channel, pending: rest}, records}
}

## Append whole records, or none: a write that fails part way is cut off again.
proc append_records(name: Str, data: Bytes) {
  let current = log_path(name)?

  if ! current.exists() {
    current.parent.mkdir()
    current.write(b"", mode: 0o600)
  }

  let size = current.metadata()?.size

  match bytes.write_at(current, size, data) {
    Ok(_) => {}
    Err(problem) => {
      let _ = current.truncate(size)
      return Err(problem)
    }
  }
}

## Write records, rotating before one that would pass the cap. Records that cannot be written are dropped and counted, and the count is the next record once the log is writable again.
proc store_records(name: Str, records: List[Bytes], time: Str, drops: LogDrops, max_size: Int, keep: Int) -> LogDrops {
  let current = log_path(name)?
  let rotates = max_size > 0 and keep > 0
  var lost = drops
  var index = 0

  while index < records.len() or (records.is_empty() and lost.records > 0) {
    let used = if let Ok(info) = current.metadata() { info.size } else { 0 }
    var batch: List[Bytes] = []
    var length = 0

    if lost.records > 0 {
      let notice = f"dropped {lost.records} records, {lost.bytes} bytes: {lost.reason}"
      batch += [log_record(time, "xinit", false, bytes.from_text(notice))]
      length = batch[0].len()
    }

    let first = index

    while index < records.len() {
      let size = records[index].len()
      break when rotates and index > first and used + length + size > max_size
      break when length > log_chunk_bytes
      batch += [records[index]]
      length += size
      index += 1
    }

    if rotates and used > 0 and used + length > max_size {
      let _ = rotate_log(name, keep)
    }

    match append_records(name, bytes.concat(batch)) {
      Ok(_) => { lost = LogDrops(records: 0, bytes: 0, reason: "") }
      Err(problem) => {
        let count = index - first
        let notice_bytes = if lost.records > 0 { batch[0].len() } else { 0 }
        lost = LogDrops(records: lost.records + count, bytes: lost.bytes + length - notice_bytes, reason: problem.message.replace("\n", with: " "))
        break when records.is_empty()
      }
    }
  }

  lost
}

## Take the write lock of a service's log. A logger that still holds it belongs to an earlier start: it is told to finish, which it does within its drain limit.
proc lock_log(name: Str) -> Result[FsFile] {
  let file = fs.open_file(fp"{run_dir()?}/log/{name}.lock", create: true)?
  let asked_after = time.monotonic()? + 200000000
  var asked = false

  while fs.set_range(file, 0, 1, .Exclusive) is Err(_) {
    if ! asked and time.monotonic()? > asked_after {
      if let Ok(pid) = (file.read_at(0, 32)? as Str).trim().parse_int() {
        asked = true
        let _ = process.kill(pid, signal: "TERM")
      }
    }
    time.sleep(20ms)
  }

  file.resize(0)
  file.write_at(0, f"{process.current_pid()?}\n")
  file
}

## A log written before records had a header moves aside whole, and one that a crash cut off gets its newline.
proc adopt_log(name: Str, keep: Int) {
  let current = log_path(name)?

  if ! current.exists() {
    current.write(b"", mode: 0o600)
    return
  }

  let data = current.read_bytes()?
  return when data.is_empty()

  if parse_log_line(data[..33]).time == "" {
    rotate_log(name, if keep > 0 { keep } else { 1 })
  } else if ! data.ends_with(b"\n") {
    append_records(name, b"\n")
  }
}

proc log_time(epoch_ms: Int) -> Result[Str] {
  time.format_ms(epoch_ms, "%Y-%m-%dT%H:%M:%S.%3NZ", utc: true)?
}

## The logger of one service: the only process that writes or rotates its log. It ends when every writer has closed both FIFOs, or soon after TERM.
proc write_log(name: Str, max_size: Int, keep: Int) {
  unix.signal_setup(["TERM", "INT", "HUP"])
  var channels = [
    LogStream(name: channel, fd: unix.open_fd(log_fifo(name, channel)?, nonblock: true, flags: ["nofollow"])?, pending: b"")
    for channel in ["out", "err"]
  ]

  if let Ok(fd) = env_value("NOTIFY_FD", "").parse_int() {
    unix.write_all_fd(fd, b"r")
    unix.close_fd(fd)
  }

  let lock = lock_log(name)?
  let _ = adopt_log(name, keep)
  var drops = LogDrops(records: 0, bytes: 0, reason: "")
  var deadline = 0

  while ! channels.is_empty() {
    let waiting = drops.records > 0 or (channels |> any { ! .pending.is_empty() })
    let timeout = if deadline > 0 { 50ms } else if waiting { log_partial_wait } else { null }
    let events = unix.poll_fds([{fd: channel.fd, events: ["readable"]} for channel in channels], timeout:)?

    if "TERM" in unix.take_signals()? and deadline == 0 {
      deadline = time.monotonic()? + log_drain_ns
    }

    let expired = deadline > 0 and time.monotonic()? >= deadline
    let ready = [event.fd for event in events]
    let now = log_time(time.now())?
    var records: List[Bytes] = []
    var open: List[LogStream] = []

    for channel in channels {
      var chunk = b""
      var ended = expired

      if channel.fd in ready {
        match unix.read_fd(channel.fd, log_chunk_bytes) {
          Ok(data) => {
            chunk = data
            ended = expired or data.is_empty()
          }
          Err(problem) => {
            return Err(problem) unless problem.errno == 11 or problem.errno == 35
          }
        }
      }

      let cut = log_records(channel, chunk, now, ended or ready.is_empty())
      records += cut.records

      if ended {
        unix.close_fd(channel.fd)
      } else {
        open += [cut.channel]
      }
    }

    channels = open

    if ! records.is_empty() or drops.records > 0 {
      drops = store_records(name, records, now, drops, max_size, keep)
    }
  }

  lock.close()
}

proc wait_ready(service: Service, pid = 0) -> Result[Bool] {
  return true when "ready" not in service.hooks

  let status = process.run(hook_command(service, "ready", pid)?)?

  guard status.ok or status.exited_with(hook_reported) else {
    return Err(XinitError.Failed(kind: "xinit-hook", message: f"{service.name}: ready hook failed"))
  }

  status.ok
}

## The command that runs one hook of a service in its own process.
proc hook_command(service: Service, step: Str, service_pid: Int) -> Result[Command] {
  let test_xsh = if test_mode() { env_value("XINIT_TEST_XSH", "") } else { "" }
  let xsh = if test_xsh == "" { applet.current_exe()? } else { fp"{test_xsh}" }
  let test_script = if test_mode() { env_value("XINIT_TEST_SCRIPT", "") } else { "" }
  let script = path.absolute(if test_script == "" { process.script_path()? } else { fp"{test_script}" })?
  process.command_argv(
    xsh,
    [xsh.display(), script.display(), "--", "hook", step, service.path.display()],
    env: {XINIT_SERVICE_PID: f"{service_pid}"},
  )
}

## Starts a command in its own process group on the scanner's own output streams.
proc spawn_attached(command: Command) -> Result[Int] {
  let streams = if p"/proc/self/fd".exists() { p"/proc/self/fd" } else { p"/dev/fd" }
  unix.spawn_process_group_log(command, fp"{streams}/1", stderr: fp"{streams}/2")?.pid
}

proc call_hook(service: Service, step: Str) [fs, process, env, time, error] {
  let loaded = module.load(service.path)?.require(ServiceFile)?

  if step == "start" {
    loaded.start()
  } else if step == "stop" {
    loaded.stop()
  } else if step == "reload" {
    loaded.reload()
  } else if step == "finish" {
    loaded.finish()
  } else {
    let deadline = elapsed_now_ms()? + service.ready_timeout_ms

    while ! (loaded.ready() ?? false) {
      exit hook_reported when elapsed_now_ms()? > deadline
      time.sleep(100ms)
    }
  }
}

proc hook_process(step: Str, path_value: Path) {
  let service = load_service_path(path_value)?

  guard step in service.hooks else {
    return Err(XinitError.Failed(kind: "xinit-hook", message: f"{service.name} has no {step}() hook"))
  }

  if let Err(problem) = call_hook(service, step) {
    report_unit_failure(service.name, step, problem)
    exit hook_reported
  }
}

## Runs one hook to its end, for a command that no scanner carries out.
proc run_hook(service: Service, step: Str, service_pid = 0) -> Result[Bool] {
  return false when step not in service.hooks

  guard process.run(hook_command(service, step, service_pid)?)?.ok else {
    return Err(XinitError.Failed(kind: "xinit-hook", message: f"{service.name}: {step} hook failed"))
  }

  true
}

proc reload_unit(service: Service, pid: Int) {
  if run_hook(service, "reload", pid) {} else if pid > 0 {
    unix.kill_process_group(pid, "HUP")
  }
}

proc cleanup_failed_start(service: Service, pid: Int, cgroup_path: Str, failure: Error) {
  if pid > 0 {
    match unix.shutdown_process_groups([pid], time.millis(service.stop_timeout_ms), 100ms) {
      Ok(cleanup) => {
        guard cleanup.remaining.is_empty() else {
          return Err(XinitError.Cleanup(message: f"{service.name}: {failure.message}; retained process group {pid}"))
        }
      }
      Err(cleanup_failure) => {
        return Err(XinitError.Cleanup(message: f"{service.name}: {failure.message}; cleanup failed: {cleanup_failure.message}"))
      }
    }
  }

  release_cgroup(service, cgroup_path)
}

proc spawned_readiness(service: Service, pid: Int, cgroup_path: Str) -> Result[Bool] {
  match wait_ready(service, pid) {
    Ok(ready) => ready
    Err(failure) => {
      cleanup_failed_start(service, pid, cgroup_path, failure)
      Err(failure)
    }
  }
}

proc account_failure(service: Service, field: Str, account: Str, failure: Error) -> Result[Command] {
  Err(XinitError.Failed(kind: "xinit-run-as", message: f"{service.name}: {field} '{account}': {failure.message}"))
}

## The command a service starts, confined and under the account its fields name. Both are resolved on every start, so a path or name that is unknown now fails this start alone.
proc service_command(service: Service) -> Result[Command] {
  let command = confined_command(service)?
  let run_as = service.run_as
  return command when run_as == null

  let account = match user.lookup(run_as.user) {
    Ok(found) => found
    Err(failure) => { return account_failure(service, "run_as.user", run_as.user, failure) }
  }
  let gid = if run_as.group == "" {
    account.gid
  } else {
    match group.lookup(run_as.group) {
      Ok(found) => found.gid
      Err(failure) => { return account_failure(service, "run_as.group", run_as.group, failure) }
    }
  }
  let groups = if run_as.supplementary_groups { user.groups(account.name, primary_gid: gid)? } else { [] }
  process.with_credentials(command, uid: account.uid, gid:, groups:)?
}

proc confined_command(service: Service) -> Result[Command] {
  let confine = service.confine
  return service.command when confine == null

  # /run is empty at every boot, so nothing else has made a service's own directory there.
  for item in confine.write {
    if item.starts_with("/run/") and ! fp"{item}".exists() { fp"{item}".mkdir() }
  }

  process.with_confinement(service.command, read: [fp"{item}" for item in confine.read], write: [fp"{item}" for item in confine.write], tcp: confine.network)
}

proc spawn_service(service: Service, restarts: Int, notify: Bool, log: ServiceLog) -> Result[SpawnResult] {
  let cgroup_path = if service.cpu_max > 0 and fake_pids() and env_value("XSH_CGROUP_ROOT", "") == "" {
    f"dry-run:/xinit/{service.name}"
  } else {
    ""
  }

  if service.kind == "oneshot" or service.kind == "scripted" {
    if ! run_hook(service, "start") {
      let status = process.run(service_command(service)?)?

      if ! status.ok {
        return Err(XinitError.Failed(kind: "xinit-service", message: f"{service.name}: start failed"))
      }
    }

    return {
      status: {
        name: service.name,
        desired: "up",
        state: "running",
        pid: 0,
        supervisor_pid: 0,
        log: service.log,
        restarts,
        ready: wait_ready(service)?,
        cgroup_path,
        start_time_ms: 0,
      },
      notify_fd: -1,
    }
  }

  let cgroup = prepare_cgroup(service)?
  errdefer { if cgroup != null { let _ = cgroup.remove_dir() } }
  let resolved = service_command(service)?
  let command = if cgroup == null { resolved } else { process.with_cgroup(resolved, cgroup) }
  let owned = if cgroup == null { cgroup_path } else { cgroup.display() }
  let use_notify = notify and service.readiness == "notify"
  let defer_ready = notify and ! use_notify and "ready" in service.hooks
  let settled_state = if defer_ready { "starting" } else { "running" }

  if service.log == "none" {
    let child = unix.spawn_process_group(command, notify: use_notify)?
    let ready = if use_notify or defer_ready { false } else { spawned_readiness(service, child.pid, owned)? }

    return {
      status: {
        name: service.name,
        desired: "up",
        state: settled_state,
        pid: child.pid,
        supervisor_pid: 0,
        log: service.log,
        restarts,
        ready,
        cgroup_path: owned,
        start_time_ms: 0,
      },
      notify_fd: child.notify_fd,
    }
  }

  let child = if log.out_fd >= 0 {
    unix.spawn_process_group_log(
      command, log_fifo(service.name, "out")?, notify: use_notify, stderr: log_fifo(service.name, "err")?,
    )?
  } else {
    let current = prepare_log_dir(service.name)?
    unix.spawn_process_group_log(command, current, notify: use_notify)?
  }
  let ready = if use_notify or defer_ready { false } else { spawned_readiness(service, child.pid, owned)? }

  {
    status: {
      name: service.name,
      desired: "up",
      state: settled_state,
      pid: child.pid,
      supervisor_pid: 0,
      log: service.log,
      restarts,
      ready,
      cgroup_path: owned,
      start_time_ms: 0,
    },
    notify_fd: child.notify_fd,
  }
}

## The log of a service that no scanner owns. Its logger must have both FIFOs open before this process lets go of them.
proc start_log(service: Service) -> Result[ServiceLog] {
  return no_log() when service.log == "none" or service.kind != "longrun" or fake_pids()

  let log = open_log(service.name)?
  let started = try {
    let child = spawn_logger(service)
    defer unix.notify_close(child.notify_fd)
    wait until unix.notify_ready(child.notify_fd)? within 5s every 10ms
  }

  if let Err(problem) = started {
    let _ = close_log(log)
    return Err(XinitError.Failed(kind: "xinit-log", message: f"{service.name}: logger did not start: {problem.message}"))
  }

  log
}

proc start_one_service(name: Str) -> Result[SavedStatus] {
  let current = read_status(name)?

  return current when current.pid > 0 and current.state == "running"

  let service = load_service(name)?

  let log = start_log(service)?
  let started = spawn_service(service, current.restarts, false, log)
  let _ = close_log(log)
  let base = started?.status

  let recorded = try {
    let start_time_ms = if base.pid > 0 { pid_start_time(base.pid)? } else { 0 }

    let status: SavedStatus = SavedStatus(
      name: base.name,
      desired: base.desired,
      state: base.state,
      pid: base.pid,
      supervisor_pid: base.supervisor_pid,
      log: base.log,
      restarts: base.restarts,
      ready: base.ready,
      cgroup_path: base.cgroup_path,
      start_time_ms:,
    )

    write_status(status)
    status
  }

  match recorded {
    Ok(status) => status
    Err(failure) => {
      cleanup_failed_start(service, base.pid, base.cgroup_path, failure)
      Err(failure)
    }
  }
}

proc scanner_active() -> Result[Bool] {
  return false when fake_pids()

  let marker = scanner_marker_path()?

  return false unless marker.exists()

  let raw = json.read(marker)?
  let pid = json.get(raw, ["pid"], 0).require(Int)?
  let start_time_ms = json.get(raw, ["start_time_ms"], 0).require(Int)?

  return false when pid <= 0

  let observed = pid_start_time(pid)?

  observed > 0 and (start_time_ms <= 0 or observed == start_time_ms)
}

proc request_desired(name: Str, desired: Str, qualifier = "") {
  let dir = inbox_dir()?
  let group_gid = control_group_gid()?
  let target = fp"{dir}/{name}"
  let scratch = fp"{dir}/.{name}.{process.current_pid()?}.tmp"
  let text = if qualifier == "" { desired } else { f"{desired} {qualifier}" }

  scratch.write(text, mode: 0o770)
  defer scratch.remove()
  fs.set_owner(scratch, gid: group_gid)

  if qualifier == "" {
    scratch.rename(to: target, overwrite: true)
  } else {
    match scratch.rename(to: target, overwrite: false) {
      Ok(_) => {}
      Err(failure) => {
        return Err(
          XinitError.Failed(
            kind: "xinit-control-busy",
            message: f"{name}: another control request is pending: {failure.message}",
          ),
        )
      }
    }
  }

  wake_scanner()
  print f"{name} {desired} queued"
}

proc wake_scanner() {
  return unless ! fake_pids()

  let marker = scanner_marker_path()?

  return unless marker.exists()

  let raw = json.read(marker)?
  let pid = json.get(raw, ["pid"], 0).require(Int)?
  let start_time_ms = json.get(raw, ["start_time_ms"], 0).require(Int)?

  return unless pid > 0 and start_time_ms > 0 and pid_start_time(pid)? == start_time_ms

  let fd = unix.open_fd(scanner_wake_path()?, write: true, nonblock: true, flags: ["nofollow"])?
  defer unix.close_fd(fd)
  match unix.write_fd(fd, b"w") {
    Ok(_) => {}
    Err(failure) => {
      return Err(failure) unless failure.errno == 11 or failure.errno == 35
    }
  }
}

proc require_scanner_for_owner(qualifier: Str) {
  if qualifier != "" and ! scanner_active() {
    return Err(
      XinitError.Failed(kind: "xinit-control", message: "an owner qualifier needs a running scanner"),
    )
  }
}

proc start_service(name: Str, qualifier = "") {
  require_scanner_for_owner(qualifier)

  if scanner_active() {
    request_desired(name, "up", qualifier)
    return
  }

  let required = required_names(name)?
  var last = default_status(name)

  for item in plan_service_start(name)? {
    if item in required {
      last = start_one_service(item)?
    } else {
      if let Ok(status) = start_one_service(item) {
        last = status
      }
    }
  }

  print status_line(last)
}

proc running_dependents(name: Str) -> Result[List[Str]] {
  let services = all_services()?
  let out = collect {
    for service in services {
      if service.name != name and name in required_dependencies(service) {
        let status = read_status(service.name)?

        yield service.name when status.state == "running"
      }
    }
  }

  out
}

proc stop_service(name: Str, qualifier = "") {
  require_scanner_for_owner(qualifier)

  if scanner_active() {
    request_desired(name, "down", qualifier)
    return
  }

  let dependents = running_dependents(name)?

  if ! dependents.is_empty() {
    return Err(XinitError.Failed(kind: "xinit-deps", message: f"{name}: running dependents: {dependents.join(", ")}"))
  }

  let current = read_status(name)?
  let service = load_service(name)?

  if run_hook(service, "stop", current.pid) {} else if current.pid > 0 {
    unix.kill_process_group(current.pid, "TERM")
    time.sleep(time.millis(service.stop_timeout_ms))

    match unix.kill_process_group(current.pid, "KILL") {
      Ok(_) | Err(_) => {}
    }
  }

  release_cgroup(service, current.cgroup_path)

  let stopped = {
    name: current.name,
    desired: "down",
    state: "down",
    pid: 0,
    supervisor_pid: 0,
    log: current.log,
    restarts: current.restarts,
    ready: false,
    cgroup_path: "",
    start_time_ms: 0,
  }

  write_status(stopped)
  print status_line(stopped)
}

proc restart_service(name: Str) {
  if scanner_active() {
    request_desired(name, "restart")
    return
  }

  stop_service(name)
  let status = start_one_service(name)?
  print status_line(status)
}

proc reload_service(name: Str) [fs, process, env, time, error, net] {
  if scanner_active() {
    request_desired(name, "reload")
    return
  }

  let current = read_status(name)?
  reload_unit(load_service(name)?, current.pid)
  print status_line(current)
}

proc show_status(name: Str) {
  var current = read_status(name)?

  if let Ok(loaded) = load_service(name) {
    current = read_status(loaded.name)?
    require_service_file(loaded.path)
    let module_value = module.load(loaded.path)?.require(ServiceFile)?

    if "status" in module_value.keys() {
      let detail = module_value.status() ?? { f"status-error={.message.replace("\n", with: " ")}" }

      if detail != "" {
        print f"{status_line(current)} {detail}"
        return
      }
    }
  }

  print status_line(current)
}

## The retained files of a log, oldest first. They are opened newest first, because a rotation only moves a file to a higher number; one seen twice counts once. With `after`, only files newer than that inode, and `found` tells whether it still exists.
proc open_logs(name: Str, after = 0) -> LogFiles {
  let current = log_path(name)?
  var files: List[OpenLog] = []
  var index = 0
  var gaps = 0

  while gaps < 2 {
    match fs.open_file(if index == 0 { current } else { rotated_log_path(current, index)? }, writable: false) {
      Ok(file) => {
        let inode = file.identity()?.ino
        return {files, found: true} when after > 0 and inode == after
        if files |> any { .inode == inode } {
          file.close()
        } else {
          files = [OpenLog(file:, inode:)] + files
        }
        gaps = 0
      }
      Err(_) => { gaps += 1 }
    }
    index += 1
  }

  {files, found: false}
}

## Read whole lines from an offset. A line still being written is left for the next read.
proc read_log(log: OpenLog, offset: Int, whole: Bool) -> Result[Bytes] {
  let size = log.file.size()?
  return b"" when size <= offset
  let data = log.file.read_at(offset, size - offset)?
  return data when whole or data.ends_with(b"\n")
  let tail = (data.split(b"\n") |> last) ?? b""
  data[..data.len() - tail.len()]
}

## The header of a record is 31 bytes for the service's own output and 33 for xinit's notes. Any other line has no time.
pure parse_log_line(line: Bytes) -> LogRecord {
  for width in [31, 33] {
    if let Ok(head) = line[..width].utf8() {
      if log_record_re.matches(head) {
        let parts = head.split(" ")
        return {time: parts[0], channel: parts[1], partial: parts[2] == "P", body: line[width..]}
      }
    }
  }

  {time: "", channel: "", partial: false, body: line}
}

pure log_lines(data: Bytes) -> List[LogRecord] {
  return [] when data.is_empty()
  let text = if data.ends_with(b"\n") { data[..data.len() - 1] } else { data }
  [parse_log_line(line) for line in text.split(b"\n")]
}

## Print records. `open` is the channel whose last piece had no newline yet, and the new one is returned.
proc print_log(records: List[LogRecord], timestamps: Bool, open: Str) -> Str {
  var channel = open
  let out = collect {
    for record in records {
      let continues = channel != "" and channel == record.channel
      if channel != "" and ! continues {
        yield b"\n"
      }
      if timestamps and ! continues and record.time != "" {
        yield bytes.from_text(f"{record.time} {record.channel} ")
      }
      yield record.body
      if record.partial {
        channel = record.channel
      } else {
        yield b"\n"
        channel = ""
      }
    }
  }
  unix.write_all_fd(1, bytes.concat(out))
  channel
}

## The last `count` lines, counting the pieces of one long line as one.
pure last_log_lines(records: List[LogRecord], count: Int) -> List[LogRecord] {
  return [] when count == 0
  var index = records.len()
  var seen = 0

  while index > 0 {
    index -= 1
    let continues = index > 0 and records[index - 1].partial and records[index - 1].channel == records[index].channel
    if ! continues {
      seen += 1
      break when seen == count
    }
  }

  records[index..]
}

proc show_logs(name: Str, view: LogView) {
  let logs = open_logs(name).files
  var records: List[LogRecord] = []
  var offset = 0

  for index, log in logs {
    let data = read_log(log, 0, index < logs.len() - 1)?
    offset = data.len()
    records += log_lines(data)
  }

  if let since = view.since {
    let cutoff = log_time(time.now() - since / 1ms)?
    records = [record for record in records if record.time >= cutoff]
  }

  if let count = view.lines {
    records = last_log_lines(records, count)
  }

  let open = print_log(records, view.timestamps, "")

  if view.follow {
    follow_log(name, if logs.is_empty() { null } else { logs[logs.len() - 1] }, offset, view.timestamps, open)
  } else if open != "" {
    unix.write_all_fd(1, b"\n")
  }
}

## The inode at a path, or 0 while a rotation has nothing there.
proc log_inode(path_value: Path) -> Int {
  if let Ok(info) = fs.stat(path_value) { info.ino } else { 0 }
}

## Print records as they arrive. A rotated file is read to its end before the files that came after it.
proc follow_log(name: Str, last_log: OpenLog?, start: Int, timestamps: Bool, open_stream: Str) {
  let current = log_path(name)?
  var log = last_log
  var offset = start
  var open = open_stream

  while true {
    let rotated = if let info = log { log_inode(current) not in [0, info.inode] } else { true }

    if let info = log {
      let data = read_log(info, offset, rotated)?
      offset += data.len()
      open = print_log(log_lines(data), timestamps, open)
    }

    if rotated {
      let newer = open_logs(name, if let info = log { info.inode } else { 0 })
      if let info = log {
        info.file.close()
        if ! newer.found {
          eprint --flush f"xinit: {name}: records may be missing: the log rotated past this reader"
        }
      }
      if newer.files.is_empty() {
        time.sleep(200ms)
      }
      for index, next in newer.files {
        log = next
        offset = 0
        if index < newer.files.len() - 1 {
          open = print_log(log_lines(read_log(next, 0, true)?), timestamps, open)
          next.file.close()
        }
      }
    } else {
      time.sleep(200ms)
    }
  }
}

proc check_service(...targets: List[Str]) {
  let services = if targets.is_empty() { all_services()? } else { [load_service(targets[0])?] }
  check_service_graph(services)
  let names = [service.name for service in services].join(" ")

  if names == "" {
    print "valid 0 services"
  } else {
    print f"valid {services.len()} service(s): {names}"
  }
}

pure escalate_delay(used_ms: Int, max_delay_ms: Int) -> Int {
  return max_delay_ms when max_delay_ms > 0 and used_ms > max_delay_ms / 2

  used_ms * 2
}

pure restart_wanted(restart_mode: Str, clean_exit: Bool) -> Bool {
  restart_mode == "always" or (restart_mode == "on_failure" and ! clean_exit)
}

pure restart_delay(service: Service, current_delay: Int, started_at: Int, now: Int) -> Int {
  return service.delay_ms when now >= started_at and now - started_at >= service.stable_after_ms

  current_delay
}

pure unit_init(service: Service) -> ServiceUnit {
  {
    service,
    desired: "up",
    state: "pending",
    pid: 0,
    restarts: 0,
    ready: false,
    cgroup_path: "",
    next_ms: 0,
    current_delay: service.delay_ms,
    started_at: 0,
    notify_fd: -1,
    hook: idle_hook,
    ending: no_ending,
    settled: "",
    log: no_log(),
  }
}

pure unit_reset(unit: ServiceUnit, state: Str) -> ServiceUnit {
  let desired = if state == "pending" { "up" } else { "down" }
  {...unit_init(unit.service), desired, state, restarts: unit.restarts, log: unit.log}
}

pure unit_live(unit: ServiceUnit) -> Bool {
  unit.state == "running" or unit.state == "starting"
}

pure unit_ending(unit: ServiceUnit) -> Bool {
  unit.state == "stopping" or unit.state == "finishing"
}

pure unit_state_label(unit: ServiceUnit) -> Str {
  return "failed" when unit.state == "failed"

  return "running" when unit.state == "running"

  return "starting" when unit.state == "starting"

  return unit.state when unit_ending(unit)

  return "dead" when unit.state == "dead"

  "down"
}

pure unit_saved_status(unit: ServiceUnit) -> SavedStatus {
  {
    name: unit.service.name,
    desired: unit.desired,
    state: unit_state_label(unit),
    pid: if unit.pid > 0 { unit.pid } else { 0 },
    supervisor_pid: 0,
    log: unit.service.log,
    restarts: unit.restarts,
    ready: unit.state == "running" and unit.ready,
    cgroup_path: unit.cgroup_path,
    start_time_ms: 0,
  }
}

pure reverse_units(units: List[ServiceUnit]) -> List[ServiceUnit] {
  var i = units.len() - 1

  let out: List[ServiceUnit] = collect {
    while i >= 0 {
      yield units[i]
      i -= 1
    }
  }

  out
}

pure unit_stopped(unit: ServiceUnit) -> Bool {
  unit.state == "stopped" or (unit.state == "failed" and unit.desired == "down")
}

pure all_units_stopped(units: List[ServiceUnit]) -> Bool {
  for unit in units {
    return false unless unit_stopped(unit)
  }

  true
}

proc begin_hook(unit: ServiceUnit, step: Str, now: Int) -> ServiceUnit {
  let hook = match spawn_attached(hook_command(unit.service, step, unit.pid)?) {
    Ok(pid) => HookRun(step:, pid:, deadline: if step == "ready" { 0 } else { now + unit.service.hook_timeout_ms })
    Err(problem) => {
      report_unit_failure(unit.service.name, step, problem)
      HookRun(step:, pid: 0, deadline: if step == "ready" { 0 } else { now })
    }
  }
  {...unit, hook}
}

proc report_hook_exit(unit: ServiceUnit, status: Status) {
  return when status.ok or status.exited_with(hook_reported)

  let subject = if unit.service.kind != "longrun" and "start" not in unit.service.hooks and unit.hook.step == "start" {
    f"{unit.service.name}: start failed"
  } else {
    f"the {unit.hook.step} hook ended"
  }
  report_unit_failure(
    unit.service.name,
    unit.hook.step,
    XinitError.Failed(kind: "xinit-hook", message: f"{subject} with status {status.shell_code()?}"),
  )
}

## Takes the step that waits for the hook of a unit. `left` holds the process group of a hook that has not ended.
proc hook_ended(unit: ServiceUnit, succeeded: Bool, left: List[Int], now: Int) -> Result[ServiceUnit] {
  let idle: ServiceUnit = {...unit, hook: idle_hook}
  let step = unit.hook.step

  if step == "stop" {
    let settled = if ! succeeded and unit.desired == "down" { "failed" } else { unit.settled }
    let groups = if succeeded { left } else { left.extend(started_groups([unit.pid])) }
    return begin_ending({...idle, settled}, groups, "finish", now, tree: true)?
  }

  if step == "finish" {
    let settled = if ! succeeded and unit.settled != "pending" { "failed" } else { unit.settled }
    return begin_ending({...idle, settled}, left, "settle", now)?
  }

  return begin_ending(idle, left, "", now)? when step == "reload"

  if step == "start" {
    return fail_unit(idle, unit.restarts, now)? when ! succeeded
    return mark_unit_running(idle, true)? when "ready" not in unit.service.hooks
    return begin_hook({...idle, started_at: now}, "ready", now)
  }

  return mark_unit_running(idle, true)? when succeeded

  {...unit, hook: HookRun(step:, pid: 0, deadline: 0)}
}

proc expire_hook(unit: ServiceUnit, now: Int) -> Result[ServiceUnit] {
  if unit.hook.pid > 0 {
    report_unit_failure(
      unit.service.name,
      unit.hook.step,
      XinitError.Failed(kind: "xinit-hook", message: f"the {unit.hook.step} hook did not end within {unit.service.hook_timeout_ms} ms"),
    )
  }

  hook_ended(unit, false, started_groups([unit.hook.pid]), now)?
}

proc mark_unit_running(unit: ServiceUnit, ready: Bool) -> Result[ServiceUnit] {
  let running: ServiceUnit = {...unit, state: "running", ready, notify_fd: -1}
  write_status(unit_saved_status(running))
  running
}

proc advance_readiness(unit: ServiceUnit, now: Int) -> Result[ServiceUnit] {
  return unit when unit.hook.step == "start"

  if unit.hook.step == "" and unit.service.readiness != "notify" and "ready" in unit.service.hooks {
    return begin_hook(unit, "ready", now)
  }

  return unit when now - unit.started_at < unit.service.ready_timeout_ms

  # A child exit or a signal that ended the last wait can hide a notification.
  let ready = unit.notify_fd > 0 and unix.notify_ready(unit.notify_fd)?

  if unit.notify_fd > 0 {
    unix.notify_close(unit.notify_fd)
  }

  if ! ready {
    eprint --flush f"xinit-readiness-timeout: service={unit.service.name} timeout_ms={unit.service.ready_timeout_ms}"
  }

  let running = mark_unit_running(unit, ready)?
  return running unless unit.hook.step == "ready"

  begin_ending({...running, hook: idle_hook}, started_groups([unit.hook.pid]), "", now)?
}

# A descriptor is ready when the service notified or closed it. A closed one stays ready, so waiting for it again
# would never sleep; the service then has until its readiness timeout, as if it had stayed silent.
proc take_notification(unit: ServiceUnit, ready_fds: List[Int]) -> Result[ServiceUnit] {
  return unit when unit.notify_fd not in ready_fds
  let notified = unix.notify_ready(unit.notify_fd)?
  unix.notify_close(unit.notify_fd)
  return mark_unit_running(unit, true)? when notified
  {...unit, notify_fd: -1}
}

pure unit_state_of(units: List[ServiceUnit], name: Str) -> Str {
  for unit in units {
    return unit.state when unit.service.name == name
  }

  ""
}

pure need_satisfied(units: List[ServiceUnit], name: Str) -> Bool {
  for unit in units {
    return unit.state == "running" and unit.ready when unit.service.name == name
  }

  true
}

pure gate_satisfied(units: List[ServiceUnit], service: Service) -> Bool {
  for dep in service.need {
    return false when ! need_satisfied(units, dep)
  }

  for dep in service.uses.extend(service.after) {
    let state = unit_state_of(units, dep)

    return false when state not in ["", "running", "stopped", "failed"]
  }

  true
}

pure unit_blocked(units: List[ServiceUnit], unit: ServiceUnit) -> Bool {
  unit.desired == "up" and unit.state == "pending" and ! gate_satisfied(units, unit.service)
}

proc report_unit_failure(name: Str, step: Str, problem: Error) {
  eprint --flush f"xinit-{step}-failed: service={name} {problem.message}"
}

proc fail_unit(unit: ServiceUnit, restarts: Int, now: Int) -> Result[ServiceUnit] {
  let failed: ServiceUnit = {
    ...unit,
    state: "failed",
    pid: 0,
    restarts,
    ready: false,
    cgroup_path: "",
    next_ms: now + unit.current_delay,
    current_delay: escalate_delay(unit.current_delay, unit.service.max_delay_ms),
    notify_fd: -1,
  }
  write_status(unit_saved_status(failed))
  failed
}

proc mark_unit_failed(unit: ServiceUnit, restarts: Int, step: Str, problem: Error) -> Result[ServiceUnit] {
  report_unit_failure(unit.service.name, step, problem)
  fail_unit(unit, restarts, elapsed_now_ms()?)?
}

pure retry_failed_start(unit: ServiceUnit) -> Bool {
  unit.state == "failed" and restart_wanted(unit.service.restart_mode, false)
}

## Close the log of a unit that will not run again, and give one that lost its logger a new one.
proc maintain_log(unit: ServiceUnit) -> Result[ServiceUnit] {
  return unit when unit.log.out_fd < 0

  let log = if unit.log.notify_fd > 0 and unix.notify_ready(unit.log.notify_fd)? { end_notify(unit.log)? } else { unit.log }
  let ended = unit.state == "stopped" or (unit.state == "failed" and (unit.desired == "down" or ! retry_failed_start(unit)))
  return {...unit, log: close_log(log)?} when ended and log.pid > 0 and log.notify_fd < 0

  match ensure_log(unit.service, log) {
    Ok(log) => {...unit, log}
    Err(problem) => {
      eprint --flush f"xinit-log-failed: service={unit.service.name} {problem.message}"
      {...unit, log: {...log, next_ms: elapsed_now_ms()? + 1000}}
    }
  }
}

proc begin_start(unit: ServiceUnit, restarts: Int, now: Int) -> Result[ServiceUnit] {
  if unit.service.kind != "longrun" {
    let command = if "start" in unit.service.hooks { hook_command(unit.service, "start", 0)? } else { service_command(unit.service)? }
    let pid = spawn_attached(command)?
    return {...unit, state: "starting", restarts, started_at: now, hook: HookRun(step: "start", pid:, deadline: 0)}
  }

  let spawned = spawn_service(unit.service, restarts, true, unit.log)?
  let started: ServiceUnit = {
    ...unit,
    state: if spawned.notify_fd > 0 { "starting" } else { spawned.status.state },
    pid: spawned.status.pid,
    restarts,
    ready: spawned.status.ready,
    cgroup_path: spawned.status.cgroup_path,
    started_at: now,
    notify_fd: spawned.notify_fd,
  }

  return begin_hook(started, "ready", now) when started.state == "starting" and started.notify_fd <= 0

  started
}

proc reconcile_one(held: ServiceUnit, units: List[ServiceUnit], now: Int) -> Result[ServiceUnit] {
  let unit = advance_ending(held, now)?
  return expire_hook(unit, now)? when unit.hook.deadline > 0 and now >= unit.hook.deadline

  return unit when unit.ending.deadline > 0

  return advance_readiness(unit, now)? when unit.state == "starting"

  return unit when unit.desired != "up"

  return unit when unit.state not in ["pending", "dead"] and ! retry_failed_start(unit)

  return unit when unit.state == "pending" and ! gate_satisfied(units, unit.service)

  return unit unless spawn_due(unit.pid, now, unit.next_ms)

  if unit.service.kind == "unloaded" {
    return match load_contained_service(unit.service.name) {
      Ok(service) => {...unit_init(service), restarts: unit.restarts}
      Err(problem) => mark_unit_failed(unit, unit.restarts, "load", problem)?
    }
  }

  let restarts = if unit.state == "pending" { unit.restarts } else { unit.restarts + 1 }

  let logged: ServiceUnit = match ensure_log(unit.service, unit.log) {
    Ok(log) => {...unit, log}
    Err(problem) => { return mark_unit_failed(unit, restarts, "start", problem)? }
  }

  match begin_start(logged, restarts, now) {
    Ok(started) => {
      write_status(unit_saved_status(started))
      started
    }
    Err(XinitError.Cleanup {message}) => Err(XinitError.Cleanup(message:))
    Err(problem) => mark_unit_failed(logged, restarts, "start", problem)?
  }
}

proc reconcile_all(units: List[ServiceUnit], now: Int) -> Result[List[ServiceUnit]] {
  [maintain_log(reconcile_one(unit, units, now)?)? for unit in units]
}

pure started_groups(pids: List[Int]) -> List[Int] {
  [pid for pid in pids if pid > 0]
}

proc group_exists(group: Int) -> Result[Bool] {
  return false when fake_pids()

  match process.kill_group(group, "0") {
    Ok(_) => true
    Err(failure) => (failure.errno ?? 0) == signal_permission_denied
  }
}

## Asks process groups of a unit and, with `tree`, the cgroup of its service to end, and takes the `next` step once they
## have. Nothing waits here: a child exit or the deadline wakes the scanner, which then asks `advance_ending` again.
proc begin_ending(unit: ServiceUnit, groups: List[Int], next: Str, now: Int, tree = false) -> Result[ServiceUnit] {
  let earlier = unit.ending
  return {...unit, ending: {...earlier, next}} when groups.is_empty() and earlier.tree

  for group in groups { unix.kill_process_group(group, "TERM") }

  if tree { terminate_strays(unit.service, unit.cgroup_path, groups) }

  let ending = Ending(
    groups: earlier.groups.extend(groups),
    tree: tree or earlier.tree,
    deadline: now + unit.service.stop_timeout_ms,
    killed: false,
    next:,
  )
  advance_ending({...unit, ending}, now)?
}

proc advance_ending(unit: ServiceUnit, now: Int) -> Result[ServiceUnit] {
  let ending = unit.ending
  return unit when ending.deadline == 0

  let service = unit.service
  let groups = [group for group in ending.groups if group_exists(group)?]
  let cgroup = Path(unit.cgroup_path)
  let busy = ending.tree and owns_tree(service, unit.cgroup_path)? and cgroup_busy(cgroup)?

  if groups.is_empty() and ! busy {
    if ending.tree { release_cgroup(service, unit.cgroup_path) }
    let ended: ServiceUnit = {...unit, cgroup_path: if ending.tree { "" } else { unit.cgroup_path }, ending: no_ending}
    return take_next_step(ended, ending.next, now)?
  }

  return {...unit, ending: {...ending, groups}} when now < ending.deadline

  guard ! ending.killed else {
    return Err(XinitError.Cleanup(message: f"service {service.name} still holds processes after a kill"))
  }

  for group in groups { unix.kill_process_group(group, "KILL") }

  if busy { fp"{cgroup}/cgroup.kill".write("1") }

  {...unit, ending: {...ending, groups, deadline: now + kill_grace_ms, killed: true}}
}

proc take_next_step(unit: ServiceUnit, next: Str, now: Int) -> Result[ServiceUnit] {
  match next {
    "stop" => {
      return begin_hook(unit, "stop", now) when "stop" in unit.service.hooks
      begin_ending(unit, started_groups([unit.pid]), "finish", now, tree: true)?
    }
    "finish" => begin_finish({...unit, pid: 0}, now)?
    "settle" => settle(unit)?
    "reload" => begin_hook(unit, "reload", now)
    else => unit
  }
}

proc settle(unit: ServiceUnit) -> Result[ServiceUnit] {
  let settled: ServiceUnit = if unit.settled in ["stopped", "pending"] or unit.desired == "down" {
    unit_reset(unit, unit.settled)
  } else {
    {...unit, state: unit.settled, settled: ""}
  }

  write_status(unit_saved_status(settled))
  settled
}

proc begin_finish(unit: ServiceUnit, now: Int) -> Result[ServiceUnit] {
  return settle(unit)? when "finish" not in unit.service.hooks

  let finishing: ServiceUnit = {...unit, state: "finishing"}
  write_status(unit_saved_status(finishing))
  begin_hook(finishing, "finish", now)
}

## Stops a live unit. `settled` is the state it enters once its hooks have run.
proc begin_stop(unit: ServiceUnit, settled: Str, now: Int) -> Result[ServiceUnit] {
  if unit.notify_fd > 0 {
    unix.notify_close(unit.notify_fd)
  }

  let stopping: ServiceUnit = {
    ...unit,
    desired: if settled == "pending" { "up" } else { "down" },
    state: "stopping",
    settled,
    ready: false,
    notify_fd: -1,
    hook: idle_hook,
  }
  write_status(unit_saved_status(stopping))
  begin_ending(stopping, started_groups([unit.hook.pid]), "stop", now)?
}

## Ends what the leader of a service left running.
proc leader_exited(unit: ServiceUnit, status: Status, now: Int) -> Result[ServiceUnit] {
  let left: ServiceUnit = {...unit, pid: 0}

  return left when unit.ending.tree

  return begin_ending(left, [unit.pid], unit.ending.next, now, tree: true)? when unit_ending(unit)

  if unit.notify_fd > 0 {
    unix.notify_close(unit.notify_fd)
  }

  let delay = restart_delay(unit.service, current_delay: unit.current_delay, started_at: unit.started_at, now:)
  let restarted = unit.desired == "up" and restart_wanted(unit.service.restart_mode, status.exited_with(0))
  let exited: ServiceUnit = {
    ...left,
    state: "stopping",
    ready: false,
    next_ms: now + delay,
    current_delay: escalate_delay(delay, unit.service.max_delay_ms),
    notify_fd: -1,
    hook: idle_hook,
    settled: if restarted { "dead" } else { "stopped" },
  }
  write_status(unit_saved_status(exited))
  begin_ending(exited, started_groups([unit.pid, unit.hook.pid]), "finish", now, tree: true)?
}

proc child_exited(unit: ServiceUnit, child: ChildExit, now: Int) -> Result[ServiceUnit] {
  if unit.hook.pid > 0 and unit.hook.pid == child.pid {
    report_hook_exit(unit, child.status)
    return hook_ended(unit, child.status.ok, [], now)?
  }

  return leader_exited(unit, child.status, now)? when unit.pid > 0 and unit.pid == child.pid

  return {...unit, log: {...end_notify(unit.log)?, pid: 0}} when unit.log.pid > 0 and unit.log.pid == child.pid

  unit
}

proc reconcile_child_exits(units: List[ServiceUnit], children: List[ChildExit], now: Int) -> Result[List[ServiceUnit]] {
  var out = units

  for child in children {
    out = [child_exited(unit, child, now)? for unit in out]
  }

  out
}

proc request_shutdown(units: List[ServiceUnit], now: Int) -> Result[List[ServiceUnit]] {
  [if unit_live(unit) { {...unit, desired: "down"} } else { apply_one(unit, "down", now)? } for unit in units]
}

## Stops the last unit in start order that is still up, so a service outlives the ones that need it.
proc advance_shutdown(units: List[ServiceUnit], now: Int) -> Result[List[ServiceUnit]] {
  var out = units
  var index = units.len() - 1

  while index >= 0 {
    let last = out[index]
    return out when unit_ending(last)

    if unit_stopped(last) {
      index -= 1
    } else {
      out = [if unit.service.name == last.service.name { begin_stop(unit, "stopped", now)? } else { unit } for unit in out]
    }
  }

  out
}

proc write_scanner_marker() {
  let dir = run_dir()?
  dir.mkdir()
  let pid = process.current_pid()?
  scanner_marker_path()?.write_atomic(json.encode({pid: pid, start_time_ms: pid_start_time(pid)?})?)
}

proc reload_live_unit(unit: ServiceUnit, now: Int) -> Result[ServiceUnit] {
  return unit when unit.hook.step == "start"

  if "reload" in unit.service.hooks {
    return begin_ending({...unit, hook: idle_hook}, started_groups([unit.hook.pid]), "reload", now)?
  }

  if unit.pid > 0 {
    if let Err(problem) = unix.kill_process_group(unit.pid, "HUP") {
      report_unit_failure(unit.service.name, "reload", problem)
    }
  }

  unit
}

proc apply_one(unit: ServiceUnit, desired: Str, now: Int) -> Result[ServiceUnit] {
  let live = unit_live(unit)

  return unit when (live and desired == "up") or (! live and desired == "reload")
  return reload_live_unit(unit, now)? when desired == "reload"

  let settled = if desired == "down" { "stopped" } else { "pending" }

  return begin_stop(unit, settled, now)? when live

  let applied: ServiceUnit = if unit_ending(unit) {
    {
      ...unit,
      desired: if desired == "down" { "down" } else { "up" },
      settled: if unit.settled == "failed" and desired == "down" { "failed" } else { settled },
    }
  } else {
    unit_reset(unit, settled)
  }

  write_status(unit_saved_status(applied))
  applied
}

proc apply_request(units: List[ServiceUnit], name: Str, desired: Str) -> Result[List[ServiceUnit]] {
  let now = elapsed_now_ms()?
  [if unit.service.name == name { apply_one(unit, desired, now)? } else { unit } for unit in units]
}

pure control_verb_word(word: Str) -> Result[Str] {
  guard word == "up" or word == "down" or word == "restart" or word == "reload" else {
    return Err(XinitError.Failed(kind: "xinit-control-refused", message: "unknown control verb"))
  }

  word
}

pure parse_control_verb(data: Bytes) -> Result[Str] {
  control_verb_word(data.utf8()?.trim())?
}

pure control_token(word: Str, prefix: Str) -> Result[Str] {
  let token = word.byte_slice(prefix.byte_len())

  guard control_token_re.matches(token) else {
    return Err(XinitError.Failed(kind: "xinit-control-refused", message: "malformed control token"))
  }

  token
}

pure parse_control_request(data: Bytes) -> Result[ControlRequest] {
  let words = data.utf8()?.words()

  guard words.len() == 1 or words.len() == 2 else {
    return Err(XinitError.Failed(kind: "xinit-control-refused", message: "unknown control verb"))
  }

  let verb = control_verb_word(words[0])?

  return ControlRequest(verb:, owner: "", if_owner: "") when words.len() == 1

  if words[1].starts_with("owner=") and verb == "down" {
    return ControlRequest(verb:, owner: control_token(words[1], "owner=")?, if_owner: "")
  }

  if words[1].starts_with("if-owner=") and verb == "up" {
    return ControlRequest(verb:, owner: "", if_owner: control_token(words[1], "if-owner=")?)
  }

  Err(XinitError.Failed(kind: "xinit-control-refused", message: "unsupported control qualifier"))
}

proc read_control_owner(name: Str) -> Result[Str] {
  let path_value = control_owner_path(name)?

  return "" unless path_value.exists()

  let token = path_value.read_text()?.trim()

  return "" unless control_token_re.matches(token)

  token
}

proc set_control_owner(name: Str, owner: Str) {
  let dir = run_dir()?
  dir.mkdir()

  if owner == "" {
    control_owner_path(name)?.remove(missing_ok: true)
  } else {
    control_owner_path(name)?.write_atomic(owner)
  }
}

proc control_skipped(request: ControlRequest, name: Str) -> Result[Bool] {
  return false when request.if_owner == ""

  read_control_owner(name)? != request.if_owner
}

proc drain_claim(out_units: List[ServiceUnit], processing: FsRoot, path_value: Path, name: Str) -> Result[List[ServiceUnit]] {
  var out = out_units
  let leaf: RelPath = fp"{name}".require()?
  let observed = processing.read_regular(leaf, max_bytes: control_request_limit) ?? {
    let info = fs.stat(path_value, follow_symlinks: false)
    let uid = if let Ok(value) = info { value.uid } else { -1 }
    let kind = if let Ok(value) = info { value.kind } else { "" }
    let oversized = if let Ok(value) = info { value.size > control_request_limit } else { false }
    let reason = if kind != "" and kind != "file" {
      "not-a-single-regular-file"
    } else if oversized {
      "oversized"
    } else {
      .message
    }
    eprint --flush f"xinit-control-refused: service={name} uid={uid} reason={reason}"
    if let Ok(value) = info {
      if value.kind == "dir" {
        let target = fp"{inbox_dir()?}/{name}"
        match fs.rename_noreplace(path_value, target) {
          Ok(_) => {}
          Err(_) => {
            let key = bytes.from_text(name).sha256().hex()
            let refused = fp"{path_value.parent()}/.refused-{key}-{process.current_pid()?}-{time.monotonic()?}"
            fs.rename_noreplace(path_value, refused)
          }
        }
      } else {
        processing.remove(leaf)
      }
    }

    return out
  }

  let uid = observed.uid

  if observed.nlink != 1 {
    eprint --flush f"xinit-control-refused: service={name} uid={uid} reason=not-a-single-regular-file"
    path_value.remove()
    return out
  }

  let refusal = match authorize_control(uid) {
    Ok(_) => ""
    Err(failure) => failure.message
  }

  if refusal != "" {
    eprint --flush f"xinit-control-refused: service={name} uid={uid} reason={refusal}"
    path_value.remove()
    return out
  }

  match parse_control_request(observed.data) {
    Ok(request) => {
      if control_skipped(request, name) {
        eprint --flush f"xinit-control-skipped: service={name} uid={uid} verb={request.verb} reason=owner-mismatch"
      } else {
        print --flush f"xinit-control accepted service={name} uid={uid} verb={request.verb}"
        if request.verb != "reload" and unit_state_of(out, name) != "" {
          set_control_owner(name, request.owner)
        }
        out = apply_request(out, name, request.verb)?
      }
    }
    Err(failure) => {
      eprint --flush f"xinit-control-refused: service={name} uid={uid} reason={failure.message}"
    }
  }

  path_value.remove()

  out
}

proc drain_inbox(units: List[ServiceUnit]) -> Result[List[ServiceUnit]] {
  let dir = inbox_dir()?
  return units unless dir.exists()
  let run_path = run_dir()?
  let run_info = run_path.metadata()?
  guard run_info.kind == "dir" and run_info.uid == control_owner_uid()? and run_info.mode.bit_and(0o022) == 0 else {
    return Err(XinitError.Failed(kind: "xinit-control", message: f"unsafe run directory: {run_path}"))
  }
  let claims = fp"{run_path}/inbox-processing"
  if ! claims.exists() {
    with root = fs.open_root(run_path)? {
      root.mkdir(p"inbox-processing".require()?, mode: 0o700)
    }
  }
  let info = fs.stat(claims, follow_symlinks: false)?
  guard info.kind == "dir" and info.uid == control_owner_uid()? and info.mode.bit_and(0o7777) == 0o700 else {
    return Err(XinitError.Failed(kind: "xinit-control", message: f"unsafe inbox processing directory: {claims}"))
  }
  with processing = fs.open_root(claims)? {
    var out = units
    for entry in fs.children(claims)? |> sort-by .name {
      continue when entry.name.starts_with(".")
      out = drain_claim(out, processing, entry.path, entry.name)?
    }
    for entry in fs.children(dir)? |> sort-by .name {
      continue when entry.name.starts_with(".")
      let claimed = fp"{claims}/{entry.name}"
      match fs.rename_noreplace(entry.path, claimed) {
        Ok(_) => { out = drain_claim(out, processing, claimed, entry.name)? }
        Err(failure) => {
          continue when fs.stat(claimed, follow_symlinks: false) is Ok(_)
          continue when fs.stat(entry.path, follow_symlinks: false) is Err(_)
          return Err(failure)
        }
      }
    }
    out
  }
}

pure remaining_ms(due: Int, now: Int) -> Int {
  if due > now { due - now } else { 0 }
}

# The last process of a cgroup can be reaped just before the kernel calls the cgroup empty, and nothing wakes the
# scanner for that.
pure ending_wait_ms(unit: ServiceUnit, now: Int) -> Int {
  let left = remaining_ms(unit.ending.deadline, now)
  if unit.ending.groups.is_empty() and left > cgroup_check_ms { cgroup_check_ms } else { left }
}

pure unit_wait_ms(units: List[ServiceUnit], unit: ServiceUnit, now: Int) -> Int {
  if unit.ending.deadline > 0 {
    let left = ending_wait_ms(unit, now)
    let hook_left = remaining_ms(unit.hook.deadline, now)
    return if unit.hook.deadline > 0 and hook_left < left { hook_left } else { left }
  }

  return remaining_ms(unit.hook.deadline, now) when unit.hook.deadline > 0

  if unit.state == "starting" {
    return -1 when unit.hook.step == "start"

    return remaining_ms(unit.started_at + unit.service.ready_timeout_ms, now)
  }

  return -1 when unit.desired != "up"

  if unit.state == "dead" or retry_failed_start(unit) or (unit.state == "pending" and ! unit_blocked(units, unit)) {
    return remaining_ms(unit.next_ms, now)
  }

  -1
}

pure next_wait_ms(units: List[ServiceUnit], now: Int) -> Int {
  var soonest = -1

  for unit in units {
    let candidate = unit_wait_ms(units, unit, now)

    if candidate >= 0 and (soonest < 0 or candidate < soonest) {
      soonest = candidate
    }

    if unit.log.out_fd >= 0 and unit.log.pid == 0 {
      let due = remaining_ms(unit.log.next_ms, now)
      soonest = if soonest < 0 or due < soonest { due } else { soonest }
    }
  }

  return 3600000 when soonest < 0

  soonest
}

## A logger that has not opened its FIFOs yet would lose them, with what they hold, if this process let go.
proc await_loggers(units: List[ServiceUnit]) {
  for unit in units {
    if unit.log.notify_fd > 0 {
      let _ = try {
        wait until unix.notify_ready(unit.log.notify_fd)? within 2s every 10ms
      }
    }
  }
}

## Wait for the loggers of stopped units to store what is left. Each ends by itself once its FIFOs close; the limit covers one that cannot.
proc stop_loggers(units: List[ServiceUnit]) {
  await_loggers(units)

  for unit in units {
    let _ = close_log(unit.log)
  }

  let groups = [unit.log.pid for unit in units if unit.log.pid > 0]
  let cleanup = unix.shutdown_process_groups(groups, 3s, 100ms)?

  guard cleanup.remaining.is_empty() else {
    return Err(XinitError.Cleanup(message: "scanner retained logger process groups during shutdown"))
  }
}

proc scan_units(services: List[Service]) {
  unix.pid1_setup(["HUP", "TERM", "INT"], subreaper: true, allow_non_pid1: true)
  var units = [unit_init(service) for service in services]
  var remaining = if test_mode() { env_int("XINIT_TEST_MAX_EVENTS", -1)? } else { -1 }
  var shutting_down = false
  var shutdown_groups: List[Int] = []
  prepare_control_inbox()

  for unit in units {
    set_control_owner(unit.service.name, "")
    end_leftovers(unit.service)
  }

  let wake_path = scanner_wake_path()?
  defer wake_path.remove()
  let wake_fd = prepare_scanner_wake()?
  defer unix.close_fd(wake_fd)
  write_scanner_marker()

  while true {
    if ! shutting_down {
      drain_scanner_wake(wake_fd)
      units = drain_inbox(units)?
    }

    units = reconcile_all(units, elapsed_now_ms()?)?

    if shutting_down {
      units = advance_shutdown(units, elapsed_now_ms()?)?

      if all_units_stopped(units) {
        guard unix.shutdown_process_groups(shutdown_groups, 0ms, 100ms)?.remaining.is_empty() else {
          return Err(XinitError.Cleanup(message: "scanner retained owned process groups during shutdown"))
        }

        stop_loggers(units)
        return
      }
    }

    if remaining == 0 {
      await_loggers(units)
      return
    }

    let ready_fds = [fd for unit in units for fd in [unit.notify_fd, unit.log.notify_fd] if fd > 0]
    let event = unix.wait_pid1_event(timeout: time.millis(next_wait_ms(units, elapsed_now_ms()?)), wake_fd:, ready_fds:)?
    units = [take_notification(unit, event.ready)? for unit in units]

    if remaining > 0 {
      remaining -= 1
    }

    if event.kind == "signal" and (event.signal == "TERM" or event.signal == "INT") {
      if ! shutting_down {
        shutting_down = true
        shutdown_groups = [unit.pid for unit in units if unit.pid > 0]
        units = request_shutdown(units, elapsed_now_ms()?)?
      }
    } else if event.kind == "children" {
      units = reconcile_child_exits(units, event.children, elapsed_now_ms()?)?
    }
  }
}

proc supervise_service(name: Str) {
  scan_units([load_service(name)?])
}

proc scan_command(target: Str) {
  var services = scan_services()?

  if ! contains_name(services, target) {
    if let Ok(service) = load_service(target) {
      services += [service]
    }
  }

  services = contain_service_graph(services)?
  let names = if contains_name(services, target) {
    visit_plan(services, target, [], [], [])?.out
  } else {
    plan_target(services, target)?
  }
  scan_units([find_loaded_service(services, name)? for name in names])
}

proc boot_target(target: Str) {
  var last = default_status(target)

  for item in plan_target_start(target)? {
    last = start_one_service(item)?
  }

  print status_line(last)
}

pure service_configuration(service: Service) -> Record {
  {
    name: service.name,
    source: service.path.display(),
    command: "redacted",
    kind: service.kind,
    targets: service.targets,
    dependencies: {need: service.need, uses: service.uses, after: service.after, before: service.before},
    restart: {mode: service.restart_mode, delay_ms: service.delay_ms, max_delay_ms: service.max_delay_ms, stable_after_ms: service.stable_after_ms},
    readiness: service.readiness,
    ready_timeout_ms: service.ready_timeout_ms,
    stop_timeout_ms: service.stop_timeout_ms,
    stop_scope: service.stop_scope,
    hook_timeout_ms: service.hook_timeout_ms,
    log: {mode: service.log, max_size: service.log_max_size, keep: service.log_keep},
    resources: {cpu_max: service.cpu_max},
    run_as: service.run_as,
    confine: service.confine,
  }
}

proc inspect_service(name: Str) {
  print json.encode(service_configuration(load_service(name)?))?
}

proc show_start_plan(name: Str) {
  let plan = [service_configuration(load_service(item)?) for item in plan_service_start(name)?]
  print json.encode(plan)?
}

proc list_services() {
  for service in all_services()? {
    let status = read_status(service.name)?
    print f"{service.name} {service.kind} targets={service.targets.join(",")} state={status.state} ready={status.ready}"
  }
}

proc graph_target(target: Str) {
  let plan = plan_target_start(target)?

  for item in plan {
    let service = load_service(item)?
    let deps = dependency_edges(service).join(",")
    print f"{item}: deps={deps}"
  }
}

proc graph_service(name: Str) {
  for item in plan_service_start(name)? {
    let service = load_service(item)?
    let deps = dependency_edges(service).join(",")
    print f"{item}: deps={deps}"
  }
}

proc control_qualifier(parsed: Record) -> Result[Str] {
  let owner = json.get(parsed, ["owner"], "").require(Str)?
  let if_owner = json.get(parsed, ["if_owner"], "").require(Str)?

  guard owner == "" or control_token_re.matches(owner) else {
    return Err(XinitError.Failed(kind: "xinit-control", message: "malformed owner token"))
  }

  guard if_owner == "" or control_token_re.matches(if_owner) else {
    return Err(XinitError.Failed(kind: "xinit-control", message: "malformed owner token"))
  }

  return f"owner={owner}" when owner != ""

  return f"if-owner={if_owner}" when if_owner != ""

  ""
}

proc control(verb: Str, name: Str, qualifier = "") {
  if qualifier != "" and verb != "start" and verb != "up" and verb != "stop" and verb != "down" {
    return Err(XinitError.Failed(kind: "xinit-control", message: f"{verb} takes no owner qualifier"))
  }

  if verb == "start" or verb == "up" {
    start_service(name, qualifier)
  } else if verb == "stop" or verb == "down" {
    stop_service(name, qualifier)
  } else if verb == "restart" {
    restart_service(name)
  } else if verb == "reload" {
    reload_service(name)
  } else if verb == "status" {
    show_status(name)
  } else if verb == "supervise" {
    supervise_service(name)
  } else {
    return Err(
      XinitError.Failed(
        kind: "xinit-control",
        message: "usage: xinit <start|stop|restart|reload|status|supervise> SERVICE",
      ),
    )
  }
}

proc main(...argv: List[Str]) [fs, process, env, time, error, io, net] {
  let init_options = {
    respawn_delay_ms: {kind: "UInt", default: 1000},
    launch_limit: {kind: "UInt", default: 0},
  }
  let parsed_raw = cli.commands(
    argv,
    rootless_default: "pid1",
    commands: {
      pid1: {
        options: init_options,
        rest: "args",
      },
      help: {
        aliases: [
          "--help",
          "-h",
        ],
        rest: "args",
      },
      boot: {
        rest: "args",
      },
      scan: {
        rest: "args",
      },
      list: {
        rest: "args",
      },
      graph: {
        rest: "args",
      },
      inspect: {
        rest: "args",
      },
      "start-plan": {
        rest: "args",
      },
      start: {
        form: "start SERVICE",
        aliases: [
          "up",
        ],
        options: {if_owner: {kind: "Str", default: ""}},
        rest: "args",
      },
      stop: {
        form: "stop SERVICE",
        aliases: [
          "down",
        ],
        options: {owner: {kind: "Str", default: ""}},
        rest: "args",
      },
      restart: {
        form: "restart SERVICE",
        rest: "args",
      },
      reload: {
        form: "reload SERVICE",
        rest: "args",
      },
      status: {
        form: "status SERVICE",
        rest: "args",
      },
      logs: {
        rest: "args",
      },
      "log-writer": {
        rest: "args",
      },
      supervise: {
        form: "supervise SERVICE",
        rest: "args",
      },
      check: {
        rest: "args",
      },
      hook: {
        rest: "args",
      },
    },
    fallback_command: {positionals: ["inittab"], types: {inittab: "Path"}, options: init_options, rest: "args"},
  )?
  let parsed = parsed_raw.require(InitArguments)?

  if parsed.command == "pid1" {
    guard parsed.args.is_empty() else {
      return Err(XinitError.Failed(kind: "xinit-control", message: "usage: xinit"))
    }

    run_pid1(fp"{env_value("XSH_INIT_INITTAB", "/etc/inittab")}", inittab_policy(parsed_raw)?)
  } else if parsed.command == "help" {
    guard parsed.args.is_empty() else {
      return Err(XinitError.Failed(kind: "xinit-control", message: "usage: xinit help"))
    }

    io.write_stdout(usage_text())
  } else if parsed.command == "boot" {
    if parsed.args.len() > 1 {
      return Err(XinitError.Failed(kind: "xinit-control", message: "usage: xinit boot [TARGET]"))
    }

    boot_target(parsed.args.get(0) ?? "boot")
  } else if parsed.command == "scan" {
    if parsed.args.len() > 1 {
      return Err(XinitError.Failed(kind: "xinit-control", message: "usage: xinit scan [SERVICE|TARGET]"))
    }

    scan_command(parsed.args.get(0) ?? "boot")
  } else if parsed.command == "inspect" or parsed.command == "start-plan" {
    guard parsed.args.len() == 1 else {
      return Err(XinitError.Failed(kind: "xinit-control", message: "usage: xinit <inspect|start-plan> SERVICE"))
    }

    if parsed.command == "inspect" {
      inspect_service(parsed.args[0])
    } else {
      show_start_plan(parsed.args[0])
    }
  } else if parsed.command == "list" {
    guard parsed.args.is_empty() else {
      return Err(XinitError.Failed(kind: "xinit-control", message: "usage: xinit list"))
    }

    list_services()
  } else if parsed.command == "graph" {
    if parsed.args.len() > 1 {
      return Err(XinitError.Failed(kind: "xinit-control", message: "usage: xinit graph [SERVICE|TARGET]"))
    }

    let target = parsed.args.get(0) ?? "boot"
    match load_service(target) {
      Ok(_) => graph_service(target)
      Err(_) => graph_target(target)
    }
  } else if parsed.command == "start" or parsed.command == "stop" or parsed.command == "restart" or parsed.command == "reload" or parsed.command == "status" or parsed.command == "supervise" {
    guard parsed.args.is_empty() else {
      return Err(XinitError.Failed(kind: "xinit-control", message: "usage: xinit <action> SERVICE"))
    }

    control(parsed.action, parsed_raw.get("service")?.require()?, control_qualifier(parsed_raw)?)
  } else if parsed.command == "logs" {
    let view = cli.parse(
      parsed.args,
      {
        follow: {form: "-f --follow", default: false},
        lines: {form: "-n --lines LINES", kind: "UInt"},
        since: {form: "--since DURATION", kind: "Duration"},
        timestamps: {form: "-t --timestamps", default: false},
        service: {form: "SERVICE", required: true},
      },
    )?
    show_logs(view.service, {follow: view.follow, lines: view.lines, since: view.since, timestamps: view.timestamps})
  } else if parsed.command == "log-writer" {
    let writer = cli.parse(
      parsed.args,
      {
        max_size: {form: "--max-size BYTES", kind: "UInt", required: true},
        keep: {form: "--keep COUNT", kind: "UInt", required: true},
        service: {form: "SERVICE", required: true},
      },
    )?
    write_log(writer.service, writer.max_size, writer.keep)
  } else if parsed.command == "check" {
    if parsed.args.len() > 1 {
      return Err(XinitError.Failed(kind: "xinit-control", message: "usage: xinit check [SERVICE|PATH]"))
    }

    if parsed.args.is_empty() {
      check_service()
    } else {
      check_service(parsed.args[0])
    }
  } else if parsed.command == "hook" {
    guard parsed.args.len() == 2 else {
      return Err(XinitError.Failed(kind: "xinit-control", message: "usage: xinit hook STEP SERVICE_FILE"))
    }

    hook_process(parsed.args[0], Path(parsed.args[1]))
  } else {
    guard parsed.args.is_empty() else {
      return Err(XinitError.Failed(kind: "xinit-control", message: "usage: xinit INITTAB"))
    }

    run_pid1(parsed_raw.get("inittab")?.require()?, inittab_policy(parsed_raw)?)
  }
}
