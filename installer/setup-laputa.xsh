##! Laputa target installer: partition a disk and deploy the profile's composed generation image to its root partition.
use desktop_account
use disk_layout
use disk_selection
use installer.rootfs_size
use installation_profile
use payload
use phase
use state_seed
use system.activation
use system.efi
use system.first_boot
use system.image as system_image
use system.installed_activation
use system.installed_disk
use system.installed_loader
use system.installed_state
use system.update_pack
use time_zone

error InstallerError = Failed(kind: Str, message: Str)

type DiskParts = {esp: Path, swap: Path, root: Path, state: Path, layout: disk_layout.Layout, identities: disk_layout.LayoutIdentities}

# What the installed system's state gets besides the generation's own files: a first-boot document, the hash of the desktop user's password, a time zone, and a directory of boot hooks.
type Answers = {document: Str?, password: Str?, zone: Str?, boot_hooks: Path?}
type DesktopAnswers = {password: Str?, zone: Str?}
## A validated payload and the partition that carries its image.
export type InstallerPayload = {directory: Path, manifest: payload.PayloadManifest, partuuid: Str}

const ROOT_PARTUUID_SOURCE = "/proc/sys/kernel/random/uuid"
const PAYLOAD_DIR = "/usr/share/laputa-installer"
const SECTOR_BYTES = disk_layout.layout_sector_bytes
const FIRST_BOOT_DOCUMENT = p"/etc/laputa-installer/first-boot"
# The hooks that the proofs drive on an installed disk. Only the CI medium has them, and only --ci installs them.
const PROOF_BOOT_HOOKS = p"/etc/laputa-installer/boot-hooks"

pure is_disk_name(name: Str) -> Bool {
  ! name.starts_with("loop") and ! name.starts_with("ram") and ! name.starts_with("dm-")
}

# A fresh kernel-generated PARTUUID for this target disk. The placeholder and the image's fixed identity are rejected so no installed target can share either.
proc new_partuuid() -> Result[Str, Error] {
  let source = fp"{ROOT_PARTUUID_SOURCE}"
  guard source.exists() else {
    return Err(InstallerError.Failed(kind: "random-source", message: f"{source} is missing"))
  }

  let generated = source.read_text()?.trim().lower()
  guard generated != "" else {
    return Err(InstallerError.Failed(kind: "partuuid", message: f"{source} is empty"))
  }

  guard generated != disk_layout.incomplete_root_partuuid() else {
    return Err(InstallerError.Failed(kind: "partuuid", message: f"{source} returned the incomplete placeholder"))
  }

  guard generated != system_image.image_root_partuuid() else {
    return Err(InstallerError.Failed(kind: "partuuid", message: f"{source} returned the image root PARTUUID"))
  }

  generated
}

pure partition_path(disk: Path, index: Int) -> Path {
  let name = disk.name

  return fp"{disk}p{index}" when name.starts_with("nvme") or name.starts_with("mmcblk")

  fp"{disk}{index}"
}

proc usage() {
  phase.phase_write_line("usage: setup-laputa [--auto] [--ci] [--disk DEV] [--erase] [--first-boot FILE] [--profile server|desktop]")
}

proc require_file(path_value: Path) {
  guard path_value.exists() else {
    return Err(InstallerError.Failed(kind: "missing-file", message: path_value.display()))
  }
}

proc checked_payload(directory: Path, selection: installation_profile.InstallerProfile?) -> Result[payload.PayloadManifest, Error] {
  let manifest = payload.payload_read(directory / "payload.json")?
  if selection != null {
    installation_profile.installation_profile_require_candidate(selection, manifest.profile)?
  }
  let bare = directory / "esp/EFI/BOOT/BOOTAA64.EFI"
  if ! bare.exists()? {
    require_file(directory / payload.payload_efi_stub_path)?
    if manifest.pack == null { require_file(directory / payload.payload_efi_kernel_path)? }
  }
  if manifest.pack != null {
    guard ! bare.exists()? else { fail "a packed payload needs an EFI stub" }
    let receipt = (directory / "generation.json").read_bytes()?
    guard receipt.sha256().hex() == manifest.receipt_sha256 else { fail "packed generation receipt mismatch" }
    let _ = installed_activation.receipt_state_format(receipt, "the generation on this medium")?
  }
  Ok(manifest)
}

