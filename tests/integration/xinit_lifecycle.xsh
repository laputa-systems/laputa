##! xinit service lifecycle drill: boot an initramfs guest under KVM and prove the
##! scanner's start, backoff, restart, readiness and shutdown behavior.
use drill_console
use system.build_store

const READY = "R1_PROOF_READY"
const PRE_SHUTDOWN = "R1_REBOOT_OWNED_STOPPED_BEFORE_FS_SHUTDOWN"
const GUEST_FAILURE = "R1_FAIL"
const SCANNER_ENTRY = "::respawn:/usr/bin/xinit scan boot"

type Graph = {base: Int, app: Int, slow: Int, scanners: Int}

type Backoff = {observed_ms: Int, restarts: Int, starts_base: Int, starts_app: Int, starts_slow: Int}

type Restart = {
  old: Int,
  new: Int,
  duplicates: Int,
  workers_base: Int,
  workers_app: Int,
  workers_slow: Int,
  scanners: Int,
  starts_base: Int,
  starts_app: Int,
  starts_slow: Int,
  helpers_before: Int,
  helpers: Int,
}

type Kill = {
  old: Int,
  new: Int,
  duplicates: Int,
  survivors: Int,
  helpers_before: Int,
  helpers: Int,
  stale_helpers: Int,
  workers_base: Int,
  workers_app: Int,
  workers_slow: Int,
}

type Malformed = {status: Int, field: Str, source: Str}

type Readiness = {ready: Bool, state: Str}

type Containment = {scanner_kept: Bool, healthy_kept: Bool, healthy_workers: Int, broken_workers: Int}

type PreShutdown = {survivors: Int, root_rw: Bool}

type Guest = {seed: Path, kernel: Path, qemu: Path, timeout: Int}

pure tail_chars(text: Str, count: Int) -> Str {
  let size = text.count_chars()
  if size > count { text[size - count..] } else { text }
}

proc require(condition: Bool, message: Str, console: Path) {
  return when condition
  var detail = ""
  if console.exists() {
    let lines = drill_console.drill_console_text(console)?.lines()
    let first = if lines.len() > 40 { lines.len() - 40 } else { 0 }
    detail = "\n" + lines[first..].join("\n")
  }

  fail message + detail
}

proc copy(source: Path, stage: Path, destination: Str, mode: Int) [fs, error] {
  fs.install(source, fp"{stage}{destination}", mode, parents: true, overwrite: true)
}

proc stage_root(root: Path, seed: Path, stage: Path) {
  for directory in [
    "bin",
    "core",
    "dev",
    "etc/r1",
    "etc/rc.d",
    "proc",
    "run",
    "sys",
    "tmp",
    "usr/bin",
    "usr/lib/init",
    "usr/lib/xinit/services",
    "var/log",
  ] {
    fp"{stage}/{directory}".mkdir()
  }

  let copied = fs.copy_tree(fp"{seed}/core", fp"{stage}/core", overwrite: true)?
  fail f"no core modules under {seed}/core" when copied.files == 0
  let baselayout = fp"{root}/packages/baselayout/files/rootfs"
  for name in ["passwd", "group"] {
    copy(fp"{baselayout}/etc/{name}", stage, f"/etc/{name}", 0o644)
  }

  copy(fp"{seed}/xsh", stage, "/bin/xsh", 0o755)
  copy(fp"{root}/xinit/xinit.xsh", stage, "/usr/bin/xinit", 0o755)
  fp"{stage}/init".symlink(to: p"usr/bin/xinit")

  copy(fp"{baselayout}/usr/lib/init/rc.boot", stage, "/usr/lib/init/rc.boot", 0o755)
  copy(fp"{baselayout}/usr/lib/init/fstab.xsh", stage, "/usr/lib/init/fstab.xsh", 0o644)
  copy(fp"{baselayout}/usr/lib/init/rc.shutdown", stage, "/usr/lib/init/rc.shutdown", 0o755)

  let shipped = [line.trim() for line in fp"{baselayout}/etc/inittab".read_lines()? if line.trim() == SCANNER_ENTRY]
  fail "baselayout inittab must name exactly one boot scanner" unless shipped.len() == 1

  let fixtures = fp"{root}/xinit/tests/fixtures"
  for name in ["base", "app", "slow", "hooks"] {
    copy(fp"{fixtures}/lifecycle_{name}.xsh", stage, f"/usr/lib/xinit/services/r1-{name}.xsh", 0o644)
  }

  copy(fp"{fixtures}/lifecycle_unloadable.xsh.txt", stage, "/usr/lib/xinit/services/r1-unloadable.xsh", 0o644)
  copy(fp"{fixtures}/lifecycle_broken.xsh", stage, "/etc/r1/broken.xsh", 0o644)
  copy(fp"{fixtures}/lifecycle_worker.xsh", stage, "/etc/r1/worker.xsh", 0o755)
  copy(fp"{fixtures}/lifecycle_proof.xsh", stage, "/etc/r1/proof.xsh", 0o755)
  copy(fp"{fixtures}/lifecycle_pre_shutdown.xsh", stage, "/etc/rc.d/50-r1.pre.shutdown", 0o755)

  fp"{stage}/etc/inittab".write(
    [
      "::sysinit:/usr/lib/init/rc.boot",
      shipped[0],
      "::once:/etc/r1/proof.xsh",
      "::restart:/usr/bin/xinit /etc/inittab",
      "::shutdown:/usr/lib/init/rc.shutdown",
      "",
    ].join("\n"),
  )
  fp"{stage}/mnt/after".mkdir()
  fp"{stage}/etc/fstab".write("LABEL=r1-gone /mnt ext4 defaults 0 2\ntmpfs /mnt/after tmpfs size=1m,nofail,user 0 0\n")
  let shown = fp"{stage}/etc/rc.d/00-fstab.boot"
  shown.write("#!/bin/xsh\nprint --flush f\"R1_FSTAB {linux.is_mountpoint(p\"/mnt/after\")?}\"\n", mode: 0o755)
}

