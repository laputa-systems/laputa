##! Find the blocks that hold each regular file of an ext4 image.

## The image is damaged, or has a feature that mkfs.ext4.xsh never writes.
export error Ext4Error = Unsupported(message: Str)

## The only block size mkfs.ext4.xsh writes.
export const block_bytes = 4096

const root_inode = 2
const pointers = 1024
const direct = 12
const filetype_feature = 2
const kind_unit = 0o10000
const regular = 0o100000
const directory = 0o040000
const ext4_magic = 61267

## One regular file and the image block of each of its blocks, with 0 for a hole.
export type FileBlocks = {path: Str, size: Int, blocks: List[Int]}

type Layout = {image: Path, blocks: Int, inodes_per_group: Int, inode_bytes: Int, tables: List[Int]}
type Entry = {inode: Int, name: Str}

## Filesystem usage in the image, independent of holes in the host file.
export type Usage = {logical_bytes: Int, allocated_bytes: Int}

pure le(data: Bytes, width: Int, offset: Int) -> Result[Int, Error] {
  bytes.unpack_le(data, width, offset: offset as UInt)
}

proc layout(image: Path) -> Result[Layout, Error] {
  let super = bytes.read_at(image, 1024, 1024)?
  guard le(super, 2, 56)? == ext4_magic and le(super, 4, 24)? == 2 and le(super, 4, 96)? == filetype_feature else {
    return Err(Ext4Error.Unsupported(f"{image} is not an ext4 image that mkfs.ext4.xsh wrote"))
  }
  let blocks = le(super, 4, 4)?
  let per_group = le(super, 4, 32)?
  guard blocks > 0 and per_group > 0 else { return Err(Ext4Error.Unsupported("invalid ext4 group dimensions")) }
  let groups = (blocks + per_group - 1) / per_group
  let descriptors = bytes.read_at(image, block_bytes, groups * 32)?
  let tables = [le(descriptors, 4, group * 32 + 8)? for group in range(groups)]
  Layout(image:, blocks:, inodes_per_group: le(super, 4, 40)?, inode_bytes: le(super, 2, 88)?, tables:)
}

proc read_block(of: Layout, block: Int) -> Result[Bytes, Error] {
  guard block > 0 and block < of.blocks else { return Err(Ext4Error.Unsupported(f"block {block} is outside {of.image}")) }
  bytes.read_at(of.image, (block * block_bytes) as UInt, block_bytes)?
}

proc read_inode(of: Layout, inode: Int) -> Result[Bytes, Error] {
  let group = (inode - 1) / of.inodes_per_group
  guard inode > 0 and group < of.tables.len() else { return Err(Ext4Error.Unsupported(f"inode {inode} is outside {of.image}")) }
  let offset = of.tables[group] * block_bytes + (inode - 1) % of.inodes_per_group * of.inode_bytes
  bytes.read_at(of.image, offset as UInt, of.inode_bytes)?
}

# The first COUNT blocks below BLOCK, which is DEPTH levels of pointers above the data.
proc below(of: Layout, block: Int, depth: Int, count: Int) -> Result[List[Int], Error] {
  return Ok([block]) when depth == 0
  return Ok([0 for _ in range(count)]) when block == 0
  let table = read_block(of, block)?
  if depth == 1 {
    return Ok([le(table, 4, index * 4)? for index in range(count)])
  }
  let span = if depth == 2 { pointers } else { pointers * pointers }
  var found: List[Int] = []
  var index = 0
  while found.len() < count {
    let left = count - found.len()
    found += below(of, le(table, 4, index * 4)?, depth - 1, if left < span { left } else { span })?
    index += 1
  }
  found
}

pure inode_size(inode: Bytes) -> Result[Int, Error] {
  le(inode, 4, 4)? + le(inode, 4, 108)? * 4GiB
}

