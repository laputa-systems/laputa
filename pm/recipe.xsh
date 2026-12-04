##! Typed package-recipe loading and dynamic procedure invocation. This is the sole boundary that reads dynamic recipe and proof-dependency exports; all callers receive `types.Package` records and use its call helpers rather than retaining dynamic module values.
use recipe_hooks as hooks
use types
use util

const initial_release = "1"
const neutral_source_architecture = "all"

proc package_contract_error(pkg: Str, message: Str) [error] {
  return Err(types.PmError.PackageContract(f"{pkg}: {message}"))
}

proc validate_package_name(name: Str) {
  let pattern = rx"^[a-z0-9][a-z0-9+._-]*$"

  if ! pattern.matches(name) {
    return package_contract_error(name, "name must match [a-z0-9][a-z0-9+._-]*")
  }
}

proc validate_positive_release(name: Str, rel: Str) {
  let pattern = rx"^[1-9][0-9]*$"

  if ! pattern.matches(rel) {
    return package_contract_error(name, "rel must be a positive decimal string")
  }
}

proc validate_package_architectures(name: Str, architectures: List[Str]) {
  if architectures.is_empty() {
    return package_contract_error(name, "architectures must name at least one target architecture")
  }

  var seen: Set[Str] = set.empty()

  for architecture in architectures {
    if architecture != "aarch64" and architecture != "x86_64" {
      return package_contract_error(name, f"architectures has unsupported architecture {architecture}")
    }

    if architecture in seen {
      return package_contract_error(name, f"architectures repeats {architecture}")
    }

    seen = seen.add(architecture)
  }
}

proc validate_dependencies(name: Str, label: Str, dependencies: List[Str]) {
  var seen: Set[Str] = set.empty()

  for dependency in dependencies {
    if dependency in seen {
      return package_contract_error(name, f"{label} contains duplicate dependency {dependency}")
    }

    if dependency == name {
      return package_contract_error(name, f"{label} may not depend on itself")
    }

    seen = seen.add(dependency)
  }
}

proc source_is_repository_local(source: Path) -> Bool {
  let raw = source.display()
  ! util.is_url_source(raw) and ! raw.starts_with("/")
}

proc decode_source_checksum(name: Str, raw: Record) -> Result[types.SourceChecksum] {
  let arch: Str = if let Ok(value) = raw.get("arch") { value.require()? } else { neutral_source_architecture }
  let sha256: Str = raw.get("sha256")?.require()?

  if arch != "aarch64" and arch != "all" and arch != "x86_64" {
    return Err(types.PmError.PackageContract(f"{name}: checksum has invalid architecture {arch}"))
  }

  if sha256 == "" {
    return Err(types.PmError.PackageContract(f"{name}: checksum for {arch} is empty"))
  }

  {arch, sha256}
}

proc decode_upstream_source(name: Str, raw: Record) -> Result[types.UpstreamSource] {
  let source: Path = raw.get("source")?.require()?
  let raw_kind: Str = raw.get("kind")?.require()?
  let kind = types.parse_source_kind(raw_kind)?
  let architectures: List[Str] = if let Ok(value) = raw.get("architectures") { value.require()? } else { [neutral_source_architecture] }
  let raw_checksums: List[Record] = raw.get("checksums")?.require()?

  if architectures.is_empty() {
    return Err(types.PmError.PackageContract(f"{name}: upstream source {source} has no target architectures"))
  }

  if (kind == .CargoVendor or kind == .CargoGitWorkspace) and util.parse_source_line(source)?.dest.normalize() == "." {
    return Err(types.PmError.PackageContract(f"{name}: {raw_kind} source {source} needs a `=> DIR` destination"))
  }

  var architecture_seen: Set[Str] = set.empty()

  for architecture in architectures {
    if architecture in architecture_seen {
      return Err(types.PmError.PackageContract(f"{name}: upstream source {source} repeats architecture {architecture}"))
    }

    if architecture != "aarch64" and architecture != "x86_64" and architecture != "all" {
      return Err(
        types.PmError.PackageContract(
          f"{name}: upstream source {source} has unsupported architecture {architecture}",
        ),
      )
    }

    architecture_seen = architecture_seen.add(architecture)
  }

  var checksum_seen: Set[Str] = set.empty()

  let checksums: List[types.SourceChecksum] = collect {
    for raw_checksum in raw_checksums {
      let checksum = decode_source_checksum(name, raw_checksum)?

      if checksum.arch in checksum_seen {
        return Err(types.PmError.PackageContract(f"{name}: upstream source {source} repeats {checksum.arch} checksum"))
      }

      if checksum.sha256 == "SKIP" and ! source_is_repository_local(source) {
        return Err(types.PmError.PackageContract(f"{name}: remote source {source} may not use SKIP"))
      }

      checksum_seen = checksum_seen.add(checksum.arch)
      yield checksum
    }
  }

  let has_neutral_checksum = neutral_source_architecture in checksum_seen
  for target_arch in ["aarch64", "x86_64"] {
    continue unless target_arch in architectures or neutral_source_architecture in architectures
    let has_target_checksum = target_arch in checksum_seen
    if has_target_checksum == has_neutral_checksum {
      return Err(
        types.PmError.PackageContract(
          f"{name}: upstream source {source} needs exactly one {target_arch} or all checksum",
        ),
      )
    }
  }

  {source, kind, architectures, checksums}
}