## Validate the payloads and select the one to install.
export proc installer_payload(root: Path, selected: installation_profile.InstallerProfile?) [fs, error] -> Result[InstallerPayload, Error] {
  if (root / "payload.json").exists()? {
    if (root / "server").exists()? or (root / "desktop").exists()? {
      return Err(InstallerError.Failed(kind: "payload", message: "single and combined payload layouts overlap"))
    }
    let manifest = checked_payload(root, selected)?
    guard manifest.pack == null else { fail "packed installation needs combined media" }
    return Ok({directory: root, manifest: manifest, partuuid: payload.payload_image_partuuid()})
  }
  let server = root / "server"
  let desktop = root / "desktop"
  let server_manifest = checked_payload(server, installation_profile.Server)?
  let desktop_manifest = checked_payload(desktop, installation_profile.Desktop)?
  guard (server_manifest.pack == null) == (desktop_manifest.pack == null) else { fail "mixed raw and packed media" }
  guard selected != null else {
    return Err(InstallerError.Failed(kind: "usage", message: "combined installer requires --profile server or desktop"))
  }
  match selected {
    installation_profile.Server => Ok({directory: server, manifest: server_manifest, partuuid: payload.payload_image_partuuid()})
    installation_profile.Desktop => Ok({directory: desktop, manifest: desktop_manifest, partuuid: payload.payload_desktop_partuuid()})
  }
}

## Resolve both payloads on the boot medium before offering any disk for installation.
export proc installer_medium(sys_block: Path, root: Path, selected: InstallerPayload) [fs, error] -> Result[Path, Error] {
  let boot = payload.payload_installer_root_partuuid()
  let primary = disk_selection.partition_device_on_medium(sys_block, boot, payload.payload_image_partuuid())?
  if selected.directory != root {
    let desktop = disk_selection.partition_device_on_medium(sys_block, boot, payload.payload_desktop_partuuid())?
    return Ok(desktop) when selected.partuuid == payload.payload_desktop_partuuid()
  }
  guard selected.partuuid == payload.payload_image_partuuid() else { fail "unexpected installer partition" }
  primary
}

# Every disk that can be written to, with what it holds. A disk whose contents cannot be read is reported as in use, because it is not known to be blank.
proc list_disks() -> Result[List[disk_selection.DiskCandidate]] {
  let mounted = disk_selection.mounted_numbers(p"/proc/self/mountinfo".read_text()?)
  let swaps = disk_selection.swap_devices(p"/proc/swaps".read_text()?)
  let devices = linux.block_devices()? |> collect
  collect {
    for device in devices {
      continue unless is_disk_name(device.name) and device.size > 0
      continue when fp"/sys/block/{device.name}/ro".read_text()?.trim() == "1"

      let probed = linux.block_signatures(device.path)
      let signatures = if let Ok(found) = probed { [signature.type for signature in found] } else { [] }
      let candidate = disk_selection.disk_candidate(
        p"/sys/block",
        device.path,
        [payload.payload_installer_root_partuuid(), payload.payload_image_partuuid(), payload.payload_desktop_partuuid()],
        mounted,
        swaps,
        signatures,
      )?
      yield if probed is Err(_) and candidate.use == disk_selection.Blank {
        {...candidate, use: disk_selection.Busy("its contents cannot be read")}
      } else {
        candidate
      }
    }
  }
}

proc print_disks(candidates: List[disk_selection.DiskCandidate]) {
  phase.phase_write_line("Available disks:")

  for candidate in candidates {
    phase.phase_write_line(f"  {candidate.device}  {disk_selection.disk_use_text(candidate)}")
  }
}

proc prompt_disk(blank: Path?) [fs, process, error, io] -> Result[Path] {
  phase.phase_write_text(if blank == null { "Install to disk: " } else { f"Install to disk [{blank}]: " })
  let answer = io.stdin_line()?.trim()
  if answer != "" { return fp"{answer}".resolve() }

  guard blank != null else { return Err(InstallerError.Failed(kind: "no-disk", message: "no disk was named")) }
  blank
}

