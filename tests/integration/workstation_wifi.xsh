##! Wi-Fi drill: boot the built qemu-workstation image with two simulated radios and the doas policy of an installed system. One radio is the desktop's, the other an access point in a network namespace of its own.
##! The desktop user joins and forgets networks, the access point goes away and comes back, and hostile names and an open network with the name of a saved one get nowhere. A second boot of the same disk joins again by itself.
##!   xsh tests/integration/workstation_wifi.xsh -- [--memory 4G] [--minutes 15]
##! `make wifi-workstation` builds what it needs: the image, the kernel with the simulated radios and the access point. The image has neither, and stays as it is.
use pm.cli as pm_cli
use system.build
use system.installed_drill
use system.installer_disk
use system.profile
use system.qemu
use system.types
use vmlib.vm

const CAPTURE = "LAPUTA_PROOF_SCREENSHOT "
const DONE = "LAPUTA_WIFI_OK"
const FAILURES = ["LAPUTA_WIFI_FAILED", "Kernel panic", "Oops", "BUG:", "blocked for more than", "general protection"]

type Drill = {config: vm.QemuConfig, declared: types.SystemProfile, work: Path, disk: Path, kernel: Path, inputs: Path, minutes: Int}

# The kernel and the access point come from packages that no profile has.
proc proof_packages(root: Path, arch: Str, work: Path) -> Result[Path, Error] {
  let composed = fp"{work}/composed"
  pm_cli.pm_cli_root_compose({
    input: fp"{root}/.out/world/{arch}/plan.json", store: fp"{root}/.out/artifacts/{arch}", runtime_roots: ["linux-hwsim", "wpa_supplicant-ap"], output: composed,
  })
  composed
}

proc boot(drill: Drill, label: Str, words: Str) -> Result[Int, Error] {
  let directory = fp"{drill.work}/{label}"
  directory.mkdir()
  let outputs = {...build.outputs(directory), disk: drill.disk, kernel: drill.kernel}
  outputs.qmp_socket.remove()
  let base = qemu.qemu_command_argv(drill.config, drill.declared, outputs, types.Test, qemu.DirectKernel, qemu.Qcow2Overlay, .ExtraDisk("inputs", drill.inputs))
  let argv = qemu.append_kernel_words(base, f"LAPUTA_GENERATION_ID=current LAPUTA_BOOT_SERIAL=1 {words}")
  let guest = vm.start(drill.config.qemu, argv, outputs.console_log, outputs.qemu_log)?
  defer vm.stop(guest)
  let started = time.monotonic()?
  let deadline = started + drill.minutes * 60000000000
  var captured = 0
  loop {
    let tick = time.monotonic()? + 300000000
    let seen = vm.watch(guest, DONE, FAILURES, started, if tick < deadline { tick } else { deadline })
    let lines = vm.qemu_log_text(outputs.console_log, outputs.qemu_log)?.replace("\r", with: "").lines()
    match seen {
      Ok(ready) => {
        for line in lines { print $line when line.starts_with("LAPUTA_WIFI_CHECK") }
        return Ok(ready.elapsed_ms)
      }
      Err(vm.VmError.Deadline {phase: _}) => {
        guard tick < deadline else { fail f"the drill took too long; inspect {outputs.console_log}" }
      }
      Err(problem) => {
        for line in lines { print $line when line.starts_with("LAPUTA_WIFI_") }
        fail f"{problem.message}; inspect {outputs.console_log}"
      }
    }
    let captures = [line for line in lines if line.starts_with(CAPTURE)]
    while captured < captures.len() {
      qemu.qmp_screenshot(outputs.qmp_socket, qemu.capture_path(outputs, captures[captured][CAPTURE.byte_len()..].trim()), 10000)
      captured += 1
    }
  }
}

cli main(memory = "4G", minutes = 15) [fs, process, net, env, time, io, error] {
  let root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  let profile_root = fp"{root}/target/laputa/qemu-workstation"
  let work = fp"{profile_root}/wifi"
  work.remove()
  let staging = fp"{work}/inputs"
  staging.mkdir()
  let config = vm.qemu_config(vm.host_target()?)?
  let composed = proof_packages(root, config.target.arch, work)?
  let fixtures = fp"{root}/tests/integration/fixtures"
  for file in [
    {from: fp"{fixtures}/workstation_wifi.xsh", to: "drill.xsh"},
    {from: fp"{fixtures}/workstation_wifi_ap.xsh", to: "ap.xsh"},
    {from: fp"{fixtures}/workstation_drill_setup.xsh", to: "setup.xsh"},
    {from: fp"{fixtures}/workstation_doas.xsh", to: "doas.xsh"},
    {from: fp"{root}/installer/desktop_account.xsh", to: "desktop_account.xsh"},
    {from: fp"{root}/installer/phase.xsh", to: "phase.xsh"},
    {from: fp"{composed}/usr/bin/wpa_supplicant-ap", to: "wpa_supplicant-ap"},
  ] { file.from.copy(to: fp"{staging}/{file.to}") }
  let inputs = installed_drill.inputs_disk(work, staging)?
  let disk = fp"{work}/disk.qcow2"
  installer_disk.installer_disk_qcow2_from_raw(build.outputs(profile_root).disk.resolve()?, disk)
  let declared = profile.load_system_profile("qemu-workstation", fp"{root}/profiles")?
  let drill = Drill(
    config:,
    declared: {...declared, qemu_memory: memory, proof.cmdline_flag: "LAPUTA_WORKSTATION_WIFI"},
    work:,
    disk:,
    kernel: fp"{composed}/boot/vmlinuz",
    inputs:,
    minutes:,
  )
  let first = boot(drill, "first", "init=/usr/bin/sh -- -c \"/usr/bin/xsh /usr/lib/xsh/core/mount -t ext4 -o ro /dev/vdb /run && /usr/bin/xsh /run/setup.xsh || echo LAPUTA_WIFI'_'FAILED setup; exec /init\"")?
  let second = boot(drill, "second", "")?
  disk.remove()
  print f"workstation wifi: ok, {first} ms and {second} ms after power-on"
}
