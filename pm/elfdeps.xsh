##! PM elfdeps operations and shared package-manager policy.
use elf
use local
use types
use util

## Why the loader cannot satisfy a DT_NEEDED entry from the package's runtime
## dependency closure: it names a build-time path, no installed package
## provides it, or the providing package is not a runtime dependency.
export enum ElfDependencyGap { BuildTimePath, Unprovided, Undeclared(Str) }

## Exported PM declaration `ElfDependencyFailure`.
export type ElfDependencyFailure = {pkg: Str, file: Path, soname: Str, gap: ElfDependencyGap}

const musl_loader_libraries = ["c", "pthread", "rt", "m", "dl", "util", "xnet"]

# musl's dynamic linker (ldso/dynlink.c) resolves `lib<name>.<anything>` for
# its reserved library names to itself, so `libc.musl-x86_64.so.1` and
# `libm.so.6` need only musl.
pure musl_loader_soname(soname: Str) -> Bool {
  for name in musl_loader_libraries {
    return true when soname.starts_with(f"lib{name}.")
  }

  false
}

# A shared Crabc program names its own interpreter, which supplies `libc.so` and none of musl's other
# library names. A library names no interpreter, so its libc is musl's.
pure loader_supplies(soname: Str, interpreter: Str) -> Bool {
  if "ld-crabc-" in interpreter { soname == "libc.so" } else { musl_loader_soname(soname) }
}

pure loader_package(interpreter: Str) -> Str {
  if "ld-crabc-" in interpreter { "crabc-runtime" } else { "musl" }
}

pure needs_loader(needed: List[Str], interpreter: Str) -> Bool {
  return true when "ld-crabc-" in interpreter or "ld-musl-" in interpreter

  for name in needed {
    return true when musl_loader_soname(name)
  }
  false
}

## Exported PM declaration `runtime_dependency_closure`.
export pure runtime_dependency_closure(initial: List[Str], package_deps: Map[List[Str]]) -> Map[Bool] {
  var closure: Map[Bool] = {}
  var pending = initial
  var index = 0

  while index < pending.len() {
    let name = pending[index]
    index += 1
    continue when closure.get(name) ?? false
    closure[name] = true

    if name in package_deps {
      pending += package_deps.get(name) ?? []
    }
  }

  closure
}

## Exported PM declaration `missing_elf_runtime_dependencies`.
export pure missing_elf_runtime_dependencies(
  pkg_name: Str,
  deps: List[Str],
  needed: List[Str],
  interpreter: Str,
  providers: Map[Str],
) -> List[ElfDependencyFailure] {
  var allowed = {dep: true for dep in deps}
  missing_elf_runtime_dependencies_with_allowed(pkg_name, allowed, needed, interpreter, providers)
}

## Exported PM declaration `missing_elf_runtime_dependencies_with_allowed`.
export pure missing_elf_runtime_dependencies_with_allowed(
  pkg_name: Str,
  allowed: Map[Bool],
  needed: List[Str],
  interpreter: Str,
  providers: Map[Str],
) -> List[ElfDependencyFailure] {
  var failures: List[ElfDependencyFailure] = []

  let loader = loader_package(interpreter)
  if needs_loader(needed, interpreter) and pkg_name != loader and ! (allowed.get(loader) ?? false) {
    failures += [{pkg: pkg_name, file: fp"", soname: "libc.so", gap: .Undeclared(loader)}]
  }

  for soname in needed {
    # A DT_NEEDED path comes from linking a library by its build-time path
    # (one without a SONAME); the loader looks for that path, not a name, so
    # no runtime root satisfies it.
    if "/" in soname {
      failures += [{pkg: pkg_name, file: fp"", soname, gap: .BuildTimePath}]
      continue
    }

    continue when loader_supplies(soname, interpreter)
    guard let provider = providers.get(soname) else {
      failures += [{pkg: pkg_name, file: fp"", soname, gap: .Unprovided}]
      continue
    }

    if provider != pkg_name and ! (allowed.get(provider) ?? false) {
      failures += [{pkg: pkg_name, file: fp"", soname, gap: .Undeclared(provider)}]
    }
  }

  failures
}

