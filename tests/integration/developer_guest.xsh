##! Developer-guest drill: boot the built qemu-developer generation on KVM through Buildlib's vm.xsh, with a blank
##! work disk, and let the guest clone XSH, build it and run xsht from that build with only its installed tools.
##!   xsh tests/integration/developer_guest.xsh -- [--xsh-rev SHA] [--memory 12G] [--cpus 4] [--jobs 4]
##!     [--tests PATH,PATH|ALL] [--minutes 120] [--fresh] [--oracles]
##! With --installed DISK --second-bundle DIR it runs the drill on copies of an installed qemu-developer disk instead: the
##! unprivileged user builds XSH in its home directory, then a reboot, an upgrade to the generation in DIR and a rollback
##! must each find the same checkout and build. DISK is what installer-qemu-test leaves for INSTALLER_PROFILE=qemu-developer.
use seed.xsh_seed
use system.build
use system.build_store
use system.developer_oracles as developer_oracles
use system.installed_boot
use system.installed_generation_proof
use system.installer_disk
use system.profile
use system.qemu
use system.types
use vmlib.vm

const FAILURES = ["LAPUTA_DEVELOPER_FAILED", "Kernel panic", "Uncaught panic"]
const INSTALLED_FAILURES = ["LAPUTA_STATE_RESCUE", "LAPUTA_GENERATION_PROOF_FAILED", "LAPUTA_GENERATION_ERROR"]

type InstalledDrill = {plan: installed_boot.InstalledBootPlan, disk: Path, bundle_disk: Path, words: Str}

type InstalledStage = {label: Str, action: Str, kept: Bool, tests: Str}

proc repository_root() -> Result[Path, Error] {
  path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
}

proc work_disk(path_value: Path, fresh: Bool) [fs, process, error] -> Result[Unit, Error] {
  path_value.parent.mkdir()
  path_value.remove() when fresh
  return when path_value.exists()?
  run unshare "-Ur" /sbin/mkfs.ext4 "-q" "-F" $path_value 24G
  path_value.chmod(0o600)
}

proc script_drive(script: Path, disk: Path, minutes: Int) [fs, error] -> Result[Str, Error] {
  let text = script.read_text()?
  let padded = text + "\n".repeat((512 - text.byte_len() % 512) % 512)?
  disk.write(padded)
  f"LAPUTA_DEVELOPER_SCRIPT=/dev/vdc LAPUTA_DEVELOPER_SCRIPT_MINUTES={minutes} "
}

pure script_drive_argv(device: Str, disk: Path, script: Str) -> List[Str] {
  return [] when script == ""
  ["-drive", f"if=none,id=script,format=raw,readonly=on,file={disk}", "-device", f"{device},drive=script"]
}

pure oracle_drive_argv(device: Str, disk: Path, enabled: Bool) -> List[Str] {
  return [] unless enabled
  ["-drive", f"if=none,id=oracles,format=raw,readonly=on,file={disk}", "-device", f"{device},drive=oracles"]
}

proc cgroup_peak() [fs, error] -> Result[Int] {
  let own = p"/proc/self/cgroup".read_text()?.trim().split(":")
  let leaf = fp"/sys/fs/cgroup{own[own.len() - 1]}/memory.peak"
  return -1 unless leaf.exists()?
  leaf.read_text()?.trim() as Int
}

proc print_markers(log: Str) {
  for line in log.split("\n") {
    print $line when line.starts_with("LAPUTA_DEVELOPER_")
  }
}

# Boot the installed disk once, run the generation action and then the drill, and wait for the guest to power itself off.
proc installed_stage(drill: InstalledDrill, stage: InstalledStage) -> Result[installed_generation_proof.RunningGeneration, Error] {
  let words = [drill.words, f"LAPUTA_DEVELOPER_TESTS={stage.tests}", f"LAPUTA_GENERATION_PROOF={stage.action}", if stage.kept { "LAPUTA_DEVELOPER_KEPT=1" } else { "LAPUTA_DEVELOPER_KEPT=0" }]
  let boot = installed_boot.start_boot(drill.plan, stage.label, drill.disk, qemu.Qcow2Overlay, words, qemu.ExtraDisk("bundle", drill.bundle_disk))?
  defer vm.stop(boot.guest)
  let failures = [@FAILURES, @INSTALLED_FAILURES]
  let _ = installed_boot.await_marker(boot, f"LAPUTA_GENERATION_PROOF_OK {stage.action}", failures)?
  let elapsed = installed_boot.await_marker(boot, "LAPUTA_DEVELOPER_OK", failures)?
  if vm.wait_exit(boot.guest, boot.deadline) is Err(_) {
    return Err(installed_boot.fail_boot(boot, "the guest did not shut down"))
  }

  let console = installed_boot.boot_console(boot)?
  if stage.kept {
    guard "LAPUTA_DEVELOPER_KEPT head=" in console else { fail f"installed stage {stage.label} did not check that the earlier build was kept" }
  }

  let running = installed_generation_proof.running_generation(console)?
  print f"installed stage {stage.label}: {running.release} from {running.root}, {elapsed} ms"
  print_markers(console)
  running
}

