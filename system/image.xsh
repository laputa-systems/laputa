##! Deterministic ext4 sizing and atomic GPT disk construction for Laputa generations.
use installer.rootfs_size

## Image-construction failures retained at the narrow image boundary.
export error ImageError = Failed : InvalidData

const sector_size = 512

const root_start_lba = 2048

## The name of the partition that holds a VM's writable state. The maintained profile's state hook mounts it in place of the second disk.
export const vm_state_label = "LAPUTA_VM_STATE"

## Return the fixed root partition UUID shared by the image GPT and the x86_64 disk image loader command line.
export pure image_root_partuuid() -> Str {
  "33333333-3333-3333-3333-333333333333"
}

## Return the kernel command line that selects the image root by its fixed PARTUUID.
export pure image_root_cmdline() -> Str {
  f"root=PARTUUID={image_root_partuuid()}"
}

## Calculate a graphical rootfs size from used bytes, rounded to MiB with a 256-MiB floor and grown past a final ext4 group too small for its metadata.
export pure rootfs_size_bytes(used_bytes: Int) -> Int {
  let raw = used_bytes + used_bytes / 4 + 64MiB
  let mib = 1MiB
  let required_mib = (raw + mib - 1) / mib
  let floored_mib = if required_mib < 256 { 256 } else { required_mib }

  rootfs_size.ext4_growable_mib(floored_mib) * mib
}

## Sum regular-file payload bytes in a verified immutable generation before allocating its ext4 image.
export proc image_generation_used_bytes(root: Path) [fs, error] -> Result[Int, Error] {
  if ! root.exists() or ! root.is_dir() {
    return Err(ImageError.Failed(f"generation root is missing or not a directory: {root}"))
  }

  var total = 0
  for entry in fs.walk(root, hidden: true) {
    if entry.kind == "file" {
      total += entry.size
    }
  }

  total
}

## Resolve a nonempty regular kernel file from its profile-declared relative manifest path.
export proc image_kernel_source(root: Path, kernel_path: Path) [fs, error] -> Result[Path, Error] {
  let relative = kernel_path.display()

  if relative == "" or relative.starts_with("/") or ".." in relative.split("/") {
    return Err(ImageError.Failed(f"kernel manifest path must be relative: {relative}"))
  }

  let source = fp"{root}/{relative}"
  if ! source.exists() or ! source.is_file() or source.metadata()?.size <= 0 {
    return Err(ImageError.Failed(f"kernel manifest path is missing or empty: {relative}"))
  }

  source
}

## Build an ext4 root filesystem from an immutable generation through the native XSH formatter and publish it only after validation.
export proc image_write_rootfs(generation_root: Path, formatter: Path, output: Path) [fs, process, error] {
  let target_size = image_generation_used_bytes(generation_root)? |> rootfs_size_bytes(_)
  output.parent.mkdir()
  atomically replace output as temporary {
    temporary.write(b"")
    temporary.truncate(target_size)

    let xsh = p"/bin/xsh"
    let status = process.run(
      process.command_argv(
        xsh,
        [
          "xsh",
          formatter,
          "--",
          "-q",
          "-O",
          "^64bit,^metadata_csum",
          "-E",
          "no_copy_xattrs",
          "-L",
          "LAPUTA_ROOT",
          "-d",
          generation_root,
          temporary,
        ],
      ),
    )?

    if ! status.ok or temporary.metadata()?.size != target_size {
      return Err(ImageError.Failed(f"native ext4 formatter failed for {output}"))
    }

    fs.fsync(temporary)
  }
}

## Replace an exact byte range inside an immutable byte value.
export proc image_put_bytes(data: Bytes, offset: Int, replacement: Bytes) [error] -> Result[Bytes, Error] {
  bytes.concat(
    [
      data[..offset],
      replacement,
      data[offset + replacement.len()..],
    ],
  )
}

## Encode an unsigned little-endian integer at an exact byte range.
export proc image_put_le(data: Bytes, offset: Int, value: Int, width: Int) [error] -> Result[Bytes, Error] {
  image_put_bytes(data, offset, bytes.pack_le(value, width)?)
}

proc gpt_name(name: Str) -> Result[Bytes] {
  let raw = bytes.from_text(name)
  var parts = [bytes.zero(0)?]
  var index = 0
  while index < raw.len() and index < 36 {
    parts += [bytes.from_ints([bytes.unpack_le(raw, 1, offset: index)?, 0])?]
    index += 1
  }

  let encoded = bytes.concat(parts)
  bytes.concat([encoded, bytes.zero(72 - encoded.len())?])
}

