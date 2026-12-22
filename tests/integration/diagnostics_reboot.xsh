##! Kill two pending-generation boots, then prove the fallback boot persists
##! activation history, survives a full state disk, and publishes a redacted
##! bounded support bundle.
##! LAPUTA_XSH and LAPUTA_QEMU_OUTPUTS override the host tools and image.
use drill_console
use system.build_store

const BOOT = "LAPUTA_DIAGNOSTICS_BOOT"
const PERSISTED = "LAPUTA_DIAGNOSTICS_PERSISTED"
const HISTORY = "LAPUTA_DIAGNOSTICS_HISTORY"
const DEGRADED = "LAPUTA_DIAGNOSTICS_DEGRADED"
const BOUND = "LAPUTA_DIAGNOSTICS_BOUND"
const BUNDLE = "LAPUTA_DIAGNOSTICS_BUNDLE"
const BUNDLE_FAILED = "LAPUTA_DIAGNOSTICS_BUNDLE_FAILED"
const SECRET_ABSENT = "LAPUTA_DIAGNOSTICS_SECRET_ABSENT"
const SECRET_PRESENT = "LAPUTA_DIAGNOSTICS_SECRET_PRESENT"
const DONE = "LAPUTA_DIAGNOSTICS_SELFTEST_DONE"
const DRILL_FAILED = "LAPUTA_DIAGNOSTICS_FAILED"
const SENTINEL = "test-only-diagnostics-reboot-sentinel-2d7a"

const MAX_BUNDLE_BYTES = 262144
const MAX_STORE_BYTES = 393216

const DRILL = r"""##! Diagnostics reboot drill fixture.
use system.activation
use system.build
use system.qemu
use system.types as types
use vmlib.vm
use profiles.qemu-maintained as maintained

proc receipt(id: Str) -> activation.GenerationReceipt {
  {id, kernel: "boot/vmlinuz", root_digest: bytes.from_text(id).sha256().hex()}
}

proc main(operation: Str, state_text: Str, outputs_text: Str, image_text: Str) [fs, process, env, time, error] {
  let state = Path(state_text)
  let images = Path(image_text)
  let outputs = build.outputs(Path(outputs_text))
  if operation == "setup" {
    let kernel = fp"{images}/current/vmlinuz"
    let disk = fp"{images}/current/disk.img"
    guard kernel.exists()? and disk.exists()? else { fail "maintained image is missing" }
    let admitted_a = activation.activation_publish_image(state, receipt("a"), kernel, disk, activation.ACTIVATION_STATE_FORMAT)?
    let admitted_b = activation.activation_publish_image(state, receipt("b"), kernel, disk, activation.ACTIVATION_STATE_FORMAT)?
    activation.activation_install(state, receipt("a"), {revision: 1, images: [admitted_a, admitted_b]})?
    activation.activation_stage(state, receipt("b"))?
    print "acknowledged"
  } else if operation == "argv" {
    let target = vm.host_target()?
    let config = vm.qemu_config(target)?
    let argv = qemu.boot_command_argv(config, maintained.profile, outputs, types.Test, state)?
    print json.encode({argv})?
  } else if operation == "status" {
    let record = activation.activation_status(state)?
    let pending = if record.pending == null { null } else { record.pending.id }
    print json.encode({current: record.current.id, pending: pending, attempts: record.boot_attempts, serial: record.boot_serial, last: record.last_operation})?
  } else {
    fail "unknown drill operation"
  }
}
"""

