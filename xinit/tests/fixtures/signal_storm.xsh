##! Drive the production xinit scanner and PID 1 in disposable containers
##! through seeded lifecycle actions, controlled interruptions and signals.

enum Mode: Str {
    Scanner = "scanner",
    Boundaries = "boundaries",
    Pid1 = "pid1",
    Shrink = "shrink",
}

enum Action: Str {
    Restart = "restart",
    StopStart = "stop-start",
    Crash = "crash",
    CloseReady = "close-ready",
    TimeoutReady = "timeout-ready",
    ScannerRestart = "scanner-restart",
    ProviderCrash = "provider-crash",
    CrashStop = "crash-stop",
}

enum Boundary: Str {
    AtSpawn = "spawn",
    AtFinish = "finish",
    AtBackoff = "backoff",
}

enum FailureKind: Str {
    ScenarioFailed = "scenario-failed",
    DuplicateService = "duplicate-service",
    OwnedGroupsRemain = "owned-groups-remain",
}

enum UnitPhase: Str {
    Pending = "pending",
    Starting = "starting",
    Running = "running",
    Dead = "dead",
    Finishing = "finishing",
    Stopped = "stopped",
    Down = "down",
}

enum Hook: Str { RestartHook = "restart", ShutdownHook = "shutdown" }

enum FinalAction: Str { ExecRestart = "restart", Halt = "halt", Poweroff = "poweroff", Reboot = "reboot" }

enum Desired: Str { DesiredUp = "up", DesiredDown = "down" }

type Failure = {actions: List[Action], kind: FailureKind, reason: Str, phase: Str}

type Pid1Case = {name: Str, signal: Str, outcome: FinalAction}

type UnitStatus = {state: UnitPhase, desired: Desired, pid: Int, ready: Bool, restarts: Int}

type UnitView = {state: UnitPhase?, desired: Desired?, pid: Int?, ready: Bool?, restarts: Int?}

type ProcStat = {pid: Int, state: Str, ppid: Int, pgrp: Int, start: Int}

type Options = {
  guest: Bool,
  mode: Mode,
  seed: Int,
  steps: Int,
  replay: Str?,
  tools: Path?,
  xsh_root: Path?,
}

type Captured = {status: Status, stdout: Str, stderr: Str}

type Inspected = {command: Str, source: Str}

type Planned = {name: Str}

const ACTIONS: List[Action] = [.Restart, .StopStart, .Crash, .CloseReady, .TimeoutReady]

const CONTROL_GID = 124

const USAGE = "usage: signal_storm.xsh [--guest] [--mode {scanner,boundaries,pid1,shrink}] [--seed SEED] [--steps STEPS] [--replay ACTIONS] [--tools DIR] [--xsh-root DIR]"

const TOOL_XSH = "/tools/xsh"

const XINIT = "/laputa/xinit/xinit.xsh"

const GUEST_SCRIPT = "/laputa/xinit/tests/fixtures/signal_storm.xsh"

proc parse_action(word: Str) -> Result[Action] {
  match word {
    "restart" => .Restart
    "stop-start" => .StopStart
    "crash" => .Crash
    "close-ready" => .CloseReady
    "timeout-ready" => .TimeoutReady
    "scanner-restart" => .ScannerRestart
    "provider-crash" => .ProviderCrash
    "crash-stop" => .CrashStop
    else => fail f"unknown replay action: {word}"
  }
}

pure action_words(actions: List[Action]) -> Str {
  [f"{action}" for action in actions].join(",")
}

pure xor_bits(left: Int, right: Int) -> Int {
  left.bit_or(right) - left.bit_and(right)
}

pure seeded_state(seed: Int) -> List[Int] {
  var key = []
  var rest = if seed < 0 { 0 - seed } else { seed }
  while rest > 0 {
    key += [rest % 4294967296]
    rest /= 4294967296
  }

  if key.is_empty() {
    key = [0]
  }

  var words: List[Int] = [19650218]
  for index in range(1, 624) {
    let previous = words[index - 1]
    words += [(1812433253 * xor_bits(previous, previous / 1073741824) + index) % 4294967296]
  }

  var index = 1
  var offset = 0
  for _ in range(if key.len() > 624 { key.len() } else { 624 }) {
    let previous = words[index - 1]
    let mixed = xor_bits(words[index], xor_bits(previous, previous / 1073741824) * 1664525)
    words[index] = (mixed + key[offset] + offset) % 4294967296
    index += 1
    offset += 1
    if index >= 624 {
      words[0] = words[623]
      index = 1
    }

    if offset >= key.len() {
      offset = 0
    }
  }

  for _ in range(623) {
    let previous = words[index - 1]
    let mixed = xor_bits(words[index], xor_bits(previous, previous / 1073741824) * 1566083941)
    words[index] = (mixed - index + 4294967296) % 4294967296
    index += 1
    if index >= 624 {
      words[0] = words[623]
      index = 1
    }
  }

  words[0] = 2147483648
  words
}

pure temper(word: Int) -> Int {
  var value = xor_bits(word, word / 2048)
  value = xor_bits(value, (value * 128).bit_and(2636928640))
  value = xor_bits(value, (value * 32768).bit_and(4022730752))
  xor_bits(value, value / 262144)
}

## The same actions Python's `random.Random(seed).choices` selects (MT19937),
## so recorded seeds keep naming the same sequences.
pure seeded_actions(seed: Int, steps: Int) -> Result[List[Action]] {
  var words = seeded_state(seed)
  for index in range(624) {
    let joined = words[index].bit_and(2147483648) + words[(index + 1) % 624].bit_and(2147483647)
    var next = xor_bits(words[(index + 397) % 624], joined / 2)
    if joined % 2 == 1 {
      next = xor_bits(next, 2567483615)
    }

    words[index] = next
  }

  let chosen: List[Action] = collect {
    for step in range(steps) {
      let high = temper(words[2 * step]) / 32
      let low = temper(words[2 * step + 1]) / 64
      let unit = (high * 67108864 + low).float() / 9007199254740992.0
      yield ACTIONS[(unit * ACTIONS.len().float()).floor()?]
    }
  }
  chosen
}

