##! Benchmark scenario driver: one boot, publish, or service round.
use scenario_lib

enum ScenarioMode {
    BootRound,
    PublishRound,
    ServiceRound,
    ServiceGuest,
    ServiceWorker,
}

enum ServiceGoal { ServiceReady, ServiceStopped, ServiceStarted }

type Loopback = {family: Str, address: Str, port: Int}

const SERVICE_MODULE = """##! Benchmark service.
## Supervised notifier.
export let service = {
  name: "demo", command: process.command_argv("/tools/xsh", ["xsh", "/laputa/bench/scenario.xsh", "--", "worker"]),
  targets: ["bench"], readiness: "notify", ready_timeout_ms: 5000, stop_timeout_ms: 500, logging: "off",
}
"""

pure parse_mode(text: Str) -> Result[ScenarioMode] {
  match text {
    "boot" => Ok(BootRound)
    "publish" => Ok(PublishRound)
    "service" => Ok(ServiceRound)
    "service-guest" => Ok(ServiceGuest)
    "worker" => Ok(ServiceWorker)
    else => fail f"unknown scenario mode {text}"
  }
}

# A failed cleanup is the error of record; the round's own error is printed first.
proc settle(outcome: Result[Int], cleanup: Result[Unit]) -> Result[Int] {
  if let Err(failure) = cleanup {
    if let Err(primary) = outcome {
      eprint f"scenario: {primary.message}"
    }

    fail failure.message
  }

  outcome?
}

proc await_marker(console: Path, guest: Int, start: Int) -> Result[Int] {
  while time.monotonic()? - start < 180 * 1000000000 {
    let output = console.read_bytes()?
    return time.monotonic()? - start when scenario_lib.boot_oracle(output)
    break when scenario_lib.boot_failed(output) or ! scenario_lib.running(guest)
    time.sleep(10ms)
  }

  fail "guest did not reach readiness marker"
}

proc boot(round_dir: Path) -> Result[Int] {
  let image = env.path("BENCH_PROFILE_IMAGE")?.resolve()?
  let xsh = e"BENCH_XSH"?
  let built = run.text $xsh bench/profile_argv.xsh -- $image
  let argv = json.decode(built)?.require(List[Str])?
  let console = fp"{round_dir}/console"
  console.write("")
  let start = time.monotonic()?
  let command = process.command_argv(
    argv[0],
    argv,
    cwd: round_dir,
    stdin: p"/dev/null",
    stdout: console,
    stderr: fp"{round_dir}/qemu.log",
    new_session: true,
  )
  let guest = spawn command?
  let outcome = try {
    let elapsed = await_marker(console, guest.pid, start)?
    let timings = scenario_lib.boot_timings(console.read_bytes()?)
    guard timings.first_userspace_boottime_ns > 0 and timings.profile_marker_boottime_ns > 0 else {
      fail f"guest emitted no boot phase timings: {json.encode(timings)?}"
    }
    guard ! timings.service_ready_boottime_ns.is_empty() else {
      fail "guest emitted no service ready timings"
    }
    var last_ready = 0
    for service in timings.service_ready_boottime_ns {
      if service.boottime_ns > last_ready {
        last_ready = service.boottime_ns
      }
    }
    guard last_ready >= timings.first_userspace_boottime_ns and timings.profile_marker_boottime_ns >= last_ready else {
      fail f"guest boot phase timings are out of order: {json.encode(timings)?}"
    }
    let firmware_ns = elapsed - timings.profile_marker_boottime_ns
    guard firmware_ns >= 0 else {
      fail f"guest marker boottime exceeds host elapsed time: elapsed={elapsed} timings={json.encode(timings)?}"
    }
    let phases = {
      total_ns: elapsed,
      firmware_ns,
      kernel_to_userspace_ns: timings.first_userspace_boottime_ns,
      service_ready_ns: last_ready - timings.first_userspace_boottime_ns,
      session_ns: timings.profile_marker_boottime_ns - last_ready,
      first_userspace_boottime_ns: timings.first_userspace_boottime_ns,
      last_service_ready_boottime_ns: last_ready,
      profile_marker_boottime_ns: timings.profile_marker_boottime_ns,
      service_ready_boottime_ns: timings.service_ready_boottime_ns,
    }
    fp"{round_dir}/phases.json".write(json.encode(phases)? + "\n")
    elapsed
  }
  settle(outcome, try { scenario_lib.stop_group(guest.pid)? })
}

pure loopback(port: Int) -> Loopback {
  {family: "inet", address: "127.0.0.1", port}
}

proc tcp_socket() -> Result[Int] {
  let constants = linux.net_constants()
  linux.socket(constants.AF_INET, constants.SOCK_STREAM)?
}

proc free_port() -> Result[Int] {
  let fd = tcp_socket()?
  defer unix.close_fd(fd)
  linux.bind(fd, loopback(0))
  linux.getsockname(fd)?.port
}

