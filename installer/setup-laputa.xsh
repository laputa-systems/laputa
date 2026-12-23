##! Laputa target installer: partition a disk and deploy the profile's composed generation image to its root partition.
use disk_layout
use disk_selection
use payload
use phase
use state_seed
use system.activation
use system.efi
use system.first_boot
use system.image as system_image
use system.installed_activation
use system.installed_loader
use system.installed_state

error InstallerError = Failed(kind: Str, message: Str)

type DiskParts = {esp: Path, swap: Path, root: Path, state: Path, layout: disk_layout.Layout, identities: disk_layout.LayoutIdentities}

const ROOT_PARTUUID_SOURCE = "/proc/sys/kernel/random/uuid"
const PAYLOAD_DIR = "/usr/share/laputa-installer"
const SECTOR_BYTES = disk_layout.layout_sector_bytes
const FIRST_BOOT_DOCUMENT = p"/etc/laputa-installer/first-boot"
const state_block_bytes = 4096
const COPY_CHUNK_BYTES = 4194304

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
  phase.phase_write_line("usage: setup-laputa [--auto] [--ci] [--disk DEV] [--first-boot FILE]")
}

proc require_file(path_value: Path) {
  guard path_value.exists() else {
    return Err(InstallerError.Failed(kind: "missing-file", message: path_value.display()))
  }
}

proc list_disks() -> Result[List[Path]] {
  var blank = []
  var partitioned = []
  let devices = linux.block_devices()?

  for device in devices {
    if is_disk_name(device.name) {
      if device.partitioned {
        partitioned += [device.path]
      } else {
        blank += [device.path]
      }
    }
  }

  blank.extend(partitioned)
}

proc print_disks(disks: List[Path]) {
  phase.phase_write_line("Available disks:")

  for disk in disks {
    phase.phase_write_line(f"  {disk}")
  }
}

proc disk_has_partitions(disk: Path) -> Result[Bool] {
  for entry in fs.children(fp"/sys/block/{disk.name}")? {
    if entry.kind == "dir" and entry.name.starts_with(disk.name) and fp"/sys/block/{disk.name}/{entry.name}/partition".exists() {
      return true
    }
  }

  false
}

proc ci_default_disk(disks: List[Path]) -> Result[Path] {
  for disk in disks {
    guard disk_has_partitions(disk) else {
      return disk
    }
  }

  Err(InstallerError.Failed(kind: "no-blank-disk", message: "no blank CI install disk found"))
}

