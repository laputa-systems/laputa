##! USB drives as disk images for a guest: partitioned drives, and one with exFAT, which no tool in the tree writes.
use system.image

const SECTOR = 512

## One partition: its name in the partition table, its size, and the image that fills it, or null for an empty one.
export type Part = {name: Str, mib: Int, content: Path?}

## Write a drive with PARTS to OUTPUT.
export proc write_drive(output: Path, parts: List[Part]) [fs, error] {
  var total = 4096
  for part in parts { total += part.mib * 2048 }
  output.write(b"")
  output.truncate(total * SECTOR)
  var start = 2048
  var entries: List[Bytes] = []
  for index in range(parts.len()) {
    let part = parts[index]
    let sectors = part.mib * 2048
    entries += [image.image_gpt_entry(image.image_linux_partition_type_guid()?, bytes.concat([bytes.zero(15)?, bytes.from_ints([index + 1])?]), start, start + sectors - 1, part.name)?]
    if let content = part.content { image.copy_sparse_range(content, output, 0, start * SECTOR, content.metadata()?.size) }
    start += sectors
  }
  let table = bytes.concat([@entries, bytes.zero((128 - entries.len()) * 128)?])
  let sum = hash.crc32(table)
  let guid = bytes.concat([bytes.zero(15)?, b"\x07"])
  let _ = bytes.write_at(output, 0, image.protective_mbr(total)?)?
  let _ = bytes.write_at(output, SECTOR, image.image_gpt_header(1, total - 1, 34, total - 34, guid, 2, 128, 128, sum)?)?
  let _ = bytes.write_at(output, 2 * SECTOR, table)?
  let _ = bytes.write_at(output, (total - 33) * SECTOR, table)?
  let _ = bytes.write_at(output, (total - 1) * SECTOR, image.image_gpt_header(total - 1, 1, 34, total - 34, guid, total - 33, 128, 128, sum)?)?
}

pure rotated_sum(data: Bytes, skipped: List[Int]) -> Int {
  var sum = 0
  for index in range(data.len()) {
    continue when index in skipped
    sum = (sum % 2 * 2147483648 + sum / 2 + (data.byte_at(index) ?? 0)) % 4294967296
  }
  sum
}

type Field = {at: Int, data: Bytes}

proc fields(size: Int, values: List[Field]) -> Result[Bytes, Error] {
  var block = bytes.zero(size)?
  for value in values { block = image.image_put_bytes(block, value.at, value.data)? }
  block
}

## Write an empty exFAT file system of MIB MiB to OUTPUT: 4 KiB clusters, of which the bitmap, the upper-case table and the root directory take one each.
export proc write_exfat(output: Path, mib: Int) [fs, error] {
  let sectors = mib * 2048
  let fat_sectors = (sectors / 8 * 4 / SECTOR + 8) / 8 * 8
  let heap = 24 + fat_sectors
  let clusters = (sectors - heap) / 8
  let boot = fields(SECTOR, [
    {at: 0, data: b"\xeb\x76\x90EXFAT   "},
    {at: 72, data: bytes.pack_le(sectors, 8)?},
    {at: 80, data: bytes.pack_le(24, 4)?},
    {at: 84, data: bytes.pack_le(fat_sectors, 4)?},
    {at: 88, data: bytes.pack_le(heap, 4)?},
    {at: 92, data: bytes.pack_le(clusters, 4)?},
    {at: 96, data: bytes.pack_le(4, 4)?},
    {at: 100, data: bytes.pack_le(305419896, 4)?},
    {at: 104, data: bytes.pack_le(256, 2)?},
    {at: 108, data: b"\x09\x03\x01\x80"},
    {at: 510, data: b"\x55\xaa"},
  ])?
  let extended = fields(SECTOR, [{at: 510, data: b"\x55\xaa"}])?
  let covered = bytes.concat([boot, @[extended for _ in range(8)], bytes.zero(2 * SECTOR)?])
  let sum = bytes.pack_le(rotated_sum(covered, [106, 107, 112]), 4)?
  let region = bytes.concat([covered, @[sum for _ in range(SECTOR / 4)]])
  let words = [65535, 97, @[letter for letter in range(65, 91)], 65535, 65413]
  let capitals = bytes.concat([bytes.pack_le(word, 2)? for word in words])
  let root = bytes.concat([
    fields(32, [{at: 0, data: b"\x81"}, {at: 20, data: bytes.pack_le(2, 4)?}, {at: 24, data: bytes.pack_le((clusters + 7) / 8, 8)?}])?,
    fields(32, [{at: 0, data: b"\x82"}, {at: 4, data: bytes.pack_le(rotated_sum(capitals, []), 4)?}, {at: 20, data: bytes.pack_le(3, 4)?}, {at: 24, data: bytes.pack_le(capitals.len(), 8)?}])?,
  ])
  output.write(b"")
  output.truncate(sectors * SECTOR)
  let _ = bytes.write_at(output, 0, bytes.concat([region, region]))?
  let _ = bytes.write_at(output, 24 * SECTOR, bytes.concat([b"\xf8\xff\xff\xff", @[b"\xff\xff\xff\xff" for _ in range(4)]]))?
  let _ = bytes.write_at(output, heap * SECTOR, b"\x07")?
  let _ = bytes.write_at(output, (heap + 8) * SECTOR, capitals)?
  let _ = bytes.write_at(output, (heap + 16) * SECTOR, root)?
}