proc token() -> Result[Str] {
  random.bytes(16)?.sha256().hex()
}

proc record(root: Path, event: Str) {
  let events = fp"{root}/events"
  events.touch()
  let fd = unix.open_fd(events, write: true, nonblock: false, flags: ["append"])?
  defer unix.close_fd(fd)
  let _ = unix.write_fd(fd, bytes.from_text(event + "\n"))?
}

proc event_lines(root: Path) -> Result[List[Str]] {
  let events = fp"{root}/events"
  if events.exists() { events.read_lines()? } else { [] }
}

proc count_events(root: Path, prefix: Str) -> Result[Int] {
  [line for line in event_lines(root)? if line.starts_with(prefix)].len()
}

proc now_ns() -> Result[Int] {
  time.monotonic()
}

proc deadline_in(limit_ms: Int) -> Result[Int] {
  now_ns()? + limit_ms * 1000000
}

proc processes() -> Result[List[ProcStat]] {
  let found: List[ProcStat] = collect {
    for entry in process.list()? {
      let {pgrp: process_group, start_ticks: started, ..} = entry
      fail f"process {entry.pid} has no process group or start time" when process_group == null or started == null
      yield {pid: entry.pid, state: entry.status, ppid: entry.parent_pid, pgrp: process_group, start: started}
    }
  }
  found
}

proc find_process(pid: Int) -> Result[ProcStat?] {
  for entry in processes()? {
    return entry when entry.pid == pid
  }

  null
}

## True once a direct child has exited, without consuming its exit status.
proc has_exited(pid: Int) -> Result[Bool] {
  for entry in process.list()? {
    return entry.status == "Z" when entry.pid == pid
  }

  true
}

proc same_process(identity: ProcStat) -> Result[Bool] {
  let found = find_process(identity.pid)?
  return false when found == null
  found.state != "Z" and found.pgrp == identity.pgrp and found.start == identity.start
}

proc exit_text(status: Status) -> Result[Str] {
  if status.signaled() { f"-{status.signal_number()?}" } else { f"{status.exit_code()?}" }
}

## One step of an observation wait: fail if the watched process died, else
## sleep and fail once the deadline has passed.
proc tick(deadline: Int, label: Str, watched: ProcessHandle?) {
  if watched != null and has_exited(watched.pid) {
    let status = wait watched?
    fail f"scanner exited {exit_text(status)?} while waiting for {label}"
  }

  time.sleep(10ms)
  fail f"deadline: {label}" when now_ns()? >= deadline
}

proc exit_status(handle: ProcessHandle, limit: Duration, label: Str) -> Result[Status] {
  let finished = process.wait_timeout([handle], limit)?
  fail f"deadline: {label}" when finished == null
  finished.status
}

proc unit_view(root: Path, name: Str) -> Result[UnitView] {
  let absent: UnitView = UnitView(state: null, desired: null, pid: null, ready: null, restarts: null)
  let file = fp"{root}/run/{name}.json"
  guard let text = file.read_text() else { return absent }
  guard let raw = json.decode(text) else { return absent }
  let unit = raw.require(UnitStatus)?
  {state: unit.state, desired: unit.desired, pid: unit.pid, ready: unit.ready, restarts: unit.restarts}
}

proc live_worker_groups(root: Path) -> Result[List[ProcStat]] {
  let groups: List[Int] = collect {
    for line in event_lines(root)? {
      let fields = line.words()
      yield fields[4] as Int when fields[0] == "start"
    }
  }
  [entry for entry in processes()? if entry.pgrp in groups]
}

proc is_owned_worker(root: Path, pid: Int?) -> Result[Bool] {
  pid != null and [entry for entry in live_worker_groups(root)? if entry.pid == pid].len() == 1
}

proc all_running(root: Path) -> Result[Bool] {
  unit_view(root, "base")?.state == Running and unit_view(root, "app")?.state == Running
}

proc only_processes(allowed: List[Int]) -> Result[Bool] {
  [entry for entry in processes()? if ! (entry.pid in allowed)].is_empty()
}

proc describe_processes(entries: List[ProcStat]) -> Result[Str] {
  json.encode(entries)
}

proc leader(root: Path, name: Str, script: Path) {
  let held = fs.lock(fp"{root}/{name}.lock", nonblocking: true)
  guard let instance = held else {
    record(root, f"duplicate {name}")
    exit 80
  }
  defer fs.unlock(instance)
  let descendant_lock = fp"{root}/{name}.descendant.lock"
  guard let probe = fs.lock(descendant_lock, nonblocking: true) else {
    record(root, f"duplicate {name}")
    exit 80
  }
  fs.unlock(probe)

  unix.signal_setup(["TERM"])
  let ready = fp"{root}/{name}.descendant.ready"
  ready.remove()
  let plan = process.command_argv(
    TOOL_XSH,
    ["xsh", script, "--", "--descendant", root, name],
    same_group: true,
  )
  let child = spawn plan?
  let started = deadline_in(6000)?
  while ! ready.exists() {
    tick(started, "descendant startup", null)
  }

  let pgid = process.group_id()?
  record(root, f"start {name} {process.current_pid()?} {child.pid} {pgid}")

  let notify = env.get_or("NOTIFY_FD", "")?
  if notify != "" {
    let fd = notify as Int
    let readiness = fp"{root}/readiness".read_text()?
    if readiness == "ready" {
      let _ = unix.write_fd(fd, b"1")?
    }

    if readiness != "timeout" {
      unix.close_fd(fd)
    }
  }

  while unix.take_signals()?.is_empty() {
    time.sleep(5ms)
  }

  process.kill(child.pid, signal: "TERM")
  let _ = wait child?
  record(root, f"stop {name}")
}

