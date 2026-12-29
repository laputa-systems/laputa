##! The disk that carries a proof into a Workstation guest. The image has no proof in it, so the image that is tested is the one that ships.
use system.installed_boot
use system.installed_drill
use system.installer_disk
use system.profile as system_profile
use system.qemu
use system.types
use vmlib.vm

## The proof of the desktop.
export const DESKTOP = ["qemu-workstation-proof.xsh"]

## A disk in WORK with the Workstation proofs of the checkout ROOT, set to run PROGRAM, or null for a profile whose image carries its own proof.
export proc proof_disk(profile: types.SystemProfile, root: Path, work: Path, program: List[Str] = DESKTOP) [fs, process, error] -> Result[qemu.ProofDisk?, Error] {
  prepare(profile, root, work, program)?.disk
}

## The helpers copied by workstation-proof-setup.xsh, measured in staging before disk construction.
export type Prepared = {disk: qemu.ProofDisk?, helpers: Map[Str]}

## Prepare the proof medium and retain its expected guest paths for the execution census.
export proc prepare(profile: types.SystemProfile, root: Path, work: Path, program: List[Str]) [fs, process, error] -> Result[Prepared, Error] {
  return Ok({disk: null, helpers: {}}) when system_profile.image_carries_proof(profile)

  let staging = fp"{work}/proof/files"
  staging.remove()
  staging.mkdir(parents: true)
  var helpers: Map[Str] = {}
  for entry in fs.children(fp"{root}/guest")? {
    continue unless entry.name.starts_with("qemu-workstation-")
    let staged = staging / entry.name
    entry.path.copy(to: staged)
    helpers[f"/usr/lib/laputa/{entry.name}"] = hash.sha256(staged)?.hex()
  }
  fp"{root}/guest/workstation-proof-setup.xsh".copy(to: fp"{staging}/setup.xsh")
  let disk = qemu.ProofDisk(disk: installed_drill.inputs_disk(staging.parent(), staging)?, program:, init: "/init")
  {disk, helpers}
}

# Boot the kernel alone on DISK to put the proof of PLAN into its root file system, and power off.
proc put_in(plan: installed_boot.InstalledBootPlan, label: Str, disk: Path, proof: qemu.ProofDisk) {
  let setup = {
    ...plan,
    kernel_boot: qemu.DirectKernel,
    root_words: ["root=PARTLABEL=LAPUTA_ROOT"],
    proof_disk: {...proof, init: "/usr/bin/xsh /usr/lib/xsh/core/poweroff --force"},
  }
  let boot = installed_boot.start_boot(setup, f"{label}-setup", disk, .Qcow2Overlay, [])?
  # QEMU closes the disk in order when it is told to end.
  defer vm.stop(boot.guest)
  let _ = installed_boot.await_marker(boot, "reboot: Power down", ["Kernel panic", "err: "])?
}

## Boot a copy of the raw disk IMAGE as PLAN and LABEL say, with the proof of PLAN in it. IMAGE has none of the CI medium's boot hooks, so one boot of the kernel alone puts the proof into the copy. The boot that follows has only the copy, and takes everything else from its firmware and loader. The caller owns the guest and must stop it.
export proc start_from_image(plan: installed_boot.InstalledBootPlan, label: Str, image: Path) [fs, process, time, error] -> Result[installed_boot.InstalledBoot, Error] {
  let proof = plan.proof_disk
  guard proof != null else { fail "the plan has no proof to put into the disk" }
  let copy = fp"{plan.work}/{label}.qcow2"
  installer_disk.installer_disk_qcow2_from_raw(image, copy)
  put_in(plan, label, copy, proof)?
  installed_boot.start_boot({...plan, proof_disk: null}, label, copy, .Qcow2Overlay, [])
}
