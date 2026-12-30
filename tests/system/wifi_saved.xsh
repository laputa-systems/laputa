use system.wifi_saved as saved
use system.wifi_wpa_keys as keys

const HOME = saved.Network(b"home", .Psk)
const LAB = saved.Network(b"lab", .Sae)
const SYNTHETIC = b"fixture-passphrase"
const OTHER = b"synthetic-sae-secret"

proc private_dir(ctx: TestContext) -> Result[Path, Error] {
  let folder = test.temp_dir(ctx, name: "station")?
  folder.chmod(0o700)
  folder
}

test test_private_commit_restart_forget_and_preference [fs, process, error] { |ctx|
  let folder = private_dir(ctx)?
  let file = fp"{folder}/networks"
  assert saved.prepare(folder, .Restart, [HOME]) is Err(saved.SavedError.Unavailable)
  assert saved.prepare(folder, .Join(HOME, null), [HOME]) is Err(saved.SavedError.MissingCredential)
  let pending = saved.prepare(folder, .Join(HOME, SYNTHETIC), [HOME])?
  assert saved.commit(folder, {...pending, action: .Connect(HOME, b"bad")}) is Err(saved.SavedError.BadRequest)
  assert ! file.exists()?
  let pmk = keys.passphrase_pmk(SYNTHETIC, HOME.ssid)?
  assert pending.action == .Connect(HOME, pmk)
  saved.commit(folder, pending)
  assert fs.stat(file)?.mode.bit_and(0o7777) == 0o600 and fs.stat(file)?.uid == applet.current_euid()
  assert SYNTHETIC as Str not in file.read_text()? and SYNTHETIC.base64() not in file.read_text()?
  let before = file.read_bytes()?
  let second = saved.prepare(folder, .Join(LAB, OTHER), [HOME, LAB])?
  assert file.read_bytes()? == before
  saved.commit(folder, second)
  assert saved.prepare(folder, .Restart, [HOME, LAB])?.action == .Connect(LAB, OTHER)
  let fallback = saved.prepare(folder, .Restart, [HOME])?
  assert fallback.action == .Connect(HOME, pmk)
  saved.commit(folder, fallback)
  assert saved.prepare(folder, .Restart, [HOME, LAB])?.action == .Connect(LAB, OTHER)
  saved.commit(folder, saved.prepare(folder, .Join(HOME, null), [HOME])?)
  assert saved.prepare(folder, .Restart, [LAB, HOME])?.action == .Connect(HOME, pmk)
  let remove = saved.prepare(folder, .Forget(LAB), [])?
  assert remove.action == .Remove(LAB)
  saved.commit(folder, remove)
  assert OTHER.base64() not in file.read_text()?
  assert saved.prepare(folder, .Restart, [LAB]) is Err(saved.SavedError.Unavailable)
  assert saved.prepare(folder, .Forget(LAB), []) is Err(saved.SavedError.MissingCredential)
}

test test_saved_suite_and_exact_ssid_are_mandatory [fs, process, error] { |ctx|
  let folder = private_dir(ctx)?
  let weaker = saved.Network(LAB.ssid, .Psk)
  saved.commit(folder, saved.prepare(folder, .Join(LAB, OTHER), [LAB])?)
  assert saved.prepare(folder, .Restart, [weaker]) is Err(saved.SavedError.Unavailable)
  assert saved.prepare(folder, .Join(weaker, SYNTHETIC), [weaker]) is Err(saved.SavedError.WrongSecurity)
  assert saved.prepare(folder, .Join(LAB, null), [weaker]) is Err(saved.SavedError.Unavailable)
  assert saved.prepare(folder, .Forget(weaker), []) is Err(saved.SavedError.MissingCredential)
  assert saved.prepare(folder, .Join(HOME, b"short"), [HOME]) is Err(saved.SavedError.BadRequest)
  assert saved.prepare(folder, .Join(LAB, b""), [LAB]) is Err(saved.SavedError.BadRequest)
  for raw in [b"", b" space", b"tail ", b"x\n", b"\xff", bytes.zero(33)?] {
    let invalid = saved.Network(raw, .Sae)
    assert saved.prepare(folder, .Join(invalid, OTHER), [invalid]) is Err(saved.SavedError.BadRequest)
  }
}