## Keeps the instance lock after the leader dies, so a live orphan is visible.
proc descendant(root: Path, name: Str) {
  let notify = env.get_or("NOTIFY_FD", "")?
  if notify != "" {
    unix.close_fd(notify as Int)
  }

  let held = fs.lock(fp"{root}/{name}.descendant.lock", nonblocking: true)?
  defer fs.unlock(held)
  fp"{root}/{name}.descendant.ready".write_atomic("1")
  while true {
    time.sleep(1h)
  }
}

proc finish_hook(root: Path, name: Str) {
  record(root, f"finish {name}")
  let hold = fp"{root}/hold-finish"
  if hold.exists() and hold.read_text()? == name {
    fp"{root}/finishing".touch()
    let release = deadline_in(6000)?
    while ! fp"{root}/finish-release".exists() {
      tick(release, "finish hook release", null)
    }
  }

  record(root, f"finish-return {name}")
}

proc service_file(root: Path, name: Str, need: Bool, script: Path) {
  let command = json.encode(["xsh", script.display(), "--", "--worker", root.display(), name])?
  let dependencies = if need { "{need: [\"base\"]}" } else { "{}" }
  fp"{root}/services/{name}.xsh".write(f"""##! A foreground process group for scanner lifecycle tests.

## The scanner owns this service and its descendants.
export let service = {{
  name: "{name}",
  command: process.command_argv("{TOOL_XSH}", {command}),
  targets: ["storm"],
  dependencies: {dependencies},
  readiness: "notify",
  ready_timeout_ms: 2000,
  stop_timeout_ms: 1000,
  restart: {{mode: "always", delay_ms: 1000, max_delay_ms: 2000, stable_after_ms: 1000}},
  logging: "off",
}}

## Record completion of the exited service instance.
export proc finish() [fs, process, env, error] -> Result[Unit, Error] {{
  run {TOOL_XSH} "{script}" -- --finish "{root}" "{name}"
}}
""")
}

proc xinit_capture(overlay: Map[Str], words: List[Str]) -> Result[Captured] {
  let argv = [TOOL_XSH, XINIT, "--", @words]
  env (overlay) {
    run.capture --text --timeout=6s @argv
  }?
}

proc configuration_checks(root: Path, overlay: Map[Str]) {
  let app = fp"{root}/services/app.xsh"
  let valid = app.read_text()?
  defer app.write(valid)
  let cases = [
    {
      malformed: valid.replace("  logging: \"off\",", with: "  logging: \"off\", typo: true,"),
      field: "typo",
    },
    {
      malformed: valid.replace("  logging: \"off\",", with: "  logging: \"off\", log: {mode: \"append\"},"),
      field: "logging",
    },
    {
      malformed: valid.replace("  ready_timeout_ms: 2000,", with: "  ready_timeout_ms: null,"),
      field: "ready_timeout_ms",
    },
  ]
  for case in cases {
    app.write(case.malformed)
    let refused = xinit_capture(overlay, ["check", app.display()])?
    assert ! refused.status.ok and case.field in refused.stderr and app.display() in refused.stderr, f"check accepted malformed {case.field}: {refused.stdout}{refused.stderr}"
  }

  app.write(valid)
  let inspect = xinit_capture(overlay, ["inspect", "app"])?
  assert inspect.status.ok, inspect.stderr
  let inspected = json.decode(inspect.stdout)?.require(Inspected)?
  assert inspected.command == "redacted" and inspected.source == app.display(), f"inspect: {inspect.stdout}"
  let plan = xinit_capture(overlay, ["start-plan", "app"])?
  assert plan.status.ok, plan.stderr
  let planned = json.decode(plan.stdout)?.require(List[Planned])?
  assert [item.name for item in planned] == ["base", "app"], f"start plan: {plan.stdout}"
  assert ! fp"{root}/run".exists()? and ! fp"{root}/logs".exists()?, "read-only commands wrote runtime state"
  assert ! fp"{root}/events".exists()?, "read-only configuration commands launched a service"
}

proc queue_control(overlay: Map[Str], verb: Str, scanner: Int) {
  let result = xinit_capture(overlay, [verb, "app"])?
  assert result.status.ok, result.stderr
  assert "queued" in result.stdout, result.stdout
  process.kill(scanner, signal: "HUP")
}

pure env_bytes(overlay: Map[Str]) -> Map[Bytes] {
  var encoded = {key: bytes.from_text(value) for {key, value} in overlay}
  encoded
}

proc scanner_plan(overlay: Map[Str], log: Path) -> Command {
  process.command_argv(
    TOOL_XSH,
    ["xsh", XINIT, "--", "scan", "storm"],
    env: env_bytes(overlay),
    stdout: log,
    stderr: log,
    stdout_append: true,
    stderr_append: true,
  )
}