type LibraryTarget = {path: Path, links: List[Path]}

proc library_target(root: Path, rel: Path) -> Result[LibraryTarget, Error] {
  var current = rel.display()
  var links = []
  for _ in range(64) {
    var parts_done = []
    var changed = false
    let parts = current.split("/")
    for index in range(parts.len()) {
      let part = parts[index]
      continue when part == "" or part == "."
      if part == ".." {
        if ! parts_done.is_empty() {
          parts_done = parts_done[..parts_done.len() - 1]
        }
        continue
      }
      parts_done += [part]
      let prefix = fp"{parts_done.join("/")}"
      let path_value = fp"{root}/{prefix}"
      return {path: fp"", links} unless path_value.exists()
      if path_value.is_symlink() {
        links += [prefix]
        let target = path_value.readlink()?.display()
        parts_done = parts_done[..parts_done.len() - 1]
        var next = if target.starts_with("/") { target } else { f"{parts_done.join("/")}/{target}" }
        for tail in range(index + 1, parts.len()) {
          next = f"{next}/{parts[tail]}"
        }
        current = next
        changed = true
        break
      }
    }
    return {path: fp"{parts_done.join("/")}", links} unless changed
  }
  {path: fp"", links}
}

## Exported PM declaration `collect_installed_path_owners`.
export proc collect_installed_path_owners(root: Path) [fs, error] -> Result[Map[Str], Error] {
  var providers: Map[Str] = {}
  let packages_db = util.packages_db_path(root)
  return providers unless packages_db.exists()
  let entries = fs.children(packages_db) |> where .kind == "dir" |> sort-by .name
  for entry in entries {
    let manifest = local.load_manifest(entry.path)?
    for rel_path in manifest {
      let _ = library_target(root, rel_path)?
      providers[rel_path.normalize().display()] = entry.name
    }
  }
  providers
}

type ResolvedLibrary = {owner: Str, link_owners: List[Str], path: Path}
type ResolvedScan = {libraries: Map[ResolvedLibrary], checked: Map[Bool]}
type ElfWalk = {path: Path, inherited: List[Str], origin: Path}

pure elf_search_paths(rel_path: Path, rpath: Str, runpath: Str) -> List[Str] {
  let origin = f"/{rel_path.parent}"
  let search_path = if runpath != "" { runpath } else { rpath }
  let expanded = search_path.replace(r"${ORIGIN}", with: origin).replace(r"$ORIGIN", with: origin)
  return [] when r"$" in expanded
  expanded.replace("\n", with: ":").split(":")
}

type ElfLoadSegment = {offset: Int, size: Int, address: Int, memory_size: Int}

proc dynamic_loads(file: Path, class: Str, endian: Str) -> Result[List[ElfLoadSegment], Error] {
  return [] unless class == "ELF64" and endian == "little"
  let length = fs.stat(file)?.size
  return [] when length < 64
  let header = bytes.read_at(file, 0, 64)?
  let phoff = bytes.unpack_le(header, 8, offset: 32)?
  let phentsize = bytes.unpack_le(header, 2, offset: 54)?
  let phnum = bytes.unpack_le(header, 2, offset: 56)?
  return [] when phoff < 0 or phentsize < 56 or phnum == 0
  return [] when phoff > length or phnum > (length - phoff) / phentsize
  return [] when phnum > 65536 / phentsize
  let data = bytes.read_at(file, phoff, phnum * phentsize)?
  var loads: List[ElfLoadSegment] = []
  var dynamic: List[ElfLoadSegment] = []
  for index in range(phnum) {
    let offset = index * phentsize
    let kind = bytes.unpack_le(data, 4, offset:)?
    if kind == 1 {
      let file_offset = bytes.unpack_le(data, 8, offset: offset + 8)?
      let file_size = bytes.unpack_le(data, 8, offset: offset + 32)?
      let memory_size = bytes.unpack_le(data, 8, offset: offset + 40)?
      return [] when file_offset < 0 or file_size < 0 or memory_size < file_size
      return [] when file_offset > length or file_size > length - file_offset
      let address = bytes.unpack_le(data, 8, offset: offset + 16)?
      return [] when address < 0
      loads += [{offset: file_offset, size: file_size, address, memory_size}]
    } else if kind == 2 {
      let file_offset = bytes.unpack_le(data, 8, offset: offset + 8)?
      let address = bytes.unpack_le(data, 8, offset: offset + 16)?
      let file_size = bytes.unpack_le(data, 8, offset: offset + 32)?
      let memory_size = bytes.unpack_le(data, 8, offset: offset + 40)?
      return [] when file_offset < 0 or address < 0 or file_size < 16 or memory_size < file_size
      return [] when file_offset > length or file_size > length - file_offset
      dynamic += [{offset: file_offset, size: file_size, address, memory_size}]
    }
  }
  for segment in dynamic {
    for load in loads {
      continue when segment.offset < load.offset or segment.address < load.address
      let file_delta = segment.offset - load.offset
      let memory_delta = segment.address - load.address
      continue when file_delta != memory_delta
      continue when file_delta > load.size or memory_delta > load.memory_size
      if segment.size <= load.size - file_delta and segment.memory_size <= load.memory_size - memory_delta {
        return loads
      }
    }
  }
  []
}

