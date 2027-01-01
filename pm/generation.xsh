##! Deterministic runtime-only system generations assembled from verified BuildPlan artifacts.
use confined
use plan as build_plan
use pm.digest as pm_digest
use root as pm_root
use store as artifact_store
use types
use util

type OverlayConfigDto = {format: Str, profile: Str, replacements: List[Str], state_format: Str?}

type GenerationArtifactDto = {package_name: Str, package_id: Str, artifact_key: Str}

## Durable generation-plan JSON shape, validated before interpreting target strings and plan identity.
export type GenerationPlanDto = {
  format: Str,
  target: Str,
  build_plan_sha256: Str,
  profile: Str,
  overlay_sha256: Str,
  replacements: List[Str],
  state_format: Str?,
  runtime_roots: List[Str],
  artifacts: List[GenerationArtifactDto],
  generation_sha256: Str,
}

type GenerationReceiptDto = {
  format: Str,
  generation_sha256: Str,
  build_plan_sha256: Str,
  profile: Str,
  overlay_sha256: Str,
  replacements: List[Str],
  state_format: Str?,
  target: Str,
  runtime_roots: List[Str],
  artifacts: List[GenerationArtifactDto],
  root_sha256: Str,
}

type GenerationOverlayEntry = {path: Str, source: Path, kind: Str, mode: Int, sha256: Str, target: Str}

pure generation_format() -> Str {
  "laputa-generation-plan-1"
}

pure generation_receipt_format() -> Str {
  "laputa-generation-1"
}

pure generation_overlay_config_path(overlay_root: Path) -> Path {
  fp"{overlay_root}/overlay.json"
}

pure generation_receipt_path(output_root: Path) -> Path {
  fp"{output_root}/var/lib/laputa/generation.json"
}

pure generation_receipt_rel() -> RelPath {
  p"var/lib/laputa/generation.json"
}

pure generation_empty_overlay_sha256() -> Str {
  bytes.from_text("format\tlaputa-generation-overlay-1\n").sha256().hex()
}

proc generation_require_sha256(value: Str, label: Str) [error] {
  guard pm_digest.digest_is_sha256(value) else {
    return Err(types.PmError.PackageContract(f"{label} must be a lowercase SHA-256 digest"))
  }
}

pure generation_sorted_unique(values: List[Str]) -> List[Str] {
  var seen: Map[Bool] = {}

  let result: List[Str] = collect {
    for value in values |> sort {
      if ! (seen.get(value) ?? false) {
        yield value
        seen[value] = true
      }
    }
  }

  result
}

proc generation_require_profile_name(value: Str) [error] {
  if value == "" or "/" in value or "\\" in value or "\n" in value {
    return Err(types.PmError.PackageContract(f"generation profile name is invalid: {value}"))
  }
}

proc generation_require_overlay_path(value: Str, label: Str) {
  if value == "" or value == "." {
    return Err(types.PmError.PackageContract(f"{label} must not be empty"))
  }

  let normalized = util.ensure_relative_path(fp"{value}", label)?

  if normalized.display() != value {
    return Err(types.PmError.PackageContract(f"{label} must be canonical and relative: {value}"))
  }
}

proc generation_validate_symlink_target(path_value: Str, target: Str) [error] {
  let result = util.pm_symlink_target_check(path_value, target, reject_empty: true)
  if result == .PmSymlinkInvalid {
    return Err(types.PmError.PackageContract(f"overlay symlink {path_value} has an invalid target {target}"))
  }
  if result == .PmSymlinkEscape {
    return Err(types.PmError.PackageContract(f"overlay symlink {path_value} escapes the generation: {target}"))
  }
}