proc pack(stage: Path, work: Path, initrd: Path) {
  let names = fs.walk(stage, gitignore: false, hidden: true)?
    |> map .path.relative_to(stage).display()
    |> sort
  let listing = fp"{work}/entries"
  listing.write_lines(["."].extend(names))
  let cpio = fp"{work}/initrd.cpio"
  let errors = fp"{work}/cpio.log"
  let status = process.run(
    process.command_argv(
      "cpio",
      ["cpio", "-o", "-H", "newc"],
      cwd: stage,
      stdin: listing,
      stdout: cpio,
      stderr: errors,
    ),
  )?
  fail errors.read_text()? unless status.ok
  archive.compress(cpio, initrd, .Gzip, level: 1)
  cpio.remove()
}

# Python-style splitlines numbering, so marker order matches the console.
proc marker_line(console: Path, prefix: Str) -> Result[Int, Error] {
  var number = 0
  for line in drill_console.drill_console_text(console)?.lines() {
    return number when line.starts_with(prefix)
    number += 1
  }

  fail f"no console line starts with {prefix}"
}

proc markers(console: Path, prefix: Str) -> Result[List[Str], Error] {
  let head = prefix + " "
  [line[head.count_chars()..] for line in drill_console.drill_console_text(console)?.lines() if line.starts_with(head)]
}

proc await_proof(guest: Guest, child: ProcessHandle, console: Path) {
  let deadline = time.monotonic()? + guest.timeout * 1000000000
  while time.monotonic()? < deadline {
    let text = drill_console.drill_console_text(console)?
    fail "guest kernel panicked\n" + tail_chars(text, 4000) when "Kernel panic" in text or "not syncing" in text
    fail "guest proof failed\n" + tail_chars(text, 4000) when GUEST_FAILURE in text
    return when READY in text
    fail "guest exited before its proof marker\n" + tail_chars(text, 4000) when process.wait_timeout([child], 0ms)? != null
    time.sleep(250ms)
  }

  fail "guest did not reach its proof marker"
}

