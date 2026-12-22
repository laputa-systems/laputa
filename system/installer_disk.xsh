##! Installed-disk base cache, promotion rule, plan handoff, and disposable overlay paths for the QEMU proof.
use installer.disk_layout
use system.build_store
use vmlib.vm

## The manifest format inside a promoted installed-disk base directory.
export const installer_base_format = "laputa-installer-base-1"

## The plan format passed from the proof parent to its scenario children.
export const installer_disk_plan_format = "laputa-installer-disk-plan-1"

## The disk shape that names one installed base: profile root size, ESP size, growth, and target size.
export type InstallerDiskShape = {
  arch: Str,
  profile: Str,
  esp_mib: Int,
  image_mib: Int,
  growth_mib: Int,
  total_mib: Int,
}

## The manifest that binds a promoted base directory to its key and its clean install.
export type InstallerBaseManifest = {
  format: Str,
  key: Str,
  clean_shutdown: Bool,
  firmware: Bool,
  receipt_sha256: Str,
  generation_sha256: Str,
  installer_image_sha256: Str,
  installer_kernel_sha256: Str,
  shape: InstallerDiskShape,
  install_ms: Int,
  disk_sha256: Str,
  vars_sha256: Str,
}

## The paths of one keyed installed base below a work directory.
export type InstallerBasePaths = {
  dir: Path,
  disk: Path,
  vars: Path,
  manifest: Path,
}

## The paths one scenario boot owns: its qcow2 overlays, copied OVMF vars, and logs.
export type InstallerBootPaths = {
  dir: Path,
  root_overlay: Path,
  secondary_overlay: Path,
  vars: Path,
}

## What one scenario child reports back to the parent proof.
export type InstallerScenarioResult = {scenario: Str, elapsed_ms: Int}

## The plan shared by the parent proof and its scenario children.
export type InstallerDiskPlan = {
  format: Str,
  root: Str,
  work: Str,
  scenarios_root: Str,
  arch: Str,
  profile: Str,
  profile_disk: Str,
  profile_kernel: Str,
  profile_base_qcow2: Str,
  receipt_sha256: Str,
  generation_sha256: Str,
  base_key: Str,
  base_disk: Str,
  base_vars: Str,
  firmware_code: Str,
  firmware_vars: Str,
  boot: Str,
  timeout_seconds: Int,
  profile_root_partuuid: Str,
  installed_root_device: Str,
  profile_root_device: Str,
}

## Compute the CI target disk shape for the installed base key.
export pure installer_disk_shape(
  arch: Str,
  profile: Str,
  esp_mib: Int,
  image_mib: Int,
  growth_mib: Int,
) -> InstallerDiskShape {
  {arch, profile, esp_mib, image_mib, growth_mib, total_mib: disk_layout.ci_target_mib(esp_mib, image_mib, growth_mib)}
}

## Compute the stable key of one installed base from its disk shape, generation receipt, installer image, and installer kernel.
export pure installer_base_key(
  shape: InstallerDiskShape,
  receipt_sha256: Str,
  installer_image_sha256: Str,
  installer_kernel_sha256: Str,
) -> Str {
  bytes.from_text(
    f"laputa-installer-base-1\narch\t{shape.arch}\nprofile\t{shape.profile}\nesp-mib\t{shape.esp_mib}\nimage-mib\t{shape.image_mib}\ngrowth-mib\t{shape.growth_mib}\ntotal-mib\t{shape.total_mib}\nreceipt\t{receipt_sha256}\ninstaller-image\t{installer_image_sha256}\ninstaller-kernel\t{installer_kernel_sha256}\n",
  )
    .sha256()
    .hex()
}

## Derive the base directory and its fixed file names from WORK and KEY.
export pure installer_base_paths(work: Path, key: Str) -> InstallerBasePaths {
  let dir = fp"{work}/bases/{key}"
  {dir, disk: fp"{dir}/base.qcow2", vars: fp"{dir}/vars.fd", manifest: fp"{dir}/manifest.json"}
}

## Derive the paths one scenario boot owns below SCENARIOS_ROOT, keeping every boot's overlays and vars separate.
export pure installer_boot_paths(scenarios_root: Path, scenario: Str, label: Str) -> InstallerBootPaths {
  let dir = fp"{scenarios_root}/{scenario}/{label}"
  {dir, root_overlay: fp"{dir}/root-overlay.qcow2", secondary_overlay: fp"{dir}/secondary-overlay.qcow2", vars: fp"{dir}/vars.fd"}
}

