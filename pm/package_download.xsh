##! Acquire package objects from static origins into a verified local cache.
use pm.package_catalog as catalog
use pm.types
use system.release_head
use system.updater

proc verify_cached(object: release_head.StoredObject, file: Path) {
  with root = fs.open_root(file.parent())? {
    let name: RelPath = fp"{object.sha256}".require()?
    let metadata = root.metadata(name)?
    guard metadata.kind == "file" and metadata.size == object.size else {
      return Err(types.PmError.PackageContract("cached package object is not a regular file of the expected size"))
    }
    guard hash.digest_stream(root.read_chunks(name)?, "sha256")?.hex() == object.sha256 else {
      return Err(types.PmError.PackageContract("package object does not match catalog"))
    }
  }
}

proc acquire_object(origins: List[updater.Origin], object: release_head.StoredObject, cache: Path) -> Result[Path, Error] {
  let destination = cache / object.sha256
  if destination.exists(follow_symlinks: false)? {
    verify_cached(object, destination)?
    return Ok(destination)
  }
  let root = fs.open_root(cache)?
  let temporary = root.tempdir(prefix: ".package-download-")?
  let directory = temporary.host_path()?
  defer directory.remove()
  let downloaded = updater.fetch_object(origins, object, directory)?
  verify_cached(object, downloaded)?
  match fs.rename_noreplace(downloaded, destination) {
    Ok(_) => {}
    Err(problem) => { return Err(problem) unless destination.exists(follow_symlinks: false)? }
  }
  verify_cached(object, destination)?
  destination
}

## Return required catalog objects absent from CACHE after verifying every present object.
export proc package_download_missing(value: catalog.PackageCatalog, keys: List[Str], cache: Path) [fs, error] -> Result[List[release_head.StoredObject], Error] {
  let objects = catalog.acquisition(value, keys, [])?
  return objects unless cache.exists(follow_symlinks: false)?
  guard cache.metadata()?.kind == "dir" else {
    return Err(types.PmError.PackageContract("package object cache is not a directory"))
  }
  var missing: List[release_head.StoredObject] = []
  for object in objects {
    let file = cache / object.sha256
    if file.exists(follow_symlinks: false)? { verify_cached(object, file)? } else { missing += [object] }
  }
  missing
}

## Acquire objects from an authenticated catalog, returning cache paths in acquisition order.
## An error may leave other verified objects in CACHE; partial transfers are discarded.
export proc package_download_acquire(
  value: catalog.PackageCatalog,
  keys: List[Str],
  origins: List[updater.Origin],
  cache: Path,
) [fs, net, time, error] -> Result[List[Path], Error] {
  let objects = catalog.acquisition(value, keys, [])?
  cache.mkdir(parents: true)?
  let needed = package_download_missing(value, keys, cache)?
  let _ = needed |> par-map(jobs: 8) { |object| acquire_object(origins, object, cache)? }
  for object in objects { verify_cached(object, cache / object.sha256)? }
  [cache / object.sha256 for object in objects]
}