proc scenario(
  root: Path,
  actions: List[Action],
  shutdown_signal: Str,
  boundary: Boundary?,
  script: Path,
) -> Result[Failure?] {
  root.mkdir()
  fp"{root}/services".mkdir()
  fp"{root}/readiness".write("ready")
  service_file(root, "base", false, script)
  service_file(root, "app", true, script)
  for entry in env.list()? {
    let control = entry.name.starts_with("XINIT_TEST_") or entry.name.starts_with("XSH_INIT_")
    assert ! control and ! entry.name.starts_with("XSH_UNIX_"), f"guest inherited a test control: {entry.name}"
  }

  let overlay: Map[Str] = {
    XINIT_SERVICE_DIR: f"{root}/services",
    XINIT_RUN_DIR: f"{root}/run",
    XINIT_LOG_ROOT: f"{root}/logs",
    XSH_ROOT: "/xsh",
    XSH_MODULE_PATH: "/laputa",
    XSH_UNIX_DRY_RUN: "1",
    XINIT_TEST_FAKE_PIDS: "1",
    XINIT_TEST_MAX_EVENTS: "0",
  }
  configuration_checks(root, overlay)
  if boundary == AtSpawn {
    fp"{root}/readiness".write("timeout")
    for name in ["base", "app"] {
      let file = fp"{root}/services/{name}.xsh"
      file.write(file.read_text()?.replace("ready_timeout_ms: 2000", with: "ready_timeout_ms: 5000"))
    }
  }

  let log = fp"{root}/scanner.log"
  log.write("")
  let launch = scanner_plan(overlay, log)
  var scanner = spawn launch?
  let sleeper = process.command_argv("sleep", ["sleep", "120"], new_session: true)
  let foreign = spawn sleeper?
  let foreign_identity = find_process(foreign.pid)?
  assert foreign_identity != null, "foreign process did not start"
  var completed: List[Action] = []

  let outcome = try {
    if boundary == AtSpawn {
      let owned = deadline_in(6000)?
      while ! fp"{root}/run/scanner.json".exists() {
        tick(owned, "scanner ownership before spawn", scanner)
      }

      assert (unit_view(root, "app")?.pid ?? 0) == 0, "a unit spawned before the ownership barrier"
    } else {
      let initial = deadline_in(6000)?
      while ! all_running(root) {
        tick(initial, "initial ready services", scanner)
      }

      assert unit_view(root, "base")?.ready == true and unit_view(root, "app")?.ready == true, "initial services are not ready"
    }

    if boundary == AtBackoff {
      let pid = unit_view(root, "app")?.pid
      assert pid != null, "no unit to crash"
      process.kill(pid, signal: "KILL")
      let dead = deadline_in(6000)?
      while unit_view(root, "app")?.state != Dead {
        tick(dead, "crash backoff before shutdown", scanner)
      }

      process.kill(scanner.pid, signal: shutdown_signal)
    }

    if boundary == AtFinish {
      fp"{root}/hold-finish".write("app")
      let pid = unit_view(root, "app")?.pid
      assert pid != null and is_owned_worker(root, pid)?, "finish target is not an owned worker"
      process.kill(pid, signal: "KILL")
      let held = deadline_in(6000)?
      while ! fp"{root}/finishing".exists() {
        tick(held, "finish hook barrier", scanner)
      }

      assert unit_view(root, "app")?.state == Finishing, "unit is not finishing"
      process.kill(scanner.pid, signal: shutdown_signal)
      fp"{root}/finish-release".write("1")
    }

    for action in actions {
      completed += [action]
      let before = unit_view(root, "app")?
      let previous = before.pid
      match action {
        Crash => {
          assert previous != null and is_owned_worker(root, previous)?, "crash target is not an owned worker"
          process.kill(previous, signal: "KILL")
          let dead = deadline_in(6000)?
          while unit_view(root, "app")?.state != Dead {
            tick(dead, "crash backoff", scanner)
          }

          assert unit_view(root, "app")?.pid == 0, "a dead unit kept a pid"
        }
        ScannerRestart => {
          let old_base = unit_view(root, "base")?.pid
          process.kill(scanner.pid, signal: "TERM")
          let status = exit_status(scanner, 6s, "scanner exit")?
          assert status.exited_with(0), f"scanner exited {exit_text(status)?}"
          let reaped = deadline_in(6000)?
          while ! live_worker_groups(root)?.is_empty() {
            tick(reaped, "old scanner groups reaped", null)
          }

          scanner = spawn launch?
          let fresh = deadline_in(6000)?
          while ! (all_running(root) and unit_view(root, "base")?.pid != old_base) {
            tick(fresh, "fresh scanner clock origin", scanner)
          }
        }
        ProviderCrash => {
          let provider = unit_view(root, "base")?.pid
          assert provider != null and is_owned_worker(root, provider)?, "provider crash target is not an owned worker"
          process.kill(provider, signal: "KILL")
          let respawned = deadline_in(6000)?
          while true {
            let base = unit_view(root, "base")?
            break when base.state == Running and base.pid != 0 and base.pid != provider
            tick(respawned, "provider respawn", scanner)
          }

          let app = unit_view(root, "app")?
          assert app.pid == previous and app.state == Running, "an operational consumer was cascaded by its provider's restart"
        }
        CrashStop => {
          assert previous != null, "no unit to crash"
          process.kill(previous, signal: "KILL")
          let dead = deadline_in(6000)?
          while unit_view(root, "app")?.state != Dead {
            tick(dead, "crash backoff", scanner)
          }

          queue_control(overlay, "stop", scanner.pid)
          let stopped = deadline_in(6000)?
          while unit_view(root, "app")?.desired != DesiredDown {
            tick(stopped, "stop during backoff", scanner)
          }

          time.sleep(2500ms)
          let idle = unit_view(root, "app")?
          assert idle.pid == 0 and idle.state != Running, "a stop overlapping a scheduled restart was respawned"
          let starts = count_events(root, "start app ")?
          queue_control(overlay, "start", scanner.pid)
          let restarted = deadline_in(6000)?
          while ! (all_running(root) and unit_view(root, "app")?.pid != previous) {
            tick(restarted, "start after backoff stop", scanner)
          }

          assert count_events(root, "start app ")? == starts + 1, "start after backoff stop spawned more than once"
        }
        StopStart => {
          queue_control(overlay, "stop", scanner.pid)
          let stopped = deadline_in(6000)?
          while unit_view(root, "app")?.desired != DesiredDown {
            tick(stopped, "stop request", scanner)
          }

          queue_control(overlay, "start", scanner.pid)
        }
        Restart | CloseReady | TimeoutReady => {
          let readiness = match action {
            CloseReady => "close",
            TimeoutReady => "timeout",
            else => "ready",
          }
          fp"{root}/readiness".write(readiness)
          queue_control(overlay, "restart", scanner.pid)
        }
      }

      if action != ProviderCrash {
        let replaced = deadline_in(6000)?
        while ! (all_running(root) and unit_view(root, "app")?.pid != previous) {
          tick(replaced, f"replacement after {action}", scanner)
        }
      }

      if action == Crash {
        let restarts = before.restarts
        assert restarts != null and unit_view(root, "app")?.restarts == restarts + 1, "restart count did not advance"
      }

      let unready = action == CloseReady or action == TimeoutReady
      assert unit_view(root, "app")?.ready == ! unready, f"unexpected readiness after {action}"
      fp"{root}/readiness".write("ready")
      assert ! ("duplicate " in fp"{root}/events".read_text()?), "a duplicate service instance started"
      assert same_process(foreign_identity)?, "foreign process changed"
      let live = live_worker_groups(root)?
      let leaders = [entry.pid for entry in live if entry.pid == entry.pgrp and entry.state != "Z"] |> sort
      let base_pid = unit_view(root, "base")?.pid
      let app_pid = unit_view(root, "app")?.pid
      assert base_pid != null and app_pid != null, "a unit has no pid"
      let expected = [base_pid, app_pid] |> sort
      assert leaders == expected, f"owned group leaders do not match the units: {describe_processes(live)?}"
    }

    if boundary != AtFinish and boundary != AtBackoff {
      process.kill(scanner.pid, signal: shutdown_signal)
    }

    let status = exit_status(scanner, 6s, "scanner exit")?
    assert status.exited_with(0), f"scanner exited {exit_text(status)?}"
    let groups_reaped = deadline_in(6000)?
    while ! live_worker_groups(root)?.is_empty() {
      tick(groups_reaped, "all owned groups reaped", null)
    }

    let children_reaped = deadline_in(6000)?
    while ! only_processes([1, foreign.pid]) {
      tick(children_reaped, "namespace children reaped", null)
    }

    for name in ["base", "app"] {
      let unit = unit_view(root, name)?
      assert unit.desired == DesiredDown and unit.pid == 0, f"{name} was not left down"
    }

    if boundary == null {
      let stops = [line for line in event_lines(root)? if line.starts_with("stop ")]
      let order = stops.join(", ")
      assert stops.len() >= 2 and stops[stops.len() - 2..] == ["stop app", "stop base"], f"shutdown order: {order}"
    }

    assert same_process(foreign_identity)?, "foreign process changed at shutdown"
    let events = event_lines(root)?
    assert ! ("duplicate " in events.join("\n")), "a duplicate service instance started"
    if boundary == null {
      for name in ["base", "app"] {
        let starts = count_events(root, f"start {name} ")?
        let finishes = [line for line in events if line == f"finish {name}"].len()
        assert starts == finishes, f"{name}: {starts} starts and {finishes} finishes"
      }
    } else {
      match boundary {
        AtSpawn => {
          assert ! ("finish app" in events), "finish ran for an unstarted dependent"
          assert count_events(root, "start app ")? == 0, "an unstarted dependent started"
        }
        AtFinish => assert "finish-return app" in events, "interruption skipped finish cleanup"
        AtBackoff => assert count_events(root, "start app ")? == 1, "shutdown during backoff respawned the unit"
      }
    }
  }

  var failure: Failure? = null
  if let Err(problem) = outcome {
    let events = event_lines(root)?.join("\n")
    let groups = live_worker_groups(root)?
    let strangers = ! only_processes([1, foreign.pid])?
    var kind: FailureKind = if "duplicate " in events { .DuplicateService } else { .ScenarioFailed }
    if has_exited(scanner.pid) and (! groups.is_empty() or strangers) {
      kind = .OwnedGroupsRemain
    }

    let phase = root.name()
    let reason = [line for line in problem.message.lines()][0]
    failure = {actions: completed, kind, reason, phase}
    eprint f"prefix={action_words(completed)}: {problem.message}"
    eprint f"{log.read_text()?}"
    eprint f"events={events}"
    eprint f"groups={describe_processes(groups)?}"
    eprint f"namespace={describe_processes(processes()?)?}"
  }

  scanner.cancel(signal: "KILL")
  for entry in live_worker_groups(root)? {
    let _ = process.kill(entry.pid, signal: "KILL")
  }

  foreign.cancel(signal: "TERM", kill_after: 6s)
  let drained = deadline_in(2000)?
  while now_ns()? < drained and ! only_processes([1]) {
    let _ = unix.reap_child_events()?.collect()
    time.sleep(10ms)
  }

  failure
}