## The root disk device name of the boot drive on the qemu command line.
export pure installer_root_disk_name(arch: Str, development: Bool) -> Str {
  return "vdb" when arch == "aarch64" and ! development

  "vda"
}

## The device name of root slot A when an installed disk is the root drive. Its state is on the same disk, so no other drive comes first.
export const installer_installed_root_device = "vda3"

## The profile disk image's root partition device name when it is the root drive.
export pure installer_profile_root_device(arch: Str, development: Bool) -> Str {
  f"{installer_root_disk_name(arch, development)}1"
}

## Create a staging directory beside the published bases so promotion is one rename on the same filesystem.
export proc installer_base_staging(work: Path, key: Str) [fs, env, error] -> Result[Path, Error] {
  let bases = fp"{work}/bases"
  if ! bases.exists() {
    bases.mkdir(parents: true)?
  }
  let staging = fp"{bases}/.staging-{key}-{random.bytes(6)?.hex()}"
  staging.mkdir()?
  Ok(staging)
}

## Remove interrupted staging directories; a staging directory is never accepted as a base.
export proc installer_base_clean_staging(work: Path) [fs, error] -> Result[Unit, Error] {
  let bases = fp"{work}/bases"
  if ! bases.exists() {
    return Ok()
  }
  for entry in fs.children(bases)? {
    if entry.name.starts_with(".staging-") {
      entry.path.remove()?
    }
  }
  Ok()
}

## Write the base manifest atomically inside STAGING.
export proc installer_base_write_manifest(staging: Path, manifest: InstallerBaseManifest) [fs, error] -> Result[Unit, Error] {
  fp"{staging}/manifest.json".write_atomic(json.encode(manifest, pretty: true)? + "\n")?
  Ok()
}

## Copy the OVMF vars template to one boot's private vars file.
export proc installer_disk_copy_vars(source: Path, dest: Path) [fs, error] -> Result[Unit, Error] {
  guard source.exists() and source.is_file() else {
    fail f"firmware vars template is missing: {source}"
  }
  let parent = dest.parent()
  if ! parent.exists() {
    parent.mkdir(parents: true)?
  }
  source.copy(to: dest, overwrite: true)?
  fs.fsync(dest)?
  Ok()
}

## Create one QCOW2 overlay of BASE using vmlib's overlay helper, holding any lease on a published build that backs it.
export proc installer_disk_overlay(base: Path, dest: Path) [fs, process, error] -> Result[build_store.BuildLease?, Error] {
  let lease = build_store.lease_path(base)?
  let parent = dest.parent()
  if ! parent.exists() {
    parent.mkdir(parents: true)?
  }
  dest.remove()?
  match vm.overlay(base, dest) {
    Ok(_) => Ok(lease),
    Err(problem) => {
      if let held = lease {
        let _ = build_store.release_build(held)
      }
      Err(problem)
    },
  }
}

## Convert a raw disk image to QCOW2 so it can be a vmlib overlay base.
export proc installer_disk_qcow2_from_raw(source: Path, dest: Path) [fs, process, error] -> Result[Unit, Error] {
  guard source.exists() and source.is_file() else {
    fail f"raw disk image is missing: {source}"
  }
  let lease = build_store.lease_path(source)?
  defer {
    if let held = lease {
      let _ = build_store.release_build(held)
    }
  }
  let parent = dest.parent()
  if ! parent.exists() {
    parent.mkdir(parents: true)?
  }
  dest.remove()?
  let image = process.which("qemu-img")?
  let converted = run.capture --text --timeout=120s $image convert -f raw -O qcow2 $source $dest
  guard converted.status.ok else {
    fail f"qemu-img convert failed: {converted.stderr.trim()}"
  }
  Ok()
}