proc listening(port: Int) -> Result[Bool] {
  let fd = tcp_socket()?
  defer unix.close_fd(fd)
  linux.set_socket_timeout(fd, linux.net_constants().SO_SNDTIMEO, 100)
  linux.connect(fd, loopback(port)) is Ok(_)
}

proc await_mirror(port: Int, server: Int) {
  for _ in range(500) {
    return when listening(port)
    fail "mirror exited" unless scenario_lib.running(server)
    time.sleep(10ms)
  }

  fail "mirror did not listen"
}

proc publish(round_dir: Path) -> Result[Int] {
  let mirror = e"BENCH_MIRROR"?
  let store = env.path("BENCH_STORE")?.resolve()?
  let plan = env.path("BENCH_PLAN")?.resolve()?
  let port = free_port()?
  let data = fp"{round_dir}/mirror"
  data.mkdir()
  let log = fp"{round_dir}/mirror.log"
  log.write("")
  let serve = process.command_argv(
    mirror,
    [mirror, "--local", data, "--listen", f"127.0.0.1:{port}"],
    stdout: log,
    stderr: log,
    stdout_append: true,
    stderr_append: true,
    new_session: true,
  )
  let server = spawn serve?
  let outcome = try { publish_timed(port, server.pid, plan, store, log)? }
  settle(outcome, try { scenario_lib.stop_group(server.pid)? })
}

proc publish_timed(port: Int, server: Int, plan: Path, store: Path, log: Path) -> Result[Int] {
  await_mirror(port, server)
  let url = f"http://127.0.0.1:{port}"
  let xsh = e"BENCH_XSH"?
  let client = process.command_argv(
    xsh,
    [xsh, "pm.xsh", "--", "repo", "publish", plan, "--store", store],
    env: {XSH_PM_REPO: url, XSH_PM_OFFLINE: "1"},
    stdout: log,
    stderr: log,
    stdout_append: true,
    stderr_append: true,
  )
  let start = time.monotonic()?
  let status = process.run(client)?
  let elapsed = time.monotonic()? - start
  fail f"publish exited with status {status.shell_code()?}" unless status.ok
  fail "published artifacts do not match plan and store" unless scenario_lib.publish_oracle(
    json.read(plan)?,
    store,
    url,
  )
  elapsed
}

proc service_status() -> Any {
  json.read(p"/work/run/demo.json") ?? {}
}

proc reached(goal: ServiceGoal, state: scenario_lib.ServiceState) -> Result[Bool] {
  match goal {
    ServiceReady => state.ready
    ServiceStopped => state.wanted_down and state.pid == 0
    ServiceStarted => state.running and state.ready and p"/work/notification".exists()?
  }
}

proc wait_for(goal: ServiceGoal, scanner: Int) -> Result[scenario_lib.ServiceState] {
  let deadline = time.monotonic()? + 20 * 1000000000
  while time.monotonic()? < deadline {
    let state = scenario_lib.service_state(service_status())
    return state when reached(goal, state)
    fail "scanner exited" unless scenario_lib.running(scanner)
    time.sleep(5ms)
  }

  fail f"service state timed out: {json.encode(service_status())?}"
}

proc measure_start(xinit: List[Str], scanner: Int) -> Result[Int] {
  let _ = wait_for(ServiceReady, scanner)?
  run @xinit stop demo
  let before = wait_for(ServiceStopped, scanner)?
  p"/work/notification".remove()
  # time.monotonic counts from each process's own origin; boottime is shared.
  let start = time.boottime()?
  run @xinit start demo
  let after = wait_for(ServiceStarted, scanner)?
  let fields = p"/work/notification".read_text()?.fields()
  fail "malformed service notification" when fields.len() != 2
  let notified = fields[0] as Int
  let end = fields[1] as Int
  fail "service readiness oracle failed" when ! scenario_lib.service_oracle(before, after, notified) or end < start
  end - start
}

proc stop_scanner(scanner: ProcessHandle) {
  process.kill(scanner.pid, signal: "TERM")
  let stopped = process.wait_timeout([scanner], 15s)?
  if let finished = stopped {
    fail "scanner cleanup failed" unless finished.status.ok
  } else {
    fail "scanner cleanup failed"
  }

  let remaining = [f"{entry.pid}" for entry in process.list()? if entry.pid != 1]
  fail f"container children remain: {remaining.join(",")}" unless remaining.is_empty()
}

proc service_guest() {
  let result = unix.duplicate_fd(1)?
  unix.dup_fd(2, 1)
  p"/work/services".mkdir()
  p"/work/services/demo.xsh".write(SERVICE_MODULE)
  env ({
    XINIT_SERVICE_DIR: "/work/services",
    XINIT_RUN_DIR: "/work/run",
    XINIT_LOG_ROOT: "/work/logs",
    XSH_ROOT: "/xsh",
    XSH_MODULE_PATH: "/laputa",
  }) {
    let xinit = ["/tools/xsh", "/laputa/xinit/xinit.xsh", "--"]
    let scan = process.command_argv("/tools/xsh", [@xinit, "scan", "bench"], same_group: true)
    let scanner = spawn scan?
    let outcome = try { measure_start(xinit, scanner.pid)? }
    let elapsed = settle(outcome, try { stop_scanner(scanner)? })?
    let _ = unix.write_fd(result, bytes.from_text(f"{elapsed}\n"))?
  }
}

