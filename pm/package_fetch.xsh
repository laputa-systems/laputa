##! Stage artifacts from an authenticated package catalog and a local static repository.
use pm.package_catalog as catalog
use pm.payload_archive
use pm.store
use pm.types
use pm.util
use system.release_head

type MetadataIdentity = {name: Str, ver: Str, rel: Str}

proc verified_object(repository: Path?, cache: Path, object: release_head.StoredObject) -> Result[Path, Error] {
  let destination = cache / object.sha256
  if destination.exists(follow_symlinks: false)? {
    guard destination.metadata()?.kind == "file" else {
      return Err(types.PmError.PackageContract("cached package object is not a regular file"))
    }
    catalog.verify_object(object, destination)?
    return Ok(destination)
  }
  guard repository != null else {
    return Err(types.PmError.PackageContract("package object is absent from cache"))
  }
  let root = fs.open_root(cache)?
  let temporary = root.tempdir(prefix: ".object-")?
  let directory = temporary.host_path()?
  defer directory.remove()
  let copied = directory / "object"
  (repository / "v3/objects" / object.sha256).copy(to: copied)?
  catalog.verify_object(object, copied)?
  match fs.rename_noreplace(copied, destination) {
    Ok(_) => {}
    Err(problem) => {
      return Err(problem) unless destination.exists(follow_symlinks: false)?
      guard destination.metadata()?.kind == "file" else {
        return Err(types.PmError.PackageContract("cached package object is not a regular file"))
      }
      catalog.verify_object(object, destination)?
    }
  }
  Ok(destination)
}

proc stage(
  value: catalog.PackageCatalog,
  target: types.Target,
  node: types.PlanNode,
  repository: Path?,
  cache: Path,
  staging: Path,
) [fs, error] -> Result[types.CatalogStage, Error] {
  catalog.validate(value)?
  guard value.target == types.target_text(target) and node.package_id == util.package_id(node.name, node.ver, node.rel) else {
    return Err(types.PmError.PackageContract("package target or identity differs from plan"))
  }
  var selected: catalog.PackageRow? = null
  for row in value.packages {
    if row.artifact_key == node.artifact_key { selected = row }
  }
  guard selected != null else { return Err(types.PmError.PackageContract("artifact is absent from package catalog")) }
  let row = selected
  guard row.name == node.name and row.ver == node.ver and row.rel == node.rel and row.recipe_sha256 == node.recipe_sha256 and row.proof_key == node.proof_key and row.proof_sha256 == node.proof_sha256 and row.dependency_keys == store.receipt_dependency_keys(node) and row.runtime_dependency_keys == store.receipt_runtime_dependency_keys(node) else {
    return Err(types.PmError.PackageContract("package catalog identity differs from plan"))
  }
  guard ! staging.exists(follow_symlinks: false)? else { return Err(types.PmError.PackageContract("package staging already exists")) }
  if repository != null { cache.mkdir(parents: true)? }
  guard cache.exists(follow_symlinks: false)? and cache.metadata()?.kind == "dir" else {
    return Err(types.PmError.PackageContract("package object cache is not a directory"))
  }
  let packed = verified_object(repository, cache, row.payload)?
  let metadata = verified_object(repository, cache, row.metadata)?
  let proof_file = verified_object(repository, cache, row.proof)?
  let parent = fs.open_root(staging.parent())?
  let temporary = parent.tempdir(prefix: ".package-")?
  let work = temporary.host_path()?
  defer { if work.exists()? { work.remove()? } }
  let staged_payload = work / "payload.tar.gz"
  let staged_metadata = work / "metadata.json"
  let staged_proof = work / "proof.json"
  metadata.copy(to: staged_metadata)?
  proof_file.copy(to: staged_proof)?
  catalog.verify_object(row.metadata, staged_metadata)?
  catalog.verify_object(row.proof, staged_proof)?
  let identity = json.read(staged_metadata)?.require(MetadataIdentity)?
  guard identity.name == row.name and identity.ver == row.ver and identity.rel == row.rel else {
    return Err(types.PmError.PackageContract("package metadata identity differs from catalog"))
  }
  catalog.package_verify_proof(staged_proof, node, row.legacy_payload_sha256, row.metadata.sha256, .Remote)?
  payload_archive.distribution_decode(packed, staged_payload, row.tar_sha256, row.payload.sha256, row.payload.size, row.legacy_payload_sha256)?
  guard hash.sha256(staged_payload)?.hex() == row.legacy_payload_sha256 else {
    return Err(types.PmError.PackageContract("staged payload differs from catalog"))
  }
  fs.rename_noreplace(work, staging)?
  let files: types.StagedArtifact = {
    payload: staging / "payload.tar.gz", payload_sha256: row.legacy_payload_sha256,
    metadata: staging / "metadata.json", proof: staging / "proof.json", executor_sha256: row.executor_sha256,
  }
  {target, node, files, metadata_sha256: row.metadata.sha256, proof_sha256: row.proof.sha256}
}

## Stage one planned artifact from an authenticated catalog. REPOSITORY, CACHE and STAGING are separate caller-owned locations; STAGING must not exist.
export proc package_fetch_stage(
  value: catalog.PackageCatalog,
  target: types.Target,
  node: types.PlanNode,
  repository: Path,
  cache: Path,
  staging: Path,
) [fs, error] -> Result[types.CatalogStage, Error] {
  stage(value, target, node, repository, cache, staging)
}

## Stage one planned artifact using only an existing verified object cache. STAGING must not exist.
export proc package_fetch_cached(
  value: catalog.PackageCatalog,
  target: types.Target,
  node: types.PlanNode,
  cache: Path,
  staging: Path,
) [fs, error] -> Result[types.CatalogStage, Error] {
  stage(value, target, node, null, cache, staging)
}