proc generation_validate_profile(value: types.GenerationProfile) {
  generation_require_profile_name(value.name)
  generation_require_sha256(value.overlay_sha256, "generation overlay_sha256")
  guard value.state_format != "" else {
    return Err(types.PmError.PackageContract("generation state format must not be empty"))
  }
  let replacements = generation_sorted_unique(value.replacements)

  if replacements != value.replacements {
    return Err(types.PmError.PackageContract("generation profile replacements must be sorted and unique"))
  }

  for replacement in value.replacements {
    generation_require_overlay_path(replacement, "generation profile replacement")

    if replacement == "overlay.json" or replacement == "var/lib/laputa/generation.json" or replacement == "var/lib/laputa/root.json" or replacement == "usr/share/man/mandoc.db" {
      return Err(types.PmError.PackageContract(f"generation profile may not replace reserved {replacement}"))
    }
  }
}

proc generation_digest(value: types.GenerationPlan) [error] -> Result[Str] {
  var lines = [
    "format\tlaputa-generation-fingerprint-1",
    f"generation-format\t{pm_digest.digest_canonical_field(value.format)}",
    f"target\t{types.target_text(value.target)}",
    f"build-plan\t{value.build_plan_sha256}",
    f"profile\t{pm_digest.digest_canonical_field(value.profile.name)}",
    f"overlay\t{value.profile.overlay_sha256}",
  ]

  for root in value.runtime_roots {
    lines += [f"runtime-root\t{pm_digest.digest_canonical_field(root)}"]
  }

  for replacement in value.profile.replacements {
    lines += [f"replacement\t{pm_digest.digest_canonical_field(replacement)}"]
  }

  if let state_format = value.profile.state_format {
    lines += [f"state-format\t{pm_digest.digest_canonical_field(state_format)}"]
  }

  for artifact in value.artifacts {
    lines += [
      f"artifact\t{pm_digest.digest_canonical_field(artifact.package_name)}\t{pm_digest.digest_canonical_field(artifact.package_id)}\t{artifact.artifact_key}",
    ]
  }

  bytes.from_text(lines.join("\n") + "\n").sha256().hex()
}

proc generation_validate_plan(value: types.GenerationPlan) {
  guard value.format == generation_format() else {
    return Err(types.PmError.PackageContract(f"unsupported generation plan format {value.format}"))
  }

  if types.pm_target_arch(value.target) == "" {
    return Err(types.PmError.PackageContract("generation plan has an unsupported target"))
  }

  generation_require_sha256(value.build_plan_sha256, "generation build_plan_sha256")
  generation_validate_profile(value.profile)

  let canonical_roots = generation_sorted_unique(value.runtime_roots)

  if value.runtime_roots.is_empty() or value.runtime_roots != canonical_roots {
    return Err(types.PmError.PackageContract("generation runtime roots must be non-empty, sorted, and unique"))
  }

  var names: Set[Str] = set.empty()
  var keys: Set[Str] = set.empty()
  var prior_name = ""

  for artifact in value.artifacts {
    if artifact.package_name == "" or artifact.package_id == "" {
      return Err(types.PmError.PackageContract("generation artifact package identity is incomplete"))
    }

    generation_require_sha256(artifact.artifact_key, f"generation artifact {artifact.package_name} key")

    if artifact.package_name in names or artifact.artifact_key in keys {
      return Err(types.PmError.PackageContract(f"generation plan repeats artifact {artifact.package_name}"))
    }

    if prior_name != "" and artifact.package_name < prior_name {
      return Err(types.PmError.PackageContract("generation artifacts are not in canonical order"))
    }

    names = names.add(artifact.package_name)
    keys = keys.add(artifact.artifact_key)
    prior_name = artifact.package_name
  }

  for root in value.runtime_roots {
    guard root in names else {
      return Err(types.PmError.PackageContract(f"generation runtime root {root} is not selected"))
    }
  }

  if value.generation_sha256 != generation_digest(value)? {
    return Err(types.PmError.PackageContract("generation plan digest does not match its canonical inputs"))
  }
}

