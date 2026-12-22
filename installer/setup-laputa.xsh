##! Laputa target installer: partition a disk and deploy the profile's composed generation image to its root partition.
use disk_selection
use installer.rootfs_size
use payload
use phase
use system.efi
use system.image as system_image

error InstallerError = Failed(kind: Str, message: Str)

## The sector bounds of the target's ESP, swap, and root partitions.
export type Layout = {esp_start: Int, esp_end: Int, swap_start: Int, swap_end: Int, root_start: Int, root_end: Int}

## One GPT partition entry the installer writes.
export type PartitionEntry = {index: Int, start: Int, end: Int, size: Int, type: Str, uuid: Str, name: Str}

## The GPT partition table the installer writes to a target disk.
export type PartitionTable = {id: Str, label: Str, sector_size: Int, partitions: List[PartitionEntry]}

type DiskParts = {esp: Path, swap: Path, root: Path, layout: Layout}

const ESP_TYPE = "C12A7328-F81F-11D2-BA4B-00A0C93EC93B"
const SWAP_TYPE = "0657FD6D-A4AB-43C4-84E5-0933C84B4F4F"
const LINUX_TYPE = "0FC63DAF-8483-4772-8E79-3D69D8477DE4"
const INCOMPLETE_ROOT_PARTUUID = "44444444-4444-4444-4444-444444444444"
const ROOT_PARTITION_NAME = "LAPUTA_ROOT"
const ROOT_PARTUUID_SOURCE = "/proc/sys/kernel/random/uuid"
const PAYLOAD_DIR = "/usr/share/laputa-installer"
const SECTOR_BYTES = 512
const COPY_CHUNK_BYTES = 4194304

pure ceil_div(value: Int, divisor: Int) -> Int {
  (value + divisor - 1) / divisor
}

pure align_up(value: Int, alignment: Int) -> Int {
  ceil_div(value, alignment) * alignment
}

pure is_disk_name(name: Str) -> Bool {
  ! name.starts_with("loop") and ! name.starts_with("ram") and ! name.starts_with("dm-")
}

# A fresh kernel-generated root PARTUUID for this target disk. The placeholder and the image's fixed identity are rejected so no installed target can share either.
proc new_root_partuuid() -> Result[Str, Error] {
  let source = fp"{ROOT_PARTUUID_SOURCE}"
  guard source.exists() else {
    return Err(InstallerError.Failed(kind: "random-source", message: f"{source} is missing"))
  }

  let generated = source.read_text()?.trim().lower()
  guard generated != "" else {
    return Err(InstallerError.Failed(kind: "root-partuuid", message: f"{source} is empty"))
  }

  guard generated != INCOMPLETE_ROOT_PARTUUID else {
    return Err(InstallerError.Failed(kind: "root-partuuid", message: f"{source} returned the incomplete placeholder"))
  }

  guard generated != system_image.image_root_partuuid() else {
    return Err(InstallerError.Failed(kind: "root-partuuid", message: f"{source} returned the image root PARTUUID"))
  }

  generated
}

pure partition_path(disk: Path, index: Int) -> Path {
  let name = disk.name

  return fp"{disk}p{index}" when name.starts_with("nvme") or name.starts_with("mmcblk")

  fp"{disk}{index}"
}

proc usage() {
  phase.phase_write_line("usage: setup-laputa [--auto] [--ci] [--disk DEV]")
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

  return 16MiB unless path_value.exists()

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
  let swap_bytes = if ci { 8MiB } else { linux.meminfo()?.total * 2 }
  let esp_sectors = ceil_div(esp_bytes, 512) |> align_up(_, 2048)
  let swap_sectors = ceil_div(swap_bytes, 512) |> align_up(_, 2048)
  let first = 2048
  let esp_start = first
  let esp_end = esp_start + esp_sectors - 1
  let swap_start = align_up(esp_end + 1, 2048)
  let swap_end = swap_start + swap_sectors - 1
  let root_start = align_up(swap_end + 1, 2048)
  let root_sectors = rootfs_size.ext4_partition_sectors(total_sectors - 2048 - root_start + 1)
  let root_end = root_start + root_sectors - 1

  if root_sectors * SECTOR_BYTES < image_bytes or root_end <= root_start {
    return Err(InstallerError.Failed(kind: "disk-too-small", message: f"{disk} is too small for Laputa"))
  }

  let layout = Layout(esp_start:, esp_end:, swap_start:, swap_end:, root_start:, root_end:)
  linux.write_partition_table(disk, partition_table(layout, INCOMPLETE_ROOT_PARTUUID, "LAPUTA_ROOT_INCOMPLETE"))
  DiskParts(esp: partition_path(disk, 1), swap: partition_path(disk, 2), root: partition_path(disk, 3), layout:)
}