proc check_guest(guest: Guest, child: ProcessHandle, console: Path) {
  await_proof(guest, child, console)
  let finished = process.wait_timeout([child], 90s)?
  if finished == null {
    child.cancel(signal: "KILL", kill_after: 0ms)
    fail "guest did not reboot within the shutdown budget"
  }

  let text = drill_console.drill_console_text(console)?
  require(finished.status.ok, f"QEMU exited with {finished.status.shell_code()?} after the guest reboot", console)
  require(! (GUEST_FAILURE in text), "guest proof reported a failure", console)
  require(! ("Kernel panic" in text) and ! ("not syncing" in text), "guest kernel panicked", console)

  require("NOT MOUNTED: /mnt (LABEL=r1-gone): there is no such device" in text, "the boot did not name the fstab line that failed", console)
  require(markers(console, "R1_FSTAB")? == ["true"], "a failed fstab line held up the next one", console)

  let graph_lines = markers(console, "R1_GRAPH")?
  require(graph_lines.len() == 1, "missing or repeated graph marker", console)
  let graph = json.decode(graph_lines[0])?.require(Graph)?
  require(
    graph.base == 1 and graph.app == 1 and graph.slow == 1,
    f"initial starts were not single: {graph_lines[0]}",
    console,
  )
  require(graph.scanners == 1, f"scanner count was not one: {graph_lines[0]}", console)

  let backoff_lines = markers(console, "R1_BACKOFF")?
  require(backoff_lines.len() == 1, "missing backoff marker", console)
  let backoff_value = json.decode(backoff_lines[0])?.require(Backoff)?
  require(backoff_value.observed_ms >= 400, f"respawn was not delayed: {backoff_lines[0]}", console)
  require(backoff_value.restarts >= 1, f"restart count did not advance: {backoff_lines[0]}", console)
  require(
    backoff_value.starts_base == 1 and backoff_value.starts_app == 2 and backoff_value.starts_slow == 1,
    f"crash cascaded to a dependent: {backoff_lines[0]}",
    console,
  )

  let restart_lines = markers(console, "R1_SCANNER_RESTART")?
  require(restart_lines.len() == 1, "missing scanner restart marker", console)
  let restart = json.decode(restart_lines[0])?.require(Restart)?
  require(restart.old != restart.new, f"scanner pid did not change: {restart_lines[0]}", console)
  require(restart.duplicates == 0, f"duplicate instances appeared: {restart_lines[0]}", console)
  require(
    restart.workers_base == 1 and restart.workers_app == 1 and restart.workers_slow == 1,
    f"worker process count was not one per unit: {restart_lines[0]}",
    console,
  )
  require(restart.scanners == 1, f"scanner process count was not one: {restart_lines[0]}", console)
  require(
    restart.starts_base == 2 and restart.starts_app == 3 and restart.starts_slow == 2,
    f"scanner restart duplicated starts: {restart_lines[0]}",
    console,
  )
  require(
    restart.helpers_before == 1 and restart.helpers == 1,
    f"scanner restart left an unrecorded session member: {restart_lines[0]}",
    console,
  )

  let killed_lines = markers(console, "R1_SCANNER_KILL")?
  require(killed_lines.len() == 1, "missing SIGKILL scanner restart", console)
  let killed = json.decode(killed_lines[0])?.require(Kill)?
  require(killed.old != killed.new, "missing SIGKILL scanner restart", console)
  require(killed.duplicates == 0 and killed.survivors == 0, f"SIGKILL left old workers: {killed_lines[0]}", console)
  require(
    killed.helpers_before == 1 and killed.helpers == 1 and killed.stale_helpers == 0,
    f"SIGKILL left an unrecorded session member: {killed_lines[0]}",
    console,
  )
  require(
    killed.workers_base == 1 and killed.workers_app == 1 and killed.workers_slow == 1,
    f"SIGKILL worker counts: {killed_lines[0]}",
    console,
  )

  let malformed_lines = markers(console, "R1_MALFORMED")?
  require(malformed_lines.len() == 1, "malformed configuration did not fail", console)
  let malformed = json.decode(malformed_lines[0])?.require(Malformed)?
  require(malformed.status != 0, "malformed configuration did not fail", console)
  require(
    malformed.field == "typo" and malformed.source == "/etc/r1/broken.xsh",
    f"malformed status was not explicit: {malformed_lines[0]}",
    console,
  )

  let readiness_lines = markers(console, "R1_READINESS")?
  require(readiness_lines.len() == 1, "readiness timeout was not explicit", console)
  let readiness = json.decode(readiness_lines[0])?.require(Readiness)?
  require(! readiness.ready and readiness.state == "running", "readiness timeout was not explicit", console)

  let contained_lines = markers(console, "R1_CONTAINMENT")?
  require(contained_lines.len() == 1, "missing containment marker", console)
  let contained = json.decode(contained_lines[0])?.require(Containment)?
  require(
    contained == Containment(scanner_kept: true, healthy_kept: true, healthy_workers: 1, broken_workers: 0),
    f"a broken unit disturbed the scanner or a healthy unit: {contained_lines[0]}",
    console,
  )
  require(PRE_SHUTDOWN in text, "reboot did not report owned services stopped before filesystem shutdown", console)
  let pre_lines = markers(console, "R1_REBOOT_PRE")?
  require(pre_lines.len() == 1, "shutdown hook saw a wrong state", console)
  let pre = json.decode(pre_lines[0])?.require(PreShutdown)?
  require(pre.survivors == 0 and pre.root_rw, f"shutdown hook saw a wrong state: {pre_lines[0]}", console)
  require(
    marker_line(console, READY)? < marker_line(console, PRE_SHUTDOWN)?,
    "reboot began before the proof finished",
    console,
  )
  print f"PASS graph={graph_lines[0]} backoff={backoff_lines[0]} scanner={restart_lines[0]} malformed={malformed_lines[0]} readiness={readiness_lines[0]} containment={contained_lines[0]} shutdown={pre_lines[0]}"
}

