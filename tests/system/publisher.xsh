##! Heads are refused when they are expired, replayed, unsigned or changed, a new key epoch replaces a stolen key, and an interrupted publication leaves the last one valid.
use pm.distribution
use system.publisher
use system.release_head
use pm.signed_head
use system.update_pack

const now = 1000000
const month = 2592000
const highest = 9223372036854775807

type Keys = {root: Bytes, backup: Bytes, release: Bytes, stolen: Bytes}

pure seed(fill: Int) -> Result[Bytes, Error] { bytes.from_ints([fill for _ in range(32)]) }

proc keys() [error] -> Result[Keys, Error] {
  Keys(root: seed(1)?, backup: seed(2)?, release: seed(3)?, stolen: seed(4)?)
}

proc roots() [error] -> Result[List[signed_head.PublicKey], Error] {
  [signed_head.public_key(keys()?.root)?, signed_head.public_key(keys()?.backup)?]
}

proc signer(epoch: Int, release_seed: Bytes, root_seed: Bytes) [error] -> Result[publisher.Signer, Error] {
  let statement = signed_head.sign_statement(distribution.repository, epoch, signed_head.public_key(release_seed)?, root_seed)?
  publisher.Signer(statement:, release_seed:, roots: roots()?)
}

proc expected(accepted: signed_head.AcceptedHead?, at: Int) [error] -> Result[signed_head.HeadExpectation, Error] {
  signed_head.HeadExpectation(format: release_head.head_format, repository: distribution.repository, name: "stable", arch: "x86_64", roots: roots()?, accepted:, now: at)
}

pure row(generation: Str, client: Int, needs_client: Int, object: distribution.StoredObject) -> release_head.ReleaseRow {
  let file = update_pack.FileDigest(size: 1, sha256: "a".repeat(64) ?? "")
  release_head.ReleaseRow(generation:, state_format: "s1", client:, needs_client:, root: file, kernel: file, receipt: file, full: [object], deltas: [])
}

proc head(epoch: Int, serial: Int, release_seed: Bytes, issued_at: Int = now, valid: Int = month) [error] -> Result[Bytes, Error] {
  let label = signed_head.HeadLabel(format: release_head.head_format, repository: distribution.repository, name: "stable", arch: "x86_64", epoch:, serial:, issued_at:, expires_at: issued_at + valid)
  let object = distribution.StoredObject(size: 1, sha256: "b".repeat(64)?)
  let payload = release_head.payload(label, [row("c".repeat(64)?, 1, 1, object)])?
  signed_head.seal(signer(epoch, release_seed, keys()?.root)?.statement, payload, release_seed)
}

proc said(data: Bytes, expectation: signed_head.HeadExpectation) [error] -> Result[Str, Error] {
  match signed_head.open_head(data, expectation) {
    Ok(_) => "accepted"
    Err(failure) => failure.message
  }
}

test test_a_head_is_accepted_once_and_again_but_never_an_older_one { |ctx|
  let release = keys()?.release
  let second = signed_head.open_head(head(1, 2, release)?, expected(null, now)?)?
  assert release_head.releases(second)?[0].generation == "c".repeat(64)?
  assert said(head(1, 2, release)?, expected(second.accepted, now + 1)?)? == "accepted"
  assert said(head(1, 3, release)?, expected(second.accepted, now + 1)?)? == "accepted"
  assert "older than" in said(head(1, 1, release)?, expected(second.accepted, now + 1)?)?
  assert "same serial" in said(head(1, 2, release, issued_at: now + 1)?, expected(second.accepted, now + 1)?)?
  assert "clock is behind" in said(head(1, 3, release, issued_at: now - 10)?, expected(second.accepted, now - 1)?)?
}

