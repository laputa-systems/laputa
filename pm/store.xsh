##! Immutable package artifacts addressed by semantic SHA-256 keys; finals appear only after a temporary-directory rename, and XSH reserves standard `path`, so exports use `artifact_path`.
use confined
use local
use pm.digest as pm_digest
use remote
use types
use util

type ArtifactReceiptDto = {
  format: Str,
  key: Str,
  target: Str,
  package_name: Str,
  package_id: Str,
  origin: Str,
  recipe_sha256: Str,
  executor_sha256: Str,
  payload_sha256: Str,
  metadata_sha256: Str,
  proof_key: Str,
  proof_sha256: Str,
  dependency_keys: List[Str],
  runtime_dependency_keys: List[Str],
}

type RemoteMetadataDto = {name: Str, ver: Str, rel: Str}

type RemoteMetapackageMetadataDto = {
  arch: Str,
  name: Str,
  ver: Str,
  rel: Str,
  deps: List[Str],
  runtime_only_deps: List[Str],
  mkdeps_host: List[Str],
  mkdeps_target: List[Str],
  filetree: List[Record],
  manifest: List[Str],
  package_kind: Str,
  files: List[Record],
}

type ReceiptFormatDto = {format: Str}

## The receipt format this Store writes and reads.
export const receipt_format = "laputa-package-artifact-2"

pure store_layout(root: Path) -> Path {
  fp"{root}/v2"
}

pure object_root(root: Path) -> Path {
  fp"{store_layout(root)}/sha256"
}

pure lock_path(root: Path, key: Str) -> Path {
  fp"{store_layout(root)}/locks/{key}.lock"
}

pure receipt_path(dir: Path) -> Path {
  fp"{dir}/artifact.json"
}

pure payload_path(dir: Path) -> Path {
  fp"{dir}/payload.tar.gz"
}

pure metadata_path(dir: Path) -> Path {
  fp"{dir}/metadata.json"
}

pure proof_path(dir: Path) -> Path {
  fp"{dir}/proof.json"
}

proc require_sha256(value: Str, label: Str) [error] {
  guard pm_digest.digest_is_sha256(value) else {
    return Err(types.PmError.PackageContract(f"{label} must be a lowercase SHA-256 digest"))
  }
}

proc require_key(key: Str) {
  require_sha256(key, "artifact key")
}

pure store_unique_artifact_keys(keys: List[Str]) -> List[Str] {
  var seen: Set[Str] = set.empty()
  let result: List[Str] = collect {
    for key in keys {
      if ! (key in seen) {
        seen = seen.add(key)
        yield key
      }
    }
  }

  result
}

## Returns canonical artifact identities for every build-input PlanNode dependency edge.
## A receipt does not serialize edge kinds: shared Runtime and BuildHost artifacts retain
## their first planned occurrence exactly once while PlanNode keeps the complete edge list.
## Runtime-only and proof edges are absent because neither changes payload identity.
export pure receipt_dependency_keys(node: types.PlanNode) -> List[Str] {
  store_unique_artifact_keys(
    [
      dependency.artifact_key
      for dependency in node.dependencies
      if dependency.kind != .RuntimeOnly and dependency.kind != .Proof
    ],
  )
}

## Returns the canonical runtime-only subset of `receipt_dependency_keys`.
export pure receipt_runtime_dependency_keys(node: types.PlanNode) -> List[Str] {
  store_unique_artifact_keys(
    [
      dependency.artifact_key
      for dependency in node.dependencies
      if dependency.kind == .Runtime
    ],
  )
}

pure receipt_dto(value: types.ArtifactReceipt) -> ArtifactReceiptDto {
  {
    format: value.format,
    key: value.key,
    target: types.target_text(value.target),
    package_name: value.package_name,
    package_id: value.package_id,
    origin: types.artifact_origin_text(value.origin),
    recipe_sha256: value.recipe_sha256,
    executor_sha256: value.executor_sha256,
    payload_sha256: value.payload_sha256,
    metadata_sha256: value.metadata_sha256,
    proof_key: value.proof_key,
    proof_sha256: value.proof_sha256,
    dependency_keys: value.dependency_keys,
    runtime_dependency_keys: value.runtime_dependency_keys,
  }
}

