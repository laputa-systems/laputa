#!/bin/xsh

##! The Developer guest drill. In the work directory, with the pinned XSH revision on the kernel command line, it clones
##! XSH with the packaged Git, builds it with the packaged Cargo and LLVM, and runs xsht from that build. Every tool comes from the installed generation. The host reads the markers from the console and stops
##! the guest at the last one, so the work directory is synced before it is printed.
##! The work directory is the host-supplied disk on /dev/vdb and the drill runs as root, unless LAPUTA_DEVELOPER_USER names
##! an account: then the drill runs as that user in its home directory, which an installed disk keeps on its state partition.
##! LAPUTA_SUCCESSOR names the stages of the successor drill instead: that user runs the script on the read-only inputs disk,
##! and root then runs the laputa-generation operations LAPUTA_SUCCESSOR_THEN lists, on the bundle the user built.
##! LAPUTA_DEVELOPER_SSH names the read-only inputs disk of the SSH drill instead, which uid 1000 runs.
##! The Workstation image does not contain this file. The CI installer puts it into /etc/rc.d of the disk it writes, where a
##! boot that names LAPUTA_DEVELOPER_USER starts it.
##! LAPUTA_DEVELOPER_KEPT=1 requires the checkout and the finished build of an earlier boot and rebuilds nothing.

const IMAGE_COPY = p"/usr/lib/laputa/qemu-developer-proof.xsh"
const WORK = p"/work"
const ORACLE_MOUNT = p"/run/developer-oracles"
const DRILL_INPUTS = p"/run/laputa-inputs"
const RUST_BIN = "/usr/lib/rust-nightly/bin"
const CARGO = "/usr/lib/rust-nightly/bin/cargo"
const RUSTC = "/usr/lib/rust-nightly/bin/rustc"
const DEFAULT_URL = "https://github.com/laputa-systems/xsh"
const TRIPLE = "x86_64-unknown-linux-musl"
const FEATURES = "xsh/net xsh/tools xsht/native-tests"
# XSH's static-musl contract aliases __isoc23_sscanf and __isoc23_strtol to the musl names. The guest's LLD 23.1.5 does not
# extract the libc.a member a --defsym right-hand side names ("symbol not found: sscanf"), so -u pulls sscanf and strtol first.
# -C link-self-contained=no does not change that (tried in this guest); LLD 23.1.7 on the host links with the defsyms alone.
const STATIC_MUSL = "-C target-feature=+crt-static -C link-arg=-Wl,-u,sscanf -C link-arg=-Wl,-u,strtol -C link-arg=-Wl,--defsym=__isoc23_sscanf=sscanf -C link-arg=-Wl,--defsym=__isoc23_strtol=strtol"

type Measured = {elapsed_ms: Int, min_available_kib: Int}

proc say(text: Str) {
  p"/dev/console".write(f"{text}\n")
}

proc cmdline_value(name: Str, fallback: Str) -> Result[Str] {
  for token in p"/proc/cmdline".read_text()?.words() {
    return token.split("=", 1)[1] when token.starts_with(f"{name}=")
  }

  fallback
}

proc available_kib() -> Result[Int] {
  for line in p"/proc/meminfo".lines()? {
    return line.fields()[1] as Int when line.starts_with("MemAvailable:")
  }

  fail "/proc/meminfo has no MemAvailable"
}

proc wait_for_lease() {
  let lease = p"/run/dhcpc/eth0.status"
  wait until lease.exists() within 90s every 200ms
  var waited = 0
  while waited < 90 {
    return when json.get(json.read(lease)?, ["state"], "").require(Str)? == "bound"
    time.sleep(1s)
    waited += 1
  }

  say(f"LAPUTA_DEVELOPER_DHCP status={if lease.exists()? { lease.read_text()?.trim() } else { "absent" }}")
  fail "dhcp lease never bound"
}

proc log_tail(log: Path, lines: Int) -> Result[Str] {
  let all = log.read_text()?.split("\n")
  let from = if all.len() > lines { all.len() - lines } else { 0 }
  all[from..].join("\n")
}

