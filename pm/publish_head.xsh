##! Local immutable head history and secondary-first publication for both distribution clients.
use pm.distribution
use pm.signed_head

## A mutable head and the store that retains its earlier versions.
export type Destination = {store: Path, file: Path}

## Prepare the repository layout for the publisher's exclusive directory lock.
export proc prepare(store: Path, name: Str, arch: Str) [fs, error] -> Result[Destination, Error] {
  guard name != "" and arch != "" and "/" not in name and "/" not in arch else {
    return Err(distribution.UpdateError.Refused("a head must have a name and architecture without path separators"))
  }
  guard store.metadata()?.kind == "dir" else { return Err(distribution.UpdateError.Refused("expected a physical distribution store")) }
  let version = store / "v3"
  for directory in [version, version / "heads", version / "objects"] {
    if ! directory.exists(follow_symlinks: false)? {
      directory.mkdir()?
      fs.fsync(directory.parent())?
    }
    guard directory.metadata()?.kind == "dir" else { return Err(distribution.UpdateError.Refused("unsafe distribution directory")) }
  }
  Destination(store:, file: distribution.head_path(store, name, arch))
}

## Read at most one bounded, regular head or history object without following symlinks.
export proc current(file: Path) [fs, error] -> Result[Bytes?, Error] {
  return Ok(null) unless file.exists(follow_symlinks: false)?
  with root = fs.open_root(file.parent())? {
    let name: RelPath = fp"{file.name()}".require()?
    root.read_regular(name, max_bytes: signed_head.head_limit)?.data
  }
}

proc verify_copy(file: Path, data: Bytes) {
  guard current(file)? == data else { return Err(distribution.UpdateError.Refused("published head differs on readback")) }
  fs.fsync(file)?
  fs.fsync(file.parent())?
}

# A head is also an immutable object for retention. Never replace a previous object.
proc retain(destination: Destination, data: Bytes) {
  let object = distribution.object_path(destination.store, data.sha256().hex())
  if ! object.exists(follow_symlinks: false)? {
    let temporary = fs.temp_sibling(object)?
    temporary.write(data)?
    defer temporary.remove(missing_ok: true)
    fs.fsync(temporary)?
    temporary.hardlink(at: object)?
  }
  verify_copy(object, data)
}

## Hold both directory locks and validate the old heads and all referenced objects before calling.
export proc publish(primary: Destination, secondary: Destination, data: Bytes) [fs, error] -> Result[Unit, Error] {
  retain(primary, data)
  retain(secondary, data)
  for file in [secondary.file, primary.file] {
    if current(file)? != data { file.write_atomic(data)? }
    verify_copy(file, data)
  }
}