proc generation_runtime_artifacts(
  value: types.BuildPlan,
  runtime_roots: List[Str],
) -> Result[List[types.GenerationArtifact]] {
  var nodes: Map[types.PlanNode] = {node.name: node for node in value.nodes}
  var selected: Map[Bool] = {}
  var pending = runtime_roots
  var pending_index = 0
  var artifacts: List[types.GenerationArtifact] = []

  while pending_index < pending.len() {
    let name = pending[pending_index]
    pending_index += 1

    continue when selected.get(name) ?? false

    if ! (name in nodes) {
      return Err(types.PmError.MissingDependency(f"generation runtime root {name} is not in the BuildPlan"))
    }

    let node: types.PlanNode = nodes.get(name)?
    selected[name] = true
    artifacts += [{package_name: node.name, package_id: node.package_id, artifact_key: node.artifact_key}]

    for dependency in node.dependencies {
      let runtime = dependency.kind == .Runtime or dependency.kind == .RuntimeOnly

      if runtime and ! (selected.get(dependency.name) ?? false) {
        pending += [dependency.name]
      }
    }
  }

  artifacts |> sort-by .package_name
}

## Plans a generic default-profile generation from explicit runtime roots and an already-computed overlay tree digest.
export proc plan(
  value: types.BuildPlan,
  runtime_roots: List[Str],
  overlay_sha256: Str,
) [error] -> Result[types.GenerationPlan, Error] {
  plan_profile(
    value,
    runtime_roots,
    {name: "default", overlay_sha256, replacements: [], state_format: null},
  )
}

## Plans a profile-owned generation, including the explicit overlay replacement declaration in its identity.
export proc plan_profile(
  value: types.BuildPlan,
  runtime_roots: List[Str],
  profile: types.GenerationProfile,
) [error] -> Result[types.GenerationPlan, Error] {
  build_plan.validate(value)
  generation_validate_profile(profile)
  let roots = generation_sorted_unique(runtime_roots)

  if roots.is_empty() {
    return Err(types.PmError.Usage("generation plan needs one or more runtime roots"))
  }

  let bare: types.GenerationPlan = types.GenerationPlan(
    format: generation_format(),
    target: value.target,
    build_plan_sha256: value.plan_sha256,
    profile:,
    runtime_roots: roots,
    artifacts: generation_runtime_artifacts(value, roots)?,
    generation_sha256: "",
  )
  let planned = {...bare, generation_sha256: generation_digest(bare)?}
  generation_validate_plan(planned)
  planned
}

pure generation_plan_dto(value: types.GenerationPlan) -> GenerationPlanDto {
  {
    format: value.format,
    target: types.target_text(value.target),
    build_plan_sha256: value.build_plan_sha256,
    profile: value.profile.name,
    overlay_sha256: value.profile.overlay_sha256,
    replacements: value.profile.replacements,
    state_format: value.profile.state_format,
    runtime_roots: value.runtime_roots,
    artifacts: [generation_artifact_dto(artifact) for artifact in value.artifacts],
    generation_sha256: value.generation_sha256,
  }
}

proc generation_plan_from_dto(value: GenerationPlanDto) -> Result[types.GenerationPlan] {
  {
    format: value.format,
    target: types.parse_target(value.target)?,
    build_plan_sha256: value.build_plan_sha256,
    profile: {name: value.profile, overlay_sha256: value.overlay_sha256, replacements: value.replacements, state_format: value.state_format},
    runtime_roots: value.runtime_roots,
    artifacts: [generation_artifact_from_dto(artifact) for artifact in value.artifacts],
    generation_sha256: value.generation_sha256,
  }
}

## Atomically writes the validated runtime-only generation plan as a durable JSON value.
export proc write_generation_plan(path_value: Path, value: types.GenerationPlan) [fs, error] -> Result[Unit, Error] {
  generation_validate_plan(value)
  path_value.parent.mkdir()
  path_value.write_atomic(json.encode(generation_plan_dto(value))? + "\n")
}

## Reads a saved generation plan and verifies its canonical content identity.
export proc read_generation_plan(path_value: Path) [fs, error] -> Result[types.GenerationPlan, Error] {
  let dto = json.read(path_value)?.require(GenerationPlanDto)?
  let value = generation_plan_from_dto(dto)?
  generation_validate_plan(value)
  value
}

