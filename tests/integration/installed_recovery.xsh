##! Opt-in XFS recovery on an installed Workstation CI disk. Use 2D scanout without an EGL host. All writes go to private overlays.
##! xsh tests/integration/installed_recovery.xsh -- DISK KERNEL [--memory 4G] [--minutes 10]
use system.installed_state_proof
use system.profile
use system.qemu
use system.types
use system.workstation_proof
use vmlib.vm

cli main(installed: Path, kernel: Path, memory = "4G", minutes = 10) [fs, process, net, env, time, io, error] {
  guard minutes > 0 else { fail "--minutes must be positive" }
  let root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  let scratch = fp"{root}/.work/tmp"
  scratch.mkdir(parents: true)
  let work = fs.temp_sibling(fp"{scratch}/installed-recovery")?
  work.mkdir(parents: false)
  let declared = profile.load_system_profile("qemu-workstation", fp"{root}/profiles")?
  let config = vm.qemu_config(vm.host_target()?)?
  guard config.target.arch == "x86_64" else { fail "the Workstation recovery drill requires x86_64" }
  let proof_disk = workstation_proof.proof_disk(declared, root, work)?
  let plan = {
    config,
    profile: {...declared, qemu_memory: memory, qemu_gpu: types.Virtio2d},
    kernel_boot: qemu.Firmware(vm.firmware(config)?),
    kernel: kernel.resolve()?,
    work,
    root_words: [],
    timeout_seconds: minutes * 60,
    proof_disk,
  }
  print f"installed recovery: logs in {work}"
  installed_state_proof.prove_installed_recovery({plan, disk: installed, root, work, arch: "x86_64"})?
}