proc receipt_from_dto(value: ArtifactReceiptDto, artifact_dir: Path) -> Result[types.ArtifactReceipt] {
  {
    format: value.format,
    key: value.key,
    target: types.parse_target(value.target)?,
    package_name: value.package_name,
    package_id: value.package_id,
    origin: types.parse_artifact_origin(value.origin)?,
    recipe_sha256: value.recipe_sha256,
    executor_sha256: value.executor_sha256,
    payload_sha256: value.payload_sha256,
    metadata_sha256: value.metadata_sha256,
    proof_key: value.proof_key,
    proof_sha256: value.proof_sha256,
    dependency_keys: value.dependency_keys,
    runtime_dependency_keys: value.runtime_dependency_keys,
    artifact_dir,
  }
}

proc validate_receipt(value: types.ArtifactReceipt, expected_key: Str) {
  guard value.format == receipt_format else {
    return Err(types.PmError.PackageContract(f"unsupported artifact receipt format {value.format}"))
  }

  require_key(expected_key)
  require_key(value.key)

  if value.key != expected_key {
    return Err(types.PmError.PackageContract(f"artifact receipt key {value.key} does not match {expected_key}"))
  }

  if types.pm_target_arch(value.target) == "" {
    return Err(types.PmError.PackageContract("artifact receipt has an unsupported target"))
  }

  if value.package_name == "" or "\n" in value.package_name {
    return Err(types.PmError.PackageContract("artifact receipt package_name is invalid"))
  }

  if value.package_id == "" or "\n" in value.package_id {
    return Err(types.PmError.PackageContract("artifact receipt package_id is invalid"))
  }

  require_sha256(value.recipe_sha256, "artifact receipt recipe_sha256")
  require_sha256(value.executor_sha256, "artifact receipt executor_sha256")
  require_sha256(value.payload_sha256, "artifact receipt payload_sha256")
  require_sha256(value.metadata_sha256, "artifact receipt metadata_sha256")
  require_sha256(value.proof_key, "artifact receipt proof_key")
  require_sha256(value.proof_sha256, "artifact receipt proof_sha256")

  var seen: Set[Str] = set.empty()

  for dependency_key in value.dependency_keys {
    require_sha256(dependency_key, "artifact receipt dependency key")

    if dependency_key in seen {
      return Err(types.PmError.PackageContract(f"artifact receipt repeats dependency key {dependency_key}"))
    }

    seen = seen.add(dependency_key)
  }

  var seen_runtime: Set[Str] = set.empty()

  for dependency_key in value.runtime_dependency_keys {
    require_sha256(dependency_key, "artifact receipt runtime dependency key")

    if ! (dependency_key in seen) {
      return Err(
        types.PmError.PackageContract(f"artifact receipt runtime dependency key {dependency_key} is not a dependency"),
      )
    }

    if dependency_key in seen_runtime {
      return Err(types.PmError.PackageContract(f"artifact receipt repeats runtime dependency key {dependency_key}"))
    }

    seen_runtime = seen_runtime.add(dependency_key)
  }
}

proc read_receipt(dir: Path, expected_key: Str) -> Result[types.ArtifactReceipt] {
  let raw = json.read(receipt_path(dir))?
  let format_field = raw.require(ReceiptFormatDto)?.format

  if format_field != receipt_format {
    return Err(
      types.PmError.PackageContract(
        f"artifact {expected_key} has unsupported receipt format {format_field}; this PM reads {receipt_format}",
      ),
    )
  }

  let value = receipt_from_dto(raw.require()?, dir)?
  validate_receipt(value, expected_key)

  if ! payload_path(dir).exists() or ! metadata_path(dir).exists() or ! proof_path(dir).exists() {
    return Err(types.PmError.PackageContract(f"artifact {expected_key} is incomplete"))
  }

  value
}