proc generation_overlay_config(config: Path) -> Result[OverlayConfigDto] {
  guard config.is_file() else {
    return Err(types.PmError.PackageContract("generation overlay.json must be a file"))
  }

  let dto = json.read(config)?.require(OverlayConfigDto)?

  if dto.format != "laputa-generation-overlay-1" {
    return Err(types.PmError.PackageContract(f"unsupported generation overlay format {dto.format}"))
  }

  dto
}

## Declares in the metadata of the overlay, and so in the receipt of its generation, the shared state format the generation expects.
export proc overlay_declare_state_format(overlay_root: Path, state_format: Str) [fs, error] -> Result[Unit, Error] {
  let config = generation_overlay_config_path(overlay_root)
  json.write(config, {...generation_overlay_config(config)?, state_format})
}

## Decodes profile-owned overlay metadata. An overlay without `overlay.json` is the strict default profile with no replacements.
export proc overlay_profile(overlay_root: Path) [fs, error] -> Result[types.GenerationProfile, Error] {
  let config = generation_overlay_config_path(overlay_root)

  if ! config.exists() {
    return {name: "default", overlay_sha256: overlay_digest(overlay_root)?, replacements: [], state_format: null}
  }

  let dto = generation_overlay_config(config)?
  let profile = {name: dto.profile, overlay_sha256: overlay_digest(overlay_root)?, replacements: dto.replacements, state_format: dto.state_format}
  generation_validate_profile(profile)
  profile
}

## Computes the canonical content identity of a profile overlay, including its explicit `overlay.json` policy metadata.
export proc overlay_digest(overlay_root: Path) [fs, error] -> Result[Str, Error] {
  guard overlay_root.exists() else {
    return generation_empty_overlay_sha256()
  }

  if ! overlay_root.is_dir() {
    return Err(types.PmError.PackageContract(f"generation overlay {overlay_root} must be a directory"))
  }

  var lines = ["format\tlaputa-generation-overlay-1"]

  for entry in fs.walk(overlay_root, gitignore: false, hidden: true) |> sort-by .path {
    let relative = entry.path.strip_prefix(overlay_root)?.display()
    continue when relative == "."
    generation_require_overlay_path(relative, "generation overlay path")

    if relative == ".git" or relative.starts_with(".git/") {
      return Err(types.PmError.PackageContract("generation overlay may not contain .git"))
    }

    let metadata = entry.path.metadata()?
    let mode = metadata.mode % 4096

    if metadata.kind == "file" {
      lines += [f"file\t{pm_digest.digest_canonical_field(relative)}\t{mode}\t{hash.sha256(entry.path)?.hex()}"]
    } else if metadata.kind == "dir" {
      lines += [f"dir\t{pm_digest.digest_canonical_field(relative)}\t{mode}"]
    } else if metadata.kind == "symlink" {
      let target = entry.path.readlink()?.display()
      generation_validate_symlink_target(relative, target)
      lines += [f"symlink\t{pm_digest.digest_canonical_field(relative)}\t{mode}\t{pm_digest.digest_canonical_field(target)}"]
    } else {
      return Err(types.PmError.PackageContract(f"generation overlay has unsupported {metadata.kind} {relative}"))
    }
  }

  bytes.from_text(lines.join("\n") + "\n").sha256().hex()
}