enum VersionTag {
  StringTable(Int),
  StringSize(Int),
  Need(Int),
  NeedCount(Int),
  Definition(Int),
  DefinitionCount(Int),
  Other,
}

pure version_tag(tag: Str, value: Int) -> VersionTag {
  match tag {
    "DT_STRTAB" => .StringTable(value)
    "DT_STRSZ" => .StringSize(value)
    "DT_VERNEED" => .Need(value)
    "DT_VERNEEDNUM" => .NeedCount(value)
    "DT_VERDEF" => .Definition(value)
    "DT_VERDEFNUM" => .DefinitionCount(value)
    else => .Other
  }
}

# Rust's aarch64 musl cargo dist names the libgcc_s.so.1 unwinding symbols under a GLIBC_2.0 version need; musl ignores version names and gnu-stubs exports the symbols unversioned.
pure allowed_glibc_need(file: Str, version: Str) -> Bool {
  file == "libgcc_s.so.1" and version == "GLIBC_2.0"
}

proc version_table_offset(loads: List[ElfLoadSegment], address: Int, size: Int) -> Result[Int, Error] {
  guard address >= 0 and size >= 0 else {
    return Err(types.PmError.PackageContract("ELF version table address is negative"))
  }
  for load in loads {
    continue when address < load.address
    let delta = address - load.address
    if delta <= load.size and size <= load.size - delta {
      return Ok(load.offset + delta)
    }
  }
  Err(types.PmError.PackageContract("ELF version table lies outside its load segments"))
}

proc version_string(table: Bytes, offset: Int) -> Result[Str, Error] {
  guard offset >= 0 and offset < table.len() else {
    return Err(types.PmError.PackageContract("ELF version name offset lies outside its string table"))
  }
  let tail = table[offset..]
  guard let end = tail.find(b"\x00") else {
    return Err(types.PmError.PackageContract("ELF version name is unterminated"))
  }
  tail[..end].utf8()
}

proc verify_version_needs(file: Path, loads: List[ElfLoadSegment], strings: Bytes, address: Int, count: Int) [fs, error] -> Result[Unit, Error] {
  var current = address
  for _ in range(count) {
    let offset = version_table_offset(loads, current, 16)?
    let entry = bytes.read_at(file, offset, 16)?
    let aux_count = bytes.unpack_le(entry, 2, offset: 2)?
    let name_offset = bytes.unpack_le(entry, 4, offset: 4)?
    let aux_offset = bytes.unpack_le(entry, 4, offset: 8)?
    let next = bytes.unpack_le(entry, 4, offset: 12)?
    let needed_by = version_string(strings, name_offset)?
    var aux_at = current + aux_offset
    for _ in range(aux_count) {
      let aux_file_offset = version_table_offset(loads, aux_at, 16)?
      let aux = bytes.read_at(file, aux_file_offset, 16)?
      let version_offset = bytes.unpack_le(aux, 4, offset: 8)?
      let aux_next = bytes.unpack_le(aux, 4, offset: 12)?
      let version = version_string(strings, version_offset)?
      if version.starts_with("GLIBC_") and ! allowed_glibc_need(needed_by, version) {
        return Err(types.PmError.PackageContract(f"{file} uses glibc symbol versions"))
      }
      break when aux_next == 0
      aux_at += aux_next
    }
    break when next == 0
    current += next
  }
  Ok()
}

