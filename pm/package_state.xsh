##! Durable anti-rollback state for signed package heads.
use pm.digest as pm_digest
use pm.package_head
use pm.types
use system.signed_head

## A package head acceptance state that is damaged or unsafe to use.
export error PackageStateError = Corrupt(message: Str)

## The accepted head for TARGET under STATE_DIR, shared by all origins.
export pure package_state_path(state_dir: Path, target: types.Target) -> Result[Path, Error] {
  let arch = types.pm_target_arch(target)
  guard arch != "" else { return Err(types.PmError.PackageContract("unsupported package head target")) }
  state_dir / "package-heads" / f"packages-{arch}.json"
}

proc read_accepted(directory: Path, file: Path) -> Result[signed_head.AcceptedHead?, Error] {
  return Ok(null) unless file.exists(follow_symlinks: false)?
  let bad = PackageStateError.Corrupt("accepted package head state is corrupt; refusing rollback")
  with root = fs.open_root(directory)? {
    let name: RelPath = fp"{file.name()}".require()?
    let metadata = file.metadata()?
    guard metadata.kind == "file" and metadata.size <= signed_head.head_limit else { return Err(bad) }
    let snapshot = root.read_regular(name, max_bytes: signed_head.head_limit)?
    let decoded = try { json.decode(snapshot.data as Str)?.require_exact(signed_head.AcceptedHead)? }
    if decoded is Err(_) { return Err(bad) }
    let value = decoded?
    let public = value.release_key.key.base64_decode()
    guard value.epoch > 0 and value.serial > 0 and value.time_floor > 0 and pm_digest.digest_is_sha256(value.payload_sha256) and value.release_key.algorithm == "ed25519" and public is Ok(_) else { return Err(bad) }
    guard public?.len() == 32 else { return Err(bad) }
    return Ok(value)
  }
}

## Verify HEAD against the latest durable floor under its selector lock and persist acceptance.
## The outer result reports local state failures; the inner result is a head refusal.
export proc package_state_accept(
  state_dir: Path, data: Bytes, target: types.Target, roots: List[signed_head.PublicKey], now: Int,
) [fs, error] -> Result[Result[signed_head.VerifiedHead, Error], Error] {
  let file = package_state_path(state_dir, target)?
  state_dir.mkdir(parents: true)?
  guard state_dir.metadata()?.kind == "dir" else { return Err(PackageStateError.Corrupt("package state directory is not a directory")) }
  let directory = file.parent()
  directory.mkdir()?
  guard directory.metadata()?.kind == "dir" else { return Err(PackageStateError.Corrupt("package head state directory is not a directory")) }
  fs.fsync(state_dir.parent())?
  fs.fsync(state_dir)?
  let lock_file = fp"{file}.lock"
  if lock_file.exists(follow_symlinks: false)? {
    guard lock_file.metadata()?.kind == "file" else { return Err(PackageStateError.Corrupt("package head lock is not a regular file")) }
  }
  let held = fs.lock(lock_file, shared: false)?
  defer fs.unlock(held)
  let accepted = read_accepted(directory, file)?
  let opened = package_head.package_head_open(data, target, roots, accepted, now)
  if let Ok(head) = opened {
    file.write_atomic(json.encode(head.accepted)? + "\n")?
    fs.fsync(file)?
    fs.fsync(directory)?
  }
  Ok(opened)
}
