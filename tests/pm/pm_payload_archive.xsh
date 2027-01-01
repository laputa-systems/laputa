use pm.payload_archive
use pm.store
use pm.types

pure digest(value: Str) -> Str {
  bytes.from_text(value).sha256().hex()
}

pure node(key: Str) -> types.PlanNode {
  {
    name: "fixture", ver: "1", rel: "1", package_id: "fixture-1-1",
    recipe_dir: p"tests/pm/fixtures/recipe-valid-payload",
    recipe_sha256: digest("recipe"), proof_sha256: digest("proof"),
    artifact_key: key, proof_key: digest("proof-key"), action: .Build("fixture"),
    level: 0, dependencies: [], remote: null,
  }
}

proc commit_fixture(root: Path, tarball: Path, key: Str) -> Result[types.ArtifactReceipt, Error] {
  let metadata = fp"{root}/metadata.json"
  let proof = fp"{root}/proof.json"
  metadata.write("metadata")
  proof.write("proof")
  store.commit(.X86_64LinuxMusl, fp"{root}/store", node(key), {
    payload: tarball, payload_sha256: hash.sha256(tarball)?.hex(), metadata, proof,
    executor_sha256: digest("executor"),
  })?
}

test test_distribution_round_trip_and_duplicate_identity [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "distribution-payload")?
  let tree = fp"{root}/tree"
  tree.mkdir()
  p"tests/pm/fixtures/recipe-valid-payload/PKGBUILD.xsh".copy(to: fp"{tree}/recipe")
  fp"{tree}/recipe".chmod(0o755)
  fp"{tree}/link".symlink(to: p"recipe")
  let original = fp"{root}/original.tar.gz"
  payload_archive.create(original, tree, [p"recipe", p"link"])
  let first = commit_fixture(root, original, digest("first"))?
  let second = commit_fixture(root, original, digest("second"))?
  let object = fp"{root}/object.zst"
  let identity = payload_archive.distribution_encode(first, object)?
  assert hash.sha256(object)?.hex() == identity.object_sha256
  assert object.metadata()?.size == identity.object_size
  let exists_encode = payload_archive.distribution_encode(first, object)
  assert exists_encode is Err(_)
  assert hash.sha256(object)?.hex() == identity.object_sha256
  let other = fp"{root}/other.zst"
  let duplicate = payload_archive.distribution_encode(second, other)?
  assert identity == duplicate
  assert object.read_bytes()? == other.read_bytes()?
  let restored = fp"{root}/restored.tar.gz"
  payload_archive.distribution_decode(object, restored, identity.tar_sha256, identity.object_sha256, identity.object_size, first.payload_sha256)
  assert hash.sha256(restored)?.hex() == first.payload_sha256
  assert restored.read_bytes()? == original.read_bytes()?
  let exists_decode = payload_archive.distribution_decode(object, restored, identity.tar_sha256, identity.object_sha256, identity.object_size, first.payload_sha256)
  assert exists_decode is Err(_)
  assert restored.read_bytes()? == original.read_bytes()?
  let extracted = fp"{root}/extracted"
  extracted.mkdir()
  archive.extract(restored, extracted, .Tar, modes: .Exact)
  assert fp"{extracted}/recipe".read_bytes()? == fp"{tree}/recipe".read_bytes()?
  assert fp"{extracted}/recipe".metadata()?.mode.bit_and(0o777) == 0o755
  assert fp"{extracted}/link".readlink()? == p"recipe"
  let bad_tar = payload_archive.distribution_decode(object, fp"{root}/bad-tar", digest("bad"), identity.object_sha256, identity.object_size, first.payload_sha256)
  assert bad_tar is Err(_)
  let bad_legacy = payload_archive.distribution_decode(object, fp"{root}/bad-legacy", identity.tar_sha256, identity.object_sha256, identity.object_size, digest("bad"))
  assert bad_legacy is Err(_)
  let bad_hash = payload_archive.distribution_decode(object, fp"{root}/bad-hash", identity.tar_sha256, digest("bad"), identity.object_size, first.payload_sha256)
  assert bad_hash is Err(_)
  let bad_size = payload_archive.distribution_decode(object, fp"{root}/bad-size", identity.tar_sha256, identity.object_sha256, identity.object_size + 1, first.payload_sha256)
  assert bad_size is Err(_)
  assert ! fp"{root}/bad-hash".exists()?
  assert ! fp"{root}/bad-legacy".exists()?
  object.write("changed")
  let bad_object = payload_archive.distribution_decode(object, fp"{root}/bad-object", identity.tar_sha256, identity.object_sha256, identity.object_size, first.payload_sha256)
  assert bad_object is Err(_)
  fp"{first.artifact_dir}/payload.tar.gz".write("changed")
  assert payload_archive.distribution_encode(first, fp"{root}/bad-source") is Err(_)
}