proc verify_version_definitions(file: Path, loads: List[ElfLoadSegment], strings: Bytes, address: Int, count: Int) [fs, error] -> Result[Unit, Error] {
  var current = address
  for _ in range(count) {
    let offset = version_table_offset(loads, current, 20)?
    let entry = bytes.read_at(file, offset, 20)?
    let aux_count = bytes.unpack_le(entry, 2, offset: 6)?
    let aux_offset = bytes.unpack_le(entry, 4, offset: 12)?
    let next = bytes.unpack_le(entry, 4, offset: 16)?
    var aux_at = current + aux_offset
    for _ in range(aux_count) {
      let aux_file_offset = version_table_offset(loads, aux_at, 8)?
      let aux = bytes.read_at(file, aux_file_offset, 8)?
      let name_offset = bytes.unpack_le(aux, 4, offset: 0)?
      let aux_next = bytes.unpack_le(aux, 4, offset: 4)?
      let version = version_string(strings, name_offset)?
      if version.starts_with("GLIBC_") {
        return Err(types.PmError.PackageContract(f"{file} uses glibc symbol versions"))
      }
      break when aux_next == 0
      aux_at += aux_next
    }
    break when next == 0
    current += next
  }
  Ok()
}

# Version names live in the dynamic string table even after stripping section headers.
proc verify_versions(file: Path, tags: List[VersionTag]) -> Result[Unit, Error] {
  var address = -1
  var size = -1
  var verneed = 0
  var verneed_count = 0
  var verdef = 0
  var verdef_count = 0
  for item in tags {
    match item {
      StringTable(value) => address = value
      StringSize(value) => size = value
      Need(value) => verneed = value
      NeedCount(value) => verneed_count = value
      Definition(value) => verdef = value
      DefinitionCount(value) => verdef_count = value
      Other => {}
    }
  }
  return Ok() unless verneed != 0 or verdef != 0
  guard address >= 0 and size > 0 else {
    return Err(types.PmError.PackageContract(f"{file} has an invalid version string table"))
  }
  let loads = dynamic_loads(file, "ELF64", "little")?
  let strings_offset = version_table_offset(loads, address, size)?
  let strings = bytes.read_at(file, strings_offset, size)?
  if verneed != 0 {
    guard verneed_count > 0 else {
      return Err(types.PmError.PackageContract(f"{file} has an invalid version need count"))
    }
    verify_version_needs(file, loads, strings, verneed, verneed_count)?
  }
  if verdef != 0 {
    guard verdef_count > 0 else {
      return Err(types.PmError.PackageContract(f"{file} has an invalid version definition count"))
    }
    verify_version_definitions(file, loads, strings, verdef, verdef_count)?
  }
  Ok()
}

## Self-contained ELF needs explicit provenance even when built as a shared object.
export enum RuntimeLinkage { NonRuntime, SelfContained, Dynamic }

## Check runtime ELF independently of the names that the loader can resolve.
export proc verify_runtime_elf(file: Path, arch: Str) [fs, error] -> Result[RuntimeLinkage, Error] {
  let info = elf.inspect(file)?
  return .NonRuntime unless info.type in ["executable", "shared"]
  if info.machine != arch or info.class != "ELF64" or info.endian != "little" {
    return Err(types.PmError.PackageContract(f"{file} is not a {arch} runtime ELF"))
  }
  if info.interpreter not in ["", f"/lib/ld-musl-{arch}.so.1", f"/lib/ld-crabc-{arch}.so.1"] {
    return Err(types.PmError.PackageContract(f"{file} requests interpreter {info.interpreter}"))
  }
  for name in [@info.needed, info.soname, file.name] {
    let base = fp"{name}".name
    if base in ["libc.so.6", "libgcompat.so.0"] or base.starts_with("ld-linux") or base.starts_with("libc-2.") {
      return Err(types.PmError.PackageContract(f"{file} names forbidden libc component {name}"))
    }
  }
  verify_versions(file, [version_tag(item.tag, item.value) for item in info.dynamic_tags])?
  if info.interpreter == "" and info.needed.is_empty() { .SelfContained } else { .Dynamic }
}