proc verify_dir(dir: Path, expected_key: Str) -> Result[types.ArtifactReceipt] {
  let value = read_receipt(dir, expected_key)?
  let payload = payload_path(dir)
  let metadata = metadata_path(dir)
  let proof = proof_path(dir)
  let actual_payload = hash.sha256(payload)?.hex()

  if actual_payload != value.payload_sha256 {
    return Err(types.PmError.PackageContract(f"artifact {expected_key} payload SHA-256 does not match receipt"))
  }

  let actual_metadata = hash.sha256(metadata)?.hex()

  if actual_metadata != value.metadata_sha256 {
    return Err(types.PmError.PackageContract(f"artifact {expected_key} metadata SHA-256 does not match receipt"))
  }

  let actual_proof = hash.sha256(proof)?.hex()

  if actual_proof != value.proof_sha256 {
    return Err(types.PmError.PackageContract(f"artifact {expected_key} proof SHA-256 does not match receipt"))
  }

  value
}

proc receipt_for(
  target: types.Target,
  node: types.PlanNode,
  object: FsRoot,
  dir: Path,
  payload_sha256: Str,
  executor_sha256: Str,
  origin: types.ArtifactOrigin,
) -> Result[types.ArtifactReceipt] {
  require_key(node.artifact_key)
  require_sha256(node.recipe_sha256, "plan node recipe_sha256")
  require_sha256(node.proof_key, "plan node proof_key")
  require_sha256(executor_sha256, "staged executor_sha256")
  require_sha256(payload_sha256, "staged payload_sha256")

  {
    format: receipt_format,
    key: node.artifact_key,
    target,
    package_name: node.name,
    package_id: node.package_id,
    origin,
    recipe_sha256: node.recipe_sha256,
    executor_sha256,
    payload_sha256,
    metadata_sha256: hash.sha256(object.read_bytes(p"metadata.json")?).hex(),
    proof_key: node.proof_key,
    proof_sha256: hash.sha256(object.read_bytes(p"proof.json")?).hex(),
    dependency_keys: receipt_dependency_keys(node),
    runtime_dependency_keys: receipt_runtime_dependency_keys(node),
    artifact_dir: dir,
  }
}

proc install_staged_object(source: Path, object: FsRoot, name: Str) {
  let source_root = fs.open_root(source.parent)?
  fs.root_install_file(source_root, confined.rel(source.name)?, object, confined.rel(name)?, 0o644)
}

proc install_staged_payload(source: Path, object: FsRoot, name: Str) -> Result[Str] {
  let source_root = fs.open_root(source.parent)?
  fs.root_install_file_sha256(source_root, confined.rel(source.name)?, object, confined.rel(name)?, 0o644)?.hex()
}

pure staging_belongs_to(name: Str, key: Str) -> Bool {
  name == key or (name.starts_with(f".{key}.") and name.ends_with(".tmp"))
}

proc reclaim_interrupted_staging(layout: FsRoot, key: Str) {
  let listing = layout.children(p"tmp")?

  guard listing.state == "complete" else {
    return Err(types.PmError.PackageContract("cannot enumerate artifact store staging"))
  }

  for child in listing.children {
    let relative = child.display()
    continue unless staging_belongs_to(child.name, key)
    continue unless layout.stat(confined.rel(relative)?)?.kind == "dir"
    confined.remove_staging(layout, relative, layout.open_root(confined.rel(relative)?)?)
  }
}

enum StoreInput { LocalBuild(types.StagedArtifact), LegacyDownload(types.StagedArtifact), CatalogDownload(types.CatalogStage) }

proc check_catalog_receipt(source: StoreInput, value: types.ArtifactReceipt) {
  if let CatalogDownload(stage) = source {
    let node = stage.node
    guard value.key == node.artifact_key and value.target == stage.target
      and value.package_name == node.name and value.package_id == node.package_id
      and value.recipe_sha256 == node.recipe_sha256 and value.proof_key == node.proof_key
      and value.dependency_keys == receipt_dependency_keys(node)
      and value.runtime_dependency_keys == receipt_runtime_dependency_keys(node)
      and value.executor_sha256 == stage.files.executor_sha256 and value.payload_sha256 == stage.files.payload_sha256
      and value.metadata_sha256 == stage.metadata_sha256 and value.proof_sha256 == stage.proof_sha256 else {
      return Err(types.PmError.PackageContract("artifact receipt differs from verified package catalog"))
    }
  }
}

