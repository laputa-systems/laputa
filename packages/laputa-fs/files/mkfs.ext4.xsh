#!/bin/xsh
##! XSH module `mkfs.ext4` package and build operations.
error Ext4ToolError = Failed(kind: Str, message: Str)

const BLOCK_SIZE = 4096
const BLOCKS_PER_GROUP = 32768
const INODES_PER_GROUP = 8192
const INODE_SIZE = 256
const INODE_TABLE_BLOCKS = 512
const FIXED_TIME = 1700000000

type ExtEntry = {
  rel: Str,
  parent: Str,
  name: Str,
  path: Path,
  kind: Str,
  mode: Int,
  uid: Int,
  gid: Int,
  mtime: Int,
  size: Int,
  target: Bytes,
  inode: Int,
}

type InodeOwner = {path: Str, uid: Int, gid: Int}

type ExtAlloc = {
  first: Int,
  count: Int,
  blocks: List[Int],
  single: Int,
  double: Int,
  indirects: List[Int],
  sectors: Int,
}

type AllocResult = {used: Map[Bool], next: Int, alloc: ExtAlloc}

type BlockResult = {used: Map[Bool], next: Int, block: Int}

type DirItem = {inode: Int, name: Str, kind: Str}

pure ceil_div(value: Int, divisor: Int) -> Int {
  return 0 when value == 0

  (value + divisor - 1) / divisor
}

pure align4(value: Int) -> Int {
  ceil_div(value, 4) * 4
}

pure min_int(left: Int, right: Int) -> Int {
  guard left >= right else {
    return left
  }

  right
}

proc bit_value(bit: Int) -> Int {
  var value = 1
  var index = 0

  while index < bit {
    value *= 2
    index += 1
  }

  value
}

proc put(data: Bytes, offset: Int, replacement: Bytes) [error] -> Result[Bytes] {
  bytes.concat(
    [
      data[..offset],
      replacement,
      data[offset + replacement.len()..],
    ],
  )
}

proc put_le(data: Bytes, offset: Int, value: Int, width: Int) -> Result[Bytes] {
  put(data, offset, bytes.pack_le(value, width)?)?
}

proc fixed_text(text: Str, width: Int) -> Result[Bytes] {
  let raw = bytes.from_text(text)

  return raw[..width] when raw.len() >= width

  bytes.concat([raw, bytes.zero(width - raw.len())?])
}

pure metadata_reserved(block: Int) -> Bool {
  block % BLOCKS_PER_GROUP < 4 + INODE_TABLE_BLOCKS
}

proc reserve_metadata_blocks(total_blocks: Int, groups: Int) -> Map[Bool] {
  let _ = [total_blocks, groups]
  map.empty()
}

proc collect_entries(root: Path, dir: Path, entries: List[ExtEntry]) -> Result[List[ExtEntry]] {
  var out = entries

  for child in fs.children(dir)? |> sort-by .path {
    continue when child.kind != "file" and child.kind != "dir" and child.kind != "symlink"
    let rel_path = child.path.strip_prefix(root)?
    let rel = rel_path.display().replace("\\", with: "/")
    let parent_raw = rel_path.parent().display().replace("\\", with: "/")
    let parent = if parent_raw == "." { "" } else { parent_raw }

    let target = if child.kind == "symlink" {
      bytes.from_text(child.path.readlink()?.display())
    } else {
      bytes.zero(0)?
    }

    out += [
      {
        rel,
        parent,
        name: child.name,
        path: child.path,
        kind: child.kind,
        mode: child.mode,
        uid: 0,
        gid: 0,
        mtime: FIXED_TIME,
        size: child.size,
        target,
        inode: 0,
      },
    ]

    if child.kind == "dir" {
      out = collect_entries(root, child.path, out)?
    }
  }

  out
}

