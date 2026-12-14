##! Qualify nonroot control wakeups against a real root scanner in a
##! disposable container.

enum Caller { RootCaller, Member, Nonmember }

enum Expected {
    AwaitAlive,
    AwaitReplaced(Int),
    AwaitDown,
    AwaitRunning,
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

type AppState = {state: UnitPhase, pid: Int}

type Marker = {pid: Int, start_time_ms: Int}

const TOOL_XSH = "/tools/xsh"

const GUEST_SCRIPT = "/laputa/xinit/tests/fixtures/control_wakeup.xsh"

proc now_ns() -> Result[Int] {
  time.monotonic()
}

proc process_dir(pid: Int) -> Path {
  fp"/proc/{pid}"
}

## True once a direct child has exited, without consuming its exit status.
proc has_exited(pid: Int) -> Result[Bool] {
  guard let status = fp"/proc/{pid}/status".read_text() else { return true }
  "\nState:\tZ" in status
}

proc exit_text(status: Status) -> Result[Str] {
  if status.signaled() { f"-{status.signal_number()?}" } else { f"{status.exit_code()?}" }
}

proc await_state(scanner: ProcessHandle, root: Path, expected: Expected) -> Result[AppState] {
  let deadline = now_ns()? + 4000000000
  var last: AppState? = null
  while now_ns()? < deadline {
    if has_exited(scanner.pid) {
      let status = wait scanner?
      assert false, f"scanner exited: {exit_text(status)?}"
    }

    match fp"{root}/run/app.json".read_text() {
      Ok(text) => {
        let found = json.decode(text)?.require(AppState)?
        last = found
        let reached = match expected {
          AwaitAlive => found.state == Running and found.pid > 0 and process_dir(found.pid).exists()?,
          AwaitReplaced(old) => found.state == Running and found.pid > 0 and found.pid != old,
          AwaitDown => found.state == Down,
          AwaitRunning => found.state == Running,
        }
        return found when reached
      }
      Err(failure) => return Err(failure) unless failure.errno == 2
    }

    time.sleep(10ms)
  }

  let seen = if last == null { "no state" } else { f"state={last.state} pid={last.pid}" }
  assert false, f"control request did not reconcile: {seen}"
  {state: .Down, pid: 0}
}

proc client(overlay: Map[Str], verb: Str, caller: Caller) {
  let command = [TOOL_XSH, "/scanner.xsh", "--", verb, "app"]
  let argv = match caller {
    RootCaller => command,
    Member => [TOOL_XSH, GUEST_SCRIPT, "--", "--as-operator", "member", @command],
    Nonmember => [TOOL_XSH, GUEST_SCRIPT, "--", "--as-operator", "nonmember", @command],
  }
  let result = env (overlay) {
    run.capture --text --timeout=4s @argv
  }?
  if caller == Nonmember {
    assert ! result.status.ok, "nonmember queued a request"
  } else {
    assert result.status.ok and "queued" in result.stdout, f"{verb}: {result.stdout}{result.stderr}"
  }
}

proc as_operator(member: Bool, command: List[Str]) {
  let groups: List[Int] = if member { [124] } else { [] }
  unix.set_groups(groups)
  unix.set_gid(1001)
  unix.set_uid(1001)
  let argv = ["xsh", @command[1..]]
  unix.exec(process.command_argv(command[0], argv))
}

proc fill_wake_and_restart(root: Path, overlay: Map[Str]) {
  let fd = unix.open_fd(fp"{root}/run/wake", write: true, nonblock: true, flags: ["nofollow"])?
  defer unix.close_fd(fd)
  var text = "x"
  for _ in range(12) {
    text += text
  }

  let chunk = bytes.from_text(text)
  while true {
    match unix.write_fd(fd, chunk) {
      Ok(_) => {}
      Err(failure) => {
        return Err(failure) unless failure.errno == 11
        break
      }
    }
  }

  client(overlay, "restart", .Member)
}

proc exercise(scanner: ProcessHandle, root: Path, overlay: Map[Str], log: Path, generation: Int, opt_in: Bool) {
  var first = await_state(scanner, root, .AwaitAlive)?
  let marker = json.decode(fp"{root}/run/scanner.json".read_text()?)?.require(Marker)?
  assert marker.pid == scanner.pid and marker.start_time_ms > 0, "scanner marker does not name the scanner"
  let fifo = fs.stat(fp"{root}/run/wake")?
  assert fifo.kind == "fifo", f"wake channel is a {fifo.kind}"
  assert fifo.uid == 0 and fifo.gid == 124 and fifo.mode.bit_and(511) == 432, f"wake channel ownership: uid={fifo.uid} gid={fifo.gid} mode={fifo.mode}"
  client(overlay, "restart", .Nonmember)
  let members: List[Caller] = [.RootCaller, .Member]
  for caller in members {
    let old_pid = first.pid
    client(overlay, "restart", caller)
    first = await_state(scanner, root, AwaitReplaced(old_pid))?
    assert ! process_dir(old_pid).exists()?, f"old service survived: {old_pid}"
  }

  let old_pid = first.pid
  process.kill(scanner.pid, signal: "STOP")
  {
    defer process.kill(scanner.pid, signal: "CONT")
    let deadline = now_ns()? + 4000000000
    while ! ("\nState:\tT" in fp"/proc/{scanner.pid}/status".read_text()?) {
      assert now_ns()? < deadline, "scanner did not stop"
      time.sleep(10ms)
    }

    fill_wake_and_restart(root, overlay)
  }
  let _ = await_state(scanner, root, AwaitReplaced(old_pid))?
  client(overlay, "stop", .Member)
  let _ = await_state(scanner, root, .AwaitDown)?
  client(overlay, "start", .Member)
  let final = await_state(scanner, root, .AwaitRunning)?
  process.kill(scanner.pid, signal: "TERM")
  let finished = process.wait_timeout([scanner], 4s)?
  assert finished != null, "scanner did not exit after TERM"
  assert finished.status.exited_with(0), f"scanner exited {exit_text(finished.status)?}"
  assert ! process_dir(final.pid).exists()?, "scanner retained its service"
  assert ! fp"{root}/run/wake".exists()?, "scanner retained wake FIFO"
  let evidence = log.read_text()?
  assert "uid=1001 verb=restart" in evidence, evidence
  let flag = if opt_in { "True" } else { "False" }
  print f"PASS generation={generation} opt-in={flag} root+member restart, nonmember refusal, full wake channel, stop/start, TERM cleanup"
  io.flush_stdout()
}

proc stop_scanner(scanner: ProcessHandle) {
  return when has_exited(scanner.pid)
  process.kill(scanner.pid, signal: "CONT")
  process.kill(scanner.pid, signal: "TERM")
  return when process.wait_timeout([scanner], 4s)? != null
  process.kill(scanner.pid, signal: "KILL")
  assert process.wait_timeout([scanner], 4s)? != null, "scanner survived KILL"
}

pure env_bytes(overlay: Map[Str]) -> Map[Bytes] {
  var encoded = {key: bytes.from_text(value) for {key, value} in overlay}
  encoded
}

proc guest() {
  let root = p"/work/scenario"
  root.mkdir()
  root.chmod(0o755)
  fp"{root}/services".mkdir()
  fp"{root}/services/app.xsh".write("""##! Steady service used to qualify control wakeups.

## The longrun service declaration.
export let service = {
  name: "app",
  command: process.command_argv("sleep", ["sleep", "600"]),
  logging: "off",
  restart: {mode: "never"},
  stop_timeout_ms: 100,
}
""")
  let base: Map[Str] = {
    XSH_ROOT: "/tools",
    XSH_MODULE_PATH: "/laputa",
    XINIT_SERVICE_DIR: f"{root}/services",
    XINIT_RUN_DIR: f"{root}/run",
    XINIT_LOG_ROOT: f"{root}/logs",
    XSH_UNIX_DRY_RUN: "1",
  }
  var fixture = base
  fixture["XINIT_TEST_FAKE_PIDS"] = "1"
  fixture["XINIT_TEST_MAX_EVENTS"] = "0"
  var allowed = base
  allowed["XINIT_TEST_ALLOW_NON_PID1"] = "1"

  for generation in range(3) {
    let opt_in = generation == 2
    let scanner_env = if opt_in { allowed } else { fixture }
    let log = fp"{root}/scanner-{generation}.log"
    log.write("")
    let plan = process.command_argv(
      TOOL_XSH,
      ["xsh", "/scanner.xsh", "--", "scan", "app"],
      env: env_bytes(scanner_env),
      stdout: log,
      stderr: log,
      stdout_append: true,
      stderr_append: true,
    )
    let scanner = spawn plan?
    defer {
      stop_scanner(scanner)
      io.write_stdout(log.read_text()?)
      io.flush_stdout()
    }
    exercise(scanner, root, fixture, log, generation, opt_in)
  }
}

proc host(tools_option: Str?, scanner_option: Str?) {
  let tools_text = tools_option ?? ""
  assert tools_text != "" and (fp"{tools_text}/xsh".is_file() ?? false) and (fp"{tools_text}/core".is_dir() ?? false), "--tools must name a directory holding xsh and core/"
  let tools = fp"{tools_text}".resolve()?
  let script = process.script_path()?.resolve()?
  let repo = script.parent().parent().parent().parent()
  let scanner_text = scanner_option ?? f"{repo}/xinit/xinit.xsh"
  let candidate = fp"{scanner_text}"
  let scanner = candidate.resolve()?
  let id = random.bytes(16)?.sha256().hex().byte_slice(0, 10)
  let scratch = fp"{repo}/.work/tmp/control-wakeup-{id}"
  scratch.mkdir()
  defer scratch.remove()
  fp"{scratch}/passwd".write(
    "root:x:0:0:root:/root:/bin/false\noperator:x:1001:1001:operator:/work:/bin/false\n",
  )
  fp"{scratch}/group".write("root:x:0:\noperator:x:1001:\nxinit-admin:x:124:operator\n")
  let name = f"xinit-control-{id}"
  let command = [
    "docker",
    "run",
    "--rm",
    "--name",
    name,
    "--network",
    "none",
    "--user",
    "0:0",
    "--group-add",
    "124",
    "--cap-drop",
    "ALL",
    "--cap-add",
    "CHOWN",
    "--cap-add",
    "SETUID",
    "--cap-add",
    "SETGID",
    "--read-only",
    "--pids-limit",
    "64",
    "--memory",
    "512m",
    "--cpus",
    "1",
    "--tmpfs",
    "/work:rw,mode=1777",
    "--env",
    "TMPDIR=/work",
    "--mount",
    f"type=bind,src={repo},dst=/laputa,readonly",
    "--mount",
    f"type=bind,src={scanner},dst=/scanner.xsh,readonly",
    "--mount",
    f"type=bind,src={tools},dst=/tools,readonly",
    "--mount",
    f"type=bind,src={scratch}/passwd,dst=/etc/passwd,readonly",
    "--mount",
    f"type=bind,src={scratch}/group,dst=/etc/group,readonly",
    "--workdir",
    "/laputa",
    "--entrypoint",
    TOOL_XSH,
    "xsh-test",
    GUEST_SCRIPT,
    "--",
    "--guest",
  ]
  defer {
    let _ = run.capture --text --timeout=10s docker rm --force $name
  }
  let status = run.status --timeout=90s @command
  assert status.exited_with(0), f"container exit {exit_text(status)?}"
}

proc dispatch(argv: List[Str]) -> Result[Unit] {
  if argv.len() > 2 and argv[0] == "--as-operator" {
    as_operator(argv[1] == "member", argv[2..])
    return
  }

  let attempt = cli.parse(
    argv,
    {
      gnu: {prog: "control_wakeup.xsh", status: 2},
      help: {form: "-h --help", default: false, stop: true},
      tools: {form: "--tools DIR"},
      scanner: {form: "--scanner PATH"},
      guest: {form: "--guest", default: false},
    },
  )
  let usage = "usage: control_wakeup.xsh [--tools DIR] [--scanner PATH] [--guest]"
  guard let parsed = attempt else { |failure|
    eprint $usage
    eprint $failure.message
    exit 2
  }
  if parsed.help {
    print $usage
    return
  }

  if parsed.guest {
    assert unix.id()?.uid == 0 and (p"/work".is_dir() ?? false), "--guest requires the disposable root container"
    guest()
  } else {
    host(parsed.tools, parsed.scanner)
  }
}

proc main(...argv: List[Str]) {
  match dispatch(argv) {
    Ok(_) => {}
    Err(failure) => {
      eprint f"control_wakeup.xsh: {failure.message}"
      exit 1
    }
  }
}