const SELFTEST = r"""#!/bin/xsh
proc note(text: Str) [fs, error] {
  p"/dev/console".write(text + "\n")
}

proc run_diag(phase: Str) [process, error] {
  match process.run(process.command_argv(
    p"/usr/bin/xsh",
    ["xsh", "/usr/lib/laputa/diagnostics.xsh", "--phase", phase, "--canary", "/etc/laputa/diagnostics-canary"],
    env: {XSH_MODULE_PATH: "/usr/lib/xsh/core"},
    stdout: p"/dev/console",
    stderr: p"/dev/console",
  )) {
    Ok(status) => {
      guard status.ok else { fail f"diagnostics {phase} failed" }
    }
    Err(_) => {
      fail f"diagnostics {phase} did not start"
    }
  }
}

proc main() [fs, process, time, error] {
  p"/dev/console".write("LAPUTA_DIAGNOSTICS_SELFTEST_START\n")
  wait until p"/run/laputa-health.json".exists()? within 90s every 200ms
  p"/dev/console".write("LAPUTA_DIAGNOSTICS_SELFTEST_HEALTH\n")
  wait until p"/run/xinit/diagnostics.json".exists()? within 90s every 200ms
  run_diag("boot")?
  p"/dev/console".write("LAPUTA_DIAGNOSTICS_SELFTEST_BOOT_DONE\n")
  let cmdline = p"/proc/cmdline".read_text()?
  if "LAPUTA_FAILED_GENERATION=" in cmdline {
    let filled = process.run(process.command_argv(p"/usr/bin/xsh", ["xsh", "/etc/laputa/diagnostics-fill.xsh", "fill"]))?
    guard filled.ok else { fail "disk fill failed" }
    run_diag("full")?
    let cleaned = process.run(process.command_argv(p"/usr/bin/xsh", ["xsh", "/etc/laputa/diagnostics-fill.xsh", "clean"]))?
    guard cleaned.ok else { fail "disk clean failed" }
    run_diag("recovered")?
  }
  p"/dev/console".write("LAPUTA_DIAGNOSTICS_SELFTEST_DONE\n")
}
"""

const HOOK = r"""#!/bin/xsh
proc main() [process, error] -> Result[Unit, Error] {
  let _ = process.spawn(process.command_argv(
    p"/usr/bin/xsh",
    ["xsh", "/etc/laputa/diagnostics-selftest.xsh"],
    stdin: p"/dev/null",
    stdout: p"/dev/console",
    stderr: p"/dev/console",
    detach: true,
  ))?
  Ok()
}
"""

const FILL = r"""#!/bin/xsh
proc fill() [fs, error] {
  let directory = p"/var/log/fill"
  directory.remove()
  directory.mkdir()
  let block = bytes.zero(1048576)?
  var index = 0
  while index < 4096 {
    match fp"{directory}/chunk-{index}".write(block) {
      Ok(_) => { index += 1 }
      Err(problem) => {
        guard problem.errno == 28 else { fail problem.message }
        break
      }
    }
  }
  let _ = fs.fsync(directory)
  p"/dev/console".write(f"LAPUTA_DIAGNOSTICS_FILL_OK files={index}\n")
}

proc clean() [fs, error] {
  p"/var/log/fill".remove()
  p"/dev/console".write("LAPUTA_DIAGNOSTICS_FILL_CLEAN\n")
}

proc main(operation: Str) [fs, error] {
  if operation == "fill" {
    fill()?
  } else if operation == "clean" {
    clean()?
  } else {
    fail "unknown operation"
  }
}
"""

type Host = {
  root: Path,
  work: Path,
  outputs: Path,
  state_dir: Path,
  image_root: Path,
  binary: Path,
  overlay: Map[Str],
}

type BootArgv = {argv: List[Str]}

type BootMarkers = {boot: Map[Str], persisted: Map[Str]}

type Activation = {current: Str, pending: Str?, attempts: Int, serial: Int, last: Str?}