proc apply_inode_owners(entries: List[ExtEntry], owners: List[InodeOwner]) -> Result[List[ExtEntry]] {
  guard owners.len() <= 3 else { fail "too many inode owners" }
  var seen: Set[Str] = set.empty()
  var result = entries
  for owner in owners {
    guard owner.uid >= 0 and owner.uid <= 65535 and owner.gid >= 0 and owner.gid <= 65535 else {
      fail "inode owner id is outside the ext4 supported range"
    }
    guard !owner.path.is_empty() and "\\" not in owner.path and owner.path not in seen else { fail "inode owner path is empty or duplicated" }
    for part in owner.path.split("/") {
      guard part != "" and part != "." and part != ".." else { fail "inode owner path is unsafe" }
    }
    seen = seen.add(owner.path)
    var found = false
    for index in range(result.len()) {
      if result[index].rel == owner.path {
        guard result[index].kind != "symlink" else { fail "inode owner path is a symlink" }
        result[index] = {...result[index], uid: owner.uid, gid: owner.gid}
        found = true
      }
    }
    guard found else { fail f"inode owner path is missing: {owner.path}" }
  }
  result
}

proc assign_inodes(entries: List[ExtEntry]) -> List[ExtEntry] {
  var index = 0

  let out = collect {
    for entry in entries |> sort-by .rel {
      yield {...entry, inode: 11 + index}
      index += 1
    }
  }

  out
}

proc inode_for(entries: List[ExtEntry], rel: Str) -> Int {
  return 2 when rel == ""

  for entry in entries {
    return entry.inode when entry.rel == rel
  }

  2
}

proc dir_links(entries: List[ExtEntry], rel: Str) -> Int {
  var links = 2

  for entry in entries {
    if entry.parent == rel and entry.kind == "dir" {
      links += 1
    }
  }

  links
}

proc dir_file_type(kind: Str) [error] -> Result[Int] {
  return 1 when kind == "file"

  return 2 when kind == "dir"

  return 7 when kind == "symlink"

  Err(Ext4ToolError.Failed(kind: "bad-dir-kind", message: kind))
}

proc dirent(item: DirItem, rec_len: Int) -> Result[Bytes] {
  let name = bytes.from_text(item.name)

  bytes.concat(
    [
      bytes.pack_le(item.inode, 4)?,
      bytes.pack_le(rec_len, 2)?,
      bytes.from_ints([name.len(), dir_file_type(item.kind)?])?,
      name,
      bytes.zero(rec_len - 8 - name.len())?,
    ],
  )
}

proc dir_items(entries: List[ExtEntry], rel: Str, self_inode: Int, parent_inode: Int) -> List[DirItem] {
  var items = [{inode: self_inode, name: ".", kind: "dir"}, {inode: parent_inode, name: "..", kind: "dir"}]

  for entry in entries {
    if entry.parent == rel {
      items += [{inode: entry.inode, name: entry.name, kind: entry.kind}]
    }
  }

  items
}

proc min_dirent_len(item: DirItem) -> Int {
  align4(8 + bytes.from_text(item.name).len())
}

proc dir_data(entries: List[ExtEntry], rel: Str, self_inode: Int, parent_inode: Int) -> Result[Bytes] {
  let items = dir_items(entries, rel, self_inode, parent_inode)
  var blocks = []
  var parts = []
  var used = 0

  for index, item in items {
    let min_len = min_dirent_len(item)

    if used > 0 and used + min_len > BLOCK_SIZE {
      blocks += [bytes.concat([bytes.concat(parts), bytes.zero(BLOCK_SIZE - used)?])]
      parts = []
      used = 0
    }

    let next_fits = if index + 1 < items.len() {
      used + min_len + min_dirent_len(items[index + 1]) <= BLOCK_SIZE
    } else {
      false
    }

    let rec_len = if next_fits { min_len } else { BLOCK_SIZE - used }
    parts += [dirent(item, rec_len)?]
    used += rec_len

    if used == BLOCK_SIZE {
      blocks += [bytes.concat(parts)]
      parts = []
      used = 0
    }
  }

  if ! parts.is_empty() {
    blocks += [bytes.concat([bytes.concat(parts), bytes.zero(BLOCK_SIZE - used)?])]
  }

  bytes.concat(blocks)
}

proc allocate_block(used: Map[Bool], next: Int, total_blocks: Int) [error] -> Result[BlockResult] {
  var cursor = next

  while cursor < total_blocks {
    guard metadata_reserved(cursor) else {
      return {used, next: cursor + 1, block: cursor}
    }

    cursor += 1
  }

  Err(Ext4ToolError.Failed(kind: "full", message: "image is full"))
}

