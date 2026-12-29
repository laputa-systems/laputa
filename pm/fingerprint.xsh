##! Exact semantic fingerprints for package inputs and executor provenance.
use payload_archive
use pm.digest as pm_digest
use types
use util
use vmlib.c_build

const c_build_import = rx"^use vmlib\.c_build( as [a-z_]+)?$"

pure ignored_tree_path(rel: Path) -> Bool {
  let key = rel.display()
  key == ".git" or key.starts_with(".git/") or key == ".work" or key.starts_with(".work/") or key == "work" or key.starts_with(
    "work/",
  )
}

pure package_input_path(rel: Path) -> Bool {
  return false when ignored_tree_path(rel) or rel.name == "proof.xsh" or rel.name == "proof_deps.xsh"

  let key = rel.display()
  rel.name.ends_with(".xsh") or key == "files" or key.starts_with("files/") or key == "patches" or key.starts_with(
    "patches/",
  )
}

proc tree_entry_line(root: Path, path_value: Path, prefix: Str) -> Result[Str] {
  let rel = path_value.strip_prefix(root)?
  let metadata = path_value.metadata()?
  let label = pm_digest.digest_canonical_field(rel.display())
  let mode = util.checkout_mode(metadata.kind, metadata.mode)

  match metadata.kind {
    "file" => f"{prefix}\tfile\t{label}\t{mode}\t{hash.sha256(path_value)?.hex()}"
    "symlink" => f"{prefix}\tsymlink\t{label}\t{pm_digest.digest_canonical_field(path_value.readlink()?.display())}"
    "dir" => f"{prefix}\tdir\t{label}\t{mode}"
    else => f"{prefix}\t{metadata.kind}\t{label}\t{metadata.mode % 4096}\t{metadata.size}"
  }
}

## The exact target checksum used by the package input fingerprint.
export pure applicable_checksum(source: types.UpstreamSource, target: types.Target) -> Result[Str, Error] {
  let arch = types.pm_target_arch(target)
  var all_checksum = ""

  for checksum in source.checksums {
    return checksum.sha256 when checksum.arch == arch

    if checksum.arch == "all" {
      all_checksum = checksum.sha256
    }
  }

  return all_checksum when all_checksum != ""

  Err(types.PmError.PackageContract(f"{source.source} has no checksum for {arch}"))
}

proc declared_local_source_lines(pkg: types.Package, target: types.Target) -> Result[List[Str]] {
  let arch = types.pm_target_arch(target)
  let lines: List[Str] = collect {
    for source in pkg.upstream_sources {
      continue unless arch in source.architectures or "all" in source.architectures
      let parsed = util.parse_source_line(source.source)?
      let expanded = util.expand_source(parsed.source, pkg, arch, arch)

      continue when util.is_url_source(expanded) or expanded.starts_with("repository/") or expanded.starts_with("/")

      let relative = util.ensure_relative_path(fp"{expanded}", f"{pkg.name} local source {expanded}")?
      let input = fp"{pkg.dir}/{relative}"

      continue unless input.exists()

      let paths = if input.is_dir() { [entry.path for entry in fs.walk(input) |> sort-by .path if entry.kind != "dir"] } else { [input] }

      for item in paths {
        let rel = item.strip_prefix(pkg.dir)?
        yield tree_entry_line(pkg.dir, item, "package-file")? unless ignored_tree_path(rel) or package_input_path(rel)
      }
    }
  }

  lines
}

proc package_source_lines(pkg: types.Package, target: types.Target) -> Result[List[Str]] {
  let declared = declared_local_source_lines(pkg, target)?
  let lines: List[Str] = collect {
    for entry in fs.walk(pkg.dir) |> sort-by .path {
      let rel = entry.path.strip_prefix(pkg.dir)?
      continue when ignored_tree_path(rel)

      if entry.kind == "symlink" {
        let link_target = entry.path.readlink()?.display()

        if util.pm_symlink_target_check(rel.display(), link_target, reject_empty: false) != .PmSymlinkValid {
          return Err(
            types.PmError.PackageContract(f"{pkg.name}: recipe symlink {rel} -> {link_target} leaves the recipe directory"),
          )
        }
      }

      yield tree_entry_line(pkg.dir, entry.path, "package-file")? when package_input_path(rel)
    }
  }

  lines.extend(declared)
}