proc resolved_providers(root: Path, pkg_name: Str, allowed: Map[Bool], needed: List[Str], interpreter: Str, search_dirs: List[Str], class: Str, endian: Str, machine: Str, providers: Map[Str], previous_checks: Map[Bool]) -> Result[ResolvedScan, Error] {
  var resolved: Map[ResolvedLibrary] = {}
  var checked = previous_checks
  var dirs = search_dirs
  let config = fp"{root}/etc/ld-musl-{machine}.path"
  if config.exists() {
    dirs += config.read_text()?.replace("\n", with: ":").split(":")
  } else {
    dirs += ["/lib", "/usr/local/lib", "/usr/lib"]
  }
  for name in needed {
    continue when "/" in name or loader_supplies(name, interpreter)
    var first_target = p""
    var first_path = p""
    for dir in dirs {
      continue unless dir.starts_with("/")
      let rel = fp"{dir}/{name}".strip_prefix(p"/")?.display()
      let target = library_target(root, fp"{rel}")?
      continue when target.path == ""
      let candidate = fp"{root}/{target.path}"
      continue unless candidate.exists() and candidate.is_file()
      continue when first_target != "" and target.path != first_target
      if let Ok(info) = elf.inspect(candidate) {
        break when info.type == "not-elf"
        break when info.class != class or info.endian != endian or info.machine != machine
        let owner = providers.get(target.path.display()) ?? ""
        var link_owners = []
        var all_owned = owner != ""
        for link in target.links {
          let link_owner = providers.get(link.display()) ?? ""
          if link_owner == "" {
            all_owned = false
          } else if link_owner != owner and link_owner not in link_owners {
            link_owners += [link_owner]
          }
        }
        let target_key = target.path.display()
        if target_key not in checked {
          checked[target_key] = info.type == "shared" and ! info.dynamic_tags.is_empty() and ! dynamic_loads(candidate, info.class, info.endian)?.is_empty()
        }
        if all_owned and (checked.get(target_key) ?? false) {
          var links_allowed = true
          for link_owner in link_owners {
            links_allowed = false when link_owner != pkg_name and ! (allowed.get(link_owner) ?? false)
          }
          if first_target == "" or links_allowed {
            let load_path = if first_target == "" { fp"{rel}" } else { first_path }
            resolved[name] = {owner, link_owners, path: load_path}
          }
          break when links_allowed
          if first_target == "" {
            first_target = target.path
            first_path = fp"{rel}"
          }
          continue
        }
        break
      }
      break
    }
  }
  {libraries: resolved, checked}
}

pure resolved_failures(pkg_name: Str, allowed: Map[Bool], rel_path: Path, needed: List[Str], interpreter: Str, resolved: Map[ResolvedLibrary]) -> Result[List[ElfDependencyFailure], Error] {
  var owners: Map[Str] = {}
  for name in needed {
    if name in resolved {
      let item = resolved.get(name)?
      owners[name] = item.owner
    }
  }
  let missing = missing_elf_runtime_dependencies_with_allowed(pkg_name, allowed, needed, interpreter, owners)
  var failures = [{pkg: failure.pkg, file: rel_path, soname: failure.soname, gap: failure.gap} for failure in missing]
  for name in needed {
    if name in resolved {
      let item = resolved.get(name)?
      for owner in item.link_owners {
        if owner != pkg_name and ! (allowed.get(owner) ?? false) {
          failures += [{pkg: pkg_name, file: rel_path, soname: name, gap: .Undeclared(owner)}]
        }
      }
    }
  }
  failures
}