proc decode_upstream_sources(name: Str, raw_sources: List[Record]) -> Result[List[types.UpstreamSource]] {
  [decode_upstream_source(name, raw_source)? for raw_source in raw_sources]
}

proc decode_filetree(name: Str, raw_entries: List[Record]) -> Result[List[types.FileTreeEntry]] {
  var seen: Set[Str] = set.empty()

  let entries: List[types.FileTreeEntry] = collect {
    for raw in raw_entries {
      let path_value: Path = raw.get("path")?.require()?
      let raw_kind: Str = raw.get("kind")?.require()?
      let kind = types.parse_file_kind(raw_kind)?
      let normalized = path_value.normalize()
      let raw_path = path_value.display()

      if raw_path == "" or normalized == "" or normalized == "." {
        return Err(types.PmError.PackageContract(f"{name}: filetree path must be nonempty"))
      }

      if path_value != normalized or raw_path.starts_with("/") or raw_path == ".." or raw_path.starts_with("../") or "/../" in raw_path {
        return Err(types.PmError.PackageContract(f"{name}: filetree path {raw_path} must be normalized and relative"))
      }

      if raw_path in seen {
        return Err(types.PmError.PackageContract(f"{name}: filetree repeats {raw_path}"))
      }

      seen = seen.add(raw_path)
      yield {path: normalized, kind}
    }
  }

  entries
}

type RecipeModule = module {
  export optional let name: Str
  export let ver: Str
  export optional let rel: Str
  export let deps: List[Str]
  export let mkdeps_host: List[Str]
  export let upstream_sources: List[Record]
  export let filetree: List[Record]
  export optional let mkdeps_target: List[Str]
  export optional let architectures: List[Str]
  export optional let runtime_only_deps: List[Str]
  export optional let filetree_aarch64: List[Record]
  export optional let filetree_x86_64: List[Record]
  export optional let package_kind: Str
  export optional let nostrip: Bool
  export optional let source_mirror: Bool
}

type RecipeProcedures = module {
  export optional let name: Str
}

type ProofDependenciesModule = module {
  export let proof_deps: List[Str]
}

type ModuleInspection = {data: Any, declarations: List[Str]}

proc load_proof_dependencies(dir: Path, name: Str, inspections: Map[Path, ModuleInspection]) -> Result[List[Str]] {
  let declaration = fp"{dir}/proof_deps.xsh"
  return [] unless declaration.exists()
  let checked = if let Ok(snapshot) = inspections.get(declaration) {
    snapshot.data.require(ProofDependenciesModule)
  } else {
    module.load(declaration)?.require(ProofDependenciesModule)
  }
  let metadata = checked.context("package-proof-dependencies", declaration.display())?
  let dependencies = metadata.proof_deps
  validate_dependencies(name, "proof_deps", dependencies)
  dependencies
}

proc load_recipe_procedures(pkgbuild: Path) -> Result[RecipeProcedures] {
  module.load(pkgbuild)?.require(RecipeProcedures).context("package-load", pkgbuild.display())?
}

proc load_recipe_module(pkgbuild: Path) -> Result[RecipeModule] {
  module.load(pkgbuild)?.require(RecipeModule).context("package-load", pkgbuild.display())?
}

proc is_production_recipe_directory(dir: Path) -> Bool {
  dir.parent.name == "repo"
}