proc host_context() [fs, process, env, error] -> Result[Host, Error] {
  let root = process.script_path()?.resolve()?.parent().parent().parent()
  let scratch = fp"{root}/.work/tmp"
  scratch.mkdir()
  let work = fp"{scratch}/diagnostics-reboot"
  var xsh_root = if let Ok(value) = e"XSH_ROOT" {
    fp"{value}"
  } else {
    fp"{root.parent()}/xsh"
  }
  if ! fp"{xsh_root}/core".exists() {
    xsh_root = fp"{root.parent().parent().parent().parent()}/xsh"
  }

  let binary = env.path("LAPUTA_XSH", fallback: fp"{root}/.out/host/x86_64/xsh")?
  let image_root = env.path("LAPUTA_QEMU_OUTPUTS", fallback: fp"{root}/target/laputa/qemu-maintained")?
  {
    root,
    work,
    outputs: fp"{work}/outputs",
    state_dir: fp"{work}/state",
    image_root,
    binary,
    overlay: {XSH_MODULE_PATH: f"{root}:{xsh_root}/core", TMPDIR: scratch.display()},
  }
}

proc run_xsh(host: Host, args: List[Str]) [process, env, error] -> Result[Str, Error] {
  let argv = [host.binary.display()].extend(args)
  let overlay = host.overlay
  let result = cd (host.root) {
    env (overlay) {
      run.capture --text --timeout=600s @argv
    }?
  }?
  fail result.stderr unless result.status.ok
  result.stdout
}

proc drill_fixture(host: Host, operation: Str) [process, env, error] -> Result[Str, Error] {
  run_xsh(
    host,
    [
      f"{host.work}/drill.xsh",
      "--",
      operation,
      host.state_dir.display(),
      host.outputs.display(),
      host.image_root.display(),
    ],
  )?
}

proc preflight(host: Host) [fs, error] {
  fail f"host xsh is missing: {host.binary} (set LAPUTA_XSH)" unless host.binary.exists()
  for name in ["current/vmlinuz", "current/disk.img"] {
    guard fp"{host.image_root}/{name}".exists() else {
      fail f"maintained image is missing {name} under {host.image_root} (build qemu-maintained or set LAPUTA_QEMU_OUTPUTS)"
    }
  }
}

proc stage_state(host: Host, staging: Path) [fs, process, env, error] {
  let root = host.root
  for name in ["etc", "home", "var"] {
    fp"{staging}/{name}".mkdir()
  }

  for entry in fs.children(fp"{root}/packages/baselayout/files/rootfs/etc")? |> sort-by .name {
    continue when entry.name == "inittab"
    run cp -a $entry.path fp"{staging}/etc/{entry.name}"
  }

  run cp fp"{root}/profiles/qemu-maintained/etc/inittab" fp"{staging}/etc/inittab"
  run cp fp"{root}/packages/crabtables/nftables.conf" fp"{staging}/etc/nftables.conf"
  fp"{staging}/etc/network".mkdir()
  run cp fp"{root}/packages/laputa-net/interfaces" fp"{staging}/etc/network/interfaces"
  fp"{staging}/var/lib/dhcpc".mkdir()
  fp"{staging}/var/lib/dhcpc".chmod(0o700)
  fp"{staging}/var/lib/laputa".mkdir()
  fp"{staging}/var/log".mkdir()
  fp"{staging}/format".write("laputa-maintained-state-1\n")
  let apply_fixture = fp"{root}/tests/integration/fixtures/maintained-state-apply.xsh"
  let _ = run_xsh(host, [apply_fixture.display(), "--", staging.display()])?

  let laputa_etc = fp"{staging}/etc/laputa"
  laputa_etc.mkdir()
  fp"{laputa_etc}/diagnostics-selftest.xsh".write(SELFTEST)
  fp"{laputa_etc}/diagnostics-fill.xsh".write(FILL)
  let hooks = fp"{staging}/etc/network/if-up.d"
  hooks.mkdir()
  fp"{hooks}/diagnostics-selftest".write(HOOK, mode: 0o755)
  fp"{laputa_etc}/diagnostics-canary".write(SENTINEL + "\n", mode: 0o600)
  fp"{staging}/var/log/logger".mkdir()
  fp"{staging}/var/log/logger/current".write(f"event=seeded token={SENTINEL} lease=bound\n")
}