proc report_failure(failure: Failure) {
  print f"LAP36_FAILURE {json.encode(failure)?}"
  exit 1
}

proc guest(options: Options, script: Path) {
  assert process.current_pid()? == 1, "signal storm requires its own disposable PID namespace"
  let identity = unix.id()?
  assert identity.uid == 0 and CONTROL_GID in identity.supplementary, "the root scanner needs its xinit-admin account fixture"
  let root = fp"/work/signal-storm-{token()?}"
  root.mkdir()
  if options.mode == Boundaries {
    let boundaries: List[Boundary] = [AtSpawn, AtFinish, AtBackoff]
    for boundary in boundaries {
      for shutdown in [{name: "term", signal: "TERM"}, {name: "int", signal: "INT"}] {
        print f"boundary={boundary} signal={shutdown.name}"
        io.flush_stdout()
        let failure = scenario(fp"{root}/{boundary}-{shutdown.name}", [], shutdown.signal, boundary, script)?
        if failure != null {
          report_failure(failure)
        }
      }
    }

    print "PASS controlled spawn+finish+backoff TERM+INT"
  } else {
    var actions: List[Action] = []
    if options.replay == null {
      actions = seeded_actions(options.seed, options.steps)?
    } else if options.replay != "" {
      actions = [parse_action(word)? for word in options.replay.split(",")]
    }

    assert actions.len() <= 16, f"replay has more than 16 actions: {actions.len()}"
    print f"seed={options.seed} actions={action_words(actions)}"
    io.flush_stdout()
    for shutdown in [{name: "term", signal: "TERM"}, {name: "int", signal: "INT"}] {
      let failure = scenario(fp"{root}/{shutdown.name}", actions, shutdown.signal, null, script)?
      if failure != null {
        report_failure(failure)
      }
    }

    print f"PASS seed={options.seed} SIGTERM+SIGINT actions={actions.len()}"
  }

  root.remove()
}