proc confirm_erase(candidate: disk_selection.DiskCandidate) [fs, process, error, io] -> Result[Path] {
  phase.phase_write_line(f"{candidate.device} {disk_selection.disk_use_text(candidate)}. Installing destroys all of it.")
  phase.phase_write_text(f"Type {candidate.device} to erase it: ")
  guard io.stdin_line()?.trim() == candidate.device.display() else {
    return Err(InstallerError.Failed(kind: "not-confirmed", message: f"{candidate.device} was left alone"))
  }
  candidate.device
}

proc target_disk(candidates: List[disk_selection.DiskCandidate], requested: Path?, auto: Bool, erase: Bool) -> Result[Path] {
  match disk_selection.choose_disk(candidates, requested, auto, erase)? {
    disk_selection.Install(disk) => Ok(disk)
    disk_selection.Confirm(candidate) => confirm_erase(candidate)
    disk_selection.Ask(blank) => target_disk(candidates, prompt_disk(blank)?, auto, erase)
  }
}

# Rereading the partition table needs the whole disk to itself, so it fails with EBUSY while anything has the disk or a partition of it mounted or open, and it writes nothing. A device manager may hold a new disk open for a moment.
proc require_unused(disk: Path) {
  for _ in range(20) {
    match linux.blockdev_reread_partition_table(disk) {
      Ok(_) => return
      Err(problem) => {
        return Err(problem) when problem.errno != 16
      }
    }
    time.sleep(100ms)
  }

  return Err(InstallerError.Failed(kind: "disk-busy", message: f"{disk} is in use"))
}

proc wait_for(path_value: Path) {
  var tries = 50

  while tries > 0 {
    return when path_value.exists()

    time.sleep(100ms)
    tries -= 1
  }

  return Err(InstallerError.Failed(kind: "device-timeout", message: path_value.display()))
}

proc configured_ci_esp_bytes() -> Result[Int] {
  let path_value = p"/etc/laputa-installer/target-esp-mb"

  return 48MiB unless path_value.exists()

  let mb = path_value.read_text()?.trim() as Int
  mb * 1024 * 1024
}

proc target_layout(disk: Path, ci: Bool, image_bytes: Int) -> Result[disk_layout.Layout] {
  let sector_size = fp"/sys/block/{disk.name}/queue/logical_block_size".read_text()?.trim() as Int
  if sector_size != 512 {
    return Err(InstallerError.Failed(kind: "unsupported-sector-size", message: f"{disk} has {sector_size}-byte logical sectors; the installer lays out 512-byte sectors"))
  }

  let total_sectors = fp"/sys/block/{disk.name}/size".read_text()?.trim() as Int
  let esp_bytes = if ci { configured_ci_esp_bytes()? } else { 128MiB }
  let swap_bytes = if ci { disk_layout.ci_swap_bytes } else { linux.meminfo()?.total * 2 }
  disk_layout.disk_layout(total_sectors, esp_bytes, swap_bytes, image_bytes)?
}

proc wipe_and_partition(disk: Path, ci: Bool, image_bytes: Int) -> Result[DiskParts] {
  let layout = target_layout(disk, ci, image_bytes)?
  let identities = disk_layout.LayoutIdentities(root_a: new_partuuid()?, root_b: new_partuuid()?, state: new_partuuid()?)
  require_unused(disk)
  linux.write_partition_table(disk, disk_layout.incomplete_partition_table(layout, identities))
  DiskParts(
    esp: partition_path(disk, 1),
    swap: partition_path(disk, 2),
    root: partition_path(disk, 3),
    state: partition_path(disk, 5),
    layout:,
    identities:,
  )
}

proc elapsed_ms(since: Int) -> Result[Int, Error] {
  (time.monotonic()? - since) / 1000000
}

# The generation the payload installs, or null on aarch64, whose bare kernel can't name one.
proc payload_generation(directory: Path, manifest: payload.PayloadManifest) -> Result[activation.GenerationReceipt?, Error] {
  let kernel = directory / payload.payload_efi_kernel_path
  if kernel.exists()? {
    Ok(installed_activation.installed_generation(manifest.receipt_sha256, hash.sha256(kernel)?.hex()))
  } else {
    Ok(null)
  }
}

