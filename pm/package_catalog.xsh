##! Typed metadata and immutable object coordinates for package distribution.
use pm.digest as pm_digest
use pm.proof as pm_proof
use pm.store
use pm.types
use system.release_head

## A package identity and its immutable distribution objects.
export type PackageRow = {
  name: Str,
  ver: Str,
  rel: Str,
  artifact_key: Str,
  recipe_sha256: Str,
  executor_sha256: Str,
  proof_key: Str,
  proof_sha256: Str,
  legacy_payload_sha256: Str,
  tar_sha256: Str,
  payload: release_head.StoredObject,
  metadata: release_head.StoredObject,
  proof: release_head.StoredObject,
  dependency_keys: List[Str],
  runtime_dependency_keys: List[Str],
}

## Catalog for one PM target.
export type PackageCatalog = {format: Str, target: Str, packages: List[PackageRow]}

## Package catalog format.
export const format = "laputa-package-catalog-1"

type PackageMetadata = {name: Str, ver: Str, rel: Str}
type ProofFormatDto = {format: Str}
type RemoteProof = {format: Str, origin: Str, package_id: Str, proof_key: Str, proof_input_sha256: Str, metadata_sha256: Str}

enum PublicationProofFormat { Built, Remote }

pure parse_publication_proof_format(raw_format: Str) -> Result[PublicationProofFormat, Error] {
  match raw_format {
    "laputa-package-proof-3" => Ok(.Built)
    "laputa-package-proof-1" => Ok(.Remote)
    else => Err(types.PmError.PackageContract("unsupported package proof format"))
  }
}

## Verify the proof format and its binding to the planned package and object digests.
export proc package_verify_proof(file: Path, node: types.PlanNode, payload_sha256: Str, metadata_sha256: Str, origin: types.ArtifactOrigin) [fs, error] -> Result[Unit, Error] {
  let raw = json.read(file)?
  let proof_format = parse_publication_proof_format(raw.require(ProofFormatDto)?.format)?
  match proof_format {
    Built => pm_proof.verify_artifact_receipt(file, node, payload_sha256)?
    Remote => {
      guard origin == .Remote else { return Err(types.PmError.PackageContract("built publication requires a built proof")) }
      let value = raw.require(RemoteProof)?
      guard value.origin == "remote" and value.package_id == node.package_id and value.proof_key == node.proof_key and value.proof_input_sha256 == node.proof_sha256 and value.metadata_sha256 == metadata_sha256 else {
        return Err(types.PmError.PackageContract("remote proof identity differs from package"))
      }
    }
  }
}

## Construct a row from a verified PM publication and encoded payload.
export proc publication_row(value: types.RepoPublication, encoded: Path) [fs, error] -> Result[PackageRow, Error] {
  let receipt = store.verify_receipt(value.receipt)?
  let node = value.node
  guard receipt == value.receipt and receipt.key == node.artifact_key and receipt.package_name == node.name and receipt.package_id == node.package_id and receipt.recipe_sha256 == node.recipe_sha256 and receipt.dependency_keys == store.receipt_dependency_keys(node) and receipt.runtime_dependency_keys == store.receipt_runtime_dependency_keys(node) else {
    return Err(types.PmError.PackageContract("publication does not match its artifact receipt"))
  }
  guard hash.sha256(value.payload)?.hex() == receipt.payload_sha256 else { return Err(types.PmError.PackageContract("publication payload changed")) }
  guard hash.sha256(value.metadata)?.hex() == receipt.metadata_sha256 else { return Err(types.PmError.PackageContract("publication metadata changed")) }
  let core = json.read(value.metadata)?.require(PackageMetadata)?
  guard core.name == node.name and core.ver == node.ver and core.rel == node.rel else { return Err(types.PmError.PackageContract("publication metadata identity differs")) }
  if receipt.origin == .Remote {
    guard hash.sha256(value.proof)?.hex() == receipt.proof_sha256 and receipt.proof_key == node.proof_key else {
      return Err(types.PmError.PackageContract("remote publication proof changed"))
    }
  }
  package_verify_proof(value.proof, node, receipt.payload_sha256, receipt.metadata_sha256, receipt.origin)?
  let temp = fs.tempdir()?
  let directory = temp.host_path()?
  defer directory.remove()
  let original_tar = fp"{directory}/original.tar"
  let encoded_tar = fp"{directory}/encoded.tar"
  compression.transform(value.payload, original_tar, format: "gzip", decode: true)?
  compression.transform(encoded, encoded_tar, format: "zstd", decode: true)?
  let tar_sha256 = hash.sha256(original_tar)?.hex()
  guard tar_sha256 == hash.sha256(encoded_tar)?.hex() else { return Err(types.PmError.PackageContract("encoded payload differs from artifact tar")) }
  let payload = release_head.StoredObject(sha256: hash.sha256(encoded)?.hex(), size: encoded.metadata()?.size)
  let metadata = release_head.StoredObject(sha256: receipt.metadata_sha256, size: value.metadata.metadata()?.size)
  let proof = release_head.StoredObject(sha256: hash.sha256(value.proof)?.hex(), size: value.proof.metadata()?.size)
  let row: PackageRow = {
    name: node.name, ver: node.ver, rel: node.rel, artifact_key: node.artifact_key,
    recipe_sha256: node.recipe_sha256, executor_sha256: receipt.executor_sha256,
    proof_key: node.proof_key, proof_sha256: node.proof_sha256,
    legacy_payload_sha256: receipt.payload_sha256, tar_sha256, payload, metadata, proof,
    dependency_keys: receipt.dependency_keys, runtime_dependency_keys: receipt.runtime_dependency_keys,
  }
  guard valid_object(payload) and valid_object(metadata) and valid_object(proof) else {
    return Err(types.PmError.PackageContract("empty publication object"))
  }
  row
}