proc setup(host: Host) [fs, process, env, error] {
  if host.work.exists() {
    host.work.remove()
  }

  host.outputs.mkdir()
  fp"{host.outputs}/current".symlink(to: fp"{host.image_root}/current")
  host.state_dir.mkdir()
  fp"{host.work}/drill.xsh".write(DRILL)
  let _ = drill_fixture(host, "setup")?
  let staging = fp"{host.work}/state-staging"
  stage_state(host, staging)
  let state_image = fp"{host.outputs}/state.ext4"
  run unshare -Ur /sbin/mkfs.ext4 -q -F -d $staging $state_image "256M"
  state_image.chmod(0o600)
  staging.remove()
}

proc launch(host: Host, console: Path, errlog: Path) [fs, process, env, error] -> Result[ProcessHandle, Error] {
  var argv = json.decode(drill_fixture(host, "argv")?)?.require(BootArgv)?.argv
  var serial = -1
  var append = -1
  var qmp = -1
  for index in range(argv.len()) {
    if argv[index] == "-serial" { serial = index }
    if argv[index] == "-append" { append = index }
    if argv[index] == "-qmp" { qmp = index }
  }

  fail "QEMU argv has no -serial or -append" when serial < 0 or append < 0
  argv[serial + 1] = f"file:{console}"
  argv[append + 1] = [token for token in argv[append + 1].split(" ") if token != "LAPUTA_MAINTAINED_PROOF_FLAG=1"].join(
    " ",
  )
  if qmp >= 0 {
    let parts = argv[qmp + 1].split("unix:", maxsplit: 1)
    if parts.len() == 2 {
      fp"{parts[1].split(",", maxsplit: 1)[0]}".remove()
    }
  }

  console.remove()
  let child = spawn process.command_argv(argv[0], argv, cwd: host.root, stdout: p"/dev/null", stderr: errlog)?
  child
}

proc wait_for(console: Path, needle: Str, seconds: Int) [fs, time, error] {
  let deadline = time.monotonic()? + seconds * 1000000000
  while time.monotonic()? < deadline {
    if console.exists() {
      let output = console.read_bytes()?
      fail f"guest kernel panicked; inspect {console}" when b"Kernel panic" in output
      return when bytes.from_text(needle) in output
    }

    time.sleep(2s)
  }

  fail f"timed out waiting for {needle}; inspect {console}"
}

proc fail_if_bad(console: Path) [fs, error] {
  let output = console.read_bytes()?
  for marker in ["Kernel panic", "not syncing", DRILL_FAILED, SECRET_PRESENT] {
    fail f"guest proof failed with {marker}; inspect {console}" when bytes.from_text(marker) in output
  }
}

pure markers(text: Str, prefix: Str) -> List[Map[Str]] {
  var joined = []
  for line in text.lines() {
    if line.starts_with(" ") and ! joined.is_empty() {
      joined[joined.len() - 1] += line
    } else {
      joined += [line]
    }
  }

  let head = prefix + " "
  let found: List[Map[Str]] = collect {
    for line in joined {
      continue unless line.starts_with(head)
      var fields: Map[Str] = {}
      for token in line[head.count_chars()..].words() {
        if "=" in token {
          let parts = token.split("=", maxsplit: 1)
          fields[parts[0]] = parts[1]
        }
      }

      yield fields
    }
  }
  found
}

pure field(marker: Map[Str], name: Str) -> Str {
  marker.get(name) ?? ""
}

pure number(marker: Map[Str], name: Str) -> Result[Int, Error] {
  marker.get(name)?.parse_int()?
}

pure last_marker(text: Str, prefix: Str) -> Result[Map[Str], Error] {
  let found = markers(text, prefix)
  fail f"the guest printed no {prefix} marker" when found.is_empty()
  found[-1]
}

