##! The signed package head and its compressed catalog object.
use pm.digest as pm_digest
use pm.package_catalog
use pm.types
use system.release_head
use system.signed_head

## The format of the packages head.
export const package_head_format = "laputa-package-head-1"
const head_name = "packages"
const catalog_limit = 256MiB

## A compressed catalog and the descriptor naming its stored bytes.
export type PackedCatalog = {object: release_head.StoredObject, bytes: Bytes}

type PackageHeadPayload = {
  format: Str,
  repository: Str,
  name: Str,
  arch: Str,
  epoch: Int,
  serial: Int,
  issued_at: Int,
  expires_at: Int,
  catalog: release_head.StoredObject,
}

type CatalogObject = {catalog: release_head.StoredObject}

pure valid_object(object: release_head.StoredObject) -> Bool {
  object.size > 0 and object.size <= catalog_limit and pm_digest.digest_is_sha256(object.sha256)
}

pure target_arch(target: types.Target) -> Result[Str, Error] {
  let arch = types.pm_target_arch(target)
  guard arch != "" else { return Err(types.PmError.PackageContract("unsupported package head target")) }
  arch
}

## Encode and compress one validated catalog for immutable storage.
export proc package_head_pack_catalog(value: package_catalog.PackageCatalog) [error] -> Result[PackedCatalog, Error] {
  let raw = bytes.from_text(package_catalog.encode(value)?)
  guard raw.len() <= catalog_limit else { return Err(types.PmError.PackageContract("package catalog exceeds size limit")) }
  let encoded = compression.compress(raw, .Zstd, level: 19)?
  let object = release_head.StoredObject(encoded.len(), encoded.sha256().hex())
  guard valid_object(object) else { return Err(types.PmError.PackageContract("invalid package catalog object")) }
  PackedCatalog(object:, bytes: encoded)
}

## Encode the payload of the packages head for LABEL and the compressed catalog descriptor.
export proc package_head_payload(label: signed_head.HeadLabel, object: release_head.StoredObject) [error] -> Result[Str, Error] {
  guard label.format == package_head_format and label.repository == release_head.repository and label.name == head_name and (label.arch == "x86_64" or label.arch == "aarch64") and valid_object(object) else {
    return Err(types.PmError.PackageContract("invalid package head label or catalog object"))
  }
  json.encode(PackageHeadPayload(
    ...label,
    catalog: object,
  ))
}

## Verify a packages head against TARGET and the caller's trusted roots and accepted state.
export proc package_head_open(data: Bytes, target: types.Target, roots: List[signed_head.PublicKey], accepted: signed_head.AcceptedHead?, now: Int) [error] -> Result[signed_head.VerifiedHead, Error] {
  signed_head.open_head(data, signed_head.HeadExpectation(format: package_head_format, repository: release_head.repository, name: head_name, arch: target_arch(target)?, roots:, accepted:, now:))
}

## Return the catalog descriptor from a verified packages head for TARGET.
export proc package_head_object(head: signed_head.VerifiedHead, target: types.Target) [error] -> Result[release_head.StoredObject, Error] {
  let arch = target_arch(target)?
  guard head.label.format == package_head_format and head.label.repository == release_head.repository and head.label.name == head_name and head.label.arch == arch else {
    return Err(types.PmError.PackageContract("package head does not match target"))
  }
  let object = json.decode(head.payload)?.require(CatalogObject)?.catalog
  guard valid_object(object) else { return Err(types.PmError.PackageContract("invalid package catalog object")) }
  object
}

## Verify the compressed object named by HEAD and decode a catalog for TARGET.
export proc package_head_catalog(head: signed_head.VerifiedHead, target: types.Target, encoded: Bytes) [error] -> Result[package_catalog.PackageCatalog, Error] {
  let object = package_head_object(head, target)?
  guard object.size == encoded.len() and object.sha256 == encoded.sha256().hex() else {
    return Err(types.PmError.PackageContract("package catalog object does not match head"))
  }
  let decoded = compression.decompress(encoded, .Zstd, max_bytes: catalog_limit)?
  let value = package_catalog.decode(decoded as Str)?
  guard types.parse_target(value.target)? == target else {
    return Err(types.PmError.PackageContract("package catalog target does not match head"))
  }
  value
}