## Exported PM declaration `installed_file_elf_dependency_failures`.
export proc installed_file_elf_dependency_failures(
  pkg_name: Str,
  allowed: Map[Bool],
  rel_path: Path,
  path_value: Path,
  root: Path,
  providers: Map[Str],
) [fs, error] -> Result[List[ElfDependencyFailure], Error] {
  return [] when path_value.is_symlink()
  if let Ok(info) = elf.inspect(path_value) {
    let resolved = resolved_providers(root, pkg_name, allowed, info.needed, info.interpreter, elf_search_paths(rel_path, info.rpath, info.runpath), info.class, info.endian, info.machine, providers, {})?.libraries
    resolved_failures(pkg_name, allowed, rel_path, info.needed, info.interpreter, resolved)
  } else {
    []
  }
}

## Returns installed owners for the direct dependencies of one ELF file.
export proc installed_elf_providers(root: Path, rel_path: Path, providers: Map[Str]) [fs, error] -> Result[Map[Str], Error] {
  var allowed = {owner: true for owner in providers.values()}
  var owners: Map[Str] = {}
  let target = library_target(root, rel_path)?
  return owners when target.path == ""
  if let Ok(info) = elf.inspect(fp"{root}/{target.path}") {
    let resolved = resolved_providers(root, "", allowed, info.needed, info.interpreter, elf_search_paths(rel_path, info.rpath, info.runpath), info.class, info.endian, info.machine, providers, {})?.libraries
    for name in info.needed {
      if loader_supplies(name, info.interpreter) {
        owners[name] = loader_package(info.interpreter)
      } else if name in resolved {
        owners[name] = resolved.get(name)?.owner
      }
    }
  }
  owners
}

## Exported PM declaration `package_elf_dependency_failures`.
export proc package_elf_dependency_failures(root: Path, pkg_name: Str, allowed: Map[Bool], manifest: List[Path], providers: Map[Str], arch = "") [fs, error] -> Result[List[ElfDependencyFailure], Error] {
  var own: Map[Bool] = {}
  var starts = []
  var libraries = []
  for rel in manifest {
    let target = library_target(root, rel)?
    continue when target.path == ""
    own[target.path.display()] = true
    let file = fp"{root}/{target.path}"
    continue unless file.is_file()
    if arch != "" and fs.stat(file)?.size >= 4 and bytes.read_at(file, 0, 4)? == b"\x7fELF" {
      let _ = verify_runtime_elf(file, arch)?
    }
    if let Ok(info) = elf.inspect(file) {
      if info.type == "executable" or info.interpreter != "" {
        starts += [target.path]
      } else if info.type == "shared" {
        libraries += [target.path]
      }
    }
  }
  var reached: Map[Bool] = {}
  var checked: Map[Bool] = {}
  var failures: List[ElfDependencyFailure] = []
  var seen: Map[Bool] = {}
  var pending: List[ElfWalk] = [{path: rel, inherited: [], origin: rel} for rel in starts]
  var index = 0
  var fallback = 0
  while index < pending.len() or fallback < libraries.len() {
    if index >= pending.len() {
      let rel = libraries[fallback]
      fallback += 1
      continue when reached.get(rel.display()) ?? false
      pending += [{path: rel, inherited: [], origin: rel}]
    }
    let walk = pending[index]
    index += 1
    let target = library_target(root, walk.path)?
    continue when target.path == ""
    let visit = json.encode([walk.origin.display(), target.path.display()])?
    continue when seen.get(visit) ?? false
    seen[visit] = true
    let file = fp"{root}/{target.path}"
    continue unless file.is_file()
    if let Ok(info) = elf.inspect(file) {
      reached[target.path.display()] = true
      let dirs = elf_search_paths(walk.path, info.rpath, info.runpath) + walk.inherited
      let scan = resolved_providers(root, pkg_name, allowed, info.needed, info.interpreter, dirs, info.class, info.endian, info.machine, providers, checked)?
      checked = scan.checked
      let resolved = scan.libraries
      if own.get(target.path.display()) ?? false {
        failures += resolved_failures(pkg_name, allowed, target.path, info.needed, info.interpreter, resolved)?
      }
      for name in info.needed {
        if name in resolved {
          let item = resolved.get(name)?
          pending += [{path: item.path, inherited: dirs, origin: walk.origin}]
        }
      }
    }
  }
  failures
}