proc docker_command(
  repo: Path,
  tools: Path,
  xsh_root: Path,
  name: Str,
  entrypoint: Str,
  argv: List[Str],
  overlay: Map[Str],
  accounts: Path?,
) -> Result[List[Str]] {
  let user_args = if accounts != null {
    [
      "--user",
      "0:0",
      "--group-add",
      f"{CONTROL_GID}",
      "--tmpfs",
      "/work:rw,mode=1777",
      "--mount",
      f"type=bind,src={accounts}/passwd,dst=/etc/passwd,readonly",
      "--mount",
      f"type=bind,src={accounts}/group,dst=/etc/group,readonly",
    ]
  } else {
    let identity = unix.id()?
    ["--user", f"{identity.uid}:{identity.gid}"]
  }
  var command = [
    "docker",
    "run",
    "--rm",
    "--name",
    name,
    "--network",
    "none",
    @user_args,
    "--cap-drop",
    "ALL",
    "--read-only",
    "--pids-limit",
    "64",
    "--memory",
    "512m",
    "--cpus",
    "1",
    "--mount",
    f"type=bind,src={repo},dst=/laputa,readonly",
    "--mount",
    f"type=bind,src={repo}/.work/tmp,dst=/laputa/.work/tmp",
    "--mount",
    f"type=bind,src={tools},dst=/tools,readonly",
    "--mount",
    f"type=bind,src={xsh_root},dst=/xsh,readonly",
    "--env",
    "TMPDIR=/laputa/.work/tmp",
    "--env",
    "XSH_ROOT=/xsh",
    "--env",
    "XSH_MODULE_PATH=/laputa",
    "--workdir",
    "/laputa",
    "--entrypoint",
    entrypoint,
  ]
  for {key, value} in overlay {
    command += ["--env", f"{key}={value}"]
  }

  [@command, "xsh-test", @argv]
}

proc remove_container(name: Str) {
  let result = run.capture --text --timeout=10s docker rm --force $name
  assert result.status.ok or "No such container" in result.stderr, result.stderr
}

## Removes the container however the run ends, keeping the run's own failure
## primary over a cleanup failure.
proc finish_container(name: Str, primary: Str?) {
  match remove_container(name) {
    Ok(_) => {}
    Err(cleanup) => {
      guard primary != null else {
        return Err(cleanup)
      }
      eprint f"container cleanup failed after {primary}: {cleanup.message}"
    }
  }
}

proc run_captured(command: List[Str], name: Str, limit: Duration) -> Result[Captured] {
  var removed = false
  defer {
    if ! removed {
      remove_container(name)
    }
  }
  let outcome = try run.capture --text --timeout=limit @command
  removed = true
  match outcome {
    Ok(result) => {
      finish_container(name, null)
      result
    }
    Err(primary) => {
      finish_container(name, primary.message)
      Err(primary)
    }
  }
}

proc run_attached(command: List[Str], name: Str, limit: Duration) -> Result[Status] {
  var removed = false
  defer {
    if ! removed {
      remove_container(name)
    }
  }
  let outcome = try {
    let status = run.status --timeout=limit @command
    status
  }
  removed = true
  match outcome {
    Ok(status) => {
      finish_container(name, null)
      status
    }
    Err(primary) => {
      finish_container(name, primary.message)
      Err(primary)
    }
  }
}

proc parse_hook(word: Str) -> Result[Hook] {
  match word {
    "restart" => RestartHook
    "shutdown" => ShutdownHook
    else => fail f"unknown PID1 hook: {word}"
  }
}

proc pid1_hook(root: Path, kind: Hook) {
  let own = process.current_pid()?
  if kind == RestartHook {
    assert own == 1, "the restart hook is not PID 1"
  } else {
    assert process.parent_pid()? == 1, "the shutdown hook is not a child of PID 1"
  }

  let capabilities = [
    line.words()[1]
    for line in p"/proc/1/status".read_lines()?
    if line.starts_with("CapEff:")
  ]
  assert capabilities.len() == 1 and rx"^0+$".matches(capabilities[0]), "PID1 proof must have no reboot or other capabilities"
  assert live_worker_groups(root)?.is_empty(), "PID1 reached its lifecycle hook before reaping owned groups"
  let allowed = if kind == RestartHook { [1] } else { [1, own] }
  assert only_processes(allowed)?, "PID1 reached its lifecycle hook with unreaped processes"
  record(root, f"{kind}")
  print f"PID1_HOOK {kind}"
}