proc stage_object(
  target: types.Target,
  node: types.PlanNode,
  source: StoreInput,
  object: FsRoot,
  final_dir: Path,
) {
  let staged = match source {
    LocalBuild(files) | LegacyDownload(files) => files
    CatalogDownload(stage) => stage.files
  }
  let origin = match source {
    LocalBuild(_) => types.Built
    LegacyDownload(_) | CatalogDownload(_) => types.Remote
  }
  let copied_payload_sha256 = install_staged_payload(staged.payload, object, "payload.tar.gz")?
  install_staged_object(staged.metadata, object, "metadata.json")
  install_staged_object(staged.proof, object, "proof.json")

  if copied_payload_sha256 != staged.payload_sha256 {
    return Err(
      types.PmError.PackageContract(
        f"staged payload changed after hashing: expected SHA-256 {staged.payload_sha256}, copied {copied_payload_sha256}",
      ),
    )
  }

  let value = receipt_for(target, node, object, final_dir, copied_payload_sha256, staged.executor_sha256, origin)?
  check_catalog_receipt(source, value)
  object.write(p"artifact.json", json.encode(receipt_dto(value))? + "\n")
}

# Unpublish before removing any payload bytes. A crash during recursive cleanup
# then leaves only a temporary entry, never a partially deleted published key.
proc retire_artifact(root: Path, key: Str) {
  require_key(key)
  fp"{store_layout(root)}/tmp".mkdir()
  let layout = fs.open_root(store_layout(root))?
  let source = confined.rel(f"sha256/{key}")?
  if layout.stat(source)?.kind != "dir" {
    return Err(types.PmError.PackageContract(f"artifact {key} is not a directory"))
  }
  let retired = f"tmp/{fs.temp_sibling(fp"{key}")?.name}"
  layout.rename(from: source, to: confined.rel(retired)?)
  layout.fsync(confined.rel("tmp")?)
  layout.fsync(confined.rel("sha256")?)
  confined.remove_staging(layout, retired, layout.open_root(confined.rel(retired)?)?)
}

proc commit_locked(
  target: types.Target,
  root: Path,
  node: types.PlanNode,
  source: StoreInput,
) -> Result[types.ArtifactReceipt] {
  let key = node.artifact_key
  let final_dir = artifact_path(root, key)

  if artifact_available(root, key) {
    let existing = reuse(root, key)?
    if existing.target != target {
      return Err(
        types.PmError.PackageContract(f"artifact {key} target does not match requested {types.target_text(target)}"),
      )
    }

    check_catalog_receipt(source, existing)
    return existing
  }

  # The key lock is held. An old interrupted GC can have left a directory
  # missing one of its fixed files; only those incomplete keys are replaceable.
  if final_dir.exists(follow_symlinks: false) {
    retire_artifact(root, key)
  }
  object_root(root).mkdir()
  fp"{store_layout(root)}/tmp".mkdir()
  let layout = fs.open_root(store_layout(root))?
  let publication_mode = 0o777.clear_bits(fs.umask()?)
  reclaim_interrupted_staging(layout, key)
  let staging_rel = confined.create_staging(layout, "tmp", key)?
  let staging = layout.open_root(confined.rel(staging_rel)?)?

  match stage_object(target, node, source, staging, final_dir) {
    Ok(_) => {}
    Err(problem) => return Err(confined.discard(layout, staging_rel, staging, problem))
  }

  confined.publish(layout, staging_rel, staging, f"sha256/{key}", publication_mode)
  read_receipt(final_dir, key)
}

proc commit_staged(
  target: types.Target,
  root: Path,
  node: types.PlanNode,
  source: StoreInput,
) -> Result[types.ArtifactReceipt] {
  if types.pm_target_arch(target) == "" {
    return Err(types.PmError.PackageContract("artifact commit target is unsupported"))
  }

  let key = node.artifact_key
  require_key(key)
  let lock_file = lock_path(root, key)
  lock_file.parent.mkdir()
  let lock = fs.lock(lock_file)?
  defer fs.unlock(lock)
  commit_locked(target, root, node, source)?
}

