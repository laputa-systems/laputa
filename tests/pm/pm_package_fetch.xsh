use pm.package_catalog as catalog
use pm.package_fetch as fetch
use pm.payload_archive
use pm.proof
use pm.store
use pm.types
use system.release_head

pure digest(value: Str) -> Str { bytes.from_text(value).sha256().hex() }

pure node(key: Str) -> types.PlanNode {
  {
    name: "fixture", ver: "1", rel: "1", package_id: "fixture-1-1",
    recipe_dir: p"tests/pm/fixtures/recipe-valid-payload",
    recipe_sha256: digest("recipe"), proof_sha256: digest("proof-input"),
    artifact_key: digest(key), proof_key: digest("proof-key"), action: .Build("fixture"),
    level: 0, dependencies: [], remote: null,
  }
}

proc publication(root: Path, repository: Path, tree: Path, value: types.PlanNode) -> Result[catalog.PackageRow, Error] {
  let staging = fp"{root}/{value.artifact_key}"
  staging.mkdir()
  let payload = staging / "payload.tar.gz"
  payload_archive.create(payload, tree, [p"recipe", p"link"])?
  let metadata = staging / "metadata.json"
  metadata.write("""{"name":"fixture","ver":"1","rel":"1"}""")?
  let proof_path = staging / "proof.json"
  proof.write_artifact_receipt(proof_path, value, hash.sha256(payload)?.hex())?
  let staged: types.StagedArtifact = {payload, payload_sha256: hash.sha256(payload)?.hex(), metadata, proof: proof_path, executor_sha256: digest("executor")}
  let receipt = store.commit(.X86_64LinuxMusl, fp"{root}/producer", value, staged)?
  let encoded = staging / "payload.zst"
  let _ = payload_archive.distribution_encode(receipt, encoded)?
  let source: types.RepoPublication = {node: value, receipt, payload, metadata, proof: proof_path, kind: .Payload}
  let row = catalog.publication_row(source, encoded)?
  for entry in [{object: row.payload, file: encoded}, {object: row.metadata, file: metadata}, {object: row.proof, file: proof_path}] {
    let dest = repository / "v3/objects" / entry.object.sha256
    if ! dest.exists()? { entry.file.copy(to: dest)? }
  }
  row
}

test test_fetch_cold_warm_and_reject_changed_objects [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "package-fetch")?
  let repository = root / "repository"
  (repository / "v3/objects").mkdir(parents: true)?
  let tree = root / "tree"
  tree.mkdir()?
  p"tests/pm/fixtures/recipe-valid-payload/PKGBUILD.xsh".copy(to: tree / "recipe")?
  (tree / "recipe").chmod(0o755)?
  (tree / "link").symlink(to: p"recipe")?
  let first = node("first")
  let second = node("second")
  let one = publication(root, repository, tree, first)?
  let two = publication(root, repository, tree, second)?
  assert one.payload == two.payload
  let value: catalog.PackageCatalog = {format: catalog.format, target: "x86_64-linux-musl", packages: [one, two]}
  let cache = root / "cache"
  let cold = fetch.package_fetch_stage(value, .X86_64LinuxMusl, first, repository, cache, root / "cold")?
  assert hash.sha256(cold.files.payload)?.hex() == one.legacy_payload_sha256
  assert cold.files.metadata.read_bytes()? == (repository / "v3/objects" / one.metadata.sha256).read_bytes()?
  assert cold.files.proof.read_bytes()? == (repository / "v3/objects" / one.proof.sha256).read_bytes()?
  let extracted = root / "extracted"
  extracted.mkdir()?
  archive.extract(cold.files.payload, extracted, .Tar, modes: .Exact)?
  assert (extracted / "recipe").read_bytes()? == (tree / "recipe").read_bytes()?
  assert (extracted / "recipe").metadata()?.mode.bit_and(0o777) == 0o755
  assert (extracted / "link").readlink()? == p"recipe"
  (repository / "v3/objects" / one.payload.sha256).remove()?
  let warm = fetch.package_fetch_stage(value, .X86_64LinuxMusl, second, repository, cache, root / "warm")?
  assert hash.sha256(warm.files.payload)?.hex() == two.legacy_payload_sha256
  assert fetch.package_fetch_stage(value, .X86_64LinuxMusl, first, repository, cache, root / "cold") is Err(_)
  assert fetch.package_fetch_stage(value, .X86_64LinuxMusl, node("unauthorized"), repository, cache, root / "unauthorized") is Err(_)
  assert ! (root / "unauthorized").exists()?
  (cache / one.payload.sha256).write("damaged")?
  assert fetch.package_fetch_stage(value, .X86_64LinuxMusl, first, repository, cache, root / "damaged-cache") is Err(_)
  assert ! (root / "damaged-cache").exists()?
}