proc install_kernel_to_esp(directory: Path, esp: Path, root_partuuid: Str, generation: activation.GenerationReceipt?) {
  let mount_point = p"/mnt/esp"
  mount_point.mkdir()
  linux.mount(esp.bytes(), mount_point, fstype: "vfat")
  defer linux.umount(mount_point)

  let boot_dir = fp"{mount_point}/EFI/BOOT"
  let bare = directory / "esp/EFI/BOOT/BOOTAA64.EFI"
  let stub = directory / payload.payload_efi_stub_path
  guard bare.exists() or stub.exists() else {
    return Err(InstallerError.Failed(kind: "installed-loader", message: f"payload has neither {bare} nor {stub}"))
  }

  if bare.exists() {
    fs.install(bare, fp"{boot_dir}/BOOTAA64.EFI", 0o644, parents: true, overwrite: true)
  } else {
    let kernel = directory / payload.payload_efi_kernel_path
    require_file(kernel)
    guard generation != null else { return Err(InstallerError.Failed(kind: "installed-loader", message: "the payload names no generation")) }
    boot_dir.mkdir()
    let cmdline = installed_loader.loader_cmdline(installed_loader.LoaderTarget(root_partuuid:, generation: generation.id))
    fp"{boot_dir}/{installed_loader.live_loader_name}".write(efi.efi_bundle(stub.read_bytes()?, kernel.read_bytes()?, cmdline)?)
  }

  installed_disk.write_out(mount_point)
}

# Compare the receipt of the generation now on the root partition with the manifest's.
proc verify_installed_receipt(root: Path, manifest: payload.PayloadManifest) -> Result[Str] {
  let mount_point = p"/mnt/target"
  mount_point.mkdir()
  linux.mount(root.bytes(), mount_point, fstype: "ext4", options: ["ro"])
  defer linux.umount(mount_point)

  let installed = hash.sha256(mount_point / installed_activation.installed_receipt_path)?.hex()

  if installed != manifest.receipt_sha256 {
    phase.phase_emit(.Receipt, .Failed, 0, {bytes: 0, sha256: installed, expected: manifest.receipt_sha256})
    return Err(InstallerError.Failed(kind: "receipt-mismatch", message: f"installed generation receipt {installed} is not {manifest.receipt_sha256}"))
  }

  installed
}

# Retain the installed generation as the current one of a new activation record, which later activations fall back to.
proc retain_generation(directory: Path, state: Path, root: Path, parts: DiskParts, manifest: payload.PayloadManifest, medium: Path, generation: activation.GenerationReceipt) {
  let generations = installed_activation.create_generations_directory(state)?
  let root_image = if manifest.pack != null { medium } else { fp"{generations}/root.ext4" }
  if manifest.pack == null {
    root_image.write(b"")
    payload.payload_copy_image(medium, root_image, manifest.image_bytes)
    fs.fsync(root_image)
  }
  let state_format = installed_activation.receipt_state_format((root / installed_activation.installed_receipt_path).read_bytes()?, "the installed generation")?
  let admission = installed_activation.publish_generation(generations, generation, directory / payload.payload_efi_kernel_path, root_image, state_format, take_root: true)?
  # Updates start from this copy, so a difference has to stop the installation, not a later update.
  guard admission.disk_sha256 == manifest.image_sha256 else {
    return Err(InstallerError.Failed(kind: "image-mismatch", message: f"the kept image {admission.disk_sha256} is not {manifest.image_sha256}"))
  }
  activation.activation_install(generations, generation, activation.AdmissionPolicy(revision: 1, images: [admission]))
  let slot = installed_activation.Slot(device: parts.root, partuuid: parts.identities.root_a, bytes: disk_layout.extent_bytes(parts.layout.root_a))
  installed_activation.record_slot(generations, slot, generation.id)
}

