##! Make and apply the packs that carry a release to an installed machine. docs/rfc/LAP-256-distribution.md has the design.
use system.ext4_files

## A pack that is damaged, breaks a limit, or does not fit its base.
export error PackError = Refused(message: Str)

## The three files of a release: the bare root filesystem image, the kernel and the generation receipt.
export type Release = {root: Path, kernel: Path, receipt: Path}

## What a delta pack starts from: the root image and kernel that activation keeps of an earlier release.
export type Base = {root: Path, kernel: Path}

## The size and SHA-256 of one file of a release, in the order of Release.
export type FileDigest = {size: Int, sha256: Str}

## What a pack holds.
export type PackSummary = {size: Int, recipe_size: Int, copies: Int, frames: Int, literal_size: Int, largest_frame: Int}

## A frame reads at most this much of the base.
export const base_limit = 32MiB
## A frame writes at most this much output.
export const output_limit = 16MiB
const frame_limit = 17MiB
const recipe_limit = 4MiB

const magic = b"LAPUPACK"
const format = "laputa-pack-1"
const header_bytes = 16
const level = 19
const block_bytes = ext4_files.block_bytes
const scan_bytes = 16MiB
const sync_bytes = 32MiB

# Smaller changed files share a frame. The base of a part of a larger file extends this far on both sides of it.
const grouped_below = 1MiB
const margin_blocks = 2048

# A range is [file, offset, length], where the file is its position in Release or Base. A copy is [base file, base offset, output file, output offset, length].
type Frame = {size: Int, base: List[List[Int]], output: List[List[Int]]}
type Recipe = {format: Str, base: List[FileDigest], output: List[FileDigest], copies: List[List[Int]], frames: List[Frame]}
type Plan = {base: List[List[Int]], output: List[List[Int]]}
type RootPlan = {copies: List[List[Int]], plans: List[Plan]}
type Literal = {index: Int, block: Int}
type Span = {start: Int, end: Int}
type Opened = {recipe: Recipe, end: Int}

pure refuse(message: Str) -> Error {
  PackError.Refused(message)
}

pure files(release: Release) -> List[Path] {
  [release.root, release.kernel, release.receipt]
}

pure base_files(base: Base?) -> List[Path] {
  if base == null { [] } else { [base.root, base.kernel] }
}

proc file_digests(paths: List[Path]) -> Result[List[FileDigest], Error] {
  [FileDigest(size: file.metadata()?.size, sha256: hash.sha256(file)?.hex()) for file in paths]
}

## The size and digest of RELEASE's root image, kernel and receipt, in that order.
export proc digests(release: Release) [fs, error] -> Result[List[FileDigest], Error] {
  file_digests(files(release))
}

pure lower(left: Int, right: Int) -> Int {
  if left < right { left } else { right }
}

# The digest of each block of IMAGE, with "" for a block of zeros.
proc block_digests(image: Path, jobs: Int) -> Result[List[Str], Error] {
  let size = image.metadata()?.size
  guard size % block_bytes == 0 else { fail f"{image} is not a whole number of blocks" }
  let zero = bytes.zero(block_bytes)?
  let parts = range(0, (size + scan_bytes - 1) / scan_bytes)
    |> par-map(jobs:) { |part|
      let start = part * scan_bytes
      let data = bytes.read_at(image, start as UInt, lower(scan_bytes, size - start))?
      collect {
        for index in range(data.len() / block_bytes) {
          let block = data[index * block_bytes..(index + 1) * block_bytes]
          yield if block == zero { "" } else { block.sha256().hex() }
        }
      }
    }
  var found: List[Str] = []
  for part in parts { found += part }
  found
}

pure root_ranges(blocks: List[Int]) -> List[List[Int]] {
  var ranges: List[List[Int]] = []
  var start = -1
  var end = -1
  for block in blocks {
    if block != end {
      ranges += [[0, start * block_bytes, (end - start) * block_bytes]] when start >= 0
      start = block
    }
    end = block + 1
  }
  ranges += [[0, start * block_bytes, (end - start) * block_bytes]] when start >= 0
  ranges
}