proc next_data_block(cursor: Int) -> Int {
  var block = cursor

  while metadata_reserved(block) {
    block += 1
  }

  block
}

proc skip_data_blocks(cursor: Int, count: Int) -> Int {
  var block = cursor
  var remaining = count

  while remaining > 0 {
    if metadata_reserved(block) {
      block += 1
    } else {
      block += 1
      remaining -= 1
    }
  }

  block
}

proc allocate_blocks(used: Map[Bool], next: Int, total_blocks: Int, count: Int) -> Result[AllocResult] {
  var current_used = used
  var current_next = next_data_block(next)
  let first = current_next
  current_next = skip_data_blocks(current_next, count)

  if current_next > total_blocks {
    return Err(Ext4ToolError.Failed(kind: "full", message: "image is full"))
  }

  var single = 0

  if count > 12 {
    let result = allocate_block(current_used, current_next, total_blocks)?
    current_used = result.used
    current_next = result.next
    single = result.block
  }

  var double = 0
  let indirects = collect {
    if count > 1036 {
      let result = allocate_block(current_used, current_next, total_blocks)?
      current_used = result.used
      current_next = result.next
      double = result.block
      var remaining = count - 1036

      while remaining > 0 {
        let indirect = allocate_block(current_used, current_next, total_blocks)?
        current_used = indirect.used
        current_next = indirect.next
        yield indirect.block
        remaining -= if remaining > 1024 { 1024 } else { remaining }
      }
    }
  }

  let metadata_blocks = (if single != 0 { 1 } else { 0 }) + (if double != 0 { 1 } else { 0 }) + indirects.len()
  let blocks = []

  {
    used: current_used,
    next: current_next,
    alloc: {
      first,
      count,
      blocks,
      single,
      double,
      indirects,
      sectors: (count + metadata_blocks) * (BLOCK_SIZE / 512),
    },
  }
}

proc write_block(image: Path, block: Int, data: Bytes, zero_block: Bytes, sparse: Bool) {
  let payload = if data.len() < BLOCK_SIZE { bytes.concat([data, zero_block[..BLOCK_SIZE - data.len()]]) } else { data }
  let slice = payload[..BLOCK_SIZE]
  if sparse and slice == zero_block {
    return
  }
  let written = bytes.write_at(image, block * BLOCK_SIZE, slice)?
  let _ = written
}

proc u32_block(values: List[Int]) -> Result[Bytes] {
  var parts = [bytes.pack_le(value, 4)? for value in values]
  bytes.concat(parts)
}

proc data_block_at(alloc: ExtAlloc, index: Int) -> Int {
  var block = alloc.first
  var seen = 0

  while true {
    if ! metadata_reserved(block) {
      return block when seen == index

      seen += 1
    }

    block += 1
  }

  0
}

proc data_blocks_slice(alloc: ExtAlloc, offset: Int, length: Int) -> List[Int] {
  var values = []
  var block = alloc.first
  var seen = 0

  while values.len() < length and seen < alloc.count {
    if ! metadata_reserved(block) {
      if seen >= offset {
        values += [block]
      }

      seen += 1
    }

    block += 1
  }

  values
}

proc write_indirect_blocks(image: Path, alloc: ExtAlloc, zero_block: Bytes, sparse: Bool) {
  if alloc.single != 0 {
    write_block(image, alloc.single, u32_block(data_blocks_slice(alloc, 12, min_int(alloc.count, 1036) - 12))?, zero_block, sparse)
  }

  if alloc.double != 0 {
    var offset = 1036

    let double_ptrs = collect {
      for indirect in alloc.indirects {
        yield indirect
        let end = min_int(offset + 1024, alloc.count)
        write_block(image, indirect, u32_block(data_blocks_slice(alloc, offset, end - offset))?, zero_block, sparse)
        offset = end
      }
    }

    write_block(image, alloc.double, u32_block(double_ptrs)?, zero_block, sparse)
  }
}