test test_stale_join_cannot_restore_forgotten_key [fs, process, error] { |ctx|
  let folder = private_dir(ctx)?
  let other = test.temp_dir(ctx, name: "other")?
  other.chmod(0o700)
  let first = saved.prepare(folder, .Join(LAB, OTHER), [LAB])?
  assert saved.commit(other, first) is Err(saved.SavedError.Changed)
  saved.commit(folder, first)
  let stale = saved.prepare(folder, .Join(LAB, null), [LAB])?
  saved.commit(folder, saved.prepare(folder, .Forget(LAB), [])?)
  assert saved.commit(folder, stale) is Err(saved.SavedError.Changed)
  assert saved.prepare(folder, .Restart, [LAB]) is Err(saved.SavedError.Unavailable)
  let earlier = saved.prepare(folder, .Join(LAB, OTHER), [LAB])?
  saved.commit(folder, saved.prepare(folder, .Join(LAB, SYNTHETIC), [LAB])?)
  saved.commit(folder, saved.prepare(folder, .Forget(LAB), [])?)
  assert saved.commit(folder, earlier) is Err(saved.SavedError.Changed)
}

test test_permissions_aliases_and_corruption_fail_closed [fs, process, error] { |ctx|
  let folder = private_dir(ctx)?
  let file = fp"{folder}/networks"
  let pending = saved.prepare(folder, .Join(LAB, OTHER), [LAB])?
  folder.chmod(0o750)
  assert saved.commit(folder, pending) is Err(saved.SavedError.UnsafeStore)
  folder.chmod(0o700)
  saved.commit(folder, pending)
  let shortcut = fp"{folder}/shortcut"
  shortcut.symlink(to: folder)
  assert saved.prepare(shortcut, .Restart, [LAB]) is Err(_)
  shortcut.remove()
  file.chmod(0o644)
  assert saved.prepare(folder, .Restart, [LAB]) is Err(saved.SavedError.UnsafeStore)
  file.chmod(0o600)
  let alias = fp"{folder}/alias"
  file.hardlink(at: alias)
  assert saved.prepare(folder, .Restart, [LAB]) is Err(saved.SavedError.UnsafeStore)
  file.remove()
  file.symlink(to: alias)
  assert saved.prepare(folder, .Restart, [LAB]) is Err(saved.SavedError.UnsafeStore)
  file.remove()
  let entry = {ssid: LAB.ssid.hex(), security: "sae", secret: OTHER.base64()}
  let zero = {ssid: HOME.ssid.hex(), security: "psk", secret: bytes.zero(32)?.base64()}
  for broken in [
    "fixture-secret",
    json.encode({version: 2, generation: 1, networks: [entry]})?,
    json.encode({version: 1, generation: 1, networks: [entry], extra: 0})?,
    json.encode({version: 1, generation: 0, networks: [entry]})?,
    json.encode({version: 1, generation: 1, networks: [entry, entry]})?,
    json.encode({version: 1, generation: 1, networks: [zero]})?,
    json.encode({version: 1, generation: 1, networks: [{...entry, secret: ""}]})?,
    json.encode({version: 1, generation: 1, networks: [{...entry, secret: "!"}]})?,
    json.encode({version: 1, generation: 1, networks: [{...entry, ssid: "6C6162"}]})?,
    json.encode({version: 1, generation: 1, networks: [{...entry, security: "open"}]})?,
  ] {
    file.write(broken, mode: 0o600)
    assert saved.prepare(folder, .Restart, [LAB]) is Err(saved.SavedError.InvalidStore)
    assert saved.commit(folder, pending) is Err(saved.SavedError.InvalidStore)
    assert file.read_text()? == broken
  }
}

test test_private_interrupted_publication_is_never_promoted [fs, process, error] { |ctx|
  let folder = private_dir(ctx)?
  let file = fp"{folder}/networks"
  saved.commit(folder, saved.prepare(folder, .Join(LAB, OTHER), [LAB])?)
  let original = file.read_bytes()?
  let interrupted = fp"{folder}/.networks.aBC123.tmp"
  interrupted.write("incomplete", mode: 0o600)
  let unrelated = fp"{folder}/.notes.aBC123.tmp"
  unrelated.write("other")
  assert saved.prepare(folder, .Restart, [LAB])?.action == .Connect(LAB, OTHER)
  assert ! interrupted.exists()? and unrelated.read_text()? == "other"
  assert file.read_bytes()? == original
  let old_identity = fs.stat(file)?
  saved.commit(folder, saved.prepare(folder, .Forget(LAB), [])?)
  assert fs.stat(file)?.ino != old_identity.ino
  interrupted.write(original, mode: 0o600)
  assert saved.prepare(folder, .Restart, [LAB]) is Err(saved.SavedError.Unavailable)
  assert ! interrupted.exists()?
}