## Reports explicit recipe declarations that equal the loader's defaults.
export proc redundant_defaults(dir: Path) [fs, env, error] -> Result[List[Str], Error] {
  let recipe = load_recipe_module(fp"{dir}/PKGBUILD.xsh")?
  let diagnostics = collect {
    if let Ok(value) = recipe.get("name") {
      let name = value
      yield "name repeats the recipe directory name" when name == dir.name
    }

    if let Ok(value) = recipe.get("rel") {
      let rel = value
      yield "rel repeats the initial release default" when rel == initial_release
    }

    if let Ok(value) = recipe.get("package_kind") {
      let kind = value
      if kind == types.package_kind_text(types.Payload) { yield "package_kind repeats the payload default" }
    }

    for source in recipe.upstream_sources {
      if let Ok(value) = source.get("architectures") {
        let architectures: List[Str] = value.require()?
        if architectures == [neutral_source_architecture] {
          yield "upstream_sources.architectures repeats the architecture-neutral default"
        }
      }

      let checksums: List[Record] = source.get("checksums")?.require()?
      for checksum in checksums {
        if let Ok(value) = checksum.get("arch") {
          let arch: Str = value.require()?
          if arch == neutral_source_architecture {
            yield "upstream_sources.checksums.arch repeats the architecture-neutral default"
          }
        }
      }
    }
  }
  diagnostics
}

proc load_target_package(
  dir: Path,
  target: types.Target,
  inspections: Map[Path, ModuleInspection],
) [fs, env, error] -> Result[types.Package, Error] {
  let arch = types.pm_target_arch(target)
  if arch == "" {
    return Err(types.PmError.PackageContract("recipe target is unsupported"))
  }

  let pkgbuild = fp"{dir}/PKGBUILD.xsh"

  if ! pkgbuild.exists() {
    return Err(types.PmError.PackageContract(f"{dir} does not contain PKGBUILD.xsh"))
  }

  let snapshot = inspections.get(pkgbuild)
  let recipe = if let Ok(inspected) = snapshot {
    inspected.data.require(RecipeModule).context("package-load", pkgbuild.display()).context("package-load", pkgbuild.display())?
  } else {
    load_recipe_module(pkgbuild).context("package-load", pkgbuild.display())?
  }
  let name = recipe.get("name") ?? pkgbuild.parent.name
  let ver = recipe.ver
  let rel = recipe.get("rel") ?? initial_release
  let architectures = recipe.get("architectures") ?? ["aarch64", "x86_64"]
  let deps = recipe.deps
  let mkdeps_host = recipe.mkdeps_host
  let mkdeps_target: List[Str] = recipe.get("mkdeps_target") ?? []
  let runtime_only_deps: List[Str] = recipe.get("runtime_only_deps") ?? []

  validate_package_name(name)

  if ver == "" {
    return Err(types.PmError.PackageContract(f"{name}: ver must be nonempty"))
  }

  validate_positive_release(name, rel)
  validate_package_architectures(name, architectures)
  validate_dependencies(name, "deps", deps)
  validate_dependencies(name, "mkdeps_host", mkdeps_host)
  validate_dependencies(name, "mkdeps_target", mkdeps_target)
  validate_dependencies(name, "runtime_only_deps", runtime_only_deps)

  for dependency in runtime_only_deps {
    if dependency in deps or dependency in mkdeps_host or dependency in mkdeps_target {
      return Err(types.PmError.PackageContract(
        f"{name}: runtime_only_deps entry {dependency} is also a build dependency; a package the build uses belongs in deps",
      ))
    }
  }

  if is_production_recipe_directory(dir) and dir.name != name {
    return Err(
      types.PmError.PackageContract(f"{name}: production recipe directory {dir.name} does not match package name"),
    )
  }

  let kind = if let Ok(value) = recipe.get("package_kind") {
    types.parse_package_kind(value)?
  } else {
    types.Payload
  }
  let upstream_sources = decode_upstream_sources(name, recipe.upstream_sources)?
  let raw_filetree = if arch == "aarch64" {
    recipe.get("filetree_aarch64") ?? recipe.filetree
  } else {
    recipe.get("filetree_x86_64") ?? recipe.filetree
  }
  let filetree = decode_filetree(name, raw_filetree)?

  if kind == .Payload {
    let has_build_declaration = if let Ok(inspected) = snapshot { "build" in inspected.declarations } else { false }
    guard has_build_declaration or recipe.get("build") is Ok(_) else {
      return Err(types.PmError.PackageContract(f"{name}: payload package must export build"))
    }

    if ! fp"{dir}/proof.xsh".exists() {
      return Err(types.PmError.PackageContract(f"{name}: payload package must contain proof.xsh"))
    }
  } else if ! filetree.is_empty() {
    return Err(types.PmError.PackageContract(f"{name}: metapackage may not declare payload filetree entries"))
  }

  {
    dir,
    name,
    ver,
    rel,
    kind,
    architectures,
    deps,
    runtime_only_deps,
    proof_deps: load_proof_dependencies(dir, name, inspections)?,
    mkdeps_host,
    mkdeps_target,
    upstream_sources,
    filetree,
    nostrip: recipe.get("nostrip") ?? false,
    source_mirror: recipe.get("source_mirror") ?? true,
  }
}

