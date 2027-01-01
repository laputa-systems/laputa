##! Workstation drill: on copies of an installed qemu-workstation disk, the desktop user writes a file, compiles a program, stores a value in the browser and changes the volume,
##! then a reboot, an upgrade to the generation in DIR and a rollback must each find all four, driven through the desktop's control socket.
##!   xsh tests/integration/workstation_guest.xsh -- DISK DIR [--memory 4G] [--minutes 5] [--two-cycles]
##! DISK is what installer-qemu-test leaves for INSTALLER_PROFILE=qemu-workstation, and DIR a published qemu-workstation bundle with another kernel release. --minutes bounds each boot; --two-cycles uses 2D scanout, adds five boots and verifies a created, edited and deleted file.
use system.build
use system.installed_generation_proof
use system.installer_disk
use system.profile
use system.qemu
use system.types
use system.upgrade_drill
use system.workstation_proof
use vmlib.vm

cli main(installed: Path, second_bundle: Path, memory = "4G", minutes = 5, two_cycles = false) [fs, process, net, env, time, io, error] {
  let root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  let declared = profile.load_system_profile("qemu-workstation", fp"{root}/profiles")?
  let config = vm.qemu_config(vm.host_target()?)?
  let outputs = build.outputs(fp"{root}/target/laputa/qemu-workstation")
  let work = fp"{root}/target/laputa-installer-x86_64-qemu/installed-workstation"
  work.remove()
  work.mkdir()
  let disk = fp"{work}/disk.qcow2"
  installer_disk.installer_disk_qcow2_from_raw(path.absolute(installed)?, disk)
  let token = random.bytes(8)?.hex()
  upgrade_drill.run_upgrade_drill({
    plan: {
      config,
      profile: {...declared, qemu_memory: memory, qemu_gpu: if two_cycles { types.Virtio2d } else { declared.qemu_gpu }},
      kernel_boot: .Firmware(vm.firmware(config)?),
      kernel: outputs.kernel,
      work,
      root_words: [],
      timeout_seconds: minutes * 60,
      proof_disk: workstation_proof.proof_disk(declared, root, work)?,
    },
    disk,
    bundle_disk: installed_generation_proof.write_bundle_disk(path.absolute(second_bundle)?, work)?,
    first_words: [f"LAPUTA_WORKSTATION_STATE=write-{token}"],
    later_words: [f"LAPUTA_WORKSTATION_STATE=check-{token}"],
    kept_marker: f"LAPUTA_WORKSTATION_STATE_OK terminal-kept {token}",
    done_marker: declared.proof.success_marker,
    report_prefix: "LAPUTA_WORKSTATION_",
    failures: qemu.profile_failure_markers(declared),
  }, file_token: if two_cycles { token } else { null })
  print "workstation guest: installed ok"
}