proc prompt_disk(default_disk: Path) [fs, process, error, io] -> Result[Path] {
  phase.phase_write_text(f"Install to disk [{default_disk}]: ")
  let answer = io.stdin_line()?
  let trimmed = answer.trim()

  return default_disk when trimmed == ""

  fp"{trimmed}"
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

proc wipe_and_partition(disk: Path, ci: Bool, image_bytes: Int) -> Result[DiskParts] {
  let sector_size = fp"/sys/block/{disk.name}/queue/logical_block_size".read_text()?.trim() as Int
  if sector_size != 512 {
    return Err(InstallerError.Failed(kind: "unsupported-sector-size", message: f"{disk} has {sector_size}-byte logical sectors; the installer lays out 512-byte sectors"))
  }

  let total_sectors = fp"/sys/block/{disk.name}/size".read_text()?.trim() as Int
  let esp_bytes = if ci { configured_ci_esp_bytes()? } else { 128MiB }
  let swap_bytes = if ci { disk_layout.ci_swap_bytes } else { linux.meminfo()?.total * 2 }
  let layout = disk_layout.disk_layout(total_sectors, esp_bytes, swap_bytes, image_bytes)?
  let identities = disk_layout.LayoutIdentities(root_a: new_partuuid()?, root_b: new_partuuid()?, state: new_partuuid()?)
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
proc payload_generation(manifest: payload.PayloadManifest) -> Result[activation.GenerationReceipt?, Error] {
  let kernel = fp"{PAYLOAD_DIR}/{payload.payload_efi_kernel_path}"
  if kernel.exists()? {
    Ok(installed_activation.installed_generation(manifest.receipt_sha256, hash.sha256(kernel)?.hex()))
  } else {
    Ok(null)
  }
}

proc install_kernel_to_esp(esp: Path, root_partuuid: Str, generation: activation.GenerationReceipt?) {
  let mount_point = p"/mnt/esp"
  mount_point.mkdir()
  linux.mount(esp.bytes(), mount_point, fstype: "vfat")
  defer linux.umount(mount_point)

  let boot_dir = fp"{mount_point}/EFI/BOOT"
  let bare = fp"{PAYLOAD_DIR}/esp/EFI/BOOT/BOOTAA64.EFI"
  let stub = fp"{PAYLOAD_DIR}/{payload.payload_efi_stub_path}"
  guard bare.exists() or stub.exists() else {
    return Err(InstallerError.Failed(kind: "installed-loader", message: f"payload has neither {bare} nor {stub}"))
  }

  if bare.exists() {
    fs.install(bare, fp"{boot_dir}/BOOTAA64.EFI", 0o644, parents: true, overwrite: true)
  } else {
    let kernel = fp"{PAYLOAD_DIR}/{payload.payload_efi_kernel_path}"
    require_file(kernel)
    guard generation != null else { return Err(InstallerError.Failed(kind: "installed-loader", message: "the payload names no generation")) }
    boot_dir.mkdir()
    let cmdline = installed_loader.loader_cmdline(installed_loader.LoaderTarget(root_partuuid:, generation: generation.id))
    fp"{boot_dir}/{installed_loader.live_loader_name}".write(efi.efi_bundle(stub.read_bytes()?, kernel.read_bytes()?, cmdline)?)
  }
}

# Compare the receipt of the generation now on the root partition with the manifest's.
proc verify_installed_receipt(root: Path, manifest: payload.PayloadManifest) -> Result[Str] {
  let mount_point = p"/mnt/target"
  mount_point.mkdir()
  linux.mount(root.bytes(), mount_point, fstype: "ext4", options: ["ro"])
  defer linux.umount(mount_point)

  let installed = hash.sha256(fp"{mount_point}/var/lib/laputa/generation.json")?.hex()

  if installed != manifest.receipt_sha256 {
    phase.phase_emit(.Receipt, .Failed, 0, {bytes: 0, sha256: installed, expected: manifest.receipt_sha256})
    return Err(InstallerError.Failed(kind: "receipt-mismatch", message: f"installed generation receipt {installed} is not {manifest.receipt_sha256}"))
  }

  installed
}

# Copy LENGTH bytes of the payload partition to the root partition. The source is a block device, which `bytes.copy_file` refuses, so the copy moves fixed chunks.
proc copy_image(medium: Path, root: Path, length: Int) {
  var offset = 0

  while offset < length {
    let want = if length - offset < COPY_CHUNK_BYTES { length - offset } else { COPY_CHUNK_BYTES }
    let block = bytes.read_at(medium, offset, want)?
    let written = bytes.write_at(root, offset, block, create: false)?

    guard block.len() == want and written == want else {
      return Err(InstallerError.Failed(kind: "image-copy", message: f"short copy at byte {offset} of {length}"))
    }

    offset += want
  }
}

# Retain the installed generation as the current one of a new activation record, which later activations fall back to.
proc retain_generation(state: Path, parts: DiskParts, manifest: payload.PayloadManifest, medium: Path, generation: activation.GenerationReceipt) {
  let generations = installed_activation.generations_directory(state)
  generations.mkdir()
  let root_image = fp"{generations}/root.ext4"
  root_image.write(b"")
  copy_image(medium, root_image, manifest.image_bytes)
  let admission = installed_activation.publish_generation(generations, generation, fp"{PAYLOAD_DIR}/{payload.payload_efi_kernel_path}", root_image)?
  root_image.remove()
  activation.activation_install(generations, generation, activation.AdmissionPolicy(revision: 1, images: [admission]))
  let slot = installed_activation.Slot(device: parts.root, partuuid: parts.identities.root_a, bytes: disk_layout.extent_bytes(parts.layout.root_a))
  installed_activation.record_slot(generations, slot, generation.id)
}

# Format the state partition with a journal, short of its end by the space a later LUKS2 conversion needs, and seed it from the installed root.
proc write_state(parts: DiskParts, manifest: payload.PayloadManifest, medium: Path, document: Str?, generation: activation.GenerationReceipt?) {
  let blocks = (disk_layout.extent_bytes(parts.layout.state) - installed_state.state_reserved_tail_bytes) / state_block_bytes
  let formatted = process.run(process.command_argv(
    p"/usr/bin/mke2fs",
    ["mke2fs", "-q", "-F", "-t", "ext4", "-b", f"{state_block_bytes}", "-L", installed_state.state_partition_name, parts.state, f"{blocks}"],
    p"/",
  ))?
  guard formatted.ok else {
    return Err(InstallerError.Failed(kind: "state-format", message: f"mke2fs failed on {parts.state}"))
  }

  let root = p"/mnt/target"
  let state = p"/mnt/state"
  root.mkdir()
  state.mkdir()
  linux.mount(parts.root.bytes(), root, fstype: "ext4", options: ["ro"])
  defer linux.umount(root)
  linux.mount(parts.state.bytes(), state, fstype: "ext4")
  defer linux.umount(state)
  if generation != null {
    retain_generation(state, parts, manifest, medium, generation)
  }
  state_seed.seed_state(root, state, document)
}

# Put the generation on the freshly partitioned disk: the image, the ESP, the grown filesystem, its receipt, and the state seeded from it. The ESP format runs beside the image write.
proc write_generation(disk: Path, parts: DiskParts, manifest: payload.PayloadManifest, medium: Path, document: Str?) {
  let partition_started = time.monotonic()?
  wait_for(parts.esp)
  wait_for(parts.swap)
  wait_for(parts.root)
  wait_for(parts.state)
  linux.mkswap(parts.swap)
  let partition_ms = elapsed_ms(partition_started)?
  phase.phase_emit(.Partition, .Passed, partition_ms, {bytes: fp"/sys/block/{disk.name}/size".read_text()?.trim() as Int * SECTOR_BYTES, sha256: "", expected: ""})

  let esp_started = time.monotonic()?
  let esp_format = spawn process.command_argv(p"/usr/bin/mkfs.vfat", ["mkfs.vfat", "-n", "LAPUTA_ESP", parts.esp], p"/", {})?

  let image_started = time.monotonic()?
  let copied = try {
    copy_image(medium, parts.root, manifest.image_bytes)
    linux.blockdev_flush(parts.root)
  }

  let esp_status = wait esp_format?
  copied?
  phase.phase_emit(.Image, .Passed, elapsed_ms(image_started)?, {bytes: manifest.image_bytes, sha256: "", expected: ""})

  guard esp_status.ok else {
    return Err(InstallerError.Failed(kind: "esp-format", message: "mkfs.vfat failed"))
  }

  let generation = payload_generation(manifest)?
  install_kernel_to_esp(parts.esp, parts.identities.root_a, generation)
  phase.phase_emit(.Esp, .Passed, elapsed_ms(esp_started)?, {bytes: 0, sha256: "", expected: ""})

  let grow_started = time.monotonic()?
  let grown = process.run(process.command_argv(p"/usr/bin/resize2fs", ["resize2fs", parts.root], p"/", {}))?

  guard grown.ok else {
    return Err(InstallerError.Failed(kind: "grow", message: f"resize2fs failed on {parts.root}"))
  }

  linux.blockdev_flush(parts.root)
  phase.phase_emit(.Grow, .Passed, elapsed_ms(grow_started)?, {bytes: fp"/sys/block/{disk.name}/{parts.root.name}/size".read_text()?.trim() as Int * SECTOR_BYTES, sha256: "", expected: ""})

  let receipt_started = time.monotonic()?
  let receipt = verify_installed_receipt(parts.root, manifest)?
  phase.phase_emit(.Receipt, .Passed, elapsed_ms(receipt_started)?, {bytes: 0, sha256: receipt, expected: manifest.receipt_sha256})

  let state_started = time.monotonic()?
  write_state(parts, manifest, medium, document, generation)
  phase.phase_emit(.State, .Passed, elapsed_ms(state_started)?, {bytes: disk_layout.extent_bytes(parts.layout.state), sha256: "", expected: ""})
}

# Invalidate both GPT headers, the primary at LBA 1 and the backup at the last LBA, so a failed install is never mistaken for a finished one. A failure to do so is reported, since the disk then still parses as partitioned.
proc discard_partition_table(disk: Path) {
  let sectors = fp"/sys/block/{disk.name}/size".read_text()?.trim() as Int
  let discarded = try {
    let _ = bytes.zero_at(disk, SECTOR_BYTES, SECTOR_BYTES)?
    let _ = bytes.zero_at(disk, (sectors - 1) * SECTOR_BYTES, SECTOR_BYTES)?
    linux.blockdev_flush(disk)
  }

  match discarded {
    Ok(_) => {}
    Err(problem) => phase.phase_report_failure(f"setup-laputa: could not invalidate the partition table of {disk}: {problem.message}")
  }
}

# Partition the disk, deploy the generation, and wait for the medium hash that ran beside it. Once the partition table is written, any failure invalidates it. The medium hash child is always waited for, so no child outlives a failure.
proc install_generation(disk: Path, ci: Bool, manifest: payload.PayloadManifest, medium: Path, document: Str?) {
  let started = time.monotonic()?
  let parts = wipe_and_partition(disk, ci, manifest.image_bytes)?
  let medium_hash = spawn process.command_argv(
    p"/bin/xsh",
    ["xsh", "/usr/lib/laputa-installer/verify-medium.xsh", "--", medium, f"{manifest.image_bytes}", manifest.image_sha256],
    p"/",
  )?

  let written = try { write_generation(disk, parts, manifest, medium, document)? }
  let medium_status = wait medium_hash?

  match written {
    Ok(_) => {}
    Err(problem) => {
      discard_partition_table(disk)
      return Err(problem)
    }
  }

  guard medium_status.ok else {
    discard_partition_table(disk)
    return Err(InstallerError.Failed(kind: "medium-mismatch", message: "the install medium does not match its manifest"))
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

proc install_to_disk(disk: Path, ci: Bool, document: Str?) {
  require_file(p"/usr/bin/mkfs.vfat")
  require_file(p"/usr/bin/resize2fs")
  require_file(p"/usr/bin/mke2fs")
  let manifest = payload.payload_read(fp"{PAYLOAD_DIR}/payload.json")?
  let medium = disk_selection.partition_device(p"/sys/block", payload.payload_image_partuuid())?
  phase.phase_write_line(f"Installing Laputa {manifest.profile} to {disk}")
  install_generation(disk, ci, manifest, medium, document)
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
  var disk_text = ""
  var document_source: Path? = null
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
    } else if arg == "--disk" {
      index += 1

      if index >= argv.len() {
        return Err(InstallerError.Failed(kind: "usage", message: "--disk requires a device"))
      }

      disk_text = argv[index]
    } else if arg == "--first-boot" {
      index += 1

      if index >= argv.len() {
        return Err(InstallerError.Failed(kind: "usage", message: "--first-boot requires a file"))
      }

      document_source = fp"{argv[index]}"
    } else {
      return Err(InstallerError.Failed(kind: "usage", message: f"unknown argument {arg}"))
    }

    index += 1
  }

  let document = first_boot_document(document_source)?
  let disks = list_disks()?

  if disks.is_empty() {
    return Err(InstallerError.Failed(kind: "no-disks", message: "no installable disks found"))
  }

  print_disks(disks)

  if ci and disk_text == "" and disk_selection.ci_target_installed(p"/sys/block", disks) {
    phase.phase_write_line("Laputa CI target already installed.")
    return
  }

  let disk = if disk_text != "" {
    fp"{disk_text}"
  } else if ci {
    ci_default_disk(disks)?
  } else if auto {
    disks[0]
  } else {
    prompt_disk(disks[0])?
  }

  install_to_disk(disk, ci, document)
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