proc worker() {
  let _ = unix.write_fd(e"NOTIFY_FD"? as Int, b"1")?
  let timestamp = time.boottime()?
  let pid = process.current_pid()?
  let temporary = fp"/work/notification-{pid}"
  temporary.write(f"{pid} {timestamp}")
  temporary.rename(to: p"/work/notification", overwrite: true)
  while true {
    time.sleep(3600s)
  }
}

pure container_name(pid: Int) -> Str {
  f"laputa-bench-service-{pid}"
}

proc remove_container(name: Str) {
  let _ = run.capture --text --timeout=10s docker rm -f $name
  let filter = "name=^/" + name + "$"
  let listed = run.capture --text --timeout=10s docker ps -aq --filter $filter
  fail "cannot inspect the service container" unless listed.status.ok
  fail "container survived" when listed.stdout.trim() != ""
}

proc service(round_dir: Path) -> Result[Int] {
  let root = fs.cwd()?
  let group_file = fp"{round_dir}/group"
  let xsh_root = env.path("BENCH_XSH_ROOT")?
  let image = scenario_lib.service_image(xsh_root)?
  let base_groups = run.text docker run --rm --pull never --entrypoint cat $image /etc/group
  group_file.write(base_groups + "\nxinit-admin:x:1000:\n")
  let name = container_name(process.current_pid()?)
  let tools = env.path("BENCH_XSH")?.resolve()?.parent()
  let argv = [
    "docker",
    "run",
    "--rm",
    "--pull",
    "never",
    "--name",
    name,
    "--label",
    "laputa.bench=xinit-service-start",
    "--network",
    "none",
    "--user",
    "0:0",
    "--cap-drop",
    "ALL",
    "--cap-add",
    "CHOWN",
    "--read-only",
    "--pids-limit",
    "64",
    "--memory",
    "512m",
    "--cpus",
    "1",
    "--tmpfs",
    "/work:mode=0700",
    "--mount",
    f"type=bind,src={root},dst=/laputa,readonly",
    "--mount",
    f"type=bind,src={group_file},dst=/etc/group,readonly",
    "--mount",
    f"type=bind,src={tools},dst=/tools,readonly",
    "--mount",
    f"type=bind,src={xsh_root.resolve()?},dst=/xsh,readonly",
    "--entrypoint",
    "/tools/xsh",
    image,
    "/laputa/bench/scenario.xsh",
    "--",
    "service-guest",
  ]
  # Not a defer: a command cannot start in one while a signal unwinds, so the
  # signal hooks remove the container themselves.
  let outcome = try { run_guest(argv, round_dir)? }
  settle(outcome, try { remove_container(name)? })
}

proc run_guest(argv: List[Str], round_dir: Path) -> Result[Int] {
  let guest = run.capture --text --timeout=90s @argv
  fail f"service container exited with status {guest.status.shell_code()?}" unless guest.status.ok
  fp"{round_dir}/service.log".write(guest.stderr)
  guest.stdout.trim() as Int
}

proc dispatch(argv: List[Str]) [fs, net, process, env, time, error, io] {
  fail "usage: scenario.xsh boot|publish|service ROUND_DIR" when argv.is_empty()
  let mode = parse_mode(argv[0])?
  match mode {
    ServiceWorker => worker()?
    ServiceGuest => service_guest()?
    else => {
      fail "usage: scenario.xsh boot|publish|service ROUND_DIR" when argv.len() < 2
      let requested = fp"{argv[1]}"
      fail f"round directory already exists: {requested}" when requested.exists()
      requested.mkdir()
      let round_dir = path.absolute(requested)?
      let elapsed = match mode {
        BootRound => boot(round_dir)?,
        PublishRound => publish(round_dir)?,
        else => service(round_dir)?,
      }
      print $elapsed
    }
  }
}

proc stop_round(owns_container: Bool) {
  scenario_lib.stop_children()
  if owns_container {
    remove_container(container_name(process.current_pid()?))
  }
}

proc interrupted(status: Int, owns_container: Bool) {
  let stopped = try { stop_round(owns_container)? }
  if let Err(failure) = stopped {
    eprint f"scenario: {failure.message}"
    exit 1
  }

  exit status
}

let owns_container = (args.get(0) ?? "") == "service"

on HUP --pre-cancel=25s [fs, process, time, error] {
  interrupted(129, owns_container)
}

on INT --pre-cancel=25s [fs, process, time, error] {
  interrupted(130, owns_container)
}

on QUIT --pre-cancel=25s [fs, process, time, error] {
  interrupted(131, owns_container)
}

on TERM --pre-cancel=25s [fs, process, time, error] {
  interrupted(143, owns_container)
}

let finished = try { dispatch(args)? }

match finished {
  Ok(_) => {}
  Err(failure) => {
    eprint f"scenario: {failure.message}"
    exit 1
  }
}
