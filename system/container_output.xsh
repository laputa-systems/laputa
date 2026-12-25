##! Atomic publication of final profile artifacts from container-local Linux staging to the host output bind mount.
use pm.digest as pm_digest
use system.build_store
## Publication failures at the local-container to host-output boundary.
export error ContainerOutputError = Failed : InvalidData

## One verified file copied into an atomic system bundle.
export type BundleFile = {name: Str, source: Path}

proc bundle_verify_file(source: Path, output: Path) {
  if ! source.exists() or ! source.is_file() or source.metadata()?.size <= 0 {
    return Err(ContainerOutputError.Failed(f"bundle source is missing or empty: {source}"))
  }

  if ! output.exists() or ! output.is_file() or hash.sha256(source)?.hex() != hash.sha256(output)?.hex() {
    return Err(ContainerOutputError.Failed(f"bundle output does not match {source}"))
  }
}

## Write OUTPUT as the `sha256sum` file of FILES, so a bundle that was copied somewhere else can be checked there.
export proc write_bundle_sums(output: Path, files: List[BundleFile]) [fs, error] -> Result[Unit, Error] {
  output.write_lines([f"{hash.sha256(item.source)?.hex()}  {item.name}" for item in files])
}

## Copy one fully produced regular file to its durable host-output destination without exposing a partial final.
export proc publish_final_file(source: Path, output: Path) [fs, error] {
  if ! source.exists() or ! source.is_file() or source.metadata()?.size <= 0 {
    return Err(ContainerOutputError.Failed(f"final publication source is missing or empty: {source}"))
  }

  output.parent.mkdir()
  atomically replace output as temporary {
    let _ = fs.copy_file(source, temporary, sparse: "auto", reflink: "never", overwrite: true)?

    if hash.sha256(source)?.hex() != hash.sha256(temporary)?.hex() {
      return Err(ContainerOutputError.Failed(f"final publication copy does not match {source}"))
    }

    fs.fsync(temporary)
  }
}

## Publishes a complete immutable system bundle before atomically selecting it
## as `current`. Existing completed bundles are reused only when every file
## exactly matches the newly verified local output.
export proc publish_bundle(output_root: Path, key: Str, files: List[BundleFile]) [fs, error] {
  guard pm_digest.digest_is_sha256(key) else {
    return Err(ContainerOutputError.Failed("system bundle key must be a lowercase SHA-256 digest"))
  }

  if files.is_empty() {
    return Err(ContainerOutputError.Failed("system bundle must contain files"))
  }

  var names: Set[Str] = set.empty()
  for item in files {
    if item.name == "" or "/" in item.name or item.name in names {
      return Err(ContainerOutputError.Failed(f"invalid system bundle file name {item.name}"))
    }

    names = names.add(item.name)
    if ! item.source.exists() or ! item.source.is_file() or item.source.metadata()?.size <= 0 {
      return Err(ContainerOutputError.Failed(f"bundle source is missing or empty: {item.source}"))
    }
  }

  let builds = fp"{output_root}/builds"
  let final_dir = fp"{builds}/{key}"
  let temporary = fp"{builds}/.{key}.tmp"
  builds.mkdir()
  let publication = build_store.lock_publication(output_root)?
  defer {
    let _ = fs.unlock(publication)
  }
  let lease = build_store.lease_key(output_root, key)?
  defer {
    let _ = build_store.release_build(lease)
  }
  if final_dir.exists() {
    guard final_dir.is_dir() else {
      return Err(ContainerOutputError.Failed(f"completed bundle path is not a directory: {final_dir}"))
    }

    for item in files {
      bundle_verify_file(item.source, fp"{final_dir}/{item.name}")
    }
  } else {
    temporary.remove()
    defer temporary.remove()
    temporary.mkdir()
    for item in files {
      let destination = fp"{temporary}/{item.name}"
      let _ = fs.copy_file(item.source, destination, sparse: "auto", reflink: "never", overwrite: true)?
      bundle_verify_file(item.source, destination)
      fs.fsync(destination)
    }

    temporary.rename(to: final_dir)
  }

  let current = fp"{output_root}/current"
  atomically replace current as current_temporary {
    current_temporary.symlink(to: fp"builds/{key}")
  }
}