proc run_installed(drill: InstalledDrill, tests: Str) {
  let stages = [
    {label: "build", action: "report", kept: false, tests},
    {label: "reboot", action: "report", kept: true, tests: "NONE"},
    {label: "activate", action: "activate", kept: true, tests: "NONE"},
    {label: "confirm", action: "confirm", kept: true, tests: "NONE"},
    {label: "rollback", action: "rollback", kept: true, tests: "NONE"},
    {label: "confirm-rollback", action: "confirm", kept: true, tests: "NONE"},
  ]
  let ran = [installed_stage(drill, stage)? for stage in stages]
  let first = ran[0]
  let second = ran[3]
  guard first.release != second.release and first.root != second.root and first.generation != second.generation else {
    fail "the upgrade did not change the kernel, the root slot and the generation"
  }

  guard ran == [first, first, first, second, second, first] else { fail "the installed disk booted an unexpected generation" }
}

cli main(
  xsh_rev = "",
  script = "",
  laputa_ref = "HEAD",
  script_minutes = 60,
  memory = "12G",
  cpus = 4,
  jobs = 4,
  tests = "core/tests/test-uu-sort-",
  minutes = 120,
  fresh = false,
  oracles = false,
  installed = "",
  second_bundle = "",
  user = "probe",
  url = "https://github.com/laputa-systems/xsh",
) [fs, process, net, env, time, io, error] {
  let root = repository_root()?
  let laputa_revision = xsh_seed.developer_revision(laputa_ref)?
  let revision = if xsh_rev == "" { xsh_seed.locked_xsh_commit(root)? } else { xsh_rev }
  let declared = profile.load_system_profile("qemu-developer", fp"{root}/profiles")?
  let intent = {...declared, qemu_memory: memory, qemu_smp: cpus}
  let config = vm.qemu_config(vm.host_target()?)?
  let outputs = build.outputs(fp"{root}/target/laputa/qemu-developer")
  guard outputs.kernel.exists()? and outputs.disk.exists()? else {
    fail "qemu-developer image is missing; run laputa build qemu-developer first"
  }
  let lease = build_store.lease_path(outputs.disk)?
  defer {
    if let held = lease {
      let _ = build_store.release_build(held)
    }
  }

  let drill_words = f"LAPUTA_DEVELOPER_XSH_REV={revision} LAPUTA_DEVELOPER_XSH_URL={url} LAPUTA_DEVELOPER_JOBS={jobs} LAPUTA_DEVELOPER_LAPUTA_REF={laputa_revision}"
  if installed != "" {
    guard second_bundle != "" else { fail "--installed needs --second-bundle" }
    guard ! oracles else { fail "--oracles is for the drill on the work disk, not --installed" }
    let work = fp"{root}/target/laputa-installer-x86_64-qemu/installed-developer"
    work.remove()
    work.mkdir(parents: true)
    let copy = fp"{work}/disk.qcow2"
    installer_disk.installer_disk_qcow2_from_raw(path.absolute(fp"{installed}")?, copy)
    let plan = {config, profile: intent, kernel_boot: qemu.Firmware(vm.firmware(config)?), kernel: outputs.kernel, work, root_words: [], timeout_seconds: minutes * 60}
    let bundle_disk = installed_generation_proof.write_bundle_disk(path.absolute(fp"{second_bundle}")?, work)?
    run_installed(InstalledDrill(plan:, disk: copy, bundle_disk:, words: f"{drill_words} LAPUTA_DEVELOPER_USER={user}"), tests)
    print f"developer guest: installed ok host_cgroup_peak_bytes={cgroup_peak()?}"
    return
  }

  let disk = fp"{root}/.work/tmp/developer/work.ext4"
  work_disk(disk, fresh)?
  outputs.qmp_socket.remove()
  let script_disk = fp"{root}/.work/tmp/developer/script.raw"
  let script_words = if script == "" { "" } else { script_drive(fp"{script}", script_disk, script_minutes)? }
  let oracle_disk = developer_oracles.oracle_disk_path(root)
  if oracles {
    developer_oracles.build_oracle_image(root, oracle_disk)?
  }
  let oracle_device = if script == "" { "/dev/vdc" } else { "/dev/vdd" }
  let oracle_words = if oracles { f"LAPUTA_DEVELOPER_ORACLES={oracle_device} " } else { "" }
  let words = f"{script_words}{oracle_words}{drill_words} LAPUTA_DEVELOPER_TESTS={tests}"
  let argv = [
    @qemu.append_kernel_words(qemu.qemu_command_argv(config, intent, outputs, types.Test), words),
    "-drive", f"if=none,id=work,format=raw,file={disk}",
    "-device", f"{config.target.block_device},drive=work",
    @script_drive_argv(config.target.block_device, script_disk, script),
    @oracle_drive_argv(config.target.block_device, oracle_disk, oracles),
  ]
  let guest = vm.start(config.qemu, argv, outputs.console_log, outputs.qemu_log)?
  defer vm.stop(guest)
  let started = time.monotonic()?
  let seen = vm.watch(guest, "LAPUTA_DEVELOPER_OK", FAILURES, started, started + minutes * 60 * 1000000000)
  let log = vm.qemu_log_text(outputs.console_log, outputs.qemu_log)?
  print_markers(log)

  let elapsed = (time.monotonic()? - started) / 1000000
  let host_peak = cgroup_peak()?
  print f"developer guest wall_ms={elapsed} host_cgroup_peak_bytes={host_peak}"
  match seen {
    Ok(_) => print "developer guest: ok"
    Err(problem) => { fail f"developer guest did not finish: {problem.message}; inspect {outputs.console_log}" }
  }
}