test test_expired_and_foreign_heads_are_refused { |ctx|
  let release = keys()?.release
  assert "expired" in said(head(1, 1, release)?, expected(null, now + month)?)?
  assert "issued after" in said(head(1, 1, release)?, expected(null, now - 1)?)?
  assert "90 days" in said(head(1, 1, release, valid: 7776001)?, expected(null, now)?)?
  assert "not the candidate head" in said(head(1, 1, release)?, {...expected(null, now)?, name: "candidate"})?
  assert "for aarch64" in said(head(1, 1, release)?, {...expected(null, now)?, arch: "aarch64"})?
}

test test_unsigned_and_changed_heads_are_refused { |ctx|
  let release = keys()?.release
  let stolen = keys()?.stolen
  let sound = head(1, 1, release)?
  let text = sound as Str

  # A release key that only its owner names.
  let label = signed_head.HeadLabel(format: release_head.head_format, repository: distribution.repository, name: "stable", arch: "x86_64", epoch: 1, serial: 9, issued_at: now, expires_at: now + month)
  let self_named = signer(1, stolen, stolen)?.statement
  assert "no root key" in said(signed_head.seal(self_named, json.encode(label)?, stolen)?, expected(null, now)?)?
  # A statement for one key, with a payload that another key signed.
  assert "did not sign" in said(signed_head.seal(signer(1, release, keys()?.root)?.statement, json.encode(label)?, stolen)?, expected(null, now)?)?
  # A statement of another epoch than the head's.
  assert "key epoch" in said(signed_head.seal(signer(2, release, keys()?.root)?.statement, json.encode(label)?, release)?, expected(null, now)?)?

  assert "did not sign" in said(bytes.from_text(text.replace("serial\\\":1", with: "serial\\\":2")), expected(null, now)?)?
  assert "no root key" in said(bytes.from_text(text.replace("epoch\\\":1,\\\"format", with: "epoch\\\":2,\\\"format")), expected(null, now)?)?
  assert signed_head.open_head(sound[..sound.len() / 2], expected(null, now)?) is Err(_)
  assert "at most" in said(bytes.zero(signed_head.head_limit + 1)?, expected(null, now)?)?
}

test test_either_root_key_is_enough { |ctx|
  let release = keys()?.release
  let label = signed_head.HeadLabel(format: release_head.head_format, repository: distribution.repository, name: "stable", arch: "x86_64", epoch: 1, serial: 1, issued_at: now, expires_at: now + month)
  let backed_up = signer(1, release, keys()?.backup)?.statement
  assert said(signed_head.seal(backed_up, json.encode(label)?, release)?, expected(null, now)?)? == "accepted"
}

test test_a_new_epoch_replaces_a_stolen_key { |ctx|
  let theft = signed_head.open_head(head(1, highest, keys()?.stolen)?, expected(null, now)?)?
  let replaced = signed_head.open_head(head(2, 1, keys()?.release)?, expected(theft.accepted, now + 1)?)?
  assert replaced.accepted.serial == 1
  assert "older key epoch" in said(head(1, highest, keys()?.stolen)?, expected(replaced.accepted, now + 1)?)?
  assert "two release keys" in said(head(2, 5, keys()?.stolen)?, expected(replaced.accepted, now + 1)?)?
}

proc put_object(store: Path, text: Str) [fs, error] -> Result[distribution.StoredObject, Error] {
  let data = bytes.from_text(text)
  let sha256 = data.sha256().hex()
  let path = distribution.object_path(store, sha256)
  path.parent().mkdir()
  path.write(data)
  distribution.StoredObject(size: data.len(), sha256:)
}

pure stable(at: Int) -> publisher.HeadRequest {
  publisher.HeadRequest(name: "stable", arch: "x86_64", now: at, valid_seconds: month)
}