proc repository_input_lines(repo_root: Path, pkg: types.Package, target: types.Target) -> Result[List[Str]] {
  let arch = types.pm_target_arch(target)
  let lines: List[Str] = collect {
    for source in pkg.upstream_sources {
      continue unless arch in source.architectures or "all" in source.architectures
      let parsed = util.parse_source_line(source.source)?
      let expanded = util.expand_source(parsed.source, pkg, arch, arch)

      continue unless expanded.starts_with("repository/")
      let relative = fp"{expanded.replace("repository/", with: "")}".normalize()
      let _ = util.ensure_relative_path(relative, f"repository source {expanded}")?
      let input = fp"{repo_root}/{relative}"

      if ! input.exists() {
        return Err(types.PmError.PackageContract(f"{pkg.name}: repository source {expanded} is missing"))
      }

      if input.is_dir() {
        for source_path in util.repository_source_paths(input)? {
          let rel = source_path.strip_prefix(repo_root)?

          if ! ignored_tree_path(rel) {
            yield tree_entry_line(repo_root, source_path, "repository-input")?
          }
        }
      } else {
        yield tree_entry_line(repo_root, input, "repository-input")?
      }
    }
  }

  lines
}

## True when a recipe module that is a build input of `pkg` imports Buildlib's C build module.
export proc uses_c_build(pkg: types.Package) [fs, error] -> Result[Bool, Error] {
  for entry in fs.walk(pkg.dir) {
    let rel = entry.path.strip_prefix(pkg.dir)?
    continue unless entry.kind == "file" and rel.name.ends_with(".xsh") and package_input_path(rel)

    for line in entry.path.read_lines()? {
      return true when c_build_import.matches(line)
    }
  }

  false
}

## Hashes every semantic package build input without absolute checkout state or modification times.
export proc package_build_input(
  repo_root: Path,
  pkg: types.Package,
  target: types.Target,
) [fs, error] -> Result[Str, Error] {
  let encoding = if pkg.kind == .Meta { "" } else { payload_archive.encoding_fingerprint()? }
  package_build_input_with_encoding(repo_root, pkg, target, encoding)?
}

## Hashes package build inputs using the supplied payload encoding fingerprint. `c_build_epoch`
## enters the digest of exactly the packages whose recipes import `vmlib.c_build`.
export proc package_build_input_with_encoding(
  repo_root: Path,
  pkg: types.Package,
  target: types.Target,
  encoding: Str,
  c_build_epoch = c_build.BUILD_EPOCH,
) [fs, error] -> Result[Str, Error] {
  if types.pm_target_arch(target) == "" {
    return Err(types.PmError.PackageContract("package build input target is unsupported"))
  }

  var lines = [
    "format\tlaputa-package-build-input-1",
    f"package\t{pm_digest.digest_canonical_field(pkg.name)}\t{pm_digest.digest_canonical_field(pkg.ver)}\t{pm_digest.digest_canonical_field(pkg.rel)}",
    f"package-kind\t{types.package_kind_text(pkg.kind)}",
    f"target\t{types.target_text(target)}",
    f"nostrip\t{pkg.nostrip}",
  ]

  if pkg.kind != .Meta {
    lines += [f"payload-encoding\t{encoding}"]
  }

  if uses_c_build(pkg) {
    lines += [f"c-build-epoch\t{c_build_epoch}"]
  }

  for dependency in pkg.deps {
    lines += [f"dependency\t{types.dependency_kind_text(types.Runtime)}\t{pm_digest.digest_canonical_field(dependency)}"]
  }

  for dependency in pkg.runtime_only_deps {
    lines += [
      f"dependency\t{types.dependency_kind_text(types.RuntimeOnly)}\t{pm_digest.digest_canonical_field(dependency)}",
    ]
  }

  for dependency in pkg.mkdeps_host {
    lines += [f"dependency\t{types.dependency_kind_text(types.BuildHost)}\t{pm_digest.digest_canonical_field(dependency)}"]
  }

  for dependency in pkg.mkdeps_target {
    lines += [
      f"dependency\t{types.dependency_kind_text(types.BuildTarget)}\t{pm_digest.digest_canonical_field(dependency)}",
    ]
  }

  for source in pkg.upstream_sources {
    continue unless types.pm_target_arch(target) in source.architectures or "all" in source.architectures
    lines += [
      f"source\t{pm_digest.digest_canonical_field(source.source.display())}\t{types.source_kind_text(source.kind)}\t{pm_digest.digest_canonical_field(applicable_checksum(source, target)?)}",
    ]
  }

  for entry in pkg.filetree {
    lines += [f"filetree\t{pm_digest.digest_canonical_field(entry.path.display())}\t{types.file_kind_text(entry.kind)}"]
  }

  lines += package_source_lines(pkg, target)?
  lines += repository_input_lines(repo_root, pkg, target)?
  pm_digest.digest_sorted_lines(lines)?
}