# The GPT for LAYOUT. The root entry carries the identity the system boots by only in the final table; until then it carries a placeholder, so a disk whose install was interrupted never answers to the target root's PARTUUID.
pure partition_table(layout: Layout, root_uuid: Str, root_name: Str) -> PartitionTable {
  {
    id: "11111111-2222-3333-4444-555555555555",
    label: "gpt",
    sector_size: SECTOR_BYTES,
    partitions: [
      {index: 1, start: layout.esp_start, end: layout.esp_end, size: layout.esp_end - layout.esp_start + 1, type: ESP_TYPE, uuid: "11111111-1111-1111-1111-111111111111", name: "LAPUTA_ESP"},
      {index: 2, start: layout.swap_start, end: layout.swap_end, size: layout.swap_end - layout.swap_start + 1, type: SWAP_TYPE, uuid: "22222222-2222-2222-2222-222222222222", name: "LAPUTA_SWAP"},
      {index: 3, start: layout.root_start, end: layout.root_end, size: layout.root_end - layout.root_start + 1, type: LINUX_TYPE, uuid: root_uuid, name: root_name},
    ],
  }
}

## The final target partition table for LAYOUT, with its root entry named and addressed by ROOT_PARTUUID.
export pure final_partition_table(layout: Layout, root_partuuid: Str) -> PartitionTable {
  partition_table(layout, root_partuuid, ROOT_PARTITION_NAME)
}

## The command line that names ROOT_PARTUUID as the installed x86_64 loader's root.
export pure installed_loader_cmdline(root_partuuid: Str) -> Str {
  f"root=PARTUUID={root_partuuid}"
}

## Bundle STUB and KERNEL for an installed target whose root has ROOT_PARTUUID.
export proc installed_loader_bundle(stub: Bytes, kernel: Bytes, root_partuuid: Str) [error] -> Result[Bytes, Error] {
  efi.efi_bundle(stub, kernel, installed_loader_cmdline(root_partuuid))
}

proc elapsed_ms(since: Int) -> Result[Int, Error] {
  (time.monotonic()? - since) / 1000000
}

proc install_kernel_to_esp(esp: Path, root_partuuid: Str) {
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
    boot_dir.mkdir()
    fp"{boot_dir}/BOOTX64.EFI".write(installed_loader_bundle(stub.read_bytes()?, kernel.read_bytes()?, root_partuuid)?)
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

# Put the generation on the freshly partitioned disk: the image, the ESP, the grown filesystem and its receipt. The ESP format runs beside the image write.
proc write_generation(disk: Path, parts: DiskParts, manifest: payload.PayloadManifest, medium: Path, root_partuuid: Str) {
  let partition_started = time.monotonic()?
  wait_for(parts.esp)
  wait_for(parts.swap)
  wait_for(parts.root)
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

  install_kernel_to_esp(parts.esp, root_partuuid)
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
proc install_generation(disk: Path, ci: Bool, manifest: payload.PayloadManifest, medium: Path) {
  let started = time.monotonic()?
  let root_partuuid = new_root_partuuid()?
  let parts = wipe_and_partition(disk, ci, manifest.image_bytes)?
  let medium_hash = spawn process.command_argv(
    p"/bin/xsh",
    ["xsh", "/usr/lib/laputa-installer/verify-medium.xsh", "--", medium, f"{manifest.image_bytes}", manifest.image_sha256],
    p"/",
  )?

  let written = try { write_generation(disk, parts, manifest, medium, root_partuuid)? }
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

  let finalized = try { linux.write_partition_table(disk, final_partition_table(parts.layout, root_partuuid))? }

  match finalized {
    Ok(_) => {}
    Err(problem) => {
      discard_partition_table(disk)
      return Err(problem)
    }
  }

  phase.phase_emit(.Complete, .Passed, elapsed_ms(started)?, {bytes: manifest.image_bytes, sha256: manifest.image_sha256, expected: manifest.image_sha256})
}

proc install_to_disk(disk: Path, ci: Bool) {
  require_file(p"/usr/bin/mkfs.vfat")
  require_file(p"/usr/bin/resize2fs")
  let manifest = payload.payload_read(fp"{PAYLOAD_DIR}/payload.json")?
  let medium = disk_selection.partition_device(p"/sys/block", payload.payload_image_partuuid())?
  phase.phase_write_line(f"Installing Laputa {manifest.profile} to {disk}")
  install_generation(disk, ci, manifest, medium)
  phase.phase_write_line("Laputa install complete. Remove installer media before booting the target disk.")
}

proc run_installer(argv: List[Str]) {
  var ci = false
  var auto = false
  var disk_text = ""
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
    } else {
      return Err(InstallerError.Failed(kind: "usage", message: f"unknown argument {arg}"))
    }

    index += 1
  }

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

  install_to_disk(disk, ci)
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