proc generation_overlay_entries(overlay_root: Path) -> Result[List[GenerationOverlayEntry]] {
  if ! overlay_root.exists() or ! overlay_root.is_dir() {
    return Err(types.PmError.PackageContract(f"generation overlay {overlay_root} must be a directory"))
  }

  let entries: List[GenerationOverlayEntry] = collect {
    for entry in fs.walk(overlay_root, gitignore: false, hidden: true) |> sort-by .path {
      let relative = entry.path.strip_prefix(overlay_root)?.display()
      continue when relative == "." or relative == "overlay.json"
      generation_require_overlay_path(relative, "generation overlay path")

      if relative == ".git" or relative.starts_with(".git/") {
        return Err(types.PmError.PackageContract("generation overlay may not contain .git"))
      }

      let metadata = entry.path.metadata()?
      let mode = metadata.mode % 4096

      if metadata.kind == "file" {
        yield {
          path: relative,
          source: entry.path,
          kind: "file",
          mode,
          sha256: hash.sha256(entry.path)?.hex(),
          target: "",
        }
      } else if metadata.kind == "dir" {
        yield {path: relative, source: entry.path, kind: "dir", mode, sha256: "", target: ""}
      } else if metadata.kind == "symlink" {
        let target = entry.path.readlink()?.display()
        generation_validate_symlink_target(relative, target)
        yield {path: relative, source: entry.path, kind: "symlink", mode, sha256: "", target}
      } else {
        return Err(types.PmError.PackageContract(f"generation overlay has unsupported {metadata.kind} {relative}"))
      }
    }
  }

  entries
}

pure generation_same_directory_metadata(entry: GenerationOverlayEntry, package_entry: types.RootEntry) -> Bool {
  entry.kind == "dir"
    and package_entry.kind == .Tree
    and entry.mode == package_entry.mode
    and entry.sha256 == package_entry.sha256
    and entry.target == package_entry.target
}

pure generation_replacement_preserves_file_metadata(
  entry: GenerationOverlayEntry,
  package_entry: types.RootEntry,
) -> Bool {
  let same_kind = if entry.kind == "file" {
    package_entry.kind == .File or package_entry.kind == .Binary
  } else {
    entry.kind == "symlink" and package_entry.kind == .Symlink
  }

  same_kind and entry.mode == package_entry.mode
}

proc generation_preflight_overlay(
  entries: List[GenerationOverlayEntry],
  root_plan: types.RootPlan,
  profile: types.GenerationProfile,
) [error] {
  var used_replacements: Set[Str] = set.empty()

  for entry in entries {
    if entry.path == "var/lib/laputa/root.json" or entry.path == "var/lib/laputa/generation.json" or entry.path == "usr/share/man/mandoc.db" {
      return Err(types.PmError.PackageContract(f"generation overlay may not own reserved {entry.path}"))
    }

    for package_entry in root_plan.entries {
      if entry.path == package_entry.path {
        continue when generation_same_directory_metadata(entry, package_entry)

        if package_entry.kind == .Tree or entry.kind == "dir" {
          return Err(
            types.PmError.PackageConflict(
              f"generation overlay {entry.path} has incompatible directory type or mode metadata with package {package_entry.package_name}",
            ),
          )
        }

        if entry.path not in profile.replacements {
          return Err(
            types.PmError.PackageConflict(f"generation overlay {entry.path} conflicts with package {package_entry.package_name}"),
          )
        }

        if ! generation_replacement_preserves_file_metadata(entry, package_entry) {
          return Err(
            types.PmError.PackageConflict(
              f"generation overlay replacement {entry.path} must preserve package file type and mode",
            ),
          )
        }

        used_replacements = used_replacements.add(entry.path)
      } else if entry.path.starts_with(f"{package_entry.path}/") and package_entry.kind != .Tree {
        return Err(
          types.PmError.PackageConflict(f"generation overlay {entry.path} conflicts below package file {package_entry.path}"),
        )
      } else if package_entry.path.starts_with(f"{entry.path}/") and entry.kind != "dir" {
        return Err(
          types.PmError.PackageConflict(f"generation overlay {entry.path} conflicts above package path {package_entry.path}"),
        )
      }
    }
  }

  for replacement in profile.replacements {
    guard replacement in used_replacements else {
      return Err(
        types.PmError.PackageContract(f"generation profile replacement {replacement} does not replace a package file"),
      )
    }
  }
}