proc allocate_bytes(
  image: Path,
  used: Map[Bool],
  next: Int,
  total_blocks: Int,
  data: Bytes,
  zero_block: Bytes,
  sparse: Bool,
) -> Result[AllocResult] {
  let result = allocate_blocks(used, next, total_blocks, ceil_div(data.len(), BLOCK_SIZE))?
  var index = 0

  while index < result.alloc.count {
    let start = index * BLOCK_SIZE

    write_block(
      image,
      data_block_at(result.alloc, index),
      data[start..start + BLOCK_SIZE],
      zero_block,
      sparse,
    )

    index += 1
  }

  write_indirect_blocks(image, result.alloc, zero_block, sparse)
  result
}

proc copy_sparse_range(
  image: Path,
  source: Path,
  source_offset: Int,
  dest_offset: Int,
  length: Int,
  zeros: Bytes,
  sparse: Bool,
) -> Result[Unit, Error] {
  var offset = 0
  while offset < length {
    let count = min_int(length - offset, zeros.len())
    let chunk = bytes.read_at(source, source_offset + offset, count)?
    guard chunk.len() == count else {
      return Err(Ext4ToolError.Failed(kind: "short-read", message: f"source ended at byte {source_offset + offset + chunk.len()} of {source}"))
    }
    if ! sparse or chunk != zeros[..count] {
      let written = bytes.write_at(image, dest_offset + offset, chunk)?
      guard written == count else {
        return Err(Ext4ToolError.Failed(kind: "short-write", message: f"short write at byte {dest_offset + offset} of {image}"))
      }
    }
    offset += count
  }
  Ok()
}

proc allocate_file(
  image: Path,
  used: Map[Bool],
  next: Int,
  total_blocks: Int,
  source: Path,
  size: Int,
  zeros: Bytes,
  zero_block: Bytes,
  sparse: Bool,
) -> Result[AllocResult] {
  let result = allocate_blocks(used, next, total_blocks, ceil_div(size, BLOCK_SIZE))?
  var source_offset = 0
  var block = result.alloc.first
  var remaining = result.alloc.count

  while remaining > 0 {
    while metadata_reserved(block) {
      block += 1
    }

    let first = block
    var run_len = 1

    while run_len < remaining and ! metadata_reserved(first + run_len) {
      run_len += 1
    }

    let length = min_int(size - source_offset, run_len * BLOCK_SIZE)

    let copied = copy_sparse_range(
      image,
      source,
      source_offset,
      first * BLOCK_SIZE,
      length,
      zeros,
      sparse,
    )?

    let _ = copied
    source_offset += length
    block = first + run_len
    remaining -= run_len
  }

  write_indirect_blocks(image, result.alloc, zero_block, sparse)
  result
}

proc inode_bytes(
  mode: Int,
  uid: Int,
  gid: Int,
  size: Int,
  mtime: Int,
  links: Int,
  alloc: ExtAlloc,
  fast_symlink: Bytes,
) -> Result[Bytes] {
  var out = bytes.zero(INODE_SIZE)?
  out = put_le(out, 0, mode, 2)?
  out = put_le(out, 2, uid % 65536, 2)?
  out = put_le(out, 4, size % 4294967296, 4)?
  out = put_le(out, 8, mtime, 4)?
  out = put_le(out, 12, mtime, 4)?
  out = put_le(out, 16, mtime, 4)?
  out = put_le(out, 24, gid % 65536, 2)?
  out = put_le(out, 26, links, 2)?
  out = put_le(out, 28, alloc.sectors, 4)?

  # ext4's 60-byte inline inode field cannot represent a 60-byte fast link:
  # Linux treats that exact length as block-backed.  Keep the boundary strict
  # so the final byte is never misread as an inode block pointer.
  if ! fast_symlink.is_empty() and fast_symlink.len() < 60 {
    out = put(out, 40, bytes.concat([fast_symlink, bytes.zero(60 - fast_symlink.len())?]))?
  } else {
    var index = 0

    while index < min_int(alloc.count, 12) {
      out = put_le(out, 40 + index * 4, data_block_at(alloc, index), 4)?
      index += 1
    }

    out = put_le(out, 88, alloc.single, 4)?
    out = put_le(out, 92, alloc.double, 4)?
  }

  out
}

proc write_inode(image: Path, inode: Int, data: Bytes) {
  let group_index = (inode - 1) / INODES_PER_GROUP
  let local = (inode - 1) % INODES_PER_GROUP
  let table = group_index * BLOCKS_PER_GROUP + 4
  let written = bytes.write_at(image, table * BLOCK_SIZE + local * INODE_SIZE, data)?
  let _ = written
}

