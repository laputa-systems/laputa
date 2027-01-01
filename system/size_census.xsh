##! Attribute the bytes of a built root filesystem to PM packages and generation additions.
use pm.generation
use pm.root
use pm.types
use system.execution_census
use system.ext4_files

## The actual contents of a regular file. Allocation excludes indirect blocks.
export type FileSize = {
  path: Str, package: Str, kind: Str, bytes: Int, allocated_bytes: Int,
  sha256: Str, identical_to: Str?,
}

## An inventory of one immutable image, ordered by path and package name.
export type Report = {
  profile: Str, target: Str, generation_sha256: Str, image_sha256: Str,
  logical_bytes: Int, allocated_bytes: Int, file_bytes: Int, file_allocated_bytes: Int,
  filesystem_overhead_bytes: Int, duplicate_bytes: Int,
  packages: List[execution_census.PackageSize], files: List[FileSize],
}

type Owner = {name: Str, sha256: Str, executable: Bool}

proc metadata(image: Path, files: List[ext4_files.FileBlocks], path: Str) -> Result[Str, Error] {
  let matches = [file for file in files if file.path == path]
  guard matches.len() == 1 and matches[0].size <= 16MiB else { fail f"expected one bounded receipt at {path}" }
  ext4_files.read_file(image, matches[0], 0, matches[0].size)? as Str
}

stream contents(image: Path, file: ext4_files.FileBlocks) -> Stream[Bytes] {
  var start = 0
  while start < file.size {
    let remaining = file.size - start
    let count = if remaining > 4MiB { 4MiB } else { remaining }
    yield ext4_files.read_file(image, file, start, count)?
    start += count
  }
}

pure kind_of(path: Str, prefix: Bytes, executable: Bool) -> Str {
  return "firmware" when path.starts_with("/usr/lib/firmware/") or path.starts_with("/lib/firmware/")
  if prefix == b"\x7fELF" {
    let name = path.split("/")[-1]
    return "library" when name.ends_with(".so") or ".so." in name
    return "executable"
  }
  return "archive" when path.ends_with(".a") or path.ends_with(".rlib")
  return "script" when prefix.starts_with(b"#!")
  return "executable" when executable
  "resource"
}

## Count shipped bytes, including files replaced or added after package composition.
export proc measure(image: Path) [fs, error] -> Result[Report, Error] {
  let space = ext4_files.usage(image)?
  let entries = ext4_files.file_blocks(image)?
  let record = root.parse_root_receipt(metadata(image, entries, "/var/lib/laputa/root.json")?)?
  let built = generation.parse_generation_receipt(metadata(image, entries, "/var/lib/laputa/generation.json")?)?
  guard record.target == built.target and record.root_sha256 == built.root_sha256 else {
    fail "generation and PM root disagree"
  }
  var owners: Map[Owner] = {}
  var packages: Map[execution_census.PackageSize] = {}
  for item in record.artifacts {
    packages[item.package_name] = {name: item.package_name, files: 0, bytes: 0}
  }
  for item in record.entries {
    if item.kind == .File or item.kind == .Binary {
      owners[f"/{item.path}"] = {name: item.package_name, sha256: item.sha256, executable: item.mode / 64 % 2 == 1}
    }
  }
  var files: List[FileSize] = []
  var seen: Map[Str] = {}
  var duplicates = 0
  var allocated = 0
  var total = 0
  for file in entries {
    let digest = hash.digest_stream(contents(image, file), "sha256")?.hex()
    let owner = owners.get(file.path) ?? Owner(name: "@generation", sha256: "", executable: false)
    let package = if owner.sha256 == digest { owner.name } else { "@generation" }
    let prev = packages.get(package) ?? execution_census.PackageSize(name: package, files: 0, bytes: 0)
    packages[package] = {name: package, files: prev.files + 1, bytes: prev.bytes + file.size}
    let used = [block for block in file.blocks if block != 0].len() * ext4_files.block_bytes
    let prefix = ext4_files.read_file(image, file, 0, if file.size < 4 { file.size } else { 4 })?
    let kind = kind_of(file.path, prefix, owner.executable)
    let identical_to = if digest in seen { seen.get(digest)? } else { null }
    if identical_to == null { seen[digest] = file.path } else { duplicates += file.size }
    allocated += used
    total += file.size
    files += [FileSize(path: file.path, package:, kind:, bytes: file.size, allocated_bytes: used, sha256: digest, identical_to:)]
  }
  guard allocated <= space.allocated_bytes else { fail "file allocation exceeds filesystem usage" }
  Report(
    profile: built.profile.name, target: types.target_text(built.target),
    generation_sha256: built.generation_sha256, image_sha256: hash.sha256(image)?.hex(),
    logical_bytes: space.logical_bytes, allocated_bytes: space.allocated_bytes,
    file_bytes: total, file_allocated_bytes: allocated, duplicate_bytes: duplicates,
    filesystem_overhead_bytes: space.allocated_bytes - allocated,
    packages: packages.values() |> sort-by .name, files:,
  )
}