## Encode one 128-byte GPT partition entry.
export proc image_gpt_entry(
  type_guid: Bytes,
  part_guid: Bytes,
  start_lba: Int,
  end_lba: Int,
  name: Str,
) [error] -> Result[Bytes, Error] {
  var entry = bytes.zero(128)?
  entry = image_put_bytes(entry, 0, type_guid)?
  entry = image_put_bytes(entry, 16, part_guid)?
  entry = image_put_le(entry, 32, start_lba, 8)?
  entry = image_put_le(entry, 40, end_lba, 8)?
  image_put_bytes(entry, 56, gpt_name(name)?)
}

## Construct a protective MBR covering the complete disk.
export proc protective_mbr(total_sectors: Int) [error] -> Result[Bytes, Error] {
  guard total_sectors > 1 else {
    return Err(ImageError.Failed("GPT disk needs at least two sectors"))
  }

  var sector = bytes.zero(sector_size)?
  sector = image_put_bytes(sector, 447, bytes.from_ints([0, 2, 0])?)?
  sector = image_put_bytes(sector, 450, bytes.from_ints([238])?)?
  sector = image_put_bytes(sector, 451, bytes.from_ints([255, 255, 255])?)?
  sector = image_put_le(sector, 454, 1, 4)?
  sector = image_put_le(sector, 458, total_sectors - 1, 4)?
  image_put_bytes(sector, 510, bytes.from_ints([85, 170])?)
}

## Construct one GPT header with a correct header checksum.
export proc image_gpt_header(
  current_lba: Int,
  backup_lba: Int,
  first_usable: Int,
  last_usable: Int,
  disk_guid: Bytes,
  entries_lba: Int,
  entry_count: Int,
  entry_size: Int,
  entries_crc: Int,
) [error] -> Result[Bytes, Error] {
  var header = bytes.zero(sector_size)?
  header = image_put_bytes(header, 0, bytes.from_text("EFI PART"))?
  header = image_put_le(header, 8, 65536, 4)?
  header = image_put_le(header, 12, 92, 4)?
  header = image_put_le(header, 24, current_lba, 8)?
  header = image_put_le(header, 32, backup_lba, 8)?
  header = image_put_le(header, 40, first_usable, 8)?
  header = image_put_le(header, 48, last_usable, 8)?
  header = image_put_bytes(header, 56, disk_guid)?
  header = image_put_le(header, 72, entries_lba, 8)?
  header = image_put_le(header, 80, entry_count, 4)?
  header = image_put_le(header, 84, entry_size, 4)?
  header = image_put_le(header, 88, entries_crc, 4)?
  image_put_le(header, 16, hash.crc32(header[..92]), 4)
}

## Return the Linux filesystem partition type GUID in GPT byte order.
export proc image_linux_partition_type_guid() [error] -> Result[Bytes, Error] {
  bytes.from_ints([175, 61, 198, 15, 131, 132, 114, 71, 142, 121, 61, 105, 216, 71, 125, 228])
}

## Return the root partition GUID in GPT byte order.
export proc root_partition_guid() [error] -> Result[Bytes, Error] {
  bytes.from_ints([51, 51, 51, 51, 51, 51, 51, 51, 51, 51, 51, 51, 51, 51, 51, 51])
}

## Return the EFI system partition type GUID in GPT byte order.
export proc image_esp_partition_type_guid() [error] -> Result[Bytes, Error] {
  bytes.from_ints([40, 115, 42, 193, 31, 248, 210, 17, 186, 75, 0, 160, 201, 62, 201, 59])
}

## Return the ESP partition GUID in GPT byte order, the one the installer gives the installed ESP.
export proc esp_partition_guid() [error] -> Result[Bytes, Error] {
  bytes.from_ints([17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17])
}

## Return the state partition GUID in GPT byte order.
export proc state_partition_guid() [error] -> Result[Bytes, Error] {
  bytes.from_ints([68, 68, 68, 68, 68, 68, 68, 68, 68, 68, 68, 68, 68, 68, 68, 68])
}

## The root filesystem partition's byte range inside a GPT disk image.
export type RootPartition = {offset: Int, length: Int}