proc group_desc(
  block_bitmap: Int,
  inode_bitmap: Int,
  inode_table: Int,
  free_blocks: Int,
  free_inodes: Int,
  used_dirs: Int,
) -> Result[Bytes] {
  var out = bytes.zero(32)?
  out = put_le(out, 0, block_bitmap, 4)?
  out = put_le(out, 4, inode_bitmap, 4)?
  out = put_le(out, 8, inode_table, 4)?
  out = put_le(out, 12, free_blocks, 2)?
  out = put_le(out, 14, free_inodes, 2)?
  out = put_le(out, 16, used_dirs, 2)?
  out
}

proc superblock(total_inodes: Int, total_blocks: Int, free_blocks: Int, free_inodes: Int, label: Str) -> Result[Bytes] {
  var out = bytes.zero(1024)?
  out = put_le(out, 0, total_inodes, 4)?
  out = put_le(out, 4, total_blocks, 4)?
  out = put_le(out, 12, free_blocks, 4)?
  out = put_le(out, 16, free_inodes, 4)?
  out = put_le(out, 24, 2, 4)?
  out = put_le(out, 28, 2, 4)?
  out = put_le(out, 32, BLOCKS_PER_GROUP, 4)?
  out = put_le(out, 36, BLOCKS_PER_GROUP, 4)?
  out = put_le(out, 40, INODES_PER_GROUP, 4)?
  out = put_le(out, 44, FIXED_TIME, 4)?
  out = put_le(out, 48, FIXED_TIME, 4)?
  out = put_le(out, 54, 65535, 2)?
  out = put_le(out, 56, 61267, 2)?
  out = put_le(out, 58, 1, 2)?
  out = put_le(out, 60, 1, 2)?
  out = put_le(out, 64, FIXED_TIME, 4)?
  out = put_le(out, 76, 1, 4)?
  out = put_le(out, 84, 11, 4)?
  out = put_le(out, 88, INODE_SIZE, 2)?
  out = put_le(out, 96, 2, 4)?
  out = put_le(out, 100, 2, 4)?

  out = put(
    out,
    104,
    bytes.from_ints(
      [
        17,
        17,
        17,
        17,
        34,
        34,
        51,
        51,
        68,
        68,
        85,
        85,
        85,
        85,
        85,
        85,
      ],
    )?,
  )?

  out = put(out, 120, fixed_text(label, 16)?)?
  out
}

proc block_bitmap_bytes(first: Int, group_blocks: Int, allocated_next: Int) -> Result[Bytes] {
  var byte_index = 0

  let out = collect {
    while byte_index < BLOCK_SIZE {
      var value = 0
      var bit = 0

      while bit < 8 {
        let local = byte_index * 8 + bit

        if local >= group_blocks or local < 4 + INODE_TABLE_BLOCKS or first + local < allocated_next {
          value += bit_value(bit)
        }

        bit += 1
      }

      yield value
      byte_index += 1
    }
  }

  bytes.from_ints(out)?
}

proc inode_bitmap_bytes(first_inode: Int, max_inode: Int) -> Result[Bytes] {
  var byte_index = 0

  let out = collect {
    while byte_index < BLOCK_SIZE {
      var value = 0
      var bit = 0

      while bit < 8 {
        let local = byte_index * 8 + bit
        let inode = first_inode + local

        if local >= INODES_PER_GROUP or inode <= 10 or (inode >= 11 and inode <= max_inode) {
          value += bit_value(bit)
        }

        bit += 1
      }

      yield value
      byte_index += 1
    }
  }

  bytes.from_ints(out)?
}

proc used_dirs_in_group(entries: List[ExtEntry], group_index: Int) -> Int {
  var count = if group_index == 0 { 1 } else { 0 }

  for entry in entries {
    if entry.kind == "dir" and (entry.inode - 1) / INODES_PER_GROUP == group_index {
      count += 1
    }
  }

  count
}