proc fetch_remote_object(remote_repo: Str, rel: Path, cache_path: Path, expected_sha256: Str, label: Str) {
  require_sha256(expected_sha256, f"remote {label} SHA-256")
  let failure = remote.try_fetch_repo_file(remote_repo, util.ensure_relative_path(rel, f"remote {label}")?, cache_path)?

  return Err(types.PmError.RemoteFetch(failure)) when failure != ""

  let actual = hash.sha256(cache_path)?.hex()

  if actual != expected_sha256 {
    cache_path.remove()
    return Err(types.PmError.RemoteFetch(f"remote {label} SHA-256 mismatch: expected {expected_sha256}, got {actual}"))
  }
}

proc remote_executor_sha256(metadata: Path, node: types.PlanNode) -> Result[Str] {
  let dto = json.read(metadata)?.require(RemoteMetadataDto)?

  if dto.name != node.name or dto.ver != node.ver or dto.rel != node.rel {
    return Err(types.PmError.PackageContract(f"remote metadata does not match plan node {node.package_id}"))
  }

  let raw = json.read(metadata)?.require(Record)?
  let value: Str = if "executor_sha256" in raw {
    raw.get("executor_sha256")?.require()?
  } else {
    hash.sha256(metadata)?.hex()
  }
  require_sha256(value, "remote metadata executor_sha256")
  value
}

proc verify_remote_metapackage_metadata(metadata: Path, node: types.PlanNode, arch: Str) {
  let dto = json.read(metadata)?.require(RemoteMetapackageMetadataDto)?
  let runtime_dependencies = [
    dependency.name for dependency in node.dependencies if dependency.kind == .Runtime
  ] |> sort
  let runtime_only_dependencies = [
    dependency.name for dependency in node.dependencies if dependency.kind == .RuntimeOnly
  ] |> sort
  let build_host_dependencies = [
    dependency.name for dependency in node.dependencies if dependency.kind == .BuildHost
  ] |> sort
  let build_target_dependencies = [
    dependency.name for dependency in node.dependencies if dependency.kind == .BuildTarget
  ] |> sort
  let metadata_runtime_dependencies = dto.deps |> sort
  let metadata_runtime_only_dependencies = dto.runtime_only_deps |> sort
  let metadata_build_host_dependencies = dto.mkdeps_host |> sort
  let metadata_build_target_dependencies = dto.mkdeps_target |> sort

  if dto.arch != arch or dto.name != node.name or dto.ver != node.ver or dto.rel != node.rel {
    return Err(types.PmError.PackageContract(f"remote metapackage metadata does not match plan node {node.package_id}"))
  }

  if types.parse_package_kind(dto.package_kind)? != .Meta {
    return Err(types.PmError.PackageContract(f"remote metapackage metadata for {node.package_id} declares a payload"))
  }

  if ! dto.filetree.is_empty() or ! dto.manifest.is_empty() or ! dto.files.is_empty() {
    return Err(types.PmError.PackageContract(f"remote metapackage metadata for {node.package_id} declares payload files"))
  }

  if metadata_runtime_dependencies != runtime_dependencies or metadata_runtime_only_dependencies != runtime_only_dependencies or metadata_build_host_dependencies != build_host_dependencies or metadata_build_target_dependencies != build_target_dependencies {
    return Err(types.PmError.PackageContract(f"remote metapackage metadata dependencies do not match plan node {node.package_id}"))
  }
}

proc verify_remote_archive_metadata(metadata: Path, node: types.PlanNode) {
  let raw = json.read(metadata)?.require(Record)?
  return when ! ("package_kind" in raw)

  let kind = types.parse_package_kind(raw.get("package_kind")?.require()?)?

  if kind == .Meta {
    return Err(types.PmError.PackageContract(f"remote archive metadata for {node.package_id} declares a metapackage"))
  }
}

