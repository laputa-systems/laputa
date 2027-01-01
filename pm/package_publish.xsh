##! Publish verified package objects to a local immutable repository.
use pm.package_catalog as catalog
use pm.package_head
use pm.payload_archive
use pm.types
use system.publisher
use system.release_head

proc verify_stored_object(object: release_head.StoredObject, file: Path) {
  guard file.metadata()?.kind == "file" else { return Err(types.PmError.PackageContract("package object is not a regular file")) }
  catalog.verify_object(object, file)
}

proc store_object(repository: Path, object: release_head.StoredObject, source: Path) {
  let target = publisher.object_path(repository, object.sha256)
  if target.exists()? {
    verify_stored_object(object, target)?
    return
  }
  target.parent().mkdir()
  let temporary = fs.temp_sibling(target)?
  let _ = fs.copy_file(source, temporary, overwrite: false)?
  defer temporary.remove(missing_ok: true)
  catalog.verify_object(object, temporary)?
  fs.fsync(temporary)
  match temporary.hardlink(at: target) {
    Ok(_) => fs.fsync(target.parent())?
    Err(failure) => {
      return Err(failure) unless target.exists()?
    }
  }
  verify_stored_object(object, target)
}

## Publish a catalog only after verifying each object it names, returning its immutable descriptor.
export proc package_publish_catalog(repository: Path, value: catalog.PackageCatalog) [fs, error] -> Result[release_head.StoredObject, Error] {
  let packed = package_head.package_head_pack_catalog(value)?
  for row in value.packages {
    for object in [row.payload, row.metadata, row.proof] {
      verify_stored_object(object, publisher.object_path(repository, object.sha256))?
    }
  }
  let handle = fs.tempdir()?
  let work = handle.host_path()?
  defer work.remove()
  let source = work / "catalog.zst"
  source.write(packed.bytes)
  store_object(repository, packed.object, source)?
  packed.object
}

## Publish the supplied packages and return their validated catalog. PREVIOUS supplies reusable objects from the same repository.
export proc publish(
  repository: Path,
  target: types.Target,
  publications: List[types.RepoPublication],
  previous: catalog.PackageCatalog?,
) [fs, error] -> Result[catalog.PackageCatalog, Error] {
  let target_name = types.target_text(target)
  var known = catalog.PackageCatalog(format: catalog.format, target: target_name, packages: [])
  catalog.validate(known)?
  if previous != null {
    catalog.validate(previous)?
    guard previous.target == target_name else { return Err(types.PmError.PackageContract("previous package catalog target differs")) }
    known = previous
  }
  let handle = fs.tempdir()?
  let work = handle.host_path()?
  defer work.remove()
  var rows: List[catalog.PackageRow] = []
  for value in publications {
    guard value.receipt.target == target else { return Err(types.PmError.PackageContract("publication target differs")) }
    let tarball = fp"{work}/payload.tar"
    archive.decompress(value.payload, tarball, format: .Gzip)
    let tar_sha256 = hash.sha256(tarball)?.hex()
    tarball.remove()
    let reusable = catalog.reusable_payload(known, tar_sha256)?
    let encoded = fp"{work}/payload.tar.zst"
    let source = if reusable != null {
      let existing = publisher.object_path(repository, reusable.sha256)
      verify_stored_object(reusable, existing)?
      let restored = fp"{work}/restored.tar.gz"
      payload_archive.distribution_decode(existing, restored, tar_sha256, reusable.sha256, reusable.size, value.receipt.payload_sha256)?
      restored.remove()
      existing
    } else {
      let _ = payload_archive.distribution_encode(value.receipt, encoded)?
      encoded
    }
    let row = catalog.publication_row(value, source)?
    store_object(repository, row.payload, source)?
    store_object(repository, row.metadata, value.metadata)?
    store_object(repository, row.proof, value.proof)?
    rows += [row]
    if reusable == null {
      known = {...known, packages: [@known.packages, row]}
      encoded.remove()
    }
  }
  let result = catalog.PackageCatalog(format: catalog.format, target: target_name, packages: rows)
  catalog.validate(result)?
  result
}