## Run one command to completion with its output in the step log, sampling available memory once a second.
proc measure(name: Str, argv: List[Str], cwd: Path, environment: Record, limit_seconds: Int) [fs, process, time, error] -> Result[Measured] {
  let log = fp"{WORK}/logs/{name}.log"
  log.parent.mkdir()
  log.remove() when log.exists()?
  let child = spawn process.command_argv(argv[0], argv, cwd: cwd, env: environment, stdout: log, stderr: log, stdout_append: true, stderr_append: true)?
  defer child.cancel(signal: "TERM", kill_after: 5s)
  let started = time.monotonic()?
  var lowest = available_kib()?
  var reported = started
  loop {
    let done = process.wait_timeout([child], timeout: 1s)?
    let now = time.monotonic()?
    let available = available_kib()?
    lowest = available when available < lowest
    if done != null {
      let elapsed = (now - started) / 1000000
      if ! done.status.ok {
        say(f"LAPUTA_DEVELOPER_LOG {name} tail")
        say(log_tail(log, 40)?)
        say(f"LAPUTA_DEVELOPER_LOG {name} errors")

        for line in log.read_text()?.split("\n") {
          say(line) when line.starts_with("error") or "signal" in line or "Killed" in line
        }

        fail f"step {name} exited with status {done.status.shell_code()?}"
      }

      say(f"LAPUTA_DEVELOPER_STEP {name} ok elapsed_ms={elapsed} min_available_kib={lowest}")
      return {elapsed_ms: elapsed, min_available_kib: lowest}
    }

    if now - reported >= 60000000000 {
      say(f"LAPUTA_DEVELOPER_PROGRESS {name} elapsed_ms={(now - started) / 1000000} available_kib={available}")
      reported = now
    }

    if now - started >= limit_seconds * 1000000000 {
      fail f"step {name} exceeded {limit_seconds} seconds"
    }
  }
}

proc probe(environment: Record) [fs, process, error] {
  for tool in [["/usr/bin/git", "--version"], ["/usr/bin/jaq", "--version"], [CARGO, "--version"], [RUSTC, "--version"], ["/usr/bin/clang", "--version"]] {
    let program = tool[0]
    let flag = tool[1]
    let reply = run.capture --text $program $flag
    say(f"LAPUTA_DEVELOPER_TOOL {program} {f"{reply.stdout}{reply.stderr}".trim().split("\n")[0]}")
  }

  let buildlib = fs.children(p"/usr/lib/buildlib")? |> count()
  say(f"LAPUTA_DEVELOPER_TOOL buildlib modules={buildlib}")
}

## Run the XSH script the host attached as a raw disk on the xsh just built, with that build's tools first on PATH. Its whole log goes to the console.
proc run_script(device: Str, xsh: Path, environment: Record, limit_seconds: Int) [fs, process, time, error] -> Result[Unit] {
  let script = fp"{WORK}/script.xsh"
  script.write(fp"{device}".read_text()?)
  let _ = measure("script", [f"{xsh}", f"{script}"], WORK, environment, limit_seconds)?
  let lines = fp"{WORK}/logs/script.log".read_text()?.split("\n")
  let from = if lines.len() > 1500 { lines.len() - 1500 } else { 0 }

  for line in lines[from..] {
    say(f"LAPUTA_DEVELOPER_SCRIPT {line}")
  }
}

# The checkout and build found in the work directory.
type KeptBuild = {head: Str, xsh_sha256: Str}

proc kept_build(checkout: Path, xsh: Path) -> Result[KeptBuild] {
  guard fp"{checkout}/.git".exists()? and xsh.exists()? else { fail "the checkout and build of the earlier boot are gone" }
  let head = run.text /usr/bin/git "-C" $checkout rev-parse HEAD
  {head: head.trim(), xsh_sha256: hash.sha256(xsh)?.hex()}
}

proc require_kept(before: KeptBuild, after: KeptBuild) {
  let compiled = [line for line in fp"{WORK}/logs/cargo-build.log".lines()? if line.trim().starts_with("Compiling ")]
  guard compiled.is_empty() and after == before else { fail f"the earlier build was not kept: {compiled.len()} crates compiled again" }
  say(f"LAPUTA_DEVELOPER_KEPT head={after.head} xsh_sha256={after.xsh_sha256}")
}