proc remote_staged_artifact_for(
  node: types.PlanNode,
  retrieval: types.RemoteRetrieval,
  remote_repo: Str,
  cache: Path,
) -> Result[types.StagedArtifact] {
  require_key(node.artifact_key)
  let cache_dir = fp"{cache}/{node.artifact_key}"
  let payload = fp"{cache_dir}/payload.tar.gz"
  let metadata = fp"{cache_dir}/metadata.json"
  let proof = fp"{cache_dir}/proof.json"
  cache_dir.mkdir()
  let imported = if types.remote_payload_is_metadata_only(retrieval.payload) {
    fetch_remote_object(remote_repo, fp"{retrieval.metadata}", metadata, retrieval.metadata_sha256, "metadata")
    let executor_sha256 = remote_executor_sha256(metadata, node)?
    verify_remote_metapackage_metadata(metadata, node, retrieval.arch)
    payload.write_atomic(local.metapackage_payload_marker())
    {payload_sha256: hash.sha256(payload)?.hex(), executor_sha256}
  } else {
    let tarball = types.remote_payload_tarball(retrieval.payload)
    let sha256 = types.remote_payload_sha256(retrieval.payload)
    fetch_remote_object(remote_repo, fp"{tarball}", payload, sha256, "payload")
    fetch_remote_object(remote_repo, fp"{retrieval.metadata}", metadata, retrieval.metadata_sha256, "metadata")
    let executor_sha256 = remote_executor_sha256(metadata, node)?
    verify_remote_archive_metadata(metadata, node)
    {payload_sha256: sha256, executor_sha256}
  }
  let {payload_sha256, executor_sha256, ..} = imported
  proof.write_atomic(
    json.encode({
      format: "laputa-package-proof-1",
      origin: "remote",
      package_id: node.package_id,
      proof_key: node.proof_key,
      proof_input_sha256: node.proof_sha256,
      metadata_sha256: retrieval.metadata_sha256,
    })? + "\n",
  )
  {payload, payload_sha256, metadata, proof, executor_sha256}
}

proc remote_staged_artifact(node: types.PlanNode, remote_repo: Str, cache: Path) -> Result[types.StagedArtifact] {
  let retrieval = node.remote

  if retrieval != null {
    return remote_staged_artifact_for(node, retrieval, remote_repo, cache)
  }

  Err(types.PmError.PackageContract(f"remote artifact {node.package_id} has no retrieval coordinates"))
}

## Returns the canonical final directory for an artifact key. `path` is reserved by XSH's standard module namespace, so `artifact_path` is the strict-safe spelling.
export pure artifact_path(root: Path, key: Str) -> Path {
  fp"{object_root(root)}/{key}"
}

## Recognizes an absent or interrupted-GC artifact before planning execution.
## Complete but corrupt receipts still fail normal validation rather than being replaced.
export proc artifact_available(root: Path, key: Str) [fs, error] -> Result[Bool, Error] {
  require_key(key)
  let dir = artifact_path(root, key)
  return false unless dir.exists(follow_symlinks: false)
  if ! dir.is_dir() {
    return Err(types.PmError.PackageContract(f"artifact {key} is not a directory"))
  }
  var complete = true
  for entry in [receipt_path(dir), payload_path(dir), metadata_path(dir), proof_path(dir)] {
    if ! entry.exists(follow_symlinks: false) {
      complete = false
    } else if ! entry.is_file() {
      return Err(types.PmError.PackageContract(f"artifact {key} contains a non-regular object {entry.name}"))
    }
  }
  complete
}

## Returns one completed artifact's validated receipt without re-hashing its objects.
## A final directory appears only through `commit`, which recorded those hashes; use
## `verify_artifact` where an artifact must be re-checked against its receipt.
export proc lookup(root: Path, key: Str) [fs, error] -> Result[types.ArtifactReceipt, Error] {
  require_key(key)
  let final_dir = artifact_path(root, key)

  if ! final_dir.exists() {
    return Err(types.PmError.PackageTarball(f"artifact {key} is missing"))
  }

  read_receipt(final_dir, key)
}

## Returns the immutable proof receipt path for an artifact re-proved under a newer proof key.
export pure reproof_receipt_path(root: Path, artifact_key: Str, proof_key: Str) -> Path {
  fp"{store_layout(root)}/proofs/{artifact_key}/{proof_key}.json"
}

## Returns a completed artifact that this run reports as its own result instead of publishing one.
## A run stopped between the publishing rename and the directory flush leaves an artifact that is
## visible but would not survive a power cut, so this flushes the directory first.
export proc reuse(root: Path, key: Str) [fs, error] -> Result[types.ArtifactReceipt, Error] {
  require_key(key)
  fs.fsync(object_root(root))
  lookup(root, key)?
}