# Format the state partition as XFS, short of its end by the space a later LUKS2 conversion needs, and seed it from the installed root.
proc mount_empty_state(parts: DiskParts) -> Result[Path, Error] {
  let size = disk_layout.extent_bytes(parts.layout.state) - installed_state.state_reserved_tail_bytes
  let formatted = process.run(process.command_argv(
    p"/usr/bin/mkfs.xfs",
    ["mkfs.xfs", "-q", "-f", "-L", installed_state.state_partition_name, "-d", f"size={size}", parts.state],
    p"/",
  ))?
  guard formatted.ok else {
    return Err(InstallerError.Failed(kind: "state-format", message: f"mkfs.xfs failed on {parts.state}"))
  }

  let state = p"/mnt/state"
  state.mkdir()
  linux.mount(parts.state.bytes(), state, fstype: "xfs")
  state
}

proc write_state(directory: Path, parts: DiskParts, manifest: payload.PayloadManifest, medium: Path, answers: Answers, generation: activation.GenerationReceipt?, state: Path) {
  let root = p"/mnt/target"
  root.mkdir()
  linux.mount(parts.root.bytes(), root, fstype: "ext4", options: ["ro"])
  defer linux.umount(root)
  if answers.zone != null and ! time_zone.is_zone(root, answers.zone)? { fail "chosen time zone is missing from the installed image" }
  if answers.password != null and ! desktop_account.has_desktop(root)? { fail "the installed image has no desktop account" }
  if generation != null {
    retain_generation(directory, state, root, parts, manifest, medium, generation)
  }
  state_seed.seed_state(root, state, answers.document, answers.password, answers.zone, answers.boot_hooks)
  installed_disk.write_out(state)
}

proc prepare_partitions(disk: Path, parts: DiskParts) {
  let partition_started = time.monotonic()?
  wait_for(parts.esp)
  wait_for(parts.swap)
  wait_for(parts.root)
  wait_for(parts.state)
  linux.mkswap(parts.swap)
  installed_disk.flush_device(parts.swap)
  let partition_ms = elapsed_ms(partition_started)?
  phase.phase_emit(.Partition, .Passed, partition_ms, {bytes: fp"/sys/block/{disk.name}/size".read_text()?.trim() as Int * SECTOR_BYTES, sha256: "", expected: ""})
}

# Grow the root only after independent, flushed readback. The ESP format runs beside the image write.
proc write_generation(directory: Path, disk: Path, parts: DiskParts, manifest: payload.PayloadManifest, medium: Path, answers: Answers, mounted: Path?) {
  phase.phase_write_line(phase.phase_root_copy_start)
  let esp_started = time.monotonic()?
  let esp_format = spawn process.command_argv(p"/usr/bin/mkfs.vfat", ["mkfs.vfat", "-n", "LAPUTA_ESP", parts.esp], p"/", {})?

  let image_started = time.monotonic()?
  let copied = try {
    payload.payload_copy_image(medium, parts.root, manifest.image_bytes)
    installed_disk.flush_device(parts.root)?
    payload.payload_verify_image(parts.root, manifest.image_bytes, manifest.image_sha256)?
  }

  let esp_status = wait esp_format?
  let image_sha256 = copied?
  phase.phase_emit(.Image, .Passed, elapsed_ms(image_started)?, {bytes: manifest.image_bytes, sha256: image_sha256, expected: manifest.image_sha256})

  guard esp_status.ok else {
    return Err(InstallerError.Failed(kind: "esp-format", message: "mkfs.vfat failed"))
  }

  let generation = payload_generation(directory, manifest)?
  install_kernel_to_esp(directory, parts.esp, parts.identities.root_a, generation)
  installed_disk.flush_device(parts.esp)
  phase.phase_emit(.Esp, .Passed, elapsed_ms(esp_started)?, {bytes: 0, sha256: "", expected: ""})

  let grow_started = time.monotonic()?
  let grown = process.run(process.command_argv(p"/usr/bin/resize2fs", ["resize2fs", parts.root], p"/", {}))?

  guard grown.ok else {
    return Err(InstallerError.Failed(kind: "grow", message: f"resize2fs failed on {parts.root}"))
  }

  installed_disk.flush_device(parts.root)
  phase.phase_emit(.Grow, .Passed, elapsed_ms(grow_started)?, {bytes: fp"/sys/block/{disk.name}/{parts.root.name}/size".read_text()?.trim() as Int * SECTOR_BYTES, sha256: "", expected: ""})

  let receipt_started = time.monotonic()?
  let receipt = verify_installed_receipt(parts.root, manifest)?
  phase.phase_emit(.Receipt, .Passed, elapsed_ms(receipt_started)?, {bytes: 0, sha256: receipt, expected: manifest.receipt_sha256})

  let state_started = time.monotonic()?
  if mounted != null {
    write_state(directory, parts, manifest, medium, answers, generation, mounted)
  } else {
    let state = mount_empty_state(parts)?
    defer linux.umount(state)
    write_state(directory, parts, manifest, medium, answers, generation, state)
  }
  phase.phase_emit(.State, .Passed, elapsed_ms(state_started)?, {bytes: disk_layout.extent_bytes(parts.layout.state), sha256: "", expected: ""})
}

