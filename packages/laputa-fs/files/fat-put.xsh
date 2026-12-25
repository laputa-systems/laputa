#!/bin/xsh
##! XSH module `fat-put` package and build operations.
error FatPutError = Failed(kind: Str, message: Str)

proc ceil_div(value: Int, divisor: Int) [error] -> Int {
  (value + divisor - 1) / divisor
}

proc le16(value: Int) -> Result[Bytes] {
  bytes.pack_le(value, 2)?
}

proc le32(value: Int) -> Result[Bytes] {
  bytes.pack_le(value, 4)?
}

proc fixed_name(name: Str) -> Result[Bytes] {
  let raw = bytes.from_text(name)

  return Err(FatPutError.Failed(kind: "name-too-long", message: name)) when raw.len() > 11

  bytes.concat([raw, bytes.zero(11 - raw.len())?])
}

proc dir_entry(name: Str, attr: Int, cluster: Int, size: Int) -> Result[Bytes] {
  bytes.concat(
    [
      fixed_name(name)?,
      bytes.from_ints([attr])?,
      bytes.zero(8)?,
      le16(cluster / 65536 % 65536)?,
      le16(0)?,
      le16(0)?,
      le16(cluster % 65536)?,
      le32(size)?,
    ],
  )
}

proc dir_block(self_cluster: Int, parent_cluster: Int, entries: List[Bytes], cluster_size: Int) -> Result[Bytes] {
  var parts = [dir_entry(".          ", 16, self_cluster, 0)?, dir_entry("..         ", 16, parent_cluster, 0)?]
  parts += entries
  bytes.concat([bytes.concat(parts), bytes.zero(cluster_size - bytes.concat(parts).len())?])
}

proc set_fat(image: Path, fat_offset: Int, fat_sectors: Int, cluster: Int, value: Int) {
  let encoded = le16(value)?
  let first = bytes.write_at(image, fat_offset + cluster * 2, encoded)?
  let second = bytes.write_at(image, fat_offset + fat_sectors * 512 + cluster * 2, encoded)?
  let _ = [first, second]
}

proc write_cluster(image: Path, data_offset: Int, cluster: Int, data: Bytes, cluster_size: Int) {
  let written = bytes.write_at(
    image,
    data_offset + (cluster - 2) * cluster_size,
    bytes.concat([data, bytes.zero(cluster_size - data.len())?]),
  )?

  let _ = written
}

type FatPutFile = {name: Str, data: Bytes, first_cluster: Int, clusters: Int}

pure fat_name(path_value: Str) -> Result[Str] {
  let parts = path_value.split("/")
  if parts.len() != 3 or parts[0] != "EFI" or parts[1] != "BOOT" {
    return Err(FatPutError.Failed(kind: "unsupported-path", message: path_value))
  }

  let filename = parts[2].upper()
  guard rx"^[A-Z0-9_-]{1,8}(\.[A-Z0-9_-]{1,3})?$".matches(filename) else {
    return Err(FatPutError.Failed(kind: "unsupported-name", message: f"{parts[2]} is not an 8.3 name of letters, digits, _ and -"))
  }

  let components = filename.split(".")
  let extension = if components.len() == 2 { components[1] } else { "" }
  Ok(components[0] + " ".repeat(8 - components[0].byte_len())? + extension + " ".repeat(3 - extension.byte_len())?)
}

type FatPutOptions = {operands: List[Str]}