proc pid1_cases(repo: Path, tools: Path, xsh_root: Path) {
  let cases: List[Pid1Case] = [
    {name: "hup", signal: "HUP", outcome: ExecRestart},
    {name: "usr1", signal: "USR1", outcome: Halt},
    {name: "usr2", signal: "USR2", outcome: Poweroff},
    {name: "int", signal: "INT", outcome: Poweroff},
    {name: "term", signal: "TERM", outcome: Reboot},
  ]
  for case in cases {
    print f"pid1 signal={case.name}"
    io.flush_stdout()
    let case_name = f"pid1-{token()?}"
    let root = fp"{repo}/.work/tmp/{case_name}"
    root.mkdir()
    let guest_root = f"/laputa/.work/tmp/{case_name}"
    let script = f"{TOOL_XSH} {GUEST_SCRIPT} --"
    fp"{root}/inittab".write(
      f"""::once:{script} --worker {guest_root} owned
::restart:{script} --pid1-hook {guest_root} restart
::shutdown:{script} --pid1-hook {guest_root} shutdown
""",
    )
    let container = f"laputa-{case_name}"
    let overlay: Map[Str] = {
      XINIT_TEST_ALLOW_NON_PID1: "1",
      XINIT_TEST_FAKE_PIDS: "1",
      XINIT_TEST_EXIT_WHEN_IDLE: "1",
      XINIT_TEST_FAST_SHUTDOWN: "1",
      XINIT_TEST_SKIP_FINAL_CLEANUP: "1",
      XINIT_TEST_ACTION_LOG: f"{guest_root}/forbidden-action",
      XSH_INIT_FAST_SHUTDOWN: "1",
      XSH_INIT_FINAL_CLEANUP: "0",
    }
    let command = docker_command(
      repo,
      tools,
      xsh_root,
      container,
      TOOL_XSH,
      [XINIT, "--", f"{guest_root}/inittab"],
      overlay,
      null,
    )?
    let log = fp"{root}/job.log"
    log.write("")
    let plan = process.command_argv(
      "docker",
      command,
      stdout: log,
      stderr: log,
      stdout_append: true,
      stderr_append: true,
    )
    let job = spawn plan?
    var removed = false
    defer {
      if ! removed {
        remove_container(container)
      }
    }
    let outcome = try {
      let owned = deadline_in(6000)?
      while ! (fp"{root}/events".exists() and "start owned " in fp"{root}/events".read_text()?) {
        tick(owned, "PID1 owned group startup", job)
      }

      let number = case.signal
      let delivered = run.capture --text --timeout=10s docker kill --signal $number $container
      assert delivered.status.ok, delivered.stderr
      let status = exit_status(job, 15s, "PID1 exit")?
      let output = log.read_text()?
      let events = event_lines(root)?
      let listed = events.join(", ")
      assert "stop owned" in events, f"owned group was not stopped: {listed}"
      assert ! fp"{root}/forbidden-action".exists()?, "PID1 honored a test-only action override"
      if case.outcome == ExecRestart {
        assert status.exited_with(0) and "restart" in events and ! ("shutdown" in events), output
      } else {
        assert status.exited_with(3) and "shutdown" in events and ! ("restart" in events), output
        assert f"linux-{case.outcome}" in output and "Operation not permitted" in output, output
      }

      print f"PASS PID1 {case.signal} -> {case.outcome} owned groups reaped; capabilities=0"
      io.flush_stdout()
      root.remove()?
    }
    removed = true
    match outcome {
      Ok(_) => finish_container(container, null)
      Err(problem) => {
        finish_container(container, problem.message)
        let _ = process.wait_timeout([job], 10s)
        if log.exists() {
          io.write_stderr(log.read_text()?)
        }

        return Err(problem)
      }
    }
  }
}

proc scanner_run_command(
  options: Options,
  repo: Path,
  tools: Path,
  xsh_root: Path,
  replay: Str?,
  name: Str,
  accounts: Path,
) -> Result[List[Str]] {
  let mode = if options.mode == Shrink { "scanner" } else { f"{options.mode}" }
  var argv = [
    GUEST_SCRIPT,
    "--",
    "--guest",
    "--seed",
    f"{options.seed}",
    "--steps",
    f"{options.steps}",
    "--mode",
    mode,
  ]
  if replay != null {
    argv += ["--replay", replay]
  }

  fp"{accounts}/passwd".write("root:x:0:0:root:/work:/bin/false\n")
  fp"{accounts}/group".write(f"root:x:0:\nxinit-admin:x:{CONTROL_GID}:root\n")
  docker_command(repo, tools, xsh_root, name, TOOL_XSH, argv, {}, accounts)
}

proc scanner_accounts(repo: Path) -> Result[Path] {
  let accounts = fp"{repo}/.work/tmp/signal-storm-accounts-{token()?.byte_slice(0, 10)}"
  accounts.mkdir()
  accounts
}

proc scanner_run_captured(
  options: Options,
  repo: Path,
  tools: Path,
  xsh_root: Path,
  replay: Str?,
  limit: Duration,
) -> Result[Captured] {
  let name = f"laputa-signal-storm-{token()?}"
  let accounts = scanner_accounts(repo)?
  defer accounts.remove()
  let command = scanner_run_command(options, repo, tools, xsh_root, replay, name, accounts)?
  run_captured(command, name, limit)
}

proc failure_record(output: Str) -> Result[Failure?] {
  for line in output.lines() {
    if line.starts_with("LAP36_FAILURE ") {
      return json.decode(line.byte_slice(14))?.require(Failure)?
    }
  }

  null
}

pure signature(failure: Failure) -> Str {
  let reason = if failure.kind == ScenarioFailed { failure.reason } else { "" }
  f"('{failure.phase}', '{failure.kind}', '{reason}')"
}