## Whether BASE holds a complete, cleanly installed base for KEY and FIRMWARE, verified against its manifest.
export proc installer_base_is_ready(base: InstallerBasePaths, key: Str, firmware: Bool) [fs, error] -> Result[Bool, Error] {
  if ! base.dir.exists() or ! base.dir.is_dir() {
    return Ok(false)
  }
  if ! base.manifest.exists() or ! base.manifest.is_file() {
    return Ok(false)
  }
  let decoded = match json.read(base.manifest) {
    Ok(value) => value
    Err(_) => { return Ok(false) }
  }
  let manifest = match decoded.require(InstallerBaseManifest) {
    Ok(value) => value
    Err(_) => { return Ok(false) }
  }
  if manifest.format != installer_base_format or manifest.key != key or ! manifest.clean_shutdown or manifest.firmware != firmware {
    return Ok(false)
  }
  if ! base.disk.exists() or ! base.disk.is_file() {
    return Ok(false)
  }
  let disk_meta = match base.disk.metadata() {
    Ok(value) => value
    Err(_) => { return Ok(false) }
  }
  if disk_meta.size <= 0 {
    return Ok(false)
  }
  let magic = match bytes.read_at(base.disk, 0, 4) {
    Ok(value) => value
    Err(_) => { return Ok(false) }
  }
  if magic != bytes.from_ints([81, 70, 73, 251])? {
    return Ok(false)
  }
  let disk_sha = match hash.sha256(base.disk) {
    Ok(value) => value.hex()
    Err(_) => { return Ok(false) }
  }
  if disk_sha != manifest.disk_sha256 {
    return Ok(false)
  }
  if firmware {
    if ! base.vars.exists() or ! base.vars.is_file() {
      return Ok(false)
    }
    let vars_meta = match base.vars.metadata() {
      Ok(value) => value
      Err(_) => { return Ok(false) }
    }
    if vars_meta.size <= 0 {
      return Ok(false)
    }
    let vars_sha = match hash.sha256(base.vars) {
      Ok(value) => value.hex()
      Err(_) => { return Ok(false) }
    }
    if vars_sha != manifest.vars_sha256 {
      return Ok(false)
    }
  }
  Ok(true)
}

## Promote STAGING to BASE by atomic rename only after the guest shut down cleanly and the staged base verifies.
export proc installer_base_promote(staging: Path, base: InstallerBasePaths, clean_shutdown: Bool) [fs, error] -> Result[Unit, Error] {
  guard clean_shutdown else {
    staging.remove()?
    fail "refusing to promote an installed base without a clean guest shutdown"
  }
  let manifest_path = fp"{staging}/manifest.json"
  guard manifest_path.exists() and manifest_path.is_file() else {
    staging.remove()?
    fail "staged installed base has no manifest"
  }
  let manifest = match json.read(manifest_path) {
    Ok(value) => match value.require(InstallerBaseManifest) {
      Ok(parsed) => parsed
      Err(_) => {
        staging.remove()?
        fail "staged installed base manifest is malformed"
      }
    }
    Err(_) => {
      staging.remove()?
      fail "staged installed base manifest is unreadable"
    }
  }
  guard manifest.format == installer_base_format else {
    staging.remove()?
    fail "staged installed base manifest has the wrong format"
  }
  guard manifest.clean_shutdown else {
    staging.remove()?
    fail "staged installed base manifest does not record a clean shutdown"
  }
  guard manifest.key == base.dir.name() else {
    staging.remove()?
    fail "staged installed base key does not match its destination"
  }
  let disk = fp"{staging}/base.qcow2"
  guard disk.exists() and disk.is_file() and disk.metadata()?.size > 0 else {
    staging.remove()?
    fail "staged installed base disk is missing"
  }
  guard hash.sha256(disk)?.hex() == manifest.disk_sha256 else {
    staging.remove()?
    fail "staged installed base disk does not match its manifest"
  }
  fs.fsync(disk)?
  if manifest.firmware {
    let vars = fp"{staging}/vars.fd"
    guard vars.exists() and vars.is_file() and vars.metadata()?.size > 0 else {
      staging.remove()?
      fail "staged installed base vars file is missing"
    }
    guard hash.sha256(vars)?.hex() == manifest.vars_sha256 else {
      staging.remove()?
      fail "staged installed base vars file does not match its manifest"
    }
    fs.fsync(vars)?
  }
  fs.fsync(manifest_path)?
  fs.fsync(staging)?
  guard ! base.dir.exists() else {
    staging.remove()?
    fail f"installed base already exists: {base.dir}"
  }
  match fs.rename_noreplace(staging, base.dir) {
    Ok(_) => {}
    Err(problem) => {
      staging.remove()?
      return Err(problem)
    }
  }
  fs.fsync(base.dir.parent())?
  Ok(())
}

## Write a plan JSON file atomically for scenario children.
export proc installer_disk_write_plan(path_value: Path, plan: InstallerDiskPlan) [fs, error] -> Result[Unit, Error] {
  path_value.write_atomic(json.encode(plan, pretty: true)? + "\n")?
  Ok()
}

## Read and validate the scenario plan JSON.
export proc installer_disk_read_plan(path_value: Path) [fs, error] -> Result[InstallerDiskPlan, Error] {
  let plan = json.read(path_value)?.require(InstallerDiskPlan)?
  guard plan.format == installer_disk_plan_format else {
    fail f"scenario plan has format {plan.format}, expected {installer_disk_plan_format}"
  }
  Ok(plan)
}