proc main(...argv: List[Str]) [fs, error] {
  let opts: FatPutOptions = cli.applet(argv, {operands: {form: "...ARG"}})?
  if opts.operands.len() < 3 or opts.operands.len() % 2 != 1 {
    return Err(
      FatPutError.Failed(kind: "usage", message: "usage: fat-put IMAGE SOURCE EFI/BOOT/NAME [SOURCE EFI/BOOT/NAME ...]"),
    )
  }

  let image = fp"{opts.operands[0]}"
  let boot = bytes.read_at(image, 0, 512)?
  let bytes_per_sector = bytes.unpack_le(boot, 2, offset: 11)?
  let sectors_per_cluster = bytes.unpack_le(boot, 1, offset: 13)?
  let reserved = bytes.unpack_le(boot, 2, offset: 14)?
  let fats = bytes.unpack_le(boot, 1, offset: 16)?
  let root_entries = bytes.unpack_le(boot, 2, offset: 17)?
  let fat_sectors = bytes.unpack_le(boot, 2, offset: 22)?

  if bytes_per_sector != 512 or fats != 2 {
    return Err(
      FatPutError.Failed(kind: "unsupported-fat", message: "only 512-byte-sector FAT16 with two FATs is supported"),
    )
  }

  let cluster_size = sectors_per_cluster * 512
  let fat_offset = reserved * 512

  if bytes.unpack_le(bytes.read_at(image, fat_offset + 4, 2)?, 2)? != 0 {
    return Err(FatPutError.Failed(kind: "image-in-use", message: f"{image} already holds files; make the filesystem again"))
  }
  let root_offset = (reserved + fats * fat_sectors) * 512
  let root_size = root_entries * 32
  let data_offset = root_offset + root_size
  let efi_cluster = 2
  let boot_cluster = 3
  var next_cluster = 4
  var files: List[FatPutFile] = []

  for pair in range((opts.operands.len() - 1) / 2) {
    let source = fp"{opts.operands[1 + pair * 2]}"
    let destination = opts.operands[2 + pair * 2]
    let name = fat_name(destination)?
    if name in [file.name for file in files] {
      return Err(FatPutError.Failed(kind: "duplicate-name", message: destination))
    }
    let data = source.read_bytes()?
    let clusters = ceil_div(data.len(), cluster_size)
    files += [FatPutFile(name:, data:, first_cluster: if clusters == 0 { 0 } else { next_cluster }, clusters:)]
    next_cluster += clusters
  }

  if (files.len() + 2) * 32 > cluster_size {
    return Err(FatPutError.Failed(kind: "too-many-files", message: f"EFI/BOOT holds at most {cluster_size / 32 - 2} files"))
  }

  let short_sectors = bytes.unpack_le(boot, 2, offset: 19)?
  let total_sectors = if short_sectors == 0 { bytes.unpack_le(boot, 4, offset: 32)? } else { short_sectors }
  let data_end = 2 + (total_sectors * 512 - data_offset) / cluster_size
  let fat_end = fat_sectors * 256
  let end_cluster = if data_end < fat_end { data_end } else { fat_end }
  if next_cluster > end_cluster {
    return Err(
      FatPutError.Failed(
        kind: "image-full",
        message: f"the files need {next_cluster - 4} clusters and the image has {end_cluster - 4}",
      ),
    )
  }

  set_fat(image, fat_offset, fat_sectors, efi_cluster, 65535)
  set_fat(image, fat_offset, fat_sectors, boot_cluster, 65535)

  for file in files {
    var index = 0
    while index < file.clusters {
      let cluster = file.first_cluster + index
      let value = if index + 1 == file.clusters { 65535 } else { cluster + 1 }
      set_fat(image, fat_offset, fat_sectors, cluster, value)
      let chunk = file.data[index * cluster_size..(index + 1) * cluster_size]
      write_cluster(image, data_offset, cluster, chunk, cluster_size)
      index += 1
    }
  }

  let root = bytes.concat([dir_entry("EFI        ", 16, efi_cluster, 0)?, bytes.zero(root_size - 32)?])
  let root_written = bytes.write_at(image, root_offset, root)?
  let _ = root_written

  write_cluster(
    image,
    data_offset,
    efi_cluster,
    dir_block(efi_cluster, 0, [dir_entry("BOOT       ", 16, boot_cluster, 0)?], cluster_size)?,
    cluster_size,
  )

  let entries = [dir_entry(file.name, 32, file.first_cluster, file.data.len())? for file in files]
  write_cluster(
    image,
    data_offset,
    boot_cluster,
    dir_block(boot_cluster, efi_cluster, entries, cluster_size)?,
    cluster_size,
  )
}