proc generation_store_artifacts(value: types.GenerationPlan, store_root: Path) -> Result[List[types.ArtifactReceipt]] {
  var keys: Set[Str] = set.empty()

  let receipts: List[types.ArtifactReceipt] = collect {
    for artifact in value.artifacts {
      let receipt = artifact_store.lookup(store_root, artifact.artifact_key)?

      if receipt.target != value.target or receipt.package_name != artifact.package_name or receipt.package_id != artifact.package_id or receipt.key != artifact.artifact_key {
        return Err(
          types.PmError.PackageContract(f"generation artifact {artifact.package_name} does not match its verified Store receipt"),
        )
      }

      keys = keys.add(receipt.key)
      yield receipt
    }
  }

  for receipt in receipts {
    for dependency_key in receipt.runtime_dependency_keys {
      guard dependency_key in keys else {
        return Err(
          types.PmError.MissingDependency(
            f"generation artifact {receipt.package_name} is missing runtime artifact {dependency_key}",
          ),
        )
      }
    }
  }

  receipts |> sort-by .package_name
}

proc generation_apply_overlay(output: FsRoot, overlay: FsRoot, entries: List[GenerationOverlayEntry], replacements: List[Str]) {
  for entry in entries {
    let rel = confined.rel(entry.path)?
    pm_root.root_ensure_parent(output, entry.path)

    if entry.kind == "dir" {
      match output.mkdir(rel, mode: entry.mode) {
        Ok(_) => {}
        Err(_) => guard output.stat(rel)?.kind == "dir" else {
          return Err(
            types.PmError.PackageConflict(f"generation overlay directory {entry.path} cannot replace a non-directory"),
          )
        }
      }

      output.chmod(rel, entry.mode)
    } else if entry.kind == "file" {
      fs.root_install_file(overlay, rel, output, rel, entry.mode, overwrite: entry.path in replacements)
    } else if entry.kind == "symlink" {
      output.symlink(target: fp"{entry.target}", path: rel, overwrite: entry.path in replacements)
    } else {
      return Err(types.PmError.PackageContract(f"generation overlay has invalid entry {entry.path}"))
    }
  }
}

pure generation_artifact_dto(value: types.GenerationArtifact) -> GenerationArtifactDto {
  {package_name: value.package_name, package_id: value.package_id, artifact_key: value.artifact_key}
}

pure generation_receipt_dto(value: types.GenerationReceipt) -> GenerationReceiptDto {
  {
    format: value.format,
    generation_sha256: value.generation_sha256,
    build_plan_sha256: value.build_plan_sha256,
    profile: value.profile.name,
    overlay_sha256: value.profile.overlay_sha256,
    replacements: value.profile.replacements,
    state_format: value.profile.state_format,
    target: types.target_text(value.target),
    runtime_roots: value.runtime_roots,
    artifacts: [generation_artifact_dto(artifact) for artifact in value.artifacts],
    root_sha256: value.root_sha256,
  }
}

proc generation_artifact_from_dto(value: GenerationArtifactDto) -> types.GenerationArtifact {
  {package_name: value.package_name, package_id: value.package_id, artifact_key: value.artifact_key}
}

proc generation_receipt_from_dto(value: GenerationReceiptDto) -> Result[types.GenerationReceipt] {
  {
    format: value.format,
    generation_sha256: value.generation_sha256,
    build_plan_sha256: value.build_plan_sha256,
    profile: {name: value.profile, overlay_sha256: value.overlay_sha256, replacements: value.replacements, state_format: value.state_format},
    target: types.parse_target(value.target)?,
    runtime_roots: value.runtime_roots,
    artifacts: [generation_artifact_from_dto(artifact) for artifact in value.artifacts],
    root_sha256: value.root_sha256,
  }
}

proc generation_validate_receipt(value: types.GenerationReceipt) {
  let receipt_plan: types.GenerationPlan = types.GenerationPlan(
    format: generation_format(),
    target: value.target,
    build_plan_sha256: value.build_plan_sha256,
    profile: value.profile,
    runtime_roots: value.runtime_roots,
    artifacts: value.artifacts,
    generation_sha256: value.generation_sha256,
  )

  if value.format != generation_receipt_format() {
    return Err(types.PmError.PackageContract(f"unsupported generation receipt format {value.format}"))
  }

  generation_require_sha256(value.root_sha256, "generation root_sha256")
  generation_validate_plan(receipt_plan)
}