proc mount_work(name: Str) {
  WORK.mkdir()
  if name == "" {
    linux.mount(b"/dev/vdb", WORK, fstype: "ext4", options: ["nosuid", "nodev"])
    return
  }

  let account = user.lookup(name)?
  let directory = fp"{account.home}/developer"
  if ! directory.exists()? {
    directory.mkdir()
    fs.set_owner(directory, uid: account.uid, gid: account.gid)
  }
  linux.mount(directory.bytes(), WORK, options: ["bind"])
}

# The disk of test-only oracle programs, when the host attached one.
proc mount_oracles(device: Str) {
  return when device == ""

  ORACLE_MOUNT.mkdir()
  linux.mount(bytes.from_text(device), ORACLE_MOUNT, fstype: "ext4", options: ["ro", "noload", "nosuid", "nodev"])
  say(f"LAPUTA_DEVELOPER_STEP oracles ok device={device}")
}

# Run the drill as NAME, with the console handed to it as login would.
proc run_as(name: Str) {
  let account = user.lookup(name)?
  fs.set_owner(p"/dev/console", uid: account.uid, gid: account.gid)
  let command = process.command_argv(p"/usr/bin/xsh", ["xsh", process.script_path()?, "drill"], cwd: WORK)
  let status = linux.run_in_namespaces(command, uid: account.uid, gid: account.gid, drop_groups: true)?
  guard status.ok else { fail f"the drill as {name} did not finish" }
}