proc write_headers(
  image: Path,
  entries: List[ExtEntry],
  allocated_next: Int,
  groups: Int,
  total_blocks: Int,
  label: Str,
  zero_block: Bytes,
  sparse: Bool,
) {
  let max_inode = if entries.is_empty() { 10 } else { entries[-1].inode }
  var free_blocks_total = 0
  var group_index = 0

  let desc_parts = collect {
    while group_index < groups {
      let first = group_index * BLOCKS_PER_GROUP
      let group_blocks = min_int(BLOCKS_PER_GROUP, total_blocks - first)
      let block_bitmap = first + 2
      let inode_bitmap = first + 3
      let inode_table = first + 4
      let block_bitmap_data = block_bitmap_bytes(first, group_blocks, allocated_next)?
      write_block(image, block_bitmap, block_bitmap_data, zero_block, sparse)
      var used_blocks = 0
      var local = 0

      while local < group_blocks {
        if local < 4 + INODE_TABLE_BLOCKS or first + local < allocated_next {
          used_blocks += 1
        }

        local += 1
      }

      let free_blocks = group_blocks - used_blocks
      free_blocks_total += free_blocks
      let first_inode = group_index * INODES_PER_GROUP + 1
      let inode_bitmap_data = inode_bitmap_bytes(first_inode, max_inode)?
      write_block(image, inode_bitmap, inode_bitmap_data, zero_block, sparse)
      var used_inodes = 0
      local = 0

      while local < INODES_PER_GROUP {
        let inode = first_inode + local

        if inode <= 10 or (inode >= 11 and inode <= max_inode) {
          used_inodes += 1
        }

        local += 1
      }

      yield group_desc(
        block_bitmap,
        inode_bitmap,
        inode_table,
        free_blocks,
        INODES_PER_GROUP - used_inodes,
        used_dirs_in_group(entries, group_index),
      )?

      group_index += 1
    }
  }

  let total_inodes = groups * INODES_PER_GROUP
  let sb = superblock(total_inodes, total_blocks, free_blocks_total, total_inodes - max_inode, label)?
  let written = bytes.write_at(image, 1024, sb)?
  let _ = written
  write_block(image, 1, bytes.concat(desc_parts), zero_block, sparse)
  group_index = 1

  while group_index < groups {
    let first = group_index * BLOCKS_PER_GROUP
    write_block(image, first, sb, zero_block, sparse)
    write_block(image, first + 1, bytes.concat(desc_parts), zero_block, sparse)
    group_index += 1
  }
}

proc zero_image(image: Path, size: Int) {
  let chunk: Int = 1MiB
  var offset = 0

  while offset < size {
    let length = min_int(size - offset, chunk)
    let _ = bytes.zero_at(image, offset, length)?
    offset += length
  }
}

proc reset_image(image: Path, size: Int, sparse: Bool) {
  if sparse {
    image.truncate(0)?
    image.truncate(size)?
    return
  }
  zero_image(image, size)
}

proc image_size(image: Path) -> Result[Int] {
  let size = image.metadata()?.size

  return size when size > 0

  let sectors_path = fp"/sys/class/block/{image.name}/size"

  return sectors_path.read_text()?.trim() as Int * 512 when sectors_path.exists()

  size
}