## Verify the GPT signatures, root GUID, partition bounds, and the ESP and state entries when there are any, before publication.
export proc verify_disk(image: Path, rootfs_bytes: Int? = null) [fs, error] -> Result[Unit, Error] {
  let metadata = image.metadata()?
  if let expected = rootfs_bytes {
    if metadata.size <= expected {
      return Err(ImageError.Failed(f"disk image is too small: {image}"))
    }
  }

  let mbr = bytes.read_at(image, 510, 2)?
  if mbr != bytes.from_ints([85, 170])? {
    return Err(ImageError.Failed(f"{image} has no protective MBR signature"))
  }

  let header = bytes.read_at(image, sector_size, 8)?
  if header != bytes.from_text("EFI PART") {
    return Err(ImageError.Failed(f"{image} has no GPT header signature"))
  }

  let entry = bytes.read_at(image, 2 * sector_size, 128)?
  let guid = entry[16..32]
  if guid != root_partition_guid()? {
    return Err(ImageError.Failed(f"{image} root partition GUID does not match {image_root_partuuid()}"))
  }

  let start = bytes.unpack_le(entry, 8, offset: 32)?
  let end = bytes.unpack_le(entry, 8, offset: 40)?
  let too_small = if let expected = rootfs_bytes { (end - start + 1) * sector_size < expected } else { false }
  if start != root_start_lba or end < start or (end + 1) * sector_size > metadata.size or too_small {
    return Err(ImageError.Failed(f"{image} has invalid root partition bounds"))
  }

  let esp = bytes.read_at(image, 2 * sector_size + 128, 128)?
  return when esp == bytes.zero(128)?

  let esp_start = bytes.unpack_le(esp, 8, offset: 32)?
  let esp_end = bytes.unpack_le(esp, 8, offset: 40)?
  if esp[..16] != image_esp_partition_type_guid()? or esp[16..32] != esp_partition_guid()? or esp_start <= end or esp_end < esp_start or (esp_end + 1) * sector_size > metadata.size {
    return Err(ImageError.Failed(f"{image} has an invalid ESP entry"))
  }

  let state = bytes.read_at(image, 2 * sector_size + 256, 128)?
  return when state == bytes.zero(128)?

  let state_start = bytes.unpack_le(state, 8, offset: 32)?
  let state_end = bytes.unpack_le(state, 8, offset: 40)?
  if state[..16] != image_linux_partition_type_guid()? or state[16..32] != state_partition_guid()? or state_start <= esp_end or state_end < state_start or (state_end + 1) * sector_size > metadata.size {
    return Err(ImageError.Failed(f"{image} has an invalid state entry"))
  }
}

## Read the root filesystem partition's byte range from a verified GPT disk image.
export proc root_partition(disk: Path) [fs, error] -> Result[RootPartition, Error] {
  verify_disk(disk)?
  let entry = bytes.read_at(disk, 2 * sector_size, 128)?
  let start = bytes.unpack_le(entry, 8, offset: 32)?
  let end = bytes.unpack_le(entry, 8, offset: 40)?
  Ok({offset: start * sector_size, length: (end - start + 1) * sector_size})
}

## Copy LENGTH bytes from SOURCE at SOURCE_OFFSET to DEST at DEST_OFFSET, skipping holes the source reports. The destination range must already be zero.
export proc copy_sparse_range(
  source: Path,
  dest: Path,
  source_offset: Int,
  dest_offset: Int,
  length: Int,
) [fs, error] -> Result[Unit, Error] {
  if length <= 0 {
    return Ok()
  }
  let source_end = source_offset + length
  let ranges = fs.data_ranges(source)?
  for range in ranges {
    let start = if range.offset < source_offset { source_offset } else { range.offset }
    let range_end = range.offset + range.length
    let end = if range_end > source_end { source_end } else { range_end }
    if end <= start {
      continue
    }
    let _ = bytes.copy_file(
      source,
      dest,
      source_offset: start,
      dest_offset: dest_offset + (start - source_offset),
      length: end - start,
      create: false,
      truncate: false,
    )?
  }
  Ok()
}

## How many bytes extract_root_partition writes for a verified disk image: the root partition without its holes.
export proc root_partition_data(disk: Path) [fs, error] -> Result[Int, Error] {
  let partition = root_partition(disk)?
  let end = partition.offset + partition.length
  var total = 0
  for range in fs.data_ranges(disk)? {
    let first = if range.offset < partition.offset { partition.offset } else { range.offset }
    let range_end = range.offset + range.length
    let last = if range_end > end { end } else { range_end }
    total += last - first when last > first
  }
  total
}

## Extract the root filesystem partition bytes of a verified disk image to OUTPUT.
export proc extract_root_partition(disk: Path, output: Path) [fs, error] -> Result[Unit, Error] {
  let partition = root_partition(disk)?
  output.parent().mkdir()
  atomically replace output as temporary {
    temporary.write(b"")
    temporary.truncate(partition.length)
    copy_sparse_range(disk, temporary, partition.offset, 0, partition.length)
    fs.fsync(temporary)
  }
  Ok()
}