## Loads, decodes, and validates one package recipe into its typed metadata record.
export proc load_package_for_target(dir: Path, target: types.Target) [fs, env, error] -> Result[types.Package, Error] {
  load_target_package(dir, target, {})?
}

proc inspect_catalog_packages(dirs: List[Path]) -> Result[Map[Path, ModuleInspection]] {
  let paths: List[Path] = collect {
    for dir in dirs {
      let pkgbuild = fp"{dir}/PKGBUILD.xsh"
      continue unless pkgbuild.exists()?
      yield pkgbuild

      let proof_deps = fp"{dir}/proof_deps.xsh"
      yield proof_deps when proof_deps.exists()?
    }
  }

  var inspections: Map[Path, ModuleInspection] = {}
  if let snapshots = module.inspect_batch(paths) {
    for index, declaration in paths {
      inspections[declaration] = snapshots[index]
    }
  }
  inspections
}

## Loads each discovered recipe in directory order and validates typed metadata for target.
export proc load_catalog_packages(dirs: List[Path], target: types.Target) [fs, env, error] -> Result[List[types.Package], Error] {
  let inspections = inspect_catalog_packages(dirs) ?? {}
  let packages: List[types.Package] = collect {
    for dir in dirs {
      continue unless fp"{dir}/PKGBUILD.xsh".exists()
      yield load_target_package(dir, target, inspections)?
    }
  }
  packages
}

## Loads a recipe using the ambient target architecture for legacy PM callers.
export proc load_package(dir: Path) [fs, env, error] -> Result[types.Package, Error] {
  load_package_for_target(dir, types.parse_target(util.machine_arch()?)?)?
}

proc dynamic_recipe_path(pkg: types.Package) -> Result[Path] {
  let pkgbuild = fp"{pkg.dir}/PKGBUILD.xsh"

  if ! pkgbuild.exists() {
    return Err(types.PmError.PackageContract(f"{pkg.name}: dynamic recipe is unavailable at {pkgbuild}"))
  }

  pkgbuild
}

## Invokes the optional dynamic `prepare` procedure for a loaded package.
export proc call_prepare(pkg: types.Package, src: Path) [fs, process, env, error] -> Result[Unit, Error] {
  let dynamic = load_recipe_procedures(dynamic_recipe_path(pkg)?)?

  return unless dynamic.get("prepare") is Ok(_)

  if let Ok(filesystem_hook) = dynamic.require(hooks.PrepareFilesystem) {
    filesystem_hook.prepare(src)
    return
  }

  if let Ok(environment_hook) = dynamic.require(hooks.PrepareFilesystemEnvironment) {
    environment_hook.prepare(src)
    return
  }

  if let Ok(process_hook) = dynamic.require(hooks.PrepareProcessesEnvironment) {
    process_hook.prepare(src)
    return
  }

  let prepare_hook = dynamic.require(hooks.PrepareFilesystemProcessesEnvironment)?
  prepare_hook.prepare(src)
}

## Invokes the required payload `build` procedure through the dynamic recipe boundary.
export proc call_build(pkg: types.Package, src: Path, dest: Path) [fs, process, env, error] -> Result[Unit, Error] {
  return when pkg.kind == .Meta

  let dynamic = load_recipe_procedures(dynamic_recipe_path(pkg)?)?

  if ! (dynamic.get("build") is Ok(_)) {
    return Err(types.PmError.PackageContract(f"{pkg.name}: payload package lost its build procedure"))
  }

  if let Ok(filesystem_hook) = dynamic.require(hooks.BuildFilesystem) {
    cd (src) { filesystem_hook.build(dest) }
    return
  }

  if let Ok(environment_hook) = dynamic.require(hooks.BuildFilesystemEnvironment) {
    cd (src) { environment_hook.build(dest) }
    return
  }

  if let Ok(process_hook) = dynamic.require(hooks.BuildProcessesEnvironment) {
    cd (src) { process_hook.build(dest) }
    return
  }

  let build_hook = dynamic.require(hooks.BuildFilesystemProcessesEnvironment)?
  cd (src) { build_hook.build(dest) }
}

## Invokes the optional dynamic `prepare_sources` procedure for a loaded package.
export proc call_prepare_sources(pkg: types.Package, src: Path) [fs, process, env, error] -> Result[Unit, Error] {
  let dynamic = load_recipe_procedures(dynamic_recipe_path(pkg)?)?

  if dynamic.get("prepare_sources") is Ok(_) {
    let sources_hook = dynamic.require(hooks.PrepareSourcesFilesystem)?
    sources_hook.prepare_sources(src)
  }
}