# Invalidate the partition table, so a failed install is never mistaken for a finished one, and report a failure to do so.
proc discard_partition_table(disk: Path) {
  let sectors = fp"/sys/block/{disk.name}/size".read_text()?.trim() as Int

  match disk_layout.invalidate_partition_table(disk, sectors) {
    Ok(_) => {}
    Err(problem) => phase.phase_report_failure(f"setup-laputa: could not invalidate the partition table of {disk}: {problem.message}")
  }
}

# The packed Server image is the only base for Desktop. No previous generation or network is needed.
proc packed_inputs(selected: InstallerPayload, medium: Path) -> Result[List[payload.Partition], Error] {
  let source = payload.Partition(device: medium, directory: selected.directory, manifest: selected.manifest)
  let root = fp"{PAYLOAD_DIR}"
  let server = installer_payload(root, installation_profile.Server)?
  let primary = installer_medium(p"/sys/block", root, server)?
  let inputs = if selected.partuuid == server.partuuid { [source] } else {
    [payload.Partition(device: primary, directory: server.directory, manifest: server.manifest), source]
  }
  var base: List[update_pack.FileDigest] = []
  for part in inputs {
    payload.verify_partition(part)
    payload.check_partition_recipe(part, base)
    base = payload.partition_outputs(part)?[..2]
  }
  guard installer_medium(p"/sys/block", root, server)? == primary and installer_medium(p"/sys/block", root, selected)? == medium else {
    fail "installer medium changed after verifying the packs"
  }
  inputs
}

proc deploy_packs(inputs: List[payload.Partition], disk: Path, parts: DiskParts, answers: Answers, started: Int) {
  let state = mount_empty_state(parts)?
  defer linux.umount(state)
  restore_and_write(inputs, disk, parts, answers, started, state)
}

# Close the temporary directory handle before its caller unmounts XFS.
proc restore_and_write(inputs: List[payload.Partition], disk: Path, parts: DiskParts, answers: Answers, started: Int, state: Path) {
  # Drain filesystem formatting before the proof observes reconstruction writes.
  installed_disk.flush_device(parts.state)
  phase.phase_write_line(phase.phase_reconstruction_start)
  let scratch = fs.tempdir_in(state)?
  let work = scratch.host_path()?
  var base: update_pack.Release? = null
  if inputs.len() == 2 {
    base = payload.restore_partition(inputs[0], work / "server", null)?
  }
  let manifest = inputs[-1].manifest
  let directory = work / "chosen"
  let release = payload.restore_partition(inputs[-1], directory, base)?
  if base != null { (work / "server").remove() }
  phase.phase_emit(.Medium, .Passed, elapsed_ms(started)?, {bytes: manifest.image_bytes, sha256: manifest.image_sha256, expected: manifest.image_sha256})
  write_generation(directory, disk, parts, manifest, release.root, answers, state)
}

proc deploy_raw(directory: Path, disk: Path, parts: DiskParts, manifest: payload.PayloadManifest, medium: Path, answers: Answers) {
  let medium_hash = spawn process.command_argv(
    p"/bin/xsh",
    ["xsh", "/usr/lib/laputa-installer/verify-medium.xsh", "--", medium, f"{manifest.image_bytes}", manifest.image_sha256],
    p"/",
  )?

  let written = try { write_generation(directory, disk, parts, manifest, medium, answers, null)? }
  let medium_status = wait medium_hash?
  written?
  guard medium_status.ok else {
    return Err(InstallerError.Failed(kind: "medium-mismatch", message: "the install medium does not match its manifest"))
  }
}

