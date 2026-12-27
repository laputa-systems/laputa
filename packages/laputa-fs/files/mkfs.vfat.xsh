#!/bin/xsh
##! XSH module `mkfs.vfat` package and build operations.
error FatToolError = Failed(kind: Str, message: Str)

pure ceil_div(value: Int, divisor: Int) -> Int {
  (value + divisor - 1) / divisor
}

proc repeated_byte(value: Int, count: Int) -> Result[Bytes] {
  var index = 0

  let items = collect {
    while index < count {
      yield value
      index += 1
    }
  }

  bytes.from_ints(items)?
}

proc fixed_text(text: Str, width: Int) -> Result[Bytes] {
  let raw = bytes.from_text(text)

  return raw[..width] when raw.len() >= width

  bytes.concat([raw, repeated_byte(32, width - raw.len())?])
}

pure total_sectors(size: Int) -> Int {
  size / 512
}

pure sectors_per_cluster(sectors: Int) -> Int {
  guard sectors >= 65536 else {
    return 1
  }

  return 4 when sectors < 262144

  return 8 when sectors < 524288

  16
}

proc fat16_sectors(sectors: Int, spc: Int, reserved: Int, fats: Int, root_dir_sectors: Int) [error] -> Int {
  var fat_sectors = 1
  var too_small = 0

  loop {
    let data_sectors = sectors - reserved - root_dir_sectors - fats * fat_sectors
    let clusters = data_sectors / spc
    let needed = ceil_div((clusters + 2) * 2, 512)

    # One more sector of table can take the last cluster that needed it. The larger table still holds every cluster, and the smaller one doesn't.
    return fat_sectors when needed == fat_sectors or needed == too_small

    too_small = fat_sectors when needed > fat_sectors
    fat_sectors = needed
  }
}

proc boot_sector(label: Str, sectors: Int, spc: Int, fat_sectors: Int, serial: Int) -> Result[Bytes] {
  let total16 = if sectors <= 65535 { sectors } else { 0 }
  let total32 = if sectors > 65535 { sectors } else { 0 }

  var boot = bytes.concat(
    [
      bytes.from_ints([235, 60, 144])?,
      fixed_text("mkfs.xsh", 8)?,
      bytes.pack_le(512, 2)?,
      bytes.from_ints([spc])?,
      bytes.pack_le(1, 2)?,
      bytes.from_ints([2])?,
      bytes.pack_le(512, 2)?,
      bytes.pack_le(total16, 2)?,
      bytes.from_ints([248])?,
      bytes.pack_le(fat_sectors, 2)?,
      bytes.pack_le(32, 2)?,
      bytes.pack_le(64, 2)?,
      bytes.pack_le(0, 4)?,
      bytes.pack_le(total32, 4)?,
      bytes.from_ints([128, 0, 41])?,
      bytes.pack_le(serial, 4)?,
      fixed_text(label, 11)?,
      fixed_text("FAT16", 8)?,
    ],
  )

  boot = bytes.concat([boot, bytes.zero(510 - boot.len())?, bytes.from_ints([85, 170])?])
  boot
}

proc image_size(image: Path) -> Result[Int] {
  let size = image.metadata()?.size

  return size when size > 0

  let sectors_path = fp"/sys/class/block/{image.name}/size"

  return sectors_path.read_text()?.trim() as Int * 512 when sectors_path.exists()

  size
}

proc format_fat16(image: Path, label: Str) {
  let size = image_size(image)?

  if size < 2MiB {
    return Err(FatToolError.Failed(kind: "too-small", message: "FAT16 image must be at least 2MiB"))
  }

  if size % 512 != 0 {
    return Err(FatToolError.Failed(kind: "bad-size", message: "FAT image size must be a multiple of 512 bytes"))
  }

  let sectors = total_sectors(size)
  let spc = sectors_per_cluster(sectors)
  let root_dir_sectors = 32
  let fat_sectors = fat16_sectors(sectors, spc, 1, 2, root_dir_sectors)
  let data_sectors = sectors - 1 - root_dir_sectors - 2 * fat_sectors
  let clusters = data_sectors / spc

  if clusters < 4085 or clusters >= 65525 {
    return Err(
      FatToolError.Failed(kind: "unsupported-size", message: "native mkfs.vfat currently supports FAT16-sized images"),
    )
  }

  let entry = fs.stat(image)?
  if entry.kind == "file" {
    image.truncate(0)?
    image.truncate(size)?
  } else {
    let cleared = bytes.zero_at(image, 0, size)?
    let _ = cleared
  }
  let boot_written = bytes.write_at(image, 0, boot_sector(label, sectors, spc, fat_sectors, 387344745)?)?
  let fat_offset = 512
  let fat_len = fat_sectors * 512
  let fat = bytes.concat([bytes.from_ints([248, 255, 255, 255])?, bytes.zero(fat_len - 4)?])
  let fat0_written = bytes.write_at(image, fat_offset, fat)?
  let fat1_written = bytes.write_at(image, fat_offset + fat_len, fat)?
  let _ = [boot_written, fat0_written, fat1_written]
}

type MkfsVfatOptions = {label: Str, fat_bits: Str, image: List[Str]}

proc main(...argv: List[Str]) [fs, error] {
  let opts: MkfsVfatOptions = cli.applet(
    argv,
    {
      label: {
        form: "-n LABEL",
        default: "NO NAME",
      },
      fat_bits: {
        form: "-F BITS",
        default: "",
      },
      image: {
        form: "...IMAGE",
      },
    },
  )?

  if opts.image.len() != 1 {
    return Err(FatToolError.Failed(kind: "usage", message: "usage: mkfs.vfat [-n LABEL] [-F 16] IMAGE"))
  }

  if opts.fat_bits not in ["", "16"] {
    return Err(FatToolError.Failed(kind: "unsupported-type", message: f"native mkfs.vfat makes FAT16 only, not FAT{opts.fat_bits}"))
  }

  format_fat16(fp"{opts.image[0]}", opts.label)
}
