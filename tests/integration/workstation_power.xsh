##! Power drill: on a copy of the built qemu-workstation image, the launcher's entry that turns the machine off, `doas reboot` and a power cut, each followed by a boot that asks the kernel whether the filesystem had to be repaired.
##!   xsh tests/integration/workstation_power.xsh -- [--memory 4G] [--minutes 10]
##! Only the boot after the cut may find something to repair. --minutes bounds each of the four boots.
use system.build
use system.installed_boot
use system.installer_disk
use system.profile
use system.qemu
use tests.integration.fixtures.workstation_drill
use vmlib.vm

const FAILURES = ["LAPUTA_DRILL_FAILED", "LAPUTA_SHUTDOWN_NOTICE", "Kernel panic", "Oops", "BUG:", "blocked for more than", "general protection"]

cli main(memory = "4G", minutes = 10) [fs, process, net, env, time, io, error] {
  let root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  let profile_root = fp"{root}/target/laputa/qemu-workstation"
  let work = fp"{profile_root}/power"
  work.remove()
  work.mkdir()
  let image = build.outputs(profile_root)
  let disk = fp"{work}/disk.qcow2"
  installer_disk.installer_disk_qcow2_from_raw(image.disk, disk)
  let inputs = workstation_drill.inputs(root, work, fp"{root}/tests/integration/fixtures/workstation_power.xsh")?
  let declared = profile.load_system_profile("qemu-workstation", fp"{root}/profiles")?
  let plan = {
    config: vm.qemu_config(vm.host_target()?)?,
    profile: {...declared, qemu_memory: memory},
    kernel_boot: qemu.DirectKernel,
    kernel: image.kernel,
    work,
    root_words: [],
    timeout_seconds: minutes * 60,
    proof_disk: null,
  }
  for boot in [
    {step: "poweroff", ends: "reboot: Power down", first: true},
    {step: "reboot", ends: "reboot: Restarting system", first: false},
    {step: "cut", ends: "LAPUTA_DRILL_OK", first: false},
    {step: "after-cut", ends: "LAPUTA_DRILL_OK", first: false},
  ] {
    let words = [f"LAPUTA_POWER_STEP={boot.step}", @if boot.first { [workstation_drill.setup_words("/dev/vdb")] } else { [] }]
    let extra = if boot.first { qemu.ExtraDisk("inputs", inputs) } else { qemu.NoExtraDisk }
    let started = installed_boot.start_boot(plan, boot.step, disk, qemu.Qcow2Overlay, words, extra)?
    let ended = try {
      # Ending QEMU is the power cut.
      defer vm.stop(started.guest)
      installed_boot.await_marker(started, boot.ends, FAILURES)?
    }
    for line in installed_boot.boot_console(started)?.lines() { print $line when line.starts_with("LAPUTA_DRILL_CHECK") }
    print f"workstation power: {boot.step} ok, {ended?} ms after power-on"
  }
}
