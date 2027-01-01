use pm.package_catalog as catalog
use pm.package_fetch as fetch
use pm.payload_archive
use pm.proof
use pm.store
use pm.types

pure digest(value: Str) -> Str { bytes.from_text(value).sha256().hex() }

pure node() -> types.PlanNode {
  {
    name: "fixture", ver: "1", rel: "1", package_id: "fixture-1-1",
    recipe_dir: p"tests/pm/fixtures/recipe-valid-payload",
    recipe_sha256: digest("recipe"), proof_sha256: digest("proof-input"),
    artifact_key: digest("artifact"), proof_key: digest("proof-key"), action: .Build("fixture"),
    level: 0, dependencies: [], remote: null,
  }
}

proc fetch_fixture(root: Path) -> Result[types.CatalogStage, Error] {
  let planned = node()
  let tree = root / "tree"
  tree.mkdir()
  p"tests/pm/fixtures/recipe-valid-payload/PKGBUILD.xsh".copy(to: tree / "recipe")
  let payload = root / "payload.tar.gz"
  payload_archive.create(payload, tree, [p"recipe"])
  let metadata = root / "metadata.json"
  metadata.write("""{"name":"fixture","ver":"1","rel":"1"}""")
  let proof_file = root / "proof.json"
  proof.write_artifact_receipt(proof_file, planned, hash.sha256(payload)?.hex())
  let original = types.StagedArtifact(payload:, payload_sha256: hash.sha256(payload)?.hex(), metadata:, proof: proof_file, executor_sha256: digest("executor"))
  let receipt = store.commit(.X86_64LinuxMusl, root / "producer", planned, original)?
  let encoded = root / "payload.zst"
  let _ = payload_archive.distribution_encode(receipt, encoded)?
  let publication = types.RepoPublication(node: planned, receipt:, payload:, metadata:, proof: proof_file, kind: .Payload)
  let row = catalog.publication_row(publication, encoded)?
  let repository = root / "repository"
  let objects = repository / "v3/objects"
  objects.mkdir()
  for entry in [{object: row.payload, file: encoded}, {object: row.metadata, file: metadata}, {object: row.proof, file: proof_file}] {
    entry.file.copy(to: objects / entry.object.sha256)
  }
  let value = catalog.PackageCatalog(format: catalog.format, target: "x86_64-linux-musl", packages: [row])
  fetch.package_fetch_stage(value, .X86_64LinuxMusl, planned, repository, root / "cache", root / "stage")?
}

test test_commit_catalog_stage_as_remote [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "store-remote-stage")?
  let staged = fetch_fixture(root)?
  let receipt = store.commit_remote_staged(.X86_64LinuxMusl, root / "store", node(), staged)?
  assert receipt.origin == .Remote
  assert receipt.key == node().artifact_key
  assert receipt.recipe_sha256 == node().recipe_sha256
  assert receipt.proof_key == node().proof_key
  assert receipt.executor_sha256 == staged.files.executor_sha256
  assert (receipt.artifact_dir / "payload.tar.gz").read_bytes()? == staged.files.payload.read_bytes()?
  assert (receipt.artifact_dir / "metadata.json").read_bytes()? == staged.files.metadata.read_bytes()?
  assert (receipt.artifact_dir / "proof.json").read_bytes()? == staged.files.proof.read_bytes()?
  assert store.verify_artifact(root / "store", node().artifact_key)? == receipt
  assert store.commit_remote_staged(.X86_64LinuxMusl, root / "store", node(), staged)? == receipt
  assert store.commit_remote_staged(.X86_64LinuxMusl, root / "store", node(), {...staged, metadata_sha256: digest("different")}) is Err(_)
  assert store.commit_remote_staged(.X86_64LinuxMusl, root / "store", node(), {...staged, proof_sha256: digest("different")}) is Err(_)
  assert store.commit_remote_staged(.Aarch64LinuxMusl, root / "store", node(), staged) is Err(_)
}

test test_remote_stage_rejects_invalid_key_and_changed_payload [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "store-remote-invalid")?
  let staged = fetch_fixture(root)?
  assert store.commit_remote_staged(.X86_64LinuxMusl, root / "store", {...node(), artifact_key: "../bad"}, staged) is Err(_)
  staged.files.payload.write("changed")
  assert store.commit_remote_staged(.X86_64LinuxMusl, root / "store", node(), staged) is Err(_)
  assert ! store.artifact_available(root / "store", node().artifact_key)?
}

test catalog_stage_rejects_changed_inputs_before_publication [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "catalog-stage-integrity")?
  let staged = fetch_fixture(root)?
  let target: types.Target = .X86_64LinuxMusl
  let destination = root / "builder"
  let planned = node()
  assert store.commit_remote_staged(.Aarch64LinuxMusl, destination, planned, staged) is Err(_)
  assert store.commit_remote_staged(target, destination, {...planned, artifact_key: digest("other")}, staged) is Err(_)
  assert store.commit_remote_staged(target, destination, {...planned, recipe_sha256: digest("other")}, staged) is Err(_)
  assert ! store.artifact_available(destination, planned.artifact_key)?
}

test catalog_stage_rejects_changed_files_before_publication [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "catalog-stage-files")?
  let staged = fetch_fixture(root)?
  let target: types.Target = .X86_64LinuxMusl
  let destination = root / "builder"
  let planned = node()
  for file in [staged.files.metadata, staged.files.proof] {
    let bytes_before = file.read_bytes()?
    file.write("changed")
    assert store.commit_remote_staged(target, destination, planned, staged) is Err(_)
    assert ! store.artifact_available(destination, planned.artifact_key)?
    file.write(bytes_before)
  }
  let receipt = store.commit_remote_staged(target, destination, planned, staged)?
  assert store.verify_artifact(destination, planned.artifact_key)? == receipt
}
