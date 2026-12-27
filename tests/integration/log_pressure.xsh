##! Log-pressure drill: xinit copy-truncate rotation and services on a full log volume, inside an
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

## A service that ends when it cannot write a message, as a program with `eprintln!` in Rust does.
pure strict_source(name: Str) -> Str {
  """##! Log-pressure fixture service: ends when a message cannot be written.
## The service declaration.
export let service = {
  name: "NAME",
  kind: "longrun",
  command: process.command_argv("sh", ["sh", "-c", "while echo tick; do sleep 0.1; done"]),
  targets: [
    "boot",
  ],
  restart: {mode: "always", delay_ms: 100, max_delay_ms: 100},
}
""".replace("NAME", with: name)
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

proc fill_inodes(dir: Path) [fs, error] {
  dir.mkdir()
  for index in range(1000) {
    if let Err(problem) = fp"{dir}/{index}".write("") {
      return Err(problem) unless problem.errno == 28
      return
    }
  }
  fail "the log volume never ran out of files"
}

## Services that end over a lost message run on a volume without a free byte or file, and log again after a restart once there is room.
proc exercise_strict(run_dir: Path, log_dir: Path, complaints: Path, seeded: Bytes) [fs, process, time, error] {
  let names = ["logged", "unlogged"]
  for name in names { wait until service_status(run_dir, name)?.state == "running" within 15s every 50ms }
  let pids = [service_status(run_dir, name)?.pid for name in names]
  time.sleep(1s)
  assert [service_status(run_dir, name)?.pid for name in names] == pids, "a service ended over a message that it could not write"
  assert fp"{log_dir}/logged/current".read_bytes()? == seeded
  assert ! fp"{log_dir}/unlogged".exists()?
  for name in names { assert f"xinit-log-unavailable: service={name} " in complaints.read_text()? }
  print "PASS full disk: services that need their output run without a log, and xinit says so"
}

proc exercise_strict_freed(run_dir: Path, log_dir: Path, seeded: Bytes) [fs, process, time, error] {
  for name in ["logged", "unlogged"] {
    let old_pid = service_status(run_dir, name)?.pid
    process.kill(old_pid, signal: "TERM")
    wait_respawned(run_dir, name, old_pid)
    wait until fp"{log_dir}/{name}/current".read_bytes()?.ends_with(b"tick\n") within 15s every 50ms
  }
  assert fp"{log_dir}/logged/current".read_bytes()?.starts_with(seeded)
  print "PASS freed disk: a restarted service has its log again"
}

proc exercise(
  scanner: ProcessHandle,
  run_dir: Path,
  log_dir: Path,
  overlay: ControlEnv,
  root: Path,
  complaints: Path,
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
  exercise_strict(run_dir, log_dir, complaints, seeded)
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
  fp"{log_dir}/files".remove()
  let freed_pid = service_status(run_dir, "sleeper")?.pid
  process.kill(freed_pid, signal: "TERM")
  wait_respawned(run_dir, "sleeper", freed_pid)
  let deadline = time.monotonic()? + 15000000000
  while ! rotated.exists() {
    fail "rotation did not resume after space was freed" unless time.monotonic()? < deadline
    time.sleep(200ms)
  }

  print "PASS freed disk: rotation resumes and keeps the bound"
  exercise_strict_freed(run_dir, log_dir, seeded)
}

## A memory filesystem without a limit reports no free space, and still takes logs.
proc exercise_unlimited(base: Path, root: Path, scratch: Path) [fs, process, env, time, error] {
  let log_dir = fp"{base}/unlimited"
  log_dir.mkdir()
  linux.mount(b"tmpfs", log_dir, fstype: "tmpfs", options: ["size=0"])
  let overlay: ControlEnv = ControlEnv(
    XSH_MODULE_PATH: root.display(),
    TMPDIR: scratch.display(),
    XINIT_SERVICE_DIR: f"{base}/services",
    XINIT_RUN_DIR: f"{base}/unlimited-run",
    XINIT_LOG_ROOT: log_dir.display(),
    XINIT_TEST_ALLOW_NON_PID1: "1",
  )
  let binary = fp"{root}/.out/host/x86_64/xsh"
  let xinit = fp"{root}/xinit/xinit.xsh"
  let verdict = try {
    env (overlay) { run --timeout=15s $binary $xinit start unlogged }?
    wait until fp"{log_dir}/unlogged/current".read_bytes()?.ends_with(b"tick\n") within 15s every 50ms
  }
  env (overlay) { run --timeout=15s $binary $xinit stop unlogged }?
  linux.umount(log_dir)
  verdict?
  print "PASS unlimited memory filesystem: the service has its log"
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
  fp"{log_dir}/logged".mkdir()
  fp"{log_dir}/logged/current".write(current.read_bytes()?)
  fill_volume(fp"{log_dir}/filler")
  fill_inodes(fp"{log_dir}/files")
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
    exercise(scanner, run_dir, log_dir, overlay, root, fp"{base}/scanner.err")?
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
  for name in ["logged", "unlogged"] { fp"{base}/services/{name}.xsh".write(strict_source(name)) }
  # The scanner gives its control inbox to this group, and root is the only one the namespace maps.
  fp"{base}/group".write("root:x:0:\nxinit-admin:x:0:\n")
  linux.mount(bytes.from_text(f"{base}/group"), p"/etc/group", options: ["bind"])
  let log_dir = fp"{scratch}/log-pressure-logs-{unique}"
  log_dir.mkdir()
  defer log_dir.remove()
  linux.mount(b"tmpfs", log_dir, fstype: "tmpfs", options: ["size=2m", "nr_inodes=40"])
  let verdict = try {
    supervise(base, log_dir, root, scratch)?
    exercise_unlimited(base, root, scratch)?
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