test test_mirrors_verify_objects_and_repair_only_the_exact_interrupted_head { |ctx|
  let root = test.temp_dir(ctx, name: "mirrors")?
  let primary = fp"{root}/primary"
  let secondary = fp"{root}/secondary"
  let old_object = put_object(primary, "old")?
  let _ = put_object(secondary, "old")?
  let new_object = put_object(primary, "new")?
  let _ = put_object(secondary, "new")?
  let delta = put_object(primary, "delta")?
  let _ = put_object(secondary, "delta")?
  let old = row("1".repeat(64)?, 1, 1, old_object)
  let new = {...row("2".repeat(64)?, 1, 1, new_object), deltas: [release_head.DeltaPack(base: old.generation, pack: delta)]}
  let owner = signer(1, keys()?.release, keys()?.root)?
  let primary_head = distribution.head_path(primary, "stable", "x86_64")
  let secondary_head = distribution.head_path(secondary, "stable", "x86_64")
  assert publisher.announce_mirrored(primary, secondary, stable(now), [old], owner)?.serial == 1
  let before = primary_head.read_bytes()?
  assert secondary_head.read_bytes()? == before
  assert publisher.announce_mirrored(primary, primary, stable(now + 1), [new, old], owner) is Err(_)

  let secondary_object = distribution.object_path(secondary, new_object.sha256)
  secondary_object.write("bad")
  assert publisher.announce_mirrored(primary, secondary, stable(now + 1), [new, old], owner) is Err(_)
  assert primary_head.read_bytes()? == before and secondary_head.read_bytes()? == before
  secondary_object.write("new")
  let secondary_delta = distribution.object_path(secondary, delta.sha256)
  secondary_delta.remove()
  assert publisher.announce_mirrored(primary, secondary, stable(now + 1), [new, old], owner) is Err(_)
  assert primary_head.read_bytes()? == before and secondary_head.read_bytes()? == before
  secondary_delta.write("delta")
  let secondary_old = distribution.object_path(secondary, old_object.sha256)
  secondary_old.remove()
  assert publisher.announce_mirrored(primary, secondary, stable(now + 1), [new, old], owner) is Err(_)
  assert primary_head.read_bytes()? == before and secondary_head.read_bytes()? == before
  secondary_old.write("old")
  let wrong_size = {...new_object, size: new_object.size + 1}
  let wrong = row("2".repeat(64)?, 1, 1, wrong_size)
  assert publisher.announce_mirrored(primary, secondary, stable(now + 1), [wrong, old], owner) is Err(_)

  assert publisher.announce(secondary, stable(now + 1), [new, old], owner)?.serial == 2
  let interrupted = secondary_head.read_bytes()?
  assert publisher.announce_mirrored(primary, secondary, stable(now + 2), [new, old], owner) is Err(_)
  assert primary_head.read_bytes()? == before and secondary_head.read_bytes()? == interrupted
  secondary_head.write_atomic(before)
  let kept = distribution.object_path(secondary, interrupted.sha256().hex())
  kept.remove()
  kept.mkdir()
  assert publisher.announce_mirrored(primary, secondary, stable(now + 1), [new, old], owner) is Err(_)
  assert primary_head.read_bytes()? == before and secondary_head.read_bytes()? == before
  kept.remove()
  kept.write(interrupted)
  secondary_head.write_atomic(interrupted)
  assert publisher.announce_mirrored(primary, secondary, stable(now + 1), [new, old], owner)?.serial == 2
  assert primary_head.read_bytes()? == interrupted and secondary_head.read_bytes()? == interrupted
  for changed in [{...new, client: 2}, {...new, needs_client: 2}] {
    assert publisher.announce_mirrored(primary, secondary, stable(now + 2), [old, changed], owner) is Err(_)
    assert primary_head.read_bytes()? == interrupted and secondary_head.read_bytes()? == interrupted
  }
  let conflict = {...new, state_format: "different"}
  assert publisher.announce_mirrored(primary, secondary, stable(now + 2), [conflict, old], owner) is Err(_)
  assert primary_head.read_bytes()? == interrupted and secondary_head.read_bytes()? == interrupted
  primary_head.write_atomic(before)
  assert publisher.announce_mirrored(secondary, primary, stable(now + 2), [new, old], owner) is Err(_)
  assert primary_head.read_bytes()? == before and secondary_head.read_bytes()? == interrupted
  primary_head.write_atomic(interrupted)
  assert publisher.announce_mirrored(primary, secondary, stable(now + 2), [old, new], owner)?.serial == 3
  assert readable(primary)? == old.generation and readable(secondary)? == old.generation
  assert primary_head.read_bytes()? == secondary_head.read_bytes()?
}