proc shrink_failure(options: Options, repo: Path, tools: Path, xsh_root: Path) -> Result[Int] {
  let original = scanner_run_captured(options, repo, tools, xsh_root, options.replay, 180s)?
  io.write_stdout(original.stdout)
  io.flush_stdout()
  io.write_stderr(original.stderr)
  io.flush_stderr()
  let status = original.status.shell_code()?
  let failure = failure_record(original.stdout)?
  if original.status.ok or failure == null {
    print "No reproducible action failure to reduce"
    return status
  }

  var current = failure.actions
  let key = signature(failure)
  var trials = 0
  var chunk = if current.len() / 2 > 1 { current.len() / 2 } else { 1 }
  let deadline = deadline_in(120000)?
  while ! current.is_empty() and trials < 8 and now_ns()? < deadline {
    var improved = false
    var start = 0
    let step = chunk
    let size = current.len()
    while start < size {
      break when trials == 8 or now_ns()? >= deadline
      let tail = if start + step < current.len() { current[start + step..] } else { [] }
      let candidate = current[..start] + tail
      start += step
      trials += 1
      let remaining = (deadline - now_ns()?) / 1000000
      let limit = time.millis(if remaining > 1000 { remaining } else { 1000 })
      let result = scanner_run_captured(options, repo, tools, xsh_root, action_words(candidate), limit)?
      let found = failure_record(result.stdout)?
      let outcome = if found != null { signature(found) } else { f"{result.status.shell_code()?}" }
      print f"SHRINK trial={trials} actions={action_words(candidate)} outcome={outcome}"
      io.flush_stdout()
      if ! result.status.ok and outcome != key {
        eprint $result.stderr
        print "Reduction stopped on a different failure signature"
        return status
      }

      if ! result.status.ok and found != null {
        current = found.actions
        improved = true
        let half = current.len() / 2
        chunk = if chunk < half { chunk } else { half }
        chunk = if chunk > 1 { chunk } else { 1 }
        break
      }
    }

    if ! improved {
      break when chunk == 1
      chunk = if chunk / 2 > 1 { chunk / 2 } else { 1 }
    }
  }

  print f"REDUCED kind={failure.kind} actions={action_words(current)} trials={trials}"
  status
}

proc usage_error(message: Str) {
  eprint $USAGE
  eprint f"signal_storm.xsh: error: {message}"
  exit 2
}

proc parse_options(argv: List[Str]) -> Result[Options] {
  let attempt = cli.parse(
    argv,
    {
      gnu: {prog: "signal_storm.xsh", status: 2},
      help: {form: "-h --help", default: false, stop: true},
      guest: {form: "--guest", default: false},
      mode: {form: "--mode MODE", default: "scanner"},
      seed: {form: "--seed SEED", kind: "Int", default: 43},
      steps: {form: "--steps STEPS", kind: "Int", default: 6},
      replay: {form: "--replay ACTIONS"},
      tools: {form: "--tools DIR"},
      xsh_root: {form: "--xsh-root DIR"},
    },
  )
  guard let parsed = attempt else { |failure|
    eprint $USAGE
    eprint $failure.message
    exit 2
  }
  if parsed.help {
    print $USAGE
    exit 0
  }

  var mode: Mode = .Scanner
  match parsed.mode {
    "scanner" => mode = .Scanner
    "boundaries" => mode = .Boundaries
    "pid1" => mode = .Pid1
    "shrink" => mode = .Shrink
    else => usage_error(f"argument --mode: invalid choice: {parsed.mode}")
  }

  if parsed.steps < 1 or parsed.steps > 16 {
    usage_error(f"argument --steps: invalid choice: {parsed.steps}")
  }

  let tools_text = parsed.tools ?? ""
  let root_text = parsed.xsh_root ?? ""
  let tools = if parsed.tools == null { null } else { fp"{tools_text}" }
  let xsh_root = if parsed.xsh_root == null { null } else { fp"{root_text}" }
  {
    guest: parsed.guest,
    mode,
    seed: parsed.seed,
    steps: parsed.steps,
    replay: parsed.replay,
    tools,
    xsh_root,
  }
}

proc host(options: Options, script: Path) -> Result[Int] {
  if options.tools == null or options.xsh_root == null {
    usage_error("--tools and --xsh-root are required")
  }

  for directory in [options.tools ?? p".", options.xsh_root ?? p"."] {
    assert directory.is_dir()?, f"not a directory: {directory}"
  }

  let tools = (options.tools ?? p".").resolve()?
  let xsh_root = (options.xsh_root ?? p".").resolve()?
  let repo = script.parent().parent().parent().parent()
  let ignored = run.capture --text git -C $repo check-ignore ".work/"
  assert ignored.status.ok, ".work/ must be ignored by Git"
  fp"{repo}/.work/tmp".mkdir()
  if options.mode == Pid1 {
    pid1_cases(repo, tools, xsh_root)
    return 0
  }

  return shrink_failure(options, repo, tools, xsh_root)? when options.mode == Shrink
  let name = f"laputa-signal-storm-{token()?}"
  let accounts = scanner_accounts(repo)?
  defer accounts.remove()
  let command = scanner_run_command(options, repo, tools, xsh_root, options.replay, name, accounts)?
  run_attached(command, name, 180s)?.shell_code()?
}

proc dispatch(argv: List[Str]) -> Result[Int] {
  let script = process.script_path()?.resolve()?
  if ! argv.is_empty() and argv[0] == "--worker" {
    leader(fp"{argv[1]}", argv[2], script)
  } else if ! argv.is_empty() and argv[0] == "--descendant" {
    descendant(fp"{argv[1]}", argv[2])
  } else if ! argv.is_empty() and argv[0] == "--pid1-hook" {
    pid1_hook(fp"{argv[1]}", parse_hook(argv[2])?)
  } else if ! argv.is_empty() and argv[0] == "--finish" {
    finish_hook(fp"{argv[1]}", argv[2])
  } else {
    let options = parse_options(argv)?
    return host(options, script)? unless options.guest
    if options.mode != Scanner and options.mode != Boundaries {
      usage_error("PID1 dispatch and reduction require the host controller")
    }

    guest(options, script)
  }

  0
}

proc main(...argv: List[Str]) {
  match dispatch(argv) {
    Ok(status) => exit status
    Err(failure) => {
      eprint f"signal_storm.xsh: {failure.message}"
      exit 1
    }
  }
}
