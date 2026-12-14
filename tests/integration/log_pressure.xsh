##! Log-pressure drill: xinit copy-truncate rotation on a full log volume, inside an
##! unprivileged user and mount namespace.

type ServiceStatus = {state: Str, pid: Int}

type ControlEnv = {
  XSH_MODULE_PATH: Str,
  TMPDIR: Str,
  XINIT_SERVICE_DIR: Str,
  XINIT_RUN_DIR: Str,
  XINIT_LOG_ROOT: Str,
  XINIT_TEST_ALLOW_NON_PID1: Str,
}

pure service_source(sleep_bin: Str) -> Str {
  """##! Log-pressure fixture service: idles while xinit owns its log.
## The service declaration.
export let service = {
  name: "sleeper",
  kind: "longrun",
  command: process.command_argv(SLEEP, ["sleep", "300"]),
  targets: [
    "boot",
  ],
  log: {mode: "append", max_size: 4096, keep: 2},
}
""".replace("SLEEP", with: f"\"{sleep_bin}\"")
}

proc wait_for(target: Path) [fs, time, error] {
  let deadline = time.monotonic()? + 15000000000
  while time.monotonic()? < deadline {
    return when target.exists()
    time.sleep(50ms)
  }

  fail f"timed out waiting for {target}"
}

proc service_status(run_dir: Path, name: Str) [fs, error] -> Result[ServiceStatus, Error] {
  json.read(fp"{run_dir}/{name}.json")?.require()?
}

proc wait_respawned(run_dir: Path, name: Str, old_pid: Int) [fs, time, error] {
  let deadline = time.monotonic()? + 30000000000
  let status_file = fp"{run_dir}/{name}.json"
  while time.monotonic()? < deadline {
    if status_file.exists() {
      let raw = json.read(status_file)?
      let state = json.get(raw, ["state"], null)
      let pid = json.get(raw, ["pid"], null)
      return when state == "running" and pid != null and pid != old_pid
    }

    time.sleep(200ms)
  }

  fail f"timed out waiting for {name} to respawn"
}

proc fill_volume(filler: Path) [fs, net, process, error] {
  filler.write("")
  let fd = unix.open_fd(filler, write: true)?
  defer unix.close_fd(fd)
  let block = bytes.zero(65536)?
  loop {
    if let Err(problem) = unix.write_fd(fd, block) {
      return Err(problem) unless problem.errno == 28
      break
    }
  }
}

proc exercise(
  scanner: ProcessHandle,
  run_dir: Path,
  log_dir: Path,
  overlay: ControlEnv,
  root: Path,
) [fs, process, env, time, error] {
  let binary = fp"{root}/.out/host/x86_64/xsh"
  let xinit = fp"{root}/xinit/xinit.xsh"
  let current = fp"{log_dir}/sleeper/current"
  let rotated = fp"{log_dir}/sleeper/current.1"
  let filler = fp"{log_dir}/filler"
  let seeded = bytes.from_text(["x" for _ in range(102400)].join())

  wait_for(fp"{run_dir}/scanner.json")
  let listed = cd (root) {
    env (overlay) {
      run.capture --text --timeout=15s $binary $xinit list
    }?
  }?
  fail listed.stderr unless listed.status.ok
  fail f"list omitted the sleeper service: {listed.stdout}" unless "sleeper longrun" in listed.stdout
  fail "sleeper is not running on the full disk" unless service_status(run_dir, "sleeper")?.state == "running"
  fail "the seeded log changed on the full disk" unless current.read_bytes()? == seeded
  fail "a full disk produced a rotated log" when rotated.exists()
  print "PASS full disk: service starts degraded and the log stays put"
  # A child exit is the scanner's real wakeup path: the next pass reconciles,
  # re-enforces the cap, and respawns, all without touching the full volume.
  let old_pid = service_status(run_dir, "sleeper")?.pid
  process.kill(old_pid, signal: "TERM")
  wait_respawned(run_dir, "sleeper", old_pid)
  time.sleep(1s)
  fail "the supervisor died on a failed rotation" unless process.wait_timeout([scanner], 0ms)? == null
  fail "sleeper is not running after rotation pressure" unless service_status(run_dir, "sleeper")?.state == "running"
  fail "the log changed under rotation pressure" unless current.read_bytes()? == seeded
  fail "rotation pressure produced a rotated log" when rotated.exists()
  print "PASS full disk: the supervisor survives rotation pressure"
  filler.remove()
  let freed_pid = service_status(run_dir, "sleeper")?.pid
  process.kill(freed_pid, signal: "TERM")
  wait_respawned(run_dir, "sleeper", freed_pid)
  let deadline = time.monotonic()? + 15000000000
  while ! rotated.exists() {
    fail "rotation did not resume after space was freed" unless time.monotonic()? < deadline
    time.sleep(200ms)
  }

  print "PASS freed disk: rotation resumes and keeps the bound"
}

