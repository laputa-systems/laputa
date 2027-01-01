use pm.package_catalog as catalog
use pm.package_head
use pm.package_state
use pm.types
use system.release_head
use system.signed_head

pure seed(fill: Int) -> Result[Bytes, Error] { bytes.from_ints([fill for _ in range(32)]) }

proc head(target: types.Target, serial: Int, change: Str) -> Result[Bytes, Error] {
  let value: catalog.PackageCatalog = {format: catalog.format, target: types.target_text(target), packages: []}
  let packed = package_head.package_head_pack_catalog(value)?
  let release = seed(2)?
  let statement = signed_head.sign_statement(release_head.repository, 1, signed_head.public_key(release)?, seed(1)?)?
  let arch = types.pm_target_arch(target)
  let label: signed_head.HeadLabel = {format: package_head.package_head_format, repository: release_head.repository, name: "packages", arch, epoch: 1, serial, issued_at: 1000, expires_at: 2000}
  let payload = package_head.package_head_payload(label, packed.object)?
  let changed = if change == "" { payload } else { payload.replace("\"serial\":", with: f"\"extra\":\"{change}\",\"serial\":") }
  signed_head.seal(statement, changed, release)
}

test accepted_heads_survive_restart_and_are_scoped_by_architecture [fs, error] { |ctx|
  let state = test.temp_dir(ctx, name: "package-state")?
  let target = types.X86_64LinuxMusl
  let arm = types.Aarch64LinuxMusl
  let roots = [signed_head.public_key(seed(1)?)?]
  let one = head(target, 1, "")?
  let two = head(target, 2, "")?
  let initial = (package_state.package_state_accept(state, one, target, roots, 1500)?)?
  assert initial.label.serial == 1
  let path = package_state.package_state_path(state, target)?
  assert path == state / "package-heads/packages-x86_64.json"
  assert json.read(path)?.require_exact(signed_head.AcceptedHead)? == initial.accepted
  let next = (package_state.package_state_accept(state, two, target, roots, 1500)?)?
  assert next.label.serial == 2
  assert package_state.package_state_accept(state, one, target, roots, 1500)? is Err(signed_head.HeadError.Older {..})
  assert (package_state.package_state_accept(state, two, target, roots, 1500)?)? == next
  let changed = head(target, 2, "different")?
  assert package_state.package_state_accept(state, changed, target, roots, 1500)? is Err(signed_head.HeadError.Refused {..})
  let arm_head = head(arm, 1, "")?
  let arm_accepted = (package_state.package_state_accept(state, arm_head, arm, roots, 1500)?)?
  assert arm_accepted.label.serial == 1
  assert json.read(path)?.require_exact(signed_head.AcceptedHead)? == next.accepted
  assert package_state.package_state_accept(state, two, target, roots, 999)? is Err(signed_head.HeadError.Refused {..})
}

test corrupt_accepted_state_fails_closed [fs, error] { |ctx|
  let state = test.temp_dir(ctx, name: "package-state-corrupt")?
  let target = types.X86_64LinuxMusl
  let roots = [signed_head.public_key(seed(1)?)?]
  let data = head(target, 1, "")?
  let accepted = (package_state.package_state_accept(state, data, target, roots, 1500)?)?
  let file = package_state.package_state_path(state, target)?
  let saved = file.read_text()?
  file.chmod(0o000)?
  let unreadable = file.read_bytes() is Err(_)
  let attempt = package_state.package_state_accept(state, data, target, roots, 1500)
  file.chmod(0o600)?
  if unreadable {
    assert attempt is Err(_)
    assert !(attempt is Err(package_state.PackageStateError.Corrupt {..}))
    assert file.read_text()? == saved
  } else {
    assert (attempt?)? == accepted
  }
  for invalid in ["", "{}", "not json", json.encode({...accepted.accepted, serial: 0})?, json.encode({...accepted.accepted, payload_sha256: "bad"})?, json.encode({...accepted.accepted, release_key: {algorithm: "other", key: accepted.accepted.release_key.key}})?] {
    file.write(invalid)?
    assert package_state.package_state_accept(state, data, target, roots, 1500) is Err(package_state.PackageStateError.Corrupt {..})
    assert file.read_text()? == invalid
  }
  file.write(bytes.from_ints([255])?)?
  assert package_state.package_state_accept(state, data, target, roots, 1500) is Err(package_state.PackageStateError.Corrupt {..})
  file.write(bytes.zero(signed_head.head_limit + 1)?)?
  assert package_state.package_state_accept(state, data, target, roots, 1500) is Err(package_state.PackageStateError.Corrupt {..})
  file.remove()?
  file.symlink(to: state / "absent")?
  assert package_state.package_state_accept(state, data, target, roots, 1500) is Err(package_state.PackageStateError.Corrupt {..})
  file.remove()?
  file.write(saved)?
  assert (package_state.package_state_accept(state, data, target, roots, 1500)?)? == accepted
  let link = state.parent() / "package-state-link"
  link.symlink(to: state)?
  assert package_state.package_state_accept(link, data, target, roots, 1500) is Err(_)
  let lock = fp"{file}.lock"
  lock.remove()?
  lock.symlink(to: file)?
  assert package_state.package_state_accept(state, data, target, roots, 1500) is Err(package_state.PackageStateError.Corrupt {..})
}

test restart_refuses_a_stale_head [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "package-state-restart")?
  let state = root / "state"
  let older = root / "old.head"
  let newer = root / "new.head"
  older.write(head(.X86_64LinuxMusl, 1, "")?)?
  newer.write(head(.X86_64LinuxMusl, 2, "")?)?
  let script = root / "client.xsh"
  script.write("""use pm.package_state
use pm.types
use system.signed_head

cli main(state: Path, file: Path) {
  let seed = bytes.from_ints([1 for _ in range(32)])?
  let roots = [signed_head.public_key(seed)?]
  let _ = (package_state.package_state_accept(state, file.read_bytes()?, types.X86_64LinuxMusl, roots, 1500)?)?
}
""")?
  let xsh = ctx.xsh_bin
  let first = run.status $xsh $script -- $state $newer
  assert first.ok
  let second = run.status $xsh $script -- $state $older
  assert ! second.ok
  let state_file = package_state.package_state_path(state, .X86_64LinuxMusl)?
  assert json.read(state_file)?.require_exact(signed_head.AcceptedHead)?.serial == 2
}

test concurrent_acceptance_never_lowers_the_floor [fs, error] { |ctx|
  let state = test.temp_dir(ctx, name: "package-state-concurrent")?
  let target = types.X86_64LinuxMusl
  let roots = [signed_head.public_key(seed(1)?)?]
  let one = head(target, 1, "")?
  let two = head(target, 2, "")?
  let results = [one, two] |> par-map(jobs: 2) { |data| package_state.package_state_accept(state, data, target, roots, 1500)? }
  assert results[1] is Ok(_)
  let file = package_state.package_state_path(state, target)?
  assert json.read(file)?.require_exact(signed_head.AcceptedHead)?.serial == 2
  assert package_state.package_state_accept(state, one, target, roots, 1500)? is Err(signed_head.HeadError.Older {..})
}