proc wait_boot(console: Path) [fs, time, error] -> Result[BootMarkers, Error] {
  wait_for(console, "LAPUTA_DIAGNOSTICS_SELFTEST_BOOT_DONE", 480)
  fail_if_bad(console)
  let text = drill_console.drill_console_text(console)?
  let boots = markers(text, BOOT)
  let persisted = markers(text, PERSISTED)
  fail "packaged service and selftest did not both finish" unless text.split("LAPUTA_DIAGNOSTICS_DONE phase=boot").len() - 1 >= 2
  fail f"no boot-phase boot marker; inspect {console}" unless ! boots.is_empty() and field(boots[-1], "phase") == "boot"
  fail f"no boot-phase persisted marker; inspect {console}" unless ! persisted.is_empty() and field(
    persisted[-1],
    "phase",
  ) == "boot"
  {boot: boots[-1], persisted: persisted[-1]}
}

# A guest that already exited and was reaped has no pid left to signal.
proc stop_kill(child: ProcessHandle) [process, time, error] {
  return when process.kill(child.pid, signal: "KILL") is Err(_)
  fail "QEMU did not exit after SIGKILL" when process.wait_timeout([child], 60s)? == null
}

proc stop_term(child: ProcessHandle) [process, time, error] {
  return when process.kill(child.pid, signal: "TERM") is Err(_)
  if process.wait_timeout([child], 120s)? == null {
    child.cancel(signal: "KILL", kill_after: 0ms)
    fail "QEMU did not exit in time"
  }
}

proc judge_forced_boot(console: Path, attempt: Int) [fs, time, error] {
  let {boot, persisted} = wait_boot(console)?
  fail f"wrong generation: {json.encode(boot)?}" unless field(boot, "generation") == "b"
  fail f"wrong boot serial: {json.encode(boot)?}" unless field(boot, "serial") == f"{attempt}"
  if attempt == 2 {
    fail f"the second boot found no earlier store: {json.encode(persisted)?}" unless number(persisted, "existing")? > 0
  }

  print f"PASS forced reboot {attempt}: diagnostics persisted before QEMU was killed"
}

proc force_reboot(host: Host, attempt: Int) [fs, process, env, time, error] {
  let console = fp"{host.work}/console-{attempt}.log"
  let child = launch(host, console, fp"{host.work}/console-{attempt}.qemu.log")?
  let verdict = try {
    judge_forced_boot(console, attempt)?
  }
  stop_kill(child)
  verdict?
}