## Write and fully verify a GPT disk in a sibling temporary path before atomic publication. With ESP, a FAT image, the disk gets an EFI system partition after the root; with STATE as well, an ext4 image, a state partition after that. The disk size is a multiple of SIZE_UNIT bytes.
export proc write_disk(
  rootfs: Path,
  image: Path,
  esp: Path? = null,
  state: Path? = null,
  size_unit = 512,
) [fs, error] -> Result[Unit, Error] {
  let rootfs_bytes = rootfs.metadata()?.size
  if rootfs_bytes <= 0 or rootfs_bytes % sector_size != 0 {
    return Err(ImageError.Failed(f"rootfs must be nonempty and sector aligned: {rootfs}"))
  }

  let esp_bytes = if esp == null { 0 } else { esp.metadata()?.size }
  if esp_bytes % sector_size != 0 {
    return Err(ImageError.Failed("ESP image must be sector aligned"))
  }

  let state_bytes = if state == null { 0 } else { state.metadata()?.size }
  if state_bytes % sector_size != 0 or (state_bytes > 0 and esp_bytes == 0) {
    return Err(ImageError.Failed("a state image must be sector aligned and needs an ESP before it"))
  }

  if size_unit <= 0 or size_unit % sector_size != 0 {
    return Err(ImageError.Failed(f"disk size unit must be whole sectors: {size_unit}"))
  }

  let rootfs_sectors = rootfs_bytes / sector_size
  let esp_sectors = esp_bytes / sector_size
  let entry_count = 128
  let entry_size = 128
  let entry_sectors = 32
  let root_end = root_start_lba + rootfs_sectors - 1
  let esp_start = (root_end + root_start_lba) / root_start_lba * root_start_lba
  let esp_end = esp_start + esp_sectors - 1
  let state_start = (esp_end + root_start_lba) / root_start_lba * root_start_lba
  let state_end = state_start + state_bytes / sector_size - 1
  let last_end = if state_bytes == 0 { esp_end } else { state_end }
  let least_sectors = if esp_sectors == 0 { rootfs_sectors + 65536 } else { last_end + 1 + 65536 - root_start_lba }
  let unit_sectors = size_unit / sector_size
  let total_sectors = (least_sectors + unit_sectors - 1) / unit_sectors * unit_sectors
  let first_usable = 2 + entry_sectors
  let last_usable = total_sectors - entry_sectors - 2
  if root_end > last_usable or last_end > last_usable {
    return Err(ImageError.Failed("root filesystem does not fit GPT disk layout"))
  }

  let partitions = [image_gpt_entry(image_linux_partition_type_guid()?, root_partition_guid()?, root_start_lba, root_end, "LAPUTA_ROOT")?]
  let with_esp = if esp_sectors == 0 { partitions } else {
    [@partitions, image_gpt_entry(image_esp_partition_type_guid()?, esp_partition_guid()?, esp_start, esp_end, "LAPUTA_ESP")?]
  }
  let entries_used = if state_bytes == 0 { with_esp } else {
    [@with_esp, image_gpt_entry(image_linux_partition_type_guid()?, state_partition_guid()?, state_start, state_end, vm_state_label)?]
  }

  let backup_entries_lba = total_sectors - entry_sectors - 1
  image.parent.mkdir()
  atomically replace image as tmp {
    tmp.write(b"")
    tmp.truncate(total_sectors * sector_size)
    let entries = bytes.concat([@entries_used, bytes.zero(entry_count * entry_size - entries_used.len() * entry_size)?])
    let entries_crc = hash.crc32(entries)
    let disk_guid = bytes.zero(16)?
    let primary_header = image_gpt_header(
      1,
      total_sectors - 1,
      first_usable,
      last_usable,
      disk_guid,
      2,
      entry_count,
      entry_size,
      entries_crc,
    )?
    let backup_header = image_gpt_header(
      total_sectors - 1,
      1,
      first_usable,
      last_usable,
      disk_guid,
      backup_entries_lba,
      entry_count,
      entry_size,
      entries_crc,
    )?
    let _ = bytes.write_at(tmp, 0, protective_mbr(total_sectors)?)?
    let _ = bytes.write_at(tmp, sector_size, primary_header)?
    let _ = bytes.write_at(tmp, 2 * sector_size, entries)?
    let _ = bytes.write_at(tmp, backup_entries_lba * sector_size, entries)?
    let _ = bytes.write_at(tmp, (total_sectors - 1) * sector_size, backup_header)?
    copy_sparse_range(rootfs, tmp, 0, root_start_lba * sector_size, rootfs_bytes)
    if esp != null {
      copy_sparse_range(esp, tmp, 0, esp_start * sector_size, esp_bytes)
    }
    if state != null {
      copy_sparse_range(state, tmp, 0, state_start * sector_size, state_bytes)
    }
    fs.fsync(tmp)
    verify_disk(tmp, rootfs_bytes)
  }
  verify_disk(image, rootfs_bytes)
}