## Re-verifies a receipt at its returned immutable artifact directory before another domain consumes its payload.
export proc verify_receipt(value: types.ArtifactReceipt) [fs, error] -> Result[types.ArtifactReceipt, Error] {
  verify_dir(value.artifact_dir, value.key)
}

## Commits one locally built artifact through a locked temporary directory and an atomic final rename.
export proc commit(
  target: types.Target,
  root: Path,
  node: types.PlanNode,
  staged: types.StagedArtifact,
) [fs, error] -> Result[types.ArtifactReceipt, Error] {
  commit_staged(target, root, node, LocalBuild(staged))?
}

## Commits a verified catalog stage as a remote artifact.
export proc commit_remote_staged(
  target: types.Target,
  root: Path,
  node: types.PlanNode,
  staged: types.CatalogStage,
) [fs, error] -> Result[types.ArtifactReceipt, Error] {
  guard target == staged.target and node == staged.node else {
    return Err(types.PmError.PackageContract("catalog stage belongs to a different target or plan node"))
  }
  commit_staged(target, root, node, CatalogDownload(staged))?
}

## Imports one exact remote artifact into the immutable store without re-resolving remote metadata.
export proc import_remote(
  target: types.Target,
  root: Path,
  node: types.PlanNode,
  remote_repo: Str,
  cache: Path,
) [fs, net, error] -> Result[types.ArtifactReceipt, Error] {
  if types.pm_target_arch(target) == "" {
    return Err(types.PmError.PackageContract("artifact import target is unsupported"))
  }

  let key = node.artifact_key
  require_key(key)
  let lock_file = lock_path(root, key)
  lock_file.parent.mkdir()
  let lock = fs.lock(lock_file)?
  defer fs.unlock(lock)

  if artifact_available(root, key) {
    let existing = reuse(root, key)?
    if existing.target != target {
      return Err(
        types.PmError.PackageContract(f"artifact {key} target does not match requested {types.target_text(target)}"),
      )
    }

    return existing
  }

  commit_locked(target, root, node, LegacyDownload(remote_staged_artifact(node, remote_repo, cache)?))?
}

## Verifies a completed artifact receipt, its key, and hashes of payload, metadata, and proof objects.
export proc verify_artifact(root: Path, key: Str) [fs, error] -> Result[types.ArtifactReceipt, Error] {
  require_key(key)
  let final_dir = artifact_path(root, key)

  if ! final_dir.exists() {
    return Err(types.PmError.PackageTarball(f"artifact {key} is missing"))
  }

  verify_dir(final_dir, key)
}

## Verifies every completed immutable object beneath one Store root in canonical key order.
## Temporary directories and locks are intentionally ignored because they never constitute artifacts.
export proc verify_all(root: Path) [fs, error] -> Result[List[types.ArtifactReceipt], Error] {
  let objects = object_root(root)

  return [] unless objects.exists()

  let receipts: List[types.ArtifactReceipt] = collect {
    for entry in fs.children(objects)? |> sort-by .name {
      guard entry.kind == "dir" else {
        return Err(types.PmError.PackageContract(f"artifact store object {entry.path} is not a directory"))
      }

      yield verify_artifact(root, entry.name)?
    }
  }

  receipts
}

## What one garbage collection removed.
export type StoreGcResult = {artifacts: Int, kept: Int}

## Remove every artifact not in `keep`, with its proofs, lock, and temporary state.
export proc gc(root: Path, keep: List[Str]) [fs, error] -> Result[StoreGcResult, Error] {
  for key in keep {
    require_key(key)
  }

  let kept = {key: true for key in keep}
  var removed = 0
  var remaining = 0
  let objects = object_root(root)

  if objects.exists() {
    for entry in fs.children(objects)? |> sort-by .name {
      if kept.get(entry.name) ?? false {
        remaining += 1
        continue
      }

      retire_artifact(root, entry.name)
      fp"{store_layout(root)}/proofs/{entry.name}".remove()
      lock_path(root, entry.name).remove()
      removed += 1
    }
  }

  let temporary = fp"{store_layout(root)}/tmp"

  if temporary.exists() {
    for entry in fs.children(temporary)? {
      entry.path.remove(missing_ok: false)
    }
  }

  {artifacts: removed, kept: remaining}
}
