##! Run a drill program as the desktop user of an installed qemu-workstation disk.
use system.build
use system.installed_boot
use system.installer_disk
use system.profile
use system.qemu
use vmlib.vm

const inputs_mib = 512

## What one drill boots and how long it may take. WORK holds its disk copy and logs, and STAGING the files the guest gets on a read-only disk, with the program as drill.xsh.
export type InstalledDrill = {root: Path, work: Path, staging: Path, memory: Str, minutes: Int}

## An empty work directory for the drill NAME of the checkout ROOT.
export proc new_drill(root: Path, name: Str, memory: Str, minutes: Int) [fs, error] -> Result[InstalledDrill, Error] {
  let work = fp"{root}/target/laputa-installer-x86_64-qemu/{name}"
  work.remove()
  let staging = fp"{work}/inputs"
  staging.mkdir()
  InstalledDrill(root:, work:, staging:, memory:, minutes:)
}

## Turn the directory STAGING into a disk in WORK that a guest mounts read-only.
export proc inputs_disk(work: Path, staging: Path) [fs, process, error] -> Result[Path, Error] {
  let raw = fp"{work}/inputs.ext4"
  run mkfs.ext4 "-q" "-F" "-d" $staging $raw f"{inputs_mib}M"
  staging.remove()
  let disk = fp"{work}/inputs.qcow2"
  installer_disk.installer_disk_qcow2_from_raw(raw, disk)
  raw.remove()
  disk
}

## Boot a copy of the disk INSTALLED, run the staged program there as the user the installer made, and print the console lines that start with PREFIX. Returns the milliseconds from power-on to the end of the drill.
## SETUP supplies pre-init words for a manual install. Firmware accepts only LAPUTA_NAME=value, so these boots use the profile kernel directly.
export proc run_drill(drill: InstalledDrill, installed: Path, prefix: Str, setup: Str? = null) [fs, process, env, time, error] -> Result[Int, Error] {
  let declared = profile.load_system_profile("qemu-workstation", fp"{drill.root}/profiles")?
  let config = vm.qemu_config(vm.host_target()?)?
  let disk = fp"{drill.work}/disk.qcow2"
  installer_disk.installer_disk_qcow2_from_raw(path.absolute(installed)?, disk)
  let inputs = inputs_disk(drill.work, drill.staging)?
  let command = if let words = setup {
    {kernel: qemu.DirectKernel, before: ["root=PARTLABEL=LAPUTA_ROOT"], after: [words]}
  } else {
    {kernel: .Firmware(vm.firmware(config)?), before: [], after: []}
  }
  let boot = installed_boot.start_boot(
    {
      config,
      profile: {...declared, qemu_memory: drill.memory},
      kernel_boot: command.kernel,
      kernel: build.outputs(fp"{drill.root}/target/laputa/qemu-workstation").kernel,
      work: drill.work,
      root_words: command.before,
      timeout_seconds: drill.minutes * 60,
      proof_disk: null,
    },
    "drill",
    disk,
    qemu.Qcow2Overlay,
    ["LAPUTA_USER_DRILL=/dev/vdb", @command.after],
    .ExtraDisk("inputs", inputs),
  )?
  defer vm.stop(boot.guest)
  let failures = [@qemu.profile_failure_markers(declared), "LAPUTA_STATE_PROOF_FAILED", "LAPUTA_STATE_RESCUE", "LAPUTA_DRILL_FAILED"]
  let elapsed = installed_boot.await_marker(boot, "LAPUTA_USER_DRILL_OK", failures)?
  for line in installed_boot.boot_console(boot)?.lines() {
    print $line when line.starts_with(prefix)
  }
  elapsed
}