pure valid_object(value: release_head.StoredObject) -> Bool {
  value.size > 0 and pm_digest.digest_is_sha256(value.sha256)
}

## Verify a downloaded or cached object's bytes against the catalog.
export proc verify_object(value: release_head.StoredObject, file: Path) [fs, error] -> Result[Unit, Error] {
  guard valid_object(value) and file.metadata()?.size == value.size and hash.sha256(file)?.hex() == value.sha256 else {
    return Err(types.PmError.PackageContract("package object does not match catalog"))
  }
  Ok()
}

## Reject malformed identities, inconsistent object descriptions, and conflicting payload reuse.
export pure validate(value: PackageCatalog) -> Result[Unit, Error] {
  guard value.format == format else {
    return Err(types.PmError.PackageContract("unsupported package catalog format or target"))
  }
  let target = types.parse_target(value.target)?
  guard target != .TargetReserved and types.target_text(target) == value.target else {
    return Err(types.PmError.PackageContract("unsupported or noncanonical package catalog target"))
  }
  var keys: Map[Bool] = {}
  var objects: Map[Int] = {}
  var payloads: Map[release_head.StoredObject] = {}
  var tar_by_payload: Map[Str] = {}
  for row in value.packages {
    let digests = [row.artifact_key, row.recipe_sha256, row.executor_sha256, row.proof_key, row.proof_sha256, row.legacy_payload_sha256, row.tar_sha256] + row.dependency_keys + row.runtime_dependency_keys
    guard row.name != "" and row.ver != "" and row.rel != "" and (digests |> all { |d| pm_digest.digest_is_sha256(d) }) else {
      return Err(types.PmError.PackageContract("invalid package catalog identity"))
    }
    guard row.artifact_key not in keys else {
      return Err(types.PmError.PackageContract("duplicate package catalog artifact key"))
    }
    keys[row.artifact_key] = true
    var dependencies: Map[Bool] = {}
    for key in row.dependency_keys { dependencies[key] = true }
    for key in row.runtime_dependency_keys {
      guard key in dependencies else { return Err(types.PmError.PackageContract("runtime dependency is not a dependency")) }
    }
    for object in [row.payload, row.metadata, row.proof] {
      guard valid_object(object) else { return Err(types.PmError.PackageContract("invalid package catalog object")) }
      if object.sha256 in objects {
        guard objects.get(object.sha256)? == object.size else { return Err(types.PmError.PackageContract("conflicting object size")) }
      } else {
        objects[object.sha256] = object.size
      }
    }
    if row.tar_sha256 in payloads {
      guard payloads.get(row.tar_sha256)? == row.payload else { return Err(types.PmError.PackageContract("conflicting payload for tar digest")) }
    } else {
      payloads[row.tar_sha256] = row.payload
    }
    if row.payload.sha256 in tar_by_payload {
      guard tar_by_payload.get(row.payload.sha256)? == row.tar_sha256 else { return Err(types.PmError.PackageContract("conflicting tar digest for payload")) }
    } else {
      tar_by_payload[row.payload.sha256] = row.tar_sha256
    }
  }
  Ok()
}

## Encode a validated catalog.
export proc encode(value: PackageCatalog) [error] -> Result[Str, Error] {
  validate(value)?
  json.encode(value)
}

## Decode and validate untrusted catalog metadata.
export proc decode(text: Str) [error] -> Result[PackageCatalog, Error] {
  let value = json.decode(text)?.require_exact(PackageCatalog)?
  validate(value)?
  value
}

## Find an existing payload by the digest of its uncompressed tar bytes.
export pure reusable_payload(value: PackageCatalog, tar_sha256: Str) -> Result[release_head.StoredObject?, Error] {
  validate(value)?
  guard pm_digest.digest_is_sha256(tar_sha256) else { return Err(types.PmError.PackageContract("invalid tar digest")) }
  for row in value.packages { return row.payload when row.tar_sha256 == tar_sha256 }
  Ok(null)
}

## Plan the distinct objects absent from a verified local object cache.
export pure acquisition(value: PackageCatalog, keys: List[Str], present: List[Str]) -> Result[List[release_head.StoredObject], Error] {
  validate(value)?
  var needed: List[release_head.StoredObject] = []
  var seen: Map[Bool] = {}
  for digest in present { seen[digest] = true }
  var rows: Map[PackageRow] = {}
  for row in value.packages { rows[row.artifact_key] = row }
  for key in keys {
    guard key in rows else { return Err(types.PmError.PackageContract(f"artifact {key} is missing from package catalog")) }
    let row = rows.get(key)?
    for object in [row.payload, row.metadata, row.proof] {
      if object.sha256 not in seen {
        needed += [object]
        seen[object.sha256] = true
      }
    }
  }
  Ok(needed)
}