proc format_ext_image(image: Path, source_root_path: Path, label: Str, owners: List[InodeOwner]) {
  let size = image_size(image)?

  if size < 8MiB {
    return Err(Ext4ToolError.Failed(kind: "too-small", message: "ext image must be at least 8MiB"))
  }

  if size % BLOCK_SIZE != 0 {
    return Err(Ext4ToolError.Failed(kind: "bad-size", message: "ext image size must be a multiple of 4096 bytes"))
  }

  let total_blocks = size / BLOCK_SIZE
  let groups = ceil_div(total_blocks, BLOCKS_PER_GROUP)
  let last_group_blocks = total_blocks % BLOCKS_PER_GROUP

  if last_group_blocks > 0 and last_group_blocks < 4 + INODE_TABLE_BLOCKS {
    return Err(
      Ext4ToolError.Failed(
        kind: "bad-size",
        message: "last ext4 block group is too small for its metadata",
      ),
    )
  }

  var used = reserve_metadata_blocks(total_blocks, groups)
  var next = 4 + INODE_TABLE_BLOCKS
  let source_root = source_root_path.resolve()?
  let collected = collect_entries(source_root, source_root, [])?
  let entries = assign_inodes(apply_inode_owners(collected, owners)?)
  let sparse = fs.stat(image)?.kind == "file"
  reset_image(image, size, sparse)
  let zeros = bytes.zero(4MiB)?
  let zero_block = zeros[..BLOCK_SIZE]
  let root_data = dir_data(entries, "", 2, 2)?
  var result = allocate_bytes(image, used, next, total_blocks, root_data, zero_block, sparse)?
  used = result.used
  next = result.next

  write_inode(
    image,
    2,
    inode_bytes(0o040755, 0, 0, root_data.len(), FIXED_TIME, dir_links(entries, ""), result.alloc, bytes.zero(0)?)?,
  )

  for entry in entries {
    if entry.kind == "dir" {
      let data = inode_for(entries, entry.parent) |> dir_data(entries, entry.rel, entry.inode, _)?
      result = allocate_bytes(image, used, next, total_blocks, data, zero_block, sparse)?
      used = result.used
      next = result.next

      write_inode(
        image,
        entry.inode,
        inode_bytes(
          0o040000 + entry.mode % 4096,
          entry.uid,
          entry.gid,
          data.len(),
          entry.mtime,
          dir_links(entries, entry.rel),
          result.alloc,
          bytes.zero(0)?,
        )?,
      )
    } else if entry.kind == "file" {
      result = allocate_file(image, used, next, total_blocks, entry.path, entry.size, zeros, zero_block, sparse)?
      used = result.used
      next = result.next

      write_inode(
        image,
        entry.inode,
        inode_bytes(
          0o100000 + entry.mode % 4096,
          entry.uid,
          entry.gid,
          entry.size,
          entry.mtime,
          1,
          result.alloc,
          bytes.zero(0)?,
        )?,
      )
    } else if entry.kind == "symlink" {
      if entry.target.len() < 60 {
        result = {
          used,
          next,
          alloc: {
            first: 0,
            count: 0,
            blocks: [],
            single: 0,
            double: 0,
            indirects: [],
            sectors: 0,
          },
        }
      } else {
        result = allocate_bytes(image, used, next, total_blocks, entry.target, zero_block, sparse)?
        used = result.used
        next = result.next
      }

      write_inode(
        image,
        entry.inode,
        inode_bytes(0o120777, entry.uid, entry.gid, entry.target.len(), entry.mtime, 1, result.alloc, entry.target)?,
      )
    }
  }

  write_headers(image, entries, next, groups, total_blocks, label, zero_block, sparse)
}

type MkfsExt4Options = {label: Str, source_root: Str, features: Str, inode_owners: Str, image: List[Str]}

proc main(...argv: List[Str]) [fs, error] {
  let opts: MkfsExt4Options = cli.applet(
    argv,
    {
      label: {
        form: "-L LABEL",
        default: "LAPUTA_ROOT",
      },
      source_root: {
        form: "-d ROOT",
        default: "",
      },
      inode_owners: {
        form: "--inode-owners PATH",
        default: "",
      },
      features: {
        form: "-O FEATURES",
        default: "",
      },
      ignored: {
        form: "-q -F",
        default: false,
      },
      ignored_value: {
        form: "-E OPTIONS",
        default: "",
      },
      image: {
        form: "...IMAGE",
      },
    },
  )?

  if opts.image.len() != 1 {
    return Err(Ext4ToolError.Failed(kind: "usage", message: "usage: mkfs.ext4 [-L LABEL] [-d ROOT] IMAGE"))
  }

  if opts.features != "" and opts.features != "^64bit,^metadata_csum" and opts.features != "^metadata_csum,^64bit" {
    return Err(Ext4ToolError.Failed(kind: "unsupported-feature", message: opts.features))
  }

  let image = opts.image[0]
  let label = opts.label
  var source_root = if opts.source_root == "" { p"" } else { fp"{opts.source_root}" }

  if source_root == "" {
    let empty_dir = p"/tmp/mkfs-ext4-empty"
    empty_dir.mkdir()
    source_root = empty_dir
  }

  let owners: List[InodeOwner] = if opts.inode_owners == "" { [] } else { json.read(fp"{opts.inode_owners}")?.require_exact()? }
  format_ext_image(fp"{image}", source_root, label, owners)
}
