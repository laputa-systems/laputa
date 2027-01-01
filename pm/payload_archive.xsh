##! Shared payload archive encoding and its process-scoped fingerprint.
use store
use types
use confined

## Writes a payload archive with PM's payload encoding.
export proc create(tarball: Path, dest: Path, archive_paths: List[Path]) [fs, error] -> Result[Unit, Error] {
  archive.create(tarball, dest, archive_paths, .Tar, compression: .Gzip, collision: .Replace)
}

proc compute_encoding_fingerprint() -> Result[Str, Error] {
  let handle = fs.tempdir()?
  let root = handle.host_path()?
  defer root.remove()
  let tree = fp"{root}/tree"
  let directory = fp"{tree}/directory"
  let file = fp"{tree}/file"
  let link = fp"{tree}/link"
  tree.mkdir()
  directory.mkdir()
  directory.chmod(0o755)
  file.write("laputa payload encoding fingerprint\n", mode: 0o644)
  link.symlink(to: p"file")
  fs.set_times(file, mtime_sec: 1700000000)
  fs.set_times(directory, mtime_sec: 1700000000)
  fs.set_times(link, mtime_sec: 1700000000, follow_symlinks: false)
  let tarball = fp"{root}/payload.tar.gz"
  create(tarball, tree, [p"directory", p"file", p"link"])
  hash.sha256(tarball)?.hex()
}

## Returns the payload encoder's fingerprint, computed once per process.
export proc encoding_fingerprint() [fs, error] -> Result[Str, Error] {
  let result = utils.cache(compute_encoding_fingerprint).require(Result[Str, Error])?
  result?
}

## Content identities and compressed byte count for a distribution payload.
export type DistributionPayload = {tar_sha256: Str, object_sha256: Str, object_size: Int}

proc recreate_legacy(tarball: Path, tree: Path, destination: Path) [fs, error] {
  let paths = [entry.path for entry in archive.list(tarball, .Tar, compression: .Plain)?]
  archive.extract(tarball, tree, .Tar, compression: .Plain, modes: .Exact)
  archive.create(destination, tree, paths, .Tar, compression: .Gzip)
}

proc publish_verified(source: Path, destination: Path) [fs, error] {
  let source_root = fs.open_root(source.parent)?
  let dest_root = fs.open_root(destination.parent)?
  fs.root_install_file(source_root, confined.rel(source.name)?, dest_root, confined.rel(destination.name)?, 0o644, overwrite: false)
}

## Verifies a stored payload and publishes its reproducible distribution object.
export proc distribution_encode(receipt: types.ArtifactReceipt, destination: Path) [fs, error] -> Result[DistributionPayload, Error] {
  let verified = store.verify_receipt(receipt)?
  let handle = fs.tempdir()?
  let work = handle.host_path()?
  defer work.remove()
  let original = fp"{work}/original.tar.gz"
  fp"{verified.artifact_dir}/payload.tar.gz".copy(to: original)
  if hash.sha256(original)?.hex() != verified.payload_sha256 {
    return Err(types.PmError.PackageContract("payload changed while copying"))
  }
  let tarball = fp"{work}/payload.tar"
  archive.decompress(original, tarball, format: .Gzip)
  let tar_sha256 = hash.sha256(tarball)?.hex()
  let packed = fp"{work}/payload.tar.zst"
  archive.compress(tarball, packed, format: .Zstd)
  let check = fp"{work}/check.tar"
  archive.decompress(packed, check, format: .Zstd)
  if hash.sha256(check)?.hex() != tar_sha256 {
    return Err(types.PmError.PackageContract("distribution payload failed round-trip verification"))
  }
  let legacy = fp"{work}/check.tar.gz"
  recreate_legacy(check, fp"{work}/tree", legacy)
  if hash.sha256(legacy)?.hex() != verified.payload_sha256 {
    return Err(types.PmError.PackageContract("distribution payload cannot reproduce legacy payload"))
  }
  let result = {tar_sha256, object_sha256: hash.sha256(packed)?.hex(), object_size: packed.metadata()?.size}
  publish_verified(packed, destination)
  result
}

## Verifies both identities and restores the exact legacy payload bytes.
export proc distribution_decode(
  source: Path,
  destination: Path,
  tar_sha256: Str,
  object_sha256: Str,
  object_size: Int,
  legacy_sha256: Str,
) [fs, error] -> Result[Unit, Error] {
  let handle = fs.tempdir()?
  let work = handle.host_path()?
  defer work.remove()
  let packed = fp"{work}/payload.tar.zst"
  source.copy(to: packed)
  if packed.metadata()?.size != object_size or hash.sha256(packed)?.hex() != object_sha256 {
    return Err(types.PmError.PackageContract("distribution payload object does not match digest and size"))
  }
  let tarball = fp"{work}/payload.tar"
  archive.decompress(packed, tarball, format: .Zstd)
  if hash.sha256(tarball)?.hex() != tar_sha256 {
    return Err(types.PmError.PackageContract("distribution payload tar digest mismatch"))
  }
  let legacy = fp"{work}/payload.tar.gz"
  recreate_legacy(tarball, fp"{work}/tree", legacy)
  if hash.sha256(legacy)?.hex() != legacy_sha256 {
    return Err(types.PmError.PackageContract("distribution payload legacy digest mismatch"))
  }
  publish_verified(legacy, destination)
}