proc install_generation(selected: InstallerPayload, disk: Path, ci: Bool, medium: Path, answers: Answers) {
  let manifest = selected.manifest
  let started = time.monotonic()?
  let packs: List[payload.Partition] = if manifest.pack != null { packed_inputs(selected, medium)? } else {
    check_medium_state_format(medium, manifest)
    []
  }
  let parts = wipe_and_partition(disk, ci, manifest.image_bytes)?
  let written = try {
    prepare_partitions(disk, parts)
    if packs.is_empty() {
      deploy_raw(selected.directory, disk, parts, manifest, medium, answers)
    } else {
      deploy_packs(packs, disk, parts, answers, started)
    }
    installed_disk.flush_device(parts.state)
  }
  if let Err(problem) = written {
    discard_partition_table(disk)
    return Err(problem)
  }
  let finalized = try { linux.write_partition_table(disk, disk_layout.final_partition_table(parts.layout, parts.identities))? }

  match finalized {
    Ok(_) => {}
    Err(problem) => {
      discard_partition_table(disk)
      return Err(problem)
    }
  }

  phase.phase_emit(.Complete, .Passed, elapsed_ms(started)?, {bytes: manifest.image_bytes, sha256: manifest.image_sha256, expected: manifest.image_sha256})
}

# Refuse a medium whose generation expects another state format than the installer seeds, before any disk is touched.
proc check_medium_state_format(medium: Path, manifest: payload.PayloadManifest) {
  let mount_point = p"/mnt/medium"
  mount_point.mkdir()
  linux.mount(medium.bytes(), mount_point, fstype: "ext4", options: ["ro"])
  defer linux.umount(mount_point)
  let receipt = (mount_point / installed_activation.installed_receipt_path).read_bytes()?
  let actual = receipt.sha256().hex()
  guard actual == manifest.receipt_sha256 else {
    return Err(InstallerError.Failed(kind: "receipt-mismatch", message: f"the medium's generation receipt {actual} is not {manifest.receipt_sha256}"))
  }
  let _ = installed_activation.receipt_state_format(receipt, "the generation on this medium")?
}

# The password hash for the desktop user and the time zone, or null for a system without a desktop or without zones. An unattended install asks nothing and leaves the desktop without a password and at UTC.
proc desktop_answers(medium: Path, auto: Bool) -> Result[DesktopAnswers, Error] {
  let mount_point = p"/mnt/medium"
  mount_point.mkdir()
  linux.mount(medium.bytes(), mount_point, fstype: "ext4", options: ["ro"])
  let answers = try { ask_for_desktop(mount_point, auto)? }
  linux.umount(mount_point)
  answers
}

proc ask_for_desktop(root: Path, auto: Bool) -> Result[DesktopAnswers, Error] {
  return Ok({password: null, zone: null}) unless desktop_account.has_desktop(root)?
  let zones = time_zone.has_zones(root)?
  if auto {
    phase.phase_write_line("The desktop gets no password, so it can't be locked. Set one with: doas passwd laputa")
    if zones {
      phase.phase_write_line("The clock shows UTC. Set a time zone with: doas ln -sf /usr/share/zoneinfo/Europe/Berlin /etc/localtime")
    }
    return Ok({password: null, zone: null})
  }

  Ok({password: desktop_account.ask_password()?, zone: if zones { time_zone.ask_zone(root)? } else { null }})
}

proc install_to_disk(disk: Path, ci: Bool, auto: Bool, document: Str?, selected: InstallerPayload, medium: Path) {
  require_file(p"/usr/bin/mkfs.vfat")
  require_file(p"/usr/bin/resize2fs")
  require_file(p"/usr/bin/mkfs.xfs")
  let manifest = selected.manifest
  if ! auto { let _ = target_layout(disk, ci, manifest.image_bytes)? }
  let desktop = if manifest.pack != null { ask_for_desktop(selected.directory, auto)? } else { desktop_answers(medium, auto)? }
  let answers = Answers(document:, password: desktop.password, zone: desktop.zone, boot_hooks: if ci { PROOF_BOOT_HOOKS } else { null })
  guard installer_medium(p"/sys/block", fp"{PAYLOAD_DIR}", selected)? == medium else {
    return Err(InstallerError.Failed(kind: "payload", message: "installer medium changed during setup"))
  }
  phase.phase_write_line(f"Installing Laputa {manifest.profile} to {disk}")
  install_generation(selected, disk, ci, medium, answers)
  phase.phase_write_line("Laputa install complete. Remove installer media before booting the target disk.")
}