proc inode_blocks(of: Layout, inode: Bytes) -> Result[List[Int], Error] {
  let count = (inode_size(inode)? + block_bytes - 1) / block_bytes
  guard count <= of.blocks else { return Err(Ext4Error.Unsupported(f"{of.image} has a file larger than itself")) }
  var found: List[Int] = []
  for slot in range(direct + 3) {
    let left = count - found.len()
    break when left == 0
    let depth = if slot < direct { 0 } else { slot - direct + 1 }
    let span = match depth {
      0 => 1
      1 => pointers
      2 => pointers * pointers
      else => pointers * pointers * pointers
    }
    found += below(of, le(inode, 4, 40 + slot * 4)?, depth, if left < span { left } else { span })?
  }
  found
}

proc directory_entries(of: Layout, inode: Bytes) -> Result[List[Entry], Error] {
  var entries: List[Entry] = []
  for block in inode_blocks(of, inode)? {
    let data = read_block(of, block)?
    var offset = 0
    while offset < block_bytes {
      let length = le(data, 2, offset + 4)?
      guard length >= 8 else { return Err(Ext4Error.Unsupported(f"{of.image} has a damaged directory")) }
      let number = le(data, 4, offset)?
      let name = data[offset + 8..offset + 8 + le(data, 1, offset + 6)?]
      entries += [Entry(inode: number, name: name as Str)] when number != 0 and name != b"." and name != b".."
      offset += length
    }
  }
  entries
}

## Account for all allocated ext4 blocks, including metadata and directories.
export proc usage(image: Path) [fs, error] -> Result[Usage, Error] {
  let of = layout(image)?
  let free = le(bytes.read_at(image, 1024, 1024)?, 4, 12)?
  guard free <= of.blocks and of.blocks * block_bytes == image.metadata()?.size else {
    return Err(Ext4Error.Unsupported(f"{image} has inconsistent ext4 block counts"))
  }
  Usage(logical_bytes: of.blocks * block_bytes, allocated_bytes: (of.blocks - free) * block_bytes)
}

## Read a bounded portion of a regular file without mounting the filesystem.
export proc read_file(image: Path, file: FileBlocks, offset: Int, length: Int) [fs, error] -> Result[Bytes, Error] {
  guard offset >= 0 and offset <= file.size and length >= 0 and length <= file.size - offset else {
    return Err(Ext4Error.Unsupported(f"range outside {file.path}"))
  }
  var chunks: List[Bytes] = []
  var pos = offset
  while pos < offset + length {
    let index = pos / block_bytes
    let block = file.blocks[index]
    let start = pos % block_bytes
    var count = 1
    while (index + count) * block_bytes < offset + length and file.blocks[index + count] == (if block == 0 { 0 } else { block + count }) {
      count += 1
    }
    let available = count * block_bytes - start
    let remaining = offset + length - pos
    let size = if remaining < available { remaining } else { available }
    chunks += [if block == 0 { bytes.zero(size)? } else { bytes.read_at(image, (block * block_bytes + start) as UInt, size)? }]
    pos += size
  }
  bytes.concat(chunks)
}

## List every regular file of IMAGE in path order.
export proc file_blocks(image: Path) [fs, error] -> Result[List[FileBlocks], Error] {
  let of = layout(image)?
  var pending = [Entry(inode: root_inode, name: "")]
  var files: List[FileBlocks] = []
  while ! pending.is_empty() {
    var next: List[Entry] = []
    for item in pending {
      let inode = read_inode(of, item.inode)?
      let kind = le(inode, 2, 0)? / kind_unit * kind_unit
      if kind == directory {
        next += [Entry(inode: entry.inode, name: f"{item.name}/{entry.name}") for entry in directory_entries(of, inode)?]
      } else if kind == regular {
        files += [FileBlocks(path: item.name, size: inode_size(inode)?, blocks: inode_blocks(of, inode)?)]
      }
    }
    pending = next
  }
  files |> sort-by .path
}