# Split the changed blocks of a large file, and give each part the same region of the earlier version as its base.
pure large_file_plans(changed: List[Literal], count: Int, earlier: List[Int]) -> List[Plan] {
  let part_blocks = output_limit / block_bytes
  var plans: List[Plan] = []
  var first = 0
  while first < changed.len() {
    var last = first
    while last + 1 < changed.len() and changed[last + 1].index - changed[first].index < part_blocks { last += 1 }
    let low = changed[first].index * earlier.len() / count - margin_blocks
    let high = (changed[last].index + 1) * earlier.len() / count + margin_blocks
    let base = [block for block in earlier[if low < 0 { 0 } else { low }..lower(high, earlier.len())] if block != 0]
    plans += [
      Plan(
        base: root_ranges(base[..lower(base.len(), base_limit / block_bytes)]),
        output: root_ranges([item.block for item in changed[first..last + 1]]),
      ),
    ]
    first = last + 1
  }
  plans
}

proc root_plan(base: Path?, target: Path, jobs: Int) -> Result[RootPlan, Error] {
  let new = block_digests(target, jobs)?
  let old: List[Str] = if base == null { [] } else { block_digests(base, jobs)? }
  var first_with: Map[Int] = {}
  for {index, value: digest} in old |> enumerate {
    if digest != "" and digest not in first_with { first_with[digest] = index }
  }

  var copies: List[List[Int]] = []
  var literal = [false for _ in new]
  var from = -1
  var start = 0
  for index in range(new.len() + 1) {
    let digest = if index < new.len() { new[index] } else { "" }
    let next = from + index - start
    continue when from >= 0 and digest != "" and next < old.len() and old[next] == digest
    if from >= 0 { copies += [[0, from * block_bytes, 0, start * block_bytes, (index - start) * block_bytes]] }
    from = -1
    continue when digest == ""
    if digest in first_with {
      from = first_with.get(digest)?
      start = index
    } else {
      literal[index] = true
    }
  }

  let old_files: List[ext4_files.FileBlocks] = if base == null { [] } else { ext4_files.file_blocks(base)? }
  var earlier: Map[List[Int]] = {}
  var in_file = [false for _ in old]
  for file in old_files {
    earlier[file.path] = file.blocks
    for block in file.blocks { in_file[block] = true }
  }

  var plans: List[Plan] = []
  var group_base: List[Int] = []
  var group_output: List[Int] = []
  for file in ext4_files.file_blocks(target)? {
    var changed: List[Literal] = []
    for {index, value: block} in file.blocks |> enumerate {
      if literal[block] {
        literal[block] = false
        changed += [Literal(index:, block:)]
      }
    }
    continue when changed.is_empty()
    let before = if file.path in earlier { earlier.get(file.path)? } else { [] }
    if file.size >= grouped_below {
      plans += large_file_plans(changed, file.blocks.len(), before)
      continue
    }
    let kept = [block for block in before[..lower(before.len(), base_limit / block_bytes)] if block != 0]
    if (group_output.len() + changed.len()) * block_bytes > output_limit or (group_base.len() + kept.len()) * block_bytes > base_limit {
      plans += [Plan(base: root_ranges(group_base), output: root_ranges(group_output))]
      group_base = []
      group_output = []
    }
    group_base += kept
    group_output += [item.block for item in changed]
  }
  if ! group_output.is_empty() { plans += [Plan(base: root_ranges(group_base), output: root_ranges(group_output))] }

  # What no file holds is filesystem metadata.
  let metadata = [index for index in range(old.len()) if old[index] != "" and ! in_file[index]]
  let metadata_ranges = root_ranges(metadata[..lower(metadata.len(), base_limit / block_bytes)])
  let rest = [index for index in range(new.len()) if literal[index]]
  var done = 0
  while done < rest.len() {
    let end = lower(done + output_limit / block_bytes, rest.len())
    plans += [Plan(base: metadata_ranges, output: root_ranges(rest[done..end]))]
    done = end
  }
  RootPlan(copies:, plans:)
}

proc read_ranges(paths: List[Path], ranges: List[List[Int]]) -> Result[Bytes, Error] {
  bytes.concat([bytes.read_at(paths[item[0]], item[1] as UInt, item[2])? for item in ranges])
}

pure length(ranges: List[List[Int]]) -> Int {
  ranges |> map { |item| item[2] } |> sum()
}

proc write_frame(frame: Path, plan: Plan, base: List[Path], output: List[Path]) -> Result[Int, Error] {
  let packed = compression.compress(read_ranges(output, plan.output)?, .Zstd, level:, prefix: read_ranges(base, plan.base)?)?
  frame.write(packed)
  packed.len()
}