proc run_drill() [fs, process, env, time, error] -> Result[Unit, Error] {
  let running = p"/run/laputa-running-generation.json"
  let receipt = json.read(if running.exists()? { running } else { p"/var/lib/laputa/generation.json" })?
  guard json.get(receipt, ["profile"], "").require(Str)? in ["qemu-developer", "qemu-workstation"] else { fail "the generation receipt is of a profile without the Developer closure" }
  let generation_sha256 = json.get(receipt, ["generation_sha256"], "").require(Str)?
  let revision = cmdline_value("LAPUTA_DEVELOPER_XSH_REV", "")?
  let url = cmdline_value("LAPUTA_DEVELOPER_XSH_URL", DEFAULT_URL)?
  let jobs = cmdline_value("LAPUTA_DEVELOPER_JOBS", "4")? as Int
  let filters = cmdline_value("LAPUTA_DEVELOPER_TESTS", "core/tests/test-uu-sort-")?
  let kept = cmdline_value("LAPUTA_DEVELOPER_KEPT", "0")? == "1"
  say(f"LAPUTA_DEVELOPER_START generation={generation_sha256} xsh={revision} jobs={jobs} uid={unix.id()?.euid}")
  let oracle_device = cmdline_value("LAPUTA_DEVELOPER_ORACLES", "")?
  let environment = {
    PATH: f"{RUST_BIN}:/usr/bin:/bin",
    HOME: "/work/home",
    TMPDIR: "/work/tmp",
    LANG: "C",
    LC_ALL: "C",
    TZ: "UTC",
    CARGO_HOME: "/work/cargo",
    CARGO_TARGET_DIR: "/work/target",
    CARGO_BUILD_TARGET: TRIPLE,
    CARGO_BUILD_JOBS: f"{jobs}",
    CARGO_HTTP_CAINFO: "/etc/ssl/cert.pem",
    GIT_TERMINAL_PROMPT: "0",
    GIT_CONFIG_NOSYSTEM: "1",
    CC: "/usr/bin/clang",
    CARGO_TARGET_X86_64_UNKNOWN_LINUX_MUSL_RUSTFLAGS: STATIC_MUSL,
  }
  fp"{WORK}/home".mkdir()
  fp"{WORK}/tmp".mkdir()
  probe(environment)?
  let checkout = fp"{WORK}/xsh"
  let products = fp"/work/target/{TRIPLE}/verification"
  let earlier = if kept { kept_build(checkout, fp"{products}/xsh")? } else { null }
  checkout.mkdir()
  if ! fp"{checkout}/.git".exists()? {
    let _ = measure("git-init", ["/usr/bin/git", "init", "--quiet", f"{checkout}"], WORK, environment, 60)?
  }

  let _ = measure("git-fetch", ["/usr/bin/git", "fetch", "--quiet", "--depth", "1", "--no-tags", url, revision], checkout, environment, 900)?
  let _ = measure("git-checkout", ["/usr/bin/git", "checkout", "--quiet", "--detach", "FETCH_HEAD"], checkout, environment, 300)?
  let head = cd (checkout) { env (environment) { run.text /usr/bin/git rev-parse HEAD }? }?
  guard head.trim() == revision else { fail f"checked out {head.trim()}, not {revision}" }
  let built = measure("cargo-build", [CARGO, "build", "--locked", "--profile", "verification", "-p", "xsh", "-p", "xsht", "--no-default-features", "--features", FEATURES, "--bin", "xsh", "--bin", "xsht"], checkout, environment, 10800)?
  fp"{products}/xshi".remove()
  fp"{products}/xshi".symlink(to: p"xsh")
  if earlier != null {
    require_kept(earlier, kept_build(checkout, fp"{products}/xsh")?)
  }
  let xsht = fp"{products}/xsht"
  guard xsht.exists()? else { fail f"cargo produced no {xsht}" }
  let tool_env = {...environment, PATH: f"{products}:{RUST_BIN}:/usr/bin:/bin"}
  let test_path = if oracle_device == "" {
    f"{products}:{RUST_BIN}:/usr/bin:/bin"
  } else {
    f"{products}:{ORACLE_MOUNT}/usr/bin:{ORACLE_MOUNT}/usr/sbin:{ORACLE_MOUNT}/bin:{RUST_BIN}:/usr/bin:/bin"
  }
  let test_env = {...tool_env, PATH: test_path}
  let script_device = cmdline_value("LAPUTA_DEVELOPER_SCRIPT", "")?
  let script_minutes = cmdline_value("LAPUTA_DEVELOPER_SCRIPT_MINUTES", "60")? as Int
  let laputa_ref = cmdline_value("LAPUTA_DEVELOPER_LAPUTA_REF", "HEAD")?

  if script_device != "" {
    run_script(script_device, fp"{products}/xsh", {...tool_env, XSH_PRODUCTS: f"{products}", XSH_CHECKOUT: f"{checkout}", LAPUTA_REF: laputa_ref}, script_minutes * 60)?
  }

  if filters == "NONE" {
    fs.sync()?
    say(f"LAPUTA_DEVELOPER_OK build_ms={built.elapsed_ms} build_min_available_kib={built.min_available_kib} test_ms=0")
    return
  }

  let selection: List[Str] = if filters == "ALL" { [] } else { filters.split(",") }
  let test_started = time.monotonic()?
  let tested = cd (checkout) { env (test_env) { run.capture --text $xsht "test" "--jobs" f"{jobs}" @selection } }?
  let test_ms = (time.monotonic()? - test_started) / 1000000
  let report = f"{tested.stdout}{tested.stderr}".trim().split("\n")
  let summary = report[report.len() - 1]
  var noted = 0

  for line in report {
    if line != "" and !line.starts_with("running ") and " ... ok " not in line and noted < 400 {
      say(f"LAPUTA_DEVELOPER_NOTE {line}")
      noted += 1
    }
  }

  say(f"LAPUTA_DEVELOPER_TESTS {summary}")
  guard tested.status.ok else { fail f"xsht test did not pass: {summary}" }
  fs.sync()?
  say(f"LAPUTA_DEVELOPER_OK build_ms={built.elapsed_ms} build_min_available_kib={built.min_available_kib} test_ms={test_ms}")
}

# Run the SSH drill on the disk DEVICE as a user with an empty home directory.
proc run_ssh_drill(device: Str) {
  DRILL_INPUTS.mkdir()
  linux.mount(bytes.from_text(device), DRILL_INPUTS, fstype: "ext4", options: ["ro", "noload", "nosuid", "nodev"])
  let home = p"/run/ssh-drill"
  home.mkdir()
  home.chmod(0o700)
  fs.set_owner(home, uid: 1000, gid: 1000)
  fs.set_owner(p"/dev/console", uid: 1000, gid: 1000)
  let command = process.command_argv(p"/usr/bin/xsh", ["xsh", f"{DRILL_INPUTS}/git_over_ssh.xsh"], home, {HOME: home, USER: "drill", PATH: "/usr/bin:/bin"}, stdout: p"/dev/console", stderr: p"/dev/console")
  let status = linux.run_in_namespaces(command, uid: 1000, gid: 1000, drop_groups: true)?
  guard status.ok else { fail "git over ssh failed" }
  say("LAPUTA_DEVELOPER_OK git clones and pushes over the packaged ssh")
}