test test_heads_replace_each_other_in_the_store { |ctx|
  let store = test.temp_dir(ctx, name: "store")?
  let object = put_object(store, "first")?
  let first = row("1".repeat(64)?, 1, 1, object)
  let second = row("2".repeat(64)?, 2, 2, object)
  let step = row("3".repeat(64)?, 2, 1, object)
  let owner = signer(1, keys()?.release, keys()?.root)?
  assert publisher.announce(store, stable(now), [first], owner)?.serial == 1

  # A machine that runs the first release could not install the second one.
  assert publisher.announce(store, stable(now), [second], owner) is Err(_)
  assert publisher.announce(store, stable(now), [second, first], owner) is Err(_), "it would never hear of the second one"
  assert publisher.announce(store, stable(now), [first], signer(1, keys()?.stolen, keys()?.root)?) is Err(_), "an epoch has one key"
  assert publisher.announce(store, stable(now), [second, step], owner)?.serial == 2
  let found = publisher.published_releases(store, stable(now), roots()?)?
  assert release_head.newest_for(found, release_head.Installed(generation: first.generation, state_format: "s1", client: 1)) == step
  assert release_head.newest_for(found, release_head.Installed(generation: step.generation, state_format: "s1", client: 2)) == second
  assert release_head.newest_for(found, release_head.Installed(generation: first.generation, state_format: "s2", client: 9)) == null

  # An expired head is renewed, and a new epoch starts at 1.
  assert publisher.announce(store, stable(now + 2 * month), found, owner)?.serial == 3
  assert publisher.announce(store, stable(now + 2 * month), found, signer(2, keys()?.stolen, keys()?.backup)?)?.serial == 1
  assert publisher.announce(store, stable(now + 2 * month), found, owner) is Err(_)

  # Nothing names an object that is missing or damaged.
  let path = distribution.object_path(store, object.sha256)
  let before = distribution.head_path(store, "stable", "x86_64").read_bytes()?
  path.write("other")
  assert publisher.announce(store, stable(now + 2 * month), found, signer(2, keys()?.stolen, keys()?.root)?) is Err(_)
  assert distribution.head_path(store, "stable", "x86_64").read_bytes()? == before
}

proc write_release(ctx: TestContext, at: Path, words: Str) [fs, process, error] -> Result[update_pack.Release, Error] {
  fp"{at}/tree/usr".mkdir()
  fp"{at}/tree/usr/words".write(words.repeat(2000)?)
  let release = update_pack.Release(root: fp"{at}/root", kernel: fp"{at}/kernel", receipt: fp"{at}/receipt")
  release.root.write(b"")
  release.root.truncate(20MiB)
  let xsh = ctx.xsh_bin
  let root = release.root
  let tree = fp"{at}/tree"
  run $xsh packages/laputa-fs/files/mkfs.ext4.xsh -- -d $tree $root
  release.kernel.write(f"kernel {words}")
  release.receipt.write("{\"state_format\":\"laputa-maintained-state-1\"}\n")
  release
}

# What a machine that follows the head can fetch: every object the head names, sound.
proc readable(store: Path) [fs, error] -> Result[Str, Error] {
  let found = publisher.published_releases(store, stable(now), roots()?)?
  for row in found {
    for object in [@row.full, @[delta.pack for delta in row.deltas]] {
      let path = distribution.object_path(store, object.sha256)
      guard path.metadata()?.size == object.size and hash.sha256(path)?.hex() == object.sha256 else { fail f"{object.sha256} is damaged" }
    }
  }
  found[0].generation
}