proc generation_receipt_for(
  value: types.GenerationPlan,
  root_receipt: types.RootReceipt,
) -> Result[types.GenerationReceipt] {
  generation_validate_plan(value)

  if root_receipt.target != value.target {
    return Err(types.PmError.PackageContract("generation root receipt target does not match the generation plan"))
  }

  {
    format: generation_receipt_format(),
    generation_sha256: value.generation_sha256,
    build_plan_sha256: value.build_plan_sha256,
    profile: value.profile,
    target: value.target,
    runtime_roots: value.runtime_roots,
    artifacts: value.artifacts,
    root_sha256: root_receipt.root_sha256,
  }
}

## Bind installed artifact keys to build inputs without consulting a possibly newer recipe checkout.
export proc runtime_recipes(build: types.BuildPlan, receipt: types.GenerationReceipt) [error] -> Result[Map[Str], Error] {
  generation_validate_receipt(receipt)
  let runtime = plan_profile(build, receipt.runtime_roots, receipt.profile)?
  if runtime.generation_sha256 != receipt.generation_sha256 {
    return Err(types.PmError.PackageContract("generation receipt does not match the saved build plan"))
  }
  let inputs = {[node.artifact_key]: node.recipe_sha256 for node in build.nodes}
  {[item.artifact_key]: inputs.get(item.artifact_key)? for item in runtime.artifacts}
}

## Reads and validates a standalone completed generation receipt without consulting a package repository.
## Profile builders publish this file next to disk images after their temporary generation root is removed.
export proc read_generation_receipt_file(receipt_path: Path) [fs, error] -> Result[types.GenerationReceipt, Error] {
  let dto = json.read(receipt_path)?.require(GenerationReceiptDto)?
  let receipt = generation_receipt_from_dto(dto)?
  generation_validate_receipt(receipt)
  receipt
}

## Reads and validates the receipt embedded in a completed generation root.
export proc read_generation_receipt(output_root: Path) [fs, error] -> Result[types.GenerationReceipt, Error] {
  read_generation_receipt_file(generation_receipt_path(output_root))?
}

proc generation_read_receipt_in(output: FsRoot) -> Result[types.GenerationReceipt] {
  parse_generation_receipt(output.read_text(generation_receipt_rel())?)
}

## Validate a generation receipt from an open root or its filesystem image.
export proc parse_generation_receipt(text: Str) [error] -> Result[types.GenerationReceipt, Error] {
  let dto = json.decode(text)?.require(GenerationReceiptDto)?
  let receipt = generation_receipt_from_dto(dto)?
  generation_validate_receipt(receipt)
  receipt
}

proc generation_compose_staged(
  value: types.GenerationPlan,
  root_plan: types.RootPlan,
  artifacts: List[types.ArtifactReceipt],
  overlay: FsRoot,
  entries: List[GenerationOverlayEntry],
  output: FsRoot,
) -> Result[types.GenerationReceipt] {
  let package_receipt = pm_root.root_compose_into(output, root_plan, artifacts)?
  generation_apply_overlay(output, overlay, entries, value.profile.replacements)
  if ! entries.is_empty() {
    pm_root.verify_runtime_files(output, package_receipt, replacements: value.profile.replacements)
  }
  let root_receipt = pm_root.root_index_manual_pages(output, package_receipt)?
  if ! root_receipt.generated_entries.is_empty() {
    pm_root.verify_runtime_files(output, root_receipt, replacements: value.profile.replacements)
  }
  let receipt = generation_receipt_for(value, root_receipt)?
  confined.ensure_dir(output, "var/lib/laputa")
  output.write_atomic(
    generation_receipt_rel(),
    json.encode(generation_receipt_dto(receipt))? + "\n",
    replace: "regular_or_absent",
  )

  if generation_read_receipt_in(output)? != receipt {
    return Err(types.PmError.PackageContract("generation receipt changed while composing"))
  }

  receipt
}