test test_fetch_rejects_missing_changed_and_mismatched_objects [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "package-fetch-invalid")?
  let repository = root / "repository"
  let objects = repository / "v3/objects"
  objects.mkdir()?
  let tree = root / "tree"
  tree.mkdir()?
  p"tests/pm/fixtures/recipe-valid-payload/PKGBUILD.xsh".copy(to: tree / "recipe")?
  (tree / "link").symlink(to: p"recipe")?
  let planned = node("first")
  let row = publication(root, repository, tree, planned)?
  let value: catalog.PackageCatalog = {format: catalog.format, target: "x86_64-linux-musl", packages: [row]}
  assert fetch.package_fetch_stage(value, .Aarch64LinuxMusl, planned, repository, root / "wrong-target-cache", root / "wrong-target") is Err(_)
  assert fetch.package_fetch_stage(value, .X86_64LinuxMusl, {...planned, recipe_sha256: digest("wrong")}, repository, root / "wrong-node-cache", root / "wrong-node") is Err(_)
  let source = objects / row.payload.sha256
  source.remove()?
  assert fetch.package_fetch_stage(value, .X86_64LinuxMusl, planned, repository, root / "missing-cache", root / "missing") is Err(_)
  source.write("damaged")?
  assert fetch.package_fetch_stage(value, .X86_64LinuxMusl, planned, repository, root / "bad-source-cache", root / "bad-source") is Err(_)
  assert ! (root / "bad-source-cache" / row.payload.sha256).exists()?
  (root / planned.artifact_key / "payload.zst").copy(to: source, overwrite: true)?
  let linked_cache = root / "linked-cache"
  linked_cache.mkdir()?
  (linked_cache / row.payload.sha256).symlink(to: source)?
  assert fetch.package_fetch_stage(value, .X86_64LinuxMusl, planned, repository, linked_cache, root / "linked") is Err(_)
  let wrong_metadata = """{"name":"other","ver":"1","rel":"1"}"""
  let metadata = release_object(wrong_metadata)
  (objects / metadata.sha256).write(wrong_metadata)?
  let bad_metadata: catalog.PackageCatalog = {...value, packages: [{...row, metadata: metadata}]}
  assert fetch.package_fetch_stage(bad_metadata, .X86_64LinuxMusl, planned, repository, root / "metadata-cache", root / "metadata") is Err(_)
  let other_proof = root / "other-proof"
  proof.write_artifact_receipt(other_proof, node("other"), row.legacy_payload_sha256)?
  let proof_object = release_head.StoredObject(sha256: hash.sha256(other_proof)?.hex(), size: other_proof.metadata()?.size)
  other_proof.copy(to: objects / proof_object.sha256)?
  let bad_proof: catalog.PackageCatalog = {...value, packages: [{...row, proof: proof_object}]}
  assert fetch.package_fetch_stage(bad_proof, .X86_64LinuxMusl, planned, repository, root / "proof-cache", root / "proof") is Err(_)
  let remote_text = json.encode({format: "laputa-package-proof-1", origin: "remote", package_id: planned.package_id, proof_key: planned.proof_key, proof_input_sha256: planned.proof_sha256, metadata_sha256: row.metadata.sha256})?
  let remote = release_object(remote_text)
  (objects / remote.sha256).write(remote_text)?
  let remote_catalog: catalog.PackageCatalog = {...value, packages: [{...row, proof: remote}]}
  let remote_stage = fetch.package_fetch_stage(remote_catalog, .X86_64LinuxMusl, planned, repository, root / "remote-cache", root / "remote-stage")?
  assert remote_stage.files.proof.read_text()? == remote_text
  (root / "remote-cache" / remote.sha256).write("changed")?
  assert fetch.package_fetch_stage(remote_catalog, .X86_64LinuxMusl, planned, repository, root / "remote-cache", root / "bad-cached-proof") is Err(_)
  let bad_tar: catalog.PackageCatalog = {...value, packages: [{...row, tar_sha256: digest("wrong tar")}]}
  assert fetch.package_fetch_stage(bad_tar, .X86_64LinuxMusl, planned, repository, root / "tar-cache", root / "tar") is Err(_)
  for name in ["wrong-target", "wrong-node", "missing", "bad-source", "linked", "metadata", "proof", "tar", "bad-cached-proof"] {
    assert ! (root / name).exists()?, name
  }
}

pure release_object(value: Str) -> release_head.StoredObject {
  {sha256: digest(value), size: value.byte_len()}
}