## Write to PACK what turns BASE into TARGET, or all of TARGET without a BASE. JOBS frames compress at a time.
export proc make(base: Base?, target: Release, pack: Path, jobs: Int = 4) [fs, error] -> Result[PackSummary, Error] {
  let output = digests(target)?
  let base_paths = base_files(base)
  let before = file_digests(base_paths)?
  let paths = files(target)
  let root = root_plan(if base == null { null } else { base.root }, target.root, jobs)?
  var copies = root.copies
  var plans = root.plans
  for file in [1, 2] {
    let size = output[file].size
    if file < before.len() and before[file] == output[file] {
      copies += [[file, 0, file, 0, size]]
      continue
    }
    let earlier = if file < before.len() { [[file, 0, lower(before[file].size, base_limit)]] } else { [] }
    var offset = 0
    while offset < size {
      let part = lower(output_limit, size - offset)
      plans += [Plan(base: earlier, output: [[file, offset, part]])]
      offset += part
    }
  }

  let scratch = fs.tempdir_in(pack.parent())?
  let frames_path = scratch.host_path()?
  let sizes = range(plans.len()) |> par-map(jobs:) { |index| write_frame(fp"{frames_path}/{index}", plans[index], base_paths, paths)? }
  let frames = [Frame(size: sizes[index], base: plans[index].base, output: plans[index].output) for index in range(plans.len())]
  let recipe = compression.compress(bytes.from_text(json.encode(Recipe(format:, base: before, output:, copies:, frames:))?), .Zstd, level:)?
  atomically replace pack as temporary {
    temporary.write(bytes.concat([magic, bytes.pack_le(recipe.len(), 8)?, recipe]))
    var offset = header_bytes + recipe.len()
    for index in range(frames.len()) {
      let _ = bytes.copy_file(fp"{frames_path}/{index}", temporary, dest_offset: offset, create: false)?
      offset += frames[index].size
    }
    fs.fsync(temporary)
  }
  PackSummary(
    size: pack.metadata()?.size,
    recipe_size: recipe.len(),
    copies: copies.len(),
    frames: frames.len(),
    literal_size: frames |> map { |frame| length(frame.output) } |> sum(),
    largest_frame: frames |> map { |frame| length(frame.base) + length(frame.output) } |> fold(0) { |most, size| if size > most { size } else { most } },
  )
}

pure inside(range: List[Int], sizes: List[FileDigest]) -> Bool {
  range.len() == 3 and range[0] >= 0 and range[0] < sizes.len() and range[1] >= 0 and range[2] > 0 and range[1] <= sizes[range[0]].size and range[2] <= sizes[range[0]].size - range[1]
}

pure all_inside(ranges: List[List[Int]], sizes: List[FileDigest]) -> Bool {
  ranges |> all { |range| inside(range, sizes) }
}

# Everything that applying a recipe relies on, checked before the first write.
proc check_recipe(recipe: Recipe, frames_bytes: Int) -> Result[Unit, Error] {
  guard recipe.format == format else { return Err(refuse(f"the pack format {recipe.format} is not known")) }
  guard recipe.output.len() == 3 and recipe.base.len() in [0, 2] else {
    return Err(refuse("the pack does not describe a release"))
  }
  var spans: List[List[Span]] = [[], [], []]
  for copy in recipe.copies {
    guard copy.len() == 5 and inside([copy[0], copy[1], copy[4]], recipe.base) and inside(copy[2..5], recipe.output) else {
      return Err(refuse("the pack copies a range outside a file"))
    }
    spans[copy[2]] += [Span(start: copy[3], end: copy[3] + copy[4])]
  }
  var total = 0
  for frame in recipe.frames {
    guard frame.size > 0 and frame.size <= frame_limit and all_inside(frame.base, recipe.base) and all_inside(frame.output, recipe.output) else {
      return Err(refuse("the pack has a frame outside a file"))
    }
    guard length(frame.base) <= base_limit and length(frame.output) <= output_limit and ! frame.output.is_empty() else {
      return Err(refuse("the pack has a frame beyond the limits"))
    }
    for range in frame.output { spans[range[0]] += [Span(start: range[1], end: range[1] + range[2])] }
    total += frame.size
  }
  guard total == frames_bytes else { return Err(refuse("the pack is shorter or longer than its recipe says")) }
  for of_file in spans {
    var end = 0
    for span in of_file |> sort-by .start {
      guard span.start >= end else { return Err(refuse("the pack writes a range twice")) }
      end = span.end
    }
  }
  Ok()
}