test test_an_interrupted_publication_leaves_the_last_one_valid { |ctx|
  let root = test.temp_dir(ctx, name: "publish")?
  let store = fp"{root}/store"
  let owner = signer(1, keys()?.release, keys()?.root)?
  let facts = publisher.ReleaseFacts(client: 1, needs_client: 1)
  let old = write_release(ctx, fp"{root}/old", "old words ")?
  let new = write_release(ctx, fp"{root}/new", "new words ")?

  let first = publisher.stage(old, facts, [], fp"{root}/first")?
  publisher.upload(store, first)
  let _ = publisher.announce(store, stable(now), [first.row], owner)?
  assert readable(store)? == first.row.generation

  let second = publisher.stage(new, facts, [publisher.EarlierRelease(generation: first.row.generation, files: update_pack.Base(root: old.root, kernel: old.kernel))], fp"{root}/second")?
  assert second.row.deltas[0].base == first.row.generation
  assert readable(store)? == first.row.generation

  # The upload stops at a lost file, after it stored the first object.
  let lost = fp"{second.objects}/{second.row.deltas[0].pack.sha256}"
  let kept = fp"{root}/kept"
  lost.rename(to: kept)
  assert publisher.upload(store, second) is Err(_)
  assert readable(store)? == first.row.generation
  assert publisher.announce(store, stable(now), [second.row, first.row], owner) is Err(_)
  assert readable(store)? == first.row.generation

  # Running it again finishes it.
  kept.rename(to: lost)
  publisher.upload(store, second)
  assert readable(store)? == first.row.generation
  assert publisher.announce(store, stable(now), [second.row, first.row], owner)?.serial == 2
  assert readable(store)? == second.row.generation

  # A machine rebuilds the release from the store.
  let out = update_pack.Release(root: fp"{root}/out-root", kernel: fp"{root}/out-kernel", receipt: fp"{root}/out-receipt")
  let made = update_pack.apply(distribution.object_path(store, second.row.deltas[0].pack.sha256), update_pack.Base(root: old.root, kernel: old.kernel), out)?
  assert made == [second.row.root, second.row.kernel, second.row.receipt]
}

test test_staged_releases_are_readable_from_both_mirrors { |ctx|
  let root = test.temp_dir(ctx, name: "mirror-packs")?
  let primary = fp"{root}/primary"
  let secondary = fp"{root}/secondary"
  let owner = signer(1, keys()?.release, keys()?.root)?
  let facts = publisher.ReleaseFacts(client: 1, needs_client: 1)
  let old = write_release(ctx, fp"{root}/old", "old words ")?
  let new = write_release(ctx, fp"{root}/new", "new words ")?
  let first = publisher.stage(old, facts, [], fp"{root}/first")?
  publisher.upload(primary, first)
  publisher.upload(secondary, first)
  let _ = publisher.announce_mirrored(primary, secondary, stable(now), [first.row], owner)?
  let second = publisher.stage(new, facts, [publisher.EarlierRelease(generation: first.row.generation, files: update_pack.Base(root: old.root, kernel: old.kernel))], fp"{root}/second")?
  publisher.upload(primary, second)
  publisher.upload(secondary, second)
  let _ = publisher.announce_mirrored(primary, secondary, stable(now + 1), [second.row, first.row], owner)?
  assert readable(primary)? == second.row.generation and readable(secondary)? == second.row.generation
  assert distribution.head_path(primary, "stable", "x86_64").read_bytes()? == distribution.head_path(secondary, "stable", "x86_64").read_bytes()?
  let out = update_pack.Release(root: fp"{root}/out-root", kernel: fp"{root}/out-kernel", receipt: fp"{root}/out-receipt")
  let made = update_pack.apply(distribution.object_path(secondary, second.row.deltas[0].pack.sha256), update_pack.Base(root: old.root, kernel: old.kernel), out)?
  assert made == [second.row.root, second.row.kernel, second.row.receipt]
}
