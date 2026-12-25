##! The disk that carries a proof into a Workstation guest. The image has no proof in it, so the image that is tested is the one that ships.
use system.installed_drill
use system.profile as system_profile
use system.qemu
use system.types

## The proof of the desktop.
export const DESKTOP = ["qemu-workstation-proof.xsh"]

## A disk in WORK with the Workstation proofs of the checkout ROOT, set to run PROGRAM, or null for a profile whose image carries its own proof.
export proc proof_disk(profile: types.SystemProfile, root: Path, work: Path, program: List[Str] = DESKTOP) [fs, process, error] -> Result[qemu.ProofDisk?, Error] {
  return Ok(null) when system_profile.image_carries_proof(profile)

  let staging = fp"{work}/proof/files"
  staging.remove()
  staging.mkdir(parents: true)
  for entry in fs.children(fp"{root}/guest")? {
    entry.path.copy(to: fp"{staging}/{entry.name}") when entry.name.starts_with("qemu-workstation-")
  }
  fp"{root}/guest/workstation-proof-setup.xsh".copy(to: fp"{staging}/setup.xsh")
  qemu.ProofDisk(disk: installed_drill.inputs_disk(staging.parent(), staging)?, program:, init: "/init")
}