proc pm_proof_module(pm_root: Path) -> Result[Str] {
  let proof = fp"{pm_root}/pm/proof.xsh"

  return Err(types.PmError.PackageContract(f"{proof} is missing")) unless proof.exists()

  hash.sha256(proof)?.hex()
}

## Hashes proof-only inputs independently from build inputs so an unchanged artifact can be re-proved.
export proc package_proof_input(repo_root: Path, pkg: types.Package) [fs, error] -> Result[Str, Error] {
  let proof = fp"{pkg.dir}/proof.xsh"
  let proof_sha256 = if proof.exists() { hash.sha256(proof)?.hex() } else { "missing" }
  let declaration = fp"{pkg.dir}/proof_deps.xsh"
  var declaration_lines = []
  if declaration.exists() {
    declaration_lines = [f"proof-dependencies\t{hash.sha256(declaration)?.hex()}"]
  }
  pm_digest.digest_sorted_lines(
    [
      @declaration_lines,
      @[f"proof-dependency\t{pm_digest.digest_canonical_field(dependency)}" for dependency in pkg.proof_deps],
      "format\tlaputa-package-proof-input-1",
      f"package\t{pm_digest.digest_canonical_field(util.package_id(pkg.name, pkg.ver, pkg.rel))}",
      f"proof\t{proof_sha256}",
      f"pm-proof\t{pm_proof_module(repo_root)?}",
    ],
  )?
}

## Hashes the PM entrypoint and every implementation module below `pm/`.
export proc pm_tree(pm_root: Path) [fs, error] -> Result[Str, Error] {
  let entrypoint = fp"{pm_root}/pm.xsh"
  let modules = fp"{pm_root}/pm"

  if ! entrypoint.exists() or ! modules.exists() {
    return Err(types.PmError.PackageContract(f"{pm_root} is not a PM source root"))
  }

  var lines = ["format\tlaputa-pm-tree-1", tree_entry_line(pm_root, entrypoint, "pm")?]

  for entry in fs.walk(modules) |> sort-by .path {
    let rel = entry.path.strip_prefix(pm_root)?

    if ! ignored_tree_path(rel) and entry.kind != "dir" and entry.path.name.ends_with(".xsh") {
      lines += [tree_entry_line(pm_root, entry.path, "pm")?]
    }
  }

  pm_digest.digest_sorted_lines(lines)?
}

## Hashes mounted XSH core applets by relative path, mode, and contents.
export proc core_tree(core_root: Path) [fs, error] -> Result[Str, Error] {
  guard core_root.exists() else {
    return Err(types.PmError.PackageContract(f"{core_root} is missing"))
  }

  var lines = ["format\tlaputa-core-tree-1"]

  for entry in fs.walk(core_root) |> sort-by .path {
    let rel = entry.path.strip_prefix(core_root)?

    if ! ignored_tree_path(rel) and rel != "" {
      lines += [tree_entry_line(core_root, entry.path, "core")?]
    }
  }

  pm_digest.digest_sorted_lines(lines)?
}

## Digests an executor provenance record for receipts and repository metadata.
export proc executor_provenance_sha256(value: types.ExecutorProvenance) [error] -> Result[Str, Error] {
  pm_digest.digest_sorted_lines(
    [
      f"format\t{pm_digest.digest_canonical_field(value.format)}",
      f"runner\txsh\t{pm_digest.digest_canonical_field(value.xsh_sha256)}",
      f"runner\txshi\t{pm_digest.digest_canonical_field(value.xshi_sha256)}",
      f"runner\txsht\t{pm_digest.digest_canonical_field(value.xsht_sha256)}",
      f"pm\t{pm_digest.digest_canonical_field(value.pm_sha256)}",
      f"c-build\t{pm_digest.digest_canonical_field(value.c_build_sha256)}",
      f"core\t{pm_digest.digest_canonical_field(value.core_sha256 ?? "none")}",
    ],
  )?
}