# Hand the console to NAME, as login would, and run the stages of the drill as that user.
proc run_successor(name: Str, stages: List[Str], operations: List[Str]) {
  let account = user.lookup(name)?
  DRILL_INPUTS.mkdir()
  linux.mount(b"/dev/vdb", DRILL_INPUTS, fstype: "ext4", options: ["ro", "noload", "nosuid", "nodev"])
  fs.set_owner(p"/dev/console", uid: account.uid, gid: account.gid)
  for stage in stages {
    let argv = ["xsh", f"{DRILL_INPUTS}/successor.xsh", "--", stage, account.home.display(), f"{DRILL_INPUTS}/request.json"]
    let status = linux.run_in_namespaces(process.command_argv(p"/usr/bin/xsh", argv, cwd: account.home), uid: account.uid, gid: account.gid, drop_groups: true)?
    guard status.ok else { fail f"successor stage {stage} failed" }
    say(f"LAPUTA_SUCCESSOR_STAGE_OK {stage}")
  }

  let receipt = json.read(p"/run/laputa-running-generation.json")?
  let bundle = fp"{account.home}/successor/laputa/target/laputa/{json.get(receipt, ["profile"])?.require(Str)?}/current"
  for operation in operations {
    let argv = if operation == "activate" { [operation, bundle.display()] } else { [operation] }
    let result = run.capture --text /usr/bin/laputa-generation @argv
    say(f"{result.stdout}{result.stderr}".trim())
    guard result.status.ok else { fail f"laputa-generation {operation} failed" }
  }

  fs.sync()
  say("LAPUTA_SUCCESSOR_OK")
}

proc report_failure(outcome: Result[Unit, Error]) -> Result[Unit, Error] {
  if let Err(problem) = outcome {
    let _ = fs.sync()
    say(f"LAPUTA_DEVELOPER_FAILED {problem.message}")
  }
  outcome
}

# A boot that names no XSH revision, successor stage or SSH drill only has to come up.
proc supervise() -> Result[Bool, Error] {
  wait_for_lease()
  say("LAPUTA_DEVELOPER_STEP lease ok")
  say("LAPUTA_DEVELOPER_READY")
  let name = cmdline_value("LAPUTA_DEVELOPER_USER", "")?
  let stages = cmdline_value("LAPUTA_SUCCESSOR", "")?
  if stages != "" {
    let operations = [operation for operation in cmdline_value("LAPUTA_SUCCESSOR_THEN", "")?.split(",") if operation != ""]
    run_successor(name, stages.split(","), operations)
    return Ok(true)
  }

  let ssh_inputs = cmdline_value("LAPUTA_DEVELOPER_SSH", "")?
  if ssh_inputs != "" {
    run_ssh_drill(ssh_inputs)
    return Ok(true)
  }

  return Ok(false) when cmdline_value("LAPUTA_DEVELOPER_XSH_REV", "")? == ""

  mount_work(name)
  mount_oracles(cmdline_value("LAPUTA_DEVELOPER_ORACLES", "")?)
  if name == "" { run_drill()? } else { run_as(name) }
  Ok(true)
}

# The boot waits for its hooks, and the network comes up after them.
proc start_from_hook(script: Path) {
  return when IMAGE_COPY.exists()? or cmdline_value("LAPUTA_DEVELOPER_USER", "")? == ""
  let _ = process.spawn(process.command_argv(p"/usr/bin/xsh", ["xsh", script, "supervise"], detach: true, new_session: true))?
}

proc main(...argv: List[Str]) [fs, process, env, time, error] {
  if argv == ["drill"] {
    report_failure(run_drill())
    return
  }

  let script = process.script_path()?
  if argv.is_empty() and script.name.ends_with(".boot") {
    start_from_hook(script)
    return
  }

  match supervise() {
    Ok(false) => {}
    Ok(true) => process.kill(1, signal: "TERM")
    Err(problem) => {
      let _ = report_failure(Err(problem))
      process.kill(1, signal: "TERM")
    }
  }
}