## Composes a complete runtime generation after Store, package-root, and overlay ownership preflight succeeds.
## The parent of `output_root` is opened once; composition then proceeds as `compose_beneath`.
export proc compose(
  value: types.GenerationPlan,
  store_root: Path,
  output_root: Path,
  overlay_root: Path,
) [fs, process, error] -> Result[types.GenerationReceipt, Error] {
  output_root.parent.mkdir()
  compose_beneath(value, store_root, fs.open_root(output_root.parent)?, output_root.name, overlay_root)?
}

## Composes a generation and publishes it as the single path component `name` inside the
## retained `publication` directory. Staging, every mutation and the no-replace publication
## resolve beneath that descriptor, so replacing the publication path or an ancestor after it
## was opened cannot redirect a write; an existing `name` is never replaced.
export proc compose_beneath(
  value: types.GenerationPlan,
  store_root: Path,
  publication: FsRoot,
  name: Str,
  overlay_root: Path,
) [fs, process, error] -> Result[types.GenerationReceipt, Error] {
  if name == "" or name == "." or name == ".." or "/" in name {
    return Err(types.PmError.Usage(f"generation name must be one path component: {name}"))
  }

  generation_validate_plan(value)
  let actual_overlay_sha256 = overlay_digest(overlay_root)?

  if actual_overlay_sha256 != value.profile.overlay_sha256 {
    return Err(types.PmError.PackageContract("generation overlay digest does not match the plan"))
  }

  let actual_profile = overlay_profile(overlay_root)?

  if actual_profile != value.profile {
    return Err(types.PmError.PackageContract("generation overlay profile metadata does not match the plan"))
  }

  let artifacts = generation_store_artifacts(value, store_root)?
  let root_plan = pm_root.preflight(value.target, artifacts)?
  let entries = generation_overlay_entries(overlay_root)?
  generation_preflight_overlay(entries, root_plan, value.profile)

  if publication.exists(confined.rel(name)?) {
    return Err(types.PmError.PackageConflict(f"immutable generation {name} already exists"))
  }

  let overlay = fs.open_root(overlay_root)?
  let publication_mode = 0o777.clear_bits(fs.umask()?)
  let staging_rel = confined.create_staging(publication, "", name)?
  let staging = publication.open_root(confined.rel(staging_rel)?)?
  let receipt = generation_compose_staged(value, root_plan, artifacts, overlay, entries, staging) ?? { |problem| return Err(confined.discard(publication, staging_rel, staging, problem)) }
  confined.publish(publication, staging_rel, staging, name, publication_mode)

  if generation_read_receipt_in(publication.open_root(confined.rel(name)?)?)? != receipt {
    return Err(types.PmError.PackageContract("completed generation receipt does not match"))
  }

  receipt
}

## Verifies that a completed generation still carries its exact immutable receipt.
export proc verify_generation(output_root: Path, expected: types.GenerationReceipt, plan: types.RootPlan? = null) [fs, error] -> Result[Unit, Error] {
  generation_validate_receipt(expected)
  let stored = read_generation_receipt(output_root)?
  pm_root.root_verify_generated_contents(output_root, expected.root_sha256, plan:, replacements: expected.profile.replacements)

  if stored != expected {
    return Err(types.PmError.PackageContract("generation receipt does not match the completed generation"))
  }
}

## Reconstruct ownership from the saved plan and Store before trusting a local receipt.
export proc verify_reuse(output: Path, value: types.GenerationPlan, store_root: Path, receipt: types.GenerationReceipt) [fs, error] -> Result[Unit, Error] {
  generation_validate_plan(value)
  if receipt.generation_sha256 != value.generation_sha256 {
    return Err(types.PmError.PackageContract("existing generation does not match the planned generation"))
  }
  let artifacts = generation_store_artifacts(value, store_root)?
  let verified = [artifact_store.verify_receipt(item)? for item in artifacts]
  let expected = pm_root.trusted_preflight(value.target, verified)?
  verify_generation(output, receipt, plan: expected)
}