proc read_recipe(pack: Path, size: Int) -> Result[Opened, Error] {
  guard size >= header_bytes else { return Err(refuse(f"{pack} is not a pack")) }
  let header = bytes.read_at(pack, 0, header_bytes)?
  guard header[..8] == magic else { return Err(refuse(f"{pack} is not a pack")) }
  let packed = bytes.unpack_le(header, 8, offset: 8)?
  guard packed > 0 and packed <= recipe_limit and packed <= size - header_bytes else { return Err(refuse("the pack has a damaged header")) }
  let text = compression.decompress(bytes.read_at(pack, header_bytes, packed)?, .Zstd, max_bytes: recipe_limit)?
  Opened(recipe: json.decode(text as Str)?.require_exact(Recipe)?, end: header_bytes + packed)
}

## Check a partition's recipe and bind its base and outputs before modifying the target disk.
export proc check_partition_recipe(pack: Path, size: Int, base: List[FileDigest], expected: List[FileDigest]) [fs, error] -> Result[Unit, Error] {
  let {recipe, end} = read_recipe(pack, size)?
  check_recipe(recipe, size - end)
  guard recipe.base == base and recipe.output == expected else {
    return Err(refuse("the pack does not describe the chosen generation and base"))
  }
}

## Rebuild the release in PACK from BASE as three new files at OUTPUT, and return their digests. The caller has checked the digest of PACK and compares the returned digests with the signed ones. After a failure, partial files remain.
export proc apply(pack: Path, base: Base?, output: Release) [fs, error] -> Result[List[FileDigest], Error] {
  rebuild(pack, pack.metadata()?.size, base, output, null)
}

## Rebuild from the verified prefix of a sector-padded partition. A block device has no regular file size.
## Bind all three outputs to the installer manifest before allocating files on the installed state partition.
export proc apply_partition(pack: Path, size: Int, base: Base?, output: Release, expected: List[FileDigest]) [fs, error] -> Result[List[FileDigest], Error] {
  rebuild(pack, size, base, output, expected)
}

proc rebuild(pack: Path, size: Int, base: Base?, output: Release, expected: List[FileDigest]?) -> Result[List[FileDigest], Error] {
  let {recipe, end} = read_recipe(pack, size)?
  check_recipe(recipe, size - end)
  if expected != null and (recipe.output != expected or recipe.base.is_empty() != (base == null)) {
    return Err(refuse("the pack does not describe the chosen generation and base"))
  }
  let base_paths: List[Path] = if recipe.base.is_empty() { [] } else { base_files(base) }
  guard file_digests(base_paths)? == recipe.base else { return Err(refuse("the pack was made for another base")) }

  let paths = files(output)
  for {index, value: path} in paths |> enumerate { bytes.resize(path, recipe.output[index].size, create: true, exclusive: true) }
  var pending = 0
  for copy in recipe.copies {
    var done = 0
    while done < copy[4] {
      let count = lower(copy[4] - done, sync_bytes - pending)
      let _ = bytes.copy_file(base_paths[copy[0]], paths[copy[2]], source_offset: copy[1] + done, dest_offset: copy[3] + done, length: count, create: false)?
      done += count
      pending += count
      if pending == sync_bytes {
        for path in paths { fs.fsync(path) }
        pending = 0
      }
    }
  }
  var offset = end
  for frame in recipe.frames {
    let wanted = length(frame.output)
    let data = compression.decompress(bytes.read_at(pack, offset as UInt, frame.size)?, .Zstd, max_bytes: wanted as UInt, prefix: read_ranges(base_paths, frame.base)?)?
    guard data.len() == wanted else { return Err(refuse("the pack has a frame of another size than its recipe says")) }
    var used = 0
    for range in frame.output {
      var done = 0
      while done < range[2] {
        let count = lower(range[2] - done, sync_bytes - pending)
        let _ = bytes.write_at(paths[range[0]], (range[1] + done) as UInt, data[used + done..used + done + count])?
        done += count
        pending += count
        if pending == sync_bytes {
          for path in paths { fs.fsync(path) }
          pending = 0
        }
      }
      used += range[2]
    }
    offset += frame.size
  }
  for path in paths { fs.fsync(path) }
  let rebuilt = digests(output)?
  guard rebuilt == recipe.output else { return Err(refuse("the rebuilt release has other digests than the pack says")) }
  rebuilt
}