proc stop_scanner(scanner: ProcessHandle) [process, time, error] {
  # A scanner that already exited and was reaped has no pid left to signal.
  return when process.kill(scanner.pid, signal: "TERM") is Err(_)
  fail "xinit scanner did not stop within 15s of SIGTERM" when process.wait_timeout([scanner], 15s)? == null
}

proc supervise(base: Path, log_dir: Path, root: Path, scratch: Path) [fs, net, process, env, time, error] {
  let service_dir = fp"{base}/services"
  let run_dir = fp"{base}/run"
  let current = fp"{log_dir}/sleeper/current"
  current.parent().mkdir()
  current.write(bytes.from_text(["x" for _ in range(102400)].join()))
  fill_volume(fp"{log_dir}/filler")
  let overlay: ControlEnv = ControlEnv(
    XSH_MODULE_PATH: root.display(),
    TMPDIR: scratch.display(),
    XINIT_SERVICE_DIR: service_dir.display(),
    XINIT_RUN_DIR: run_dir.display(),
    XINIT_LOG_ROOT: log_dir.display(),
    XINIT_TEST_ALLOW_NON_PID1: "1",
  )
  let binary = fp"{root}/.out/host/x86_64/xsh"
  let xinit = fp"{root}/xinit/xinit.xsh"
  let scanner = spawn process.command_argv(
    binary,
    [binary, xinit, "scan", "boot"],
    cwd: root,
    env: overlay,
    stdout: fp"{base}/scanner.out",
    stderr: fp"{base}/scanner.err",
  )?
  let verdict = try {
    exercise(scanner, run_dir, log_dir, overlay, root)?
  }
  stop_scanner(scanner)
  verdict?
}

proc log_pressure(root: Path, scratch: Path) [fs, net, process, env, time, error] {
  let unique = f"{process.current_pid()?}-{time.monotonic()?}"
  # Scanner status stays on writable scratch: production keeps /run (tmpfs) apart
  # from /var/log (state disk), so a full log volume must not stop status writes
  # or the supervisor itself.
  let base = fp"{scratch}/log-pressure-{unique}"
  base.mkdir()
  defer base.remove()
  fp"{base}/services".mkdir()
  fp"{base}/run".mkdir()
  let sleep_bin = process.which("sleep") ?? p"/bin/sleep"
  fp"{base}/services/sleeper.xsh".write(service_source(sleep_bin.display()))
  let log_dir = fp"{scratch}/log-pressure-logs-{unique}"
  log_dir.mkdir()
  defer log_dir.remove()
  linux.mount(b"tmpfs", log_dir, fstype: "tmpfs", options: ["size=2m"])
  let verdict = try {
    supervise(base, log_dir, root, scratch)?
  }
  linux.umount(log_dir)
  verdict?
}

proc drill(argv: List[Str]) [fs, net, process, env, time, error] {
  let script = process.script_path()?.resolve()?
  let root = script.parent().parent().parent()
  let scratch = fp"{root}/.work/tmp"
  scratch.mkdir()
  if "--log-pressure" in argv {
    log_pressure(root, scratch)
    return
  }

  let runtime = p"/proc/self/exe".readlink()?
  let status = linux.run_in_namespaces(
    process.command_argv(
      runtime,
      [runtime, script, "--", "--log-pressure"],
      cwd: root,
      env: {XSH_MODULE_PATH: root, TMPDIR: scratch},
      timeout: 120s,
    ),
    unshare: ["user", "mnt"],
    map_root_user: true,
    propagation: "private",
  )?
  fail "log pressure failed inside its namespace" unless status.ok
  print "PASS log pressure: copy-truncate degrades on a full disk and recovers"
}

proc main(...argv: List[Str]) [fs, net, process, env, time, error] {
  match try {
    drill(argv)?
  } {
    Ok(_) => {}
    Err(problem) => {
      eprint f"log_pressure: {problem.message}"
      exit 1
    }
  }
}