proc validate_fallback(console: Path) [fs, error] {
  let text = drill_console.drill_console_text(console)?
  fail_if_bad(console)
  fail "fallback diagnostics selftest did not finish" unless DONE in text
  fail "packaged service and selftest did not both finish" unless text.split("LAPUTA_DIAGNOSTICS_DONE phase=boot").len() - 1 >= 2
  let final = last_marker(text, BOOT)?
  let shown = json.encode(final)?
  fail f"fallback did not select generation a: {shown}" unless field(final, "generation") == "a"
  fail f"wrong fallback serial: {shown}" unless field(final, "serial") == "2"
  fail f"the failed generation is not named: {shown}" unless field(final, "failed") == "b"
  fail f"missing clocks: {shown}" unless number(final, "boottime_ns")? > 0 and number(final, "wall_ns")? > 0
  for service in ["logger=running", "dhcp-eth0=running", "oxish=running"] {
    fail f"{service} missing: {shown}" unless service in field(final, "services")
  }

  fail f"wrong marker count: {shown}" unless field(final, "markers") == "3"

  let persisted = last_marker(text, PERSISTED)?
  fail f"no earlier store found: {json.encode(persisted)?}" unless number(persisted, "existing")? > 0
  let history = last_marker(text, HISTORY)?
  let history_shown = json.encode(history)?
  fail f"wrong history marker count: {history_shown}" unless field(history, "markers") == "3"
  fail f"history does not name the failed generation: {history_shown}" unless field(history, "failed") == "b"
  for entry in ["b/1/", "b/2/", "a/2/b"] {
    fail f"history entry {entry} missing: {history_shown}" unless entry in field(history, "entries")
  }

  fail "the full-disk collection did not degrade" when markers(text, DEGRADED).is_empty()
  fail "disk fill did not reach ENOSPC" unless "LAPUTA_DIAGNOSTICS_FILL_OK" in text
  fail "disk cleanup did not run" unless "LAPUTA_DIAGNOSTICS_FILL_CLEAN" in text
  let full_failed = [marker for marker in markers(text, BUNDLE_FAILED) if field(marker, "phase") == "full"]
  fail "the full disk did not fail the bundle build" when full_failed.is_empty()
  let last_failed = full_failed[-1]
  fail f"the failed bundle preserved nothing: {json.encode(last_failed)?}" unless number(last_failed, "preserved")? > 0
  let recovered = [marker for marker in markers(text, BUNDLE) if field(marker, "phase") == "recovered"]
  fail "the recovered collection published no bundle" when recovered.is_empty()
  let last_recovered = recovered[-1]
  fail f"empty recovered bundle: {json.encode(last_recovered)?}" unless number(last_recovered, "bytes")? > 0

  for item in markers(text, BOUND) {
    fail f"bound check failed: {json.encode(item)?}" unless field(item, "ok") in ["1", "true"]
    fail f"store exceeds its bound: {json.encode(item)?}" unless number(item, "bytes")? <= MAX_STORE_BYTES
  }

  for item in markers(text, BUNDLE) {
    fail f"bundle exceeds its bound: {json.encode(item)?}" unless number(item, "bytes")? <= MAX_BUNDLE_BYTES
  }

  for phase in ["boot", "recovered"] {
    let proven = markers(text, SECRET_ABSENT) |> any field(., "phase") == phase
    fail f"no secret-absence proof for {phase}" unless proven
  }

  fail "boot marker history did not accumulate" unless "LAPUTA_BOOT_MARKER_COUNT 3" in text
  print "PASS fallback: persistent diagnostics name failed generation b with service history"
  print "PASS retention: bounded store held under ENOSPC and recovered"
  print "PASS secrets: the seeded sentinel is absent from the store and bundle"
}

proc judge_fallback(console: Path) [fs, time, error] {
  wait_for(console, DONE, 600)
  validate_fallback(console)
}

proc drill() [fs, process, env, time, error] {
  let host = host_context()?
  preflight(host)
  let lease = build_store.lease_path(fp"{host.image_root}/current/disk.img")?
  defer {
    if let held = lease {
      let _ = build_store.release_build(held)
    }
  }
  setup(host)
  force_reboot(host, 1)
  force_reboot(host, 2)
  let console = fp"{host.work}/console-3.log"
  let child = launch(host, console, fp"{host.work}/console-3.qemu.log")?
  let verdict = try {
    judge_fallback(console)?
  }
  stop_term(child)
  verdict?
  let status_line = drill_fixture(host, "status")?.trim()
  let status = json.decode(status_line)?.require(Activation)?
  fail f"activation did not return to a: {status_line}" unless status.current == "a"
  fail f"a generation is still pending: {status_line}" unless status.pending == null
  fail f"wrong attempt count: {status_line}" unless status.attempts == 2
  fail f"wrong boot serial: {status_line}" unless status.serial == 2
  fail f"the last operation is not a fallback: {status_line}" unless status.last == "fell-back"
  print f"PASS activation: {status_line}"
  print "PASS diagnostics-reboot"
}

proc main(...argv: List[Str]) [fs, process, env, time, error] {
  if "--help" in argv or "-h" in argv {
    print "usage: diagnostics_reboot.xsh"
    print "  Kills two pending-generation boots, then proves the fallback boot"
    print "  persists activation history, survives a full state disk, and"
    print "  publishes a redacted bounded support bundle."
    print "  LAPUTA_XSH and LAPUTA_QEMU_OUTPUTS override the host tools and image."
    return
  }

  match try {
    drill()?
  } {
    Ok(_) => {}
    Err(problem) => {
      eprint f"diagnostics_reboot: {problem.message}"
      exit 1
    }
  }
}