proc run_guest(root: Path, guest: Guest) {
  let work = fp"{root}/.work/tmp/xinit-lifecycle-{process.current_pid()?}-{time.now() / 1000000000}"
  fail f"{work} already exists" when work.exists()
  let stage = fp"{work}/root"
  stage.mkdir()
  let initrd = fp"{work}/initrd.gz"
  let console = fp"{work}/console.log"
  stage_root(root, guest.seed, stage)
  let scanners = regex.find_bytes("xinit scan boot", fp"{stage}/etc/inittab".read_bytes()?)?
  fail "inittab must name exactly one boot scanner" unless scanners.len() == 1
  pack(stage, work, initrd)

  let child = spawn process.command_argv(
    guest.qemu,
    [
      guest.qemu,
      "-enable-kvm",
      "-cpu",
      "host",
      "-m",
      "512",
      "-smp",
      "2",
      "-display",
      "none",
      "-monitor",
      "none",
      "-no-reboot",
      "-serial",
      f"file:{console}",
      "-kernel",
      guest.kernel,
      "-initrd",
      initrd,
      "-append",
      "console=ttyS0 rdinit=/init panic=-1 loglevel=4 devtmpfs.mount=1",
    ],
    stdout: p"/dev/null",
    stderr: fp"{work}/qemu.log",
  )?
  let verdict = try {
    check_guest(guest, child, console)?
  }
  child.cancel(signal: "KILL", kill_after: 0ms)
  match verdict {
    Ok(_) => work.remove()
    Err(problem) => {
      eprint f"guest evidence kept at {work}"
      return Err(problem)
    }
  }
}

proc check_and_run(root: Path, kernel: Str, xsh_root: Str, qemu: Str, timeout: Int) {
  let kernel_path = if kernel == "" { fp"{root}/target/laputa/qemu-maintained/current/vmlinuz" } else { fp"{kernel}" }
  let seed = if xsh_root == "" { fp"{root}/.out/seed/x86_64" } else { fp"{xsh_root}" }
  fail f"kernel is missing at {kernel_path}; build qemu-maintained or pass --kernel" unless kernel_path.exists()
  let lease = build_store.lease_path(kernel_path)?
  defer {
    if let held = lease {
      let _ = build_store.release_build(held)
    }
  }
  fail f"xsh root at {seed} needs xsh and core/" unless fp"{seed}/xsh".exists() and fp"{seed}/core".is_dir()
  fail "KVM is required for the lifecycle guest" unless p"/dev/kvm".exists()
  let resolved = process.which(qemu)
  fail f"{qemu} is not installed" when resolved is Err(_)
  fail "cpio is required to stage the initramfs" when process.which("cpio") is Err(_)
  fp"{root}/.work/tmp".mkdir()
  run_guest(root, {seed: seed.resolve()?, kernel: kernel_path.resolve()?, qemu: resolved?, timeout})
}

proc main(...argv: List[Str]) [fs, process, time, error] {
  let parsed = cli.parse(
    argv,
    {
      kernel: {form: "--kernel PATH", default: ""},
      xsh_root: {form: "--xsh-root PATH", default: ""},
      qemu: {form: "--qemu PROGRAM", default: "qemu-system-x86_64"},
      timeout: {form: "--timeout SECONDS", kind: "Int", default: 180},
    },
    command: "xinit_lifecycle.xsh",
  )?
  let {kernel, xsh_root, qemu, timeout, ..} = parsed
  let root = process.script_path()?.resolve()?.parent().parent().parent()
  match try { check_and_run(root, kernel, xsh_root, qemu, timeout)? } {
    Ok(_) => {}
    Err(problem) => {
      eprint f"xinit_lifecycle: {problem.message}"
      exit 1
    }
  }
}
