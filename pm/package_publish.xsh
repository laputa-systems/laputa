##! Publish verified package objects to a local immutable repository.
use pm.distribution
use pm.package_catalog as catalog
use pm.package_head
use pm.payload_archive
use pm.publish_head
use pm.signed_head
use pm.types

proc verify_stored_object(object: distribution.StoredObject, file: Path) {
  guard file.metadata()?.kind == "file" else { return Err(types.PmError.PackageContract("package object is not a regular file")) }
  catalog.verify_object(object, file)
}

proc store_object(repository: Path, object: distribution.StoredObject, source: Path) {
  let target = distribution.object_path(repository, object.sha256)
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

## Copy every object named by a verified package head to a second immutable store.
export proc replicate(primary: Path, secondary: Path, target: types.Target, head: signed_head.VerifiedHead) [fs, error] -> Result[Unit, Error] {
  let descriptor = package_head.package_head_object(head, target)?
  let objects_dir = primary / "v3/objects"
  let root = fs.open_root(objects_dir)?
  let replica_dir = secondary / "v3/objects"
  if replica_dir.exists()? {
    let source_dir = fs.stat(objects_dir, follow_symlinks: true)?
    let destination_dir = fs.stat(replica_dir, follow_symlinks: true)?
    guard source_dir.dev != destination_dir.dev or source_dir.ino != destination_dir.ino else {
      return Err(types.PmError.PackageContract("package replica uses the primary object directory"))
    }
  }
  let relative: RelPath = fp"{descriptor.sha256}".require()?
  var chunks: List[Bytes] = []
  var size = 0
  for chunk in root.read_chunks(relative)? {
    guard chunk.len() <= descriptor.size - size else {
      return Err(types.PmError.PackageContract("package catalog exceeds signed size"))
    }
    size += chunk.len()
    chunks += [chunk]
  }
  let value = package_head.package_head_catalog(head, target, bytes.concat(chunks))?
  let objects = catalog.acquisition(value, [row.artifact_key for row in value.packages], [])?
  for object in [descriptor, @objects] {
    verify_stored_object(object, distribution.object_path(primary, object.sha256))?
  }
  for object in [@objects, descriptor] {
    store_object(secondary, object, distribution.object_path(primary, object.sha256))?
  }
}

## Publish a catalog only after verifying each object it names, returning its immutable descriptor.
export proc package_publish_catalog(repository: Path, value: catalog.PackageCatalog) [fs, error] -> Result[distribution.StoredObject, Error] {
  let packed = package_head.package_head_pack_catalog(value)?
  for row in value.packages {
    for object in [row.payload, row.metadata, row.proof] {
      verify_stored_object(object, distribution.object_path(repository, object.sha256))?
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
      let existing = distribution.object_path(repository, reusable.sha256)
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

## Publish an externally signed packages head to two local stores, secondary first.
export proc promote(
  primary: Path, secondary: Path, target: types.Target, data: Bytes, roots: List[signed_head.PublicKey], now: Int,
) [fs, error] -> Result[Unit, Error] {
  let candidate = package_head.package_head_open(data, target, roots, null, now)?
  let main = publish_head.prepare(primary, candidate.label.name, candidate.label.arch)?
  let backup = publish_head.prepare(secondary, candidate.label.name, candidate.label.arch)?
  let first = fs.lock(main.file.parent(), shared: false, nonblocking: true)?
  defer fs.unlock(first)
  let second = fs.lock(backup.file.parent(), shared: false, nonblocking: true)?
  defer fs.unlock(second)
  let previous = publish_head.current(main.file)?
  let replica = publish_head.current(backup.file)?
  # A retry after interruption can find the new head already visible on the secondary.
  guard previous == replica or replica == data or (replica == null and previous == data) else {
    return Err(types.PmError.PackageContract("package heads differ; finish the interrupted publication first"))
  }
  if previous != null {
    let old = package_head.package_head_open(previous, target, roots, null, signed_head.issue_time(previous)?)?
    let _ = package_head.package_head_open(data, target, roots, old.accepted, now)?
  }
  replicate(primary, secondary, target, candidate)?
  publish_head.publish(main, backup, data)
}