# The first-boot document to apply: the named file, or the one the medium was built with. It is parsed before any disk is touched.
proc first_boot_document(source: Path?) -> Result[Str?, Error] {
  let chosen = source ?? FIRST_BOOT_DOCUMENT
  return Ok(null) when source == null and ! chosen.exists()

  let document = chosen.read_text()?
  let _ = first_boot.parse(document)?
  Ok(document)
}

proc run_installer(argv: List[Str]) {
  var ci = false
  var auto = false
  var erase = false
  var disk_text = ""
  var document_source: Path? = null
  var profile: installation_profile.InstallerProfile? = null
  var index = 0

  while index < argv.len() {
    let arg = argv[index]

    if arg == "--help" {
      usage()
      return
    } else if arg == "--ci" {
      ci = true
      auto = true
    } else if arg == "--auto" {
      auto = true
    } else if arg == "--erase" {
      erase = true
    } else if arg == "--disk" {
      index += 1

      if index >= argv.len() or argv[index] == "" or argv[index].starts_with("--") {
        return Err(InstallerError.Failed(kind: "usage", message: "--disk requires a device"))
      }

      disk_text = argv[index]
    } else if arg == "--first-boot" {
      index += 1

      if index >= argv.len() or argv[index] == "" or argv[index].starts_with("--") {
        return Err(InstallerError.Failed(kind: "usage", message: "--first-boot requires a file"))
      }

      document_source = fp"{argv[index]}"
    } else if arg == "--profile" {
      if profile != null {
        return Err(InstallerError.Failed(kind: "usage", message: "--profile may only be passed once"))
      }
      index += 1
      if index >= argv.len() or argv[index].starts_with("--") or argv[index] == "" {
        return Err(InstallerError.Failed(kind: "usage", message: "--profile requires server or desktop"))
      }
      let value = argv[index]
      profile = installation_profile.installation_profile_parse(value) ?? {|_|
        return Err(InstallerError.Failed(kind: "usage", message: f"invalid profile {value}"))
      }
    } else {
      return Err(InstallerError.Failed(kind: "usage", message: f"unknown argument {arg}"))
    }

    index += 1
  }

  let root = fp"{PAYLOAD_DIR}"
  if profile == null and ! (root / "payload.json").exists()? and ! auto {
    phase.phase_write_text("Install profile (server or desktop): ")
    profile = installation_profile.installation_profile_parse(io.stdin_line()?.trim())?
  }
  let selected = installer_payload(root, profile)?
  let medium = installer_medium(p"/sys/block", root, selected)?
  let document = first_boot_document(document_source)?
  let disks = list_disks()?

  if disks.is_empty() {
    return Err(InstallerError.Failed(kind: "no-disks", message: "no installable disks found"))
  }

  print_disks(disks)

  if ci and disk_text == "" and disk_selection.ci_target_installed(p"/sys/block", [candidate.device for candidate in disks]) {
    phase.phase_write_line("Laputa CI target already installed.")
    return
  }

  let requested = if disk_text == "" { null } else { fp"{disk_text}".resolve()? }
  let disk = target_disk(disks, requested, auto, erase)?
  install_to_disk(disk, ci, auto, document, selected, medium)
}

## The installer entry point.
export proc main(...argv: List[Str]) [fs, process, time, env, error, io] -> Result[Unit, Error] {
  let outcome = try {
    env ({XSH_LINUX_REAL: "1"}) {
      run_installer(argv)?
    }
  }

  match outcome {
    Ok(_) => {}
    Err(problem) => {
      phase.phase_report_failure(f"setup-laputa: {problem.message}")
      return Err(problem)
    }
  }
}
