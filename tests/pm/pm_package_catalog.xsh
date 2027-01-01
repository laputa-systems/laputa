use pm.package_catalog as catalog
use pm.package_fetch as fetch
use pm.package_publish
use pm.payload_archive
use pm.proof
use pm.store
use pm.types
use system.release_head

pure digest(value: Str) -> Str { bytes.from_text(value).sha256().hex() }

pure object(value: Str) -> release_head.StoredObject { {sha256: digest(value), size: value.byte_len()} }

pure row(key: Str, tar: Str, payload: Str) -> catalog.PackageRow {
  {
    name: "demo", ver: "1", rel: "1", artifact_key: digest(key),
    recipe_sha256: digest("recipe"), executor_sha256: digest("executor"),
    proof_key: digest("proof-key"), proof_sha256: digest("proof-input"),
    legacy_payload_sha256: digest("legacy"), tar_sha256: digest(tar),
    payload: object(payload), metadata: object("metadata"), proof: object("proof"),
    dependency_keys: [], runtime_dependency_keys: [],
  }
}

test test_catalog_roundtrip_and_cold_acquisition [error] {
  let value = catalog.PackageCatalog(format: catalog.format, target: "x86_64-linux-musl", packages: [row("one", "tar", "payload")])
  let decoded = catalog.decode(catalog.encode(value)?)?
  assert decoded == value
  let objects = catalog.acquisition(decoded, [digest("one")], [])?
  assert objects == [object("payload"), object("metadata"), object("proof")]
  assert catalog.acquisition(decoded, [digest("one")], [digest("payload")])? == [object("metadata"), object("proof")]
  assert catalog.acquisition(decoded, [digest("missing")], []) is Err(_)
}

test test_reuse_is_keyed_by_tar_digest [error] {
  let first = row("one", "same tar", "first encoding")
  let changed = row("two", "other tar", "second encoding")
  let value = catalog.PackageCatalog(format: catalog.format, target: "x86_64-linux-musl", packages: [first, changed])
  assert catalog.reusable_payload(value, digest("same tar"))? == first.payload
  assert catalog.reusable_payload(value, digest("absent"))? == null
  let reused = row("new key", "same tar", "first encoding")
  let extended: catalog.PackageCatalog = {...value, packages: [first, changed, reused]}
  assert catalog.acquisition(extended, [first.artifact_key, reused.artifact_key], [])?.len() == 3
}

test test_catalog_rejects_invalid_or_conflicting_data [error] {
  let good = row("one", "tar", "payload")
  let value = catalog.PackageCatalog(format: catalog.format, target: "x86_64-linux-musl", packages: [good])
  for name in ["amd64", "amd64-linux-musl", "x86_64", "arm64", "aarch64", "arm64-linux-musl"] {
    assert types.parse_target(name) is Ok(_)
    assert catalog.validate({...value, target: name}) is Err(types.PmError.PackageContract {..})
  }
  assert catalog.validate({...value, target: "aarch64-linux-musl"}) is Ok(_)
  assert catalog.decode("{}") is Err(_)
  assert catalog.validate({...value, packages: [{...good, proof: release_head.StoredObject(sha256: "", size: 0)}]}) is Err(_)
  assert catalog.validate({...value, packages: [good, {...good, artifact_key: digest("two"), payload: object("changed")}]}) is Err(_)
  assert catalog.validate({...value, packages: [good, {...good, artifact_key: digest("two"), tar_sha256: digest("other")}]}) is Err(_)
  assert catalog.validate({...value, packages: [{...good, runtime_dependency_keys: [digest("missing")]}]}) is Err(_)
  assert catalog.validate({...value, packages: [good, good]}) is Err(_)
}

test test_large_catalog_repeated_keys_and_cached_objects [error] {
  var rows: List[catalog.PackageRow] = []
  var keys: List[Str] = []
  for i in range(2000) {
    let item = row(f"key-{i}", f"tar-{i}", f"payload-{i}")
    rows += [item]
    keys += [item.artifact_key, item.artifact_key]
  }
  let value = catalog.PackageCatalog(format: catalog.format, target: "x86_64-linux-musl", packages: rows)
  let needed = catalog.acquisition(value, keys, [digest("metadata")])?
  assert needed.len() == 2001
  assert needed[0] == rows[0].payload
  assert needed[1] == rows[0].proof
  assert needed[2000] == rows[1999].payload
}

# Store does not yet expose a commit for catalog staging. Construct the same
# verified Remote receipt by changing only the origin of a committed fixture.
proc remote_publication(root: Path, node: types.PlanNode, staged: types.StagedArtifact) -> Result[types.RepoPublication, Error] {
  let built = store.commit(.X86_64LinuxMusl, root, node, staged)?
  let receipt_path = built.artifact_dir / "artifact.json"
  let text = receipt_path.read_text()?
  assert "\"origin\":\"built\"" in text
  receipt_path.write(text.replace("\"origin\":\"built\"", with: "\"origin\":\"remote\""))?
  let receipt = store.verify_receipt({...built, origin: .Remote})?
  assert receipt.origin == .Remote
  {node, receipt, payload: receipt.artifact_dir / "payload.tar.gz", metadata: receipt.artifact_dir / "metadata.json", proof: receipt.artifact_dir / "proof.json", kind: .Payload}
}

test test_remote_fetched_proofs_can_be_republished [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "catalog-remote-publication")?
  let node: types.PlanNode = {
    name: "demo", ver: "1", rel: "1", package_id: "demo-1-1", recipe_dir: p"packages/demo",
    recipe_sha256: digest("recipe"), proof_sha256: digest("proof-input"), artifact_key: digest("key"),
    proof_key: digest("proof-key"), action: .Build("test"), level: 0, dependencies: [], remote: null,
  }
  let tree = root / "tree"
  tree.mkdir()?
  (tree / "file").write("payload")?
  let gzip = root / "payload.tar.gz"
  payload_archive.create(gzip, tree, [p"file"])?
  let metadata = root / "metadata.json"
  metadata.write("""{"name":"demo","ver":"1","rel":"1"}""")?
  let proof_path = root / "proof.json"
  proof.write_artifact_receipt(proof_path, node, hash.sha256(gzip)?.hex())?
  let staged: types.StagedArtifact = {payload: gzip, payload_sha256: hash.sha256(gzip)?.hex(), metadata, proof: proof_path, executor_sha256: digest("executor")}
  let built = store.commit(.X86_64LinuxMusl, root / "producer", node, staged)?
  let encoded = root / "payload.zst"
  let _ = payload_archive.distribution_encode(built, encoded)?
  let source: types.RepoPublication = {node, receipt: built, payload: gzip, metadata, proof: proof_path, kind: .Payload}
  let published = catalog.publication_row(source, encoded)?
  let objects = root / "repository/v3/objects"
  objects.mkdir(parents: true)?
  for entry in [{object: published.payload, file: encoded}, {object: published.metadata, file: metadata}, {object: published.proof, file: proof_path}] {
    entry.file.copy(to: objects / entry.object.sha256)?
  }
  let value: catalog.PackageCatalog = {format: catalog.format, target: "x86_64-linux-musl", packages: [published]}
  let fetched = fetch.package_fetch_stage(value, .X86_64LinuxMusl, node, root / "repository", root / "cache", root / "stage-3")?
  assert fetched.files.proof.read_bytes()? == proof_path.read_bytes()?
  let remote3 = remote_publication(root / "remote-3", node, fetched.files)?
  assert catalog.publication_row(remote3, encoded)? == published
  assert package_publish.publish(root / "published-3", .X86_64LinuxMusl, [remote3], null)?.packages == [published]
  let remote_text = json.encode({format: "laputa-package-proof-1", origin: "remote", package_id: node.package_id, proof_key: node.proof_key, proof_input_sha256: node.proof_sha256, metadata_sha256: published.metadata.sha256})?
  let remote_object = release_head.StoredObject(sha256: digest(remote_text), size: remote_text.byte_len())
  (objects / remote_object.sha256).write(remote_text)?
  let remote_value: catalog.PackageCatalog = {...value, packages: [{...published, proof: remote_object}]}
  let fetched1 = fetch.package_fetch_stage(remote_value, .X86_64LinuxMusl, node, root / "repository", root / "cache", root / "stage-1")?
  let remote1 = remote_publication(root / "remote-1", node, fetched1.files)?
  assert catalog.publication_row(remote1, encoded)?.proof == remote_object
  assert package_publish.publish(root / "published-1", .X86_64LinuxMusl, [remote1], null)?.packages[0].proof == remote_object
  assert catalog.publication_row({...remote3, node: {...node, proof_key: digest("other-key")}}, encoded) is Err(_)
  assert catalog.publication_row({...remote1, node: {...node, proof_key: digest("other-key")}}, encoded) is Err(_)
  assert catalog.publication_row({...remote3, proof: remote1.proof}, encoded) is Err(_)
  assert catalog.publication_row({...remote1, proof: remote3.proof}, encoded) is Err(_)
}

test test_remote_publication_rejects_invalid_proof_identity [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "catalog-remote-invalid")?
  let node: types.PlanNode = {
    name: "demo", ver: "1", rel: "1", package_id: "demo-1-1", recipe_dir: p"packages/demo",
    recipe_sha256: digest("recipe"), proof_sha256: digest("proof-input"), artifact_key: digest("key"),
    proof_key: digest("proof-key"), action: .Build("test"), level: 0, dependencies: [], remote: null,
  }
  let tar = root / "payload.tar"
  tar.write("tar bytes")?
  let gzip = root / "payload.tar.gz"
  let encoded = root / "payload.zst"
  compression.transform(tar, gzip, format: "gzip")?
  compression.transform(tar, encoded, format: "zstd")?
  let metadata = root / "metadata.json"
  metadata.write("""{"name":"demo","ver":"1","rel":"1"}""")?
  let proof_path = root / "proof.json"
  let three = {format: "laputa-package-proof-3", package_id: node.package_id, artifact_key: node.artifact_key, proof_key: node.proof_key, proof_sha256: node.proof_sha256, payload_sha256: hash.sha256(gzip)?.hex()}
  let one = {format: "laputa-package-proof-1", origin: "remote", package_id: node.package_id, proof_key: node.proof_key, proof_input_sha256: node.proof_sha256, metadata_sha256: hash.sha256(metadata)?.hex()}
  proof_path.write(json.encode(three)?)?
  let good_stage: types.StagedArtifact = {payload: gzip, payload_sha256: hash.sha256(gzip)?.hex(), metadata, proof: proof_path, executor_sha256: digest("executor")}
  let good_receipt = store.commit(.X86_64LinuxMusl, root / "good", node, good_stage)?
  let good_publication: types.RepoPublication = {node, receipt: good_receipt, payload: gzip, metadata, proof: proof_path, kind: .Payload}
  let row = catalog.publication_row(good_publication, encoded)?
  let objects = root / "repository/v3/objects"
  objects.mkdir(parents: true)?
  encoded.copy(to: objects / row.payload.sha256)?
  metadata.copy(to: objects / row.metadata.sha256)?
  let cases = [
    "{}",
    "not json",
    json.encode({...three, proof_key: digest("wrong")})?,
    json.encode({...three, package_id: "other-1-1"})?,
    json.encode({...three, artifact_key: digest("wrong")})?,
    json.encode({...three, proof_sha256: digest("wrong")})?,
    json.encode({...three, payload_sha256: digest("wrong")})?,
    json.encode({...three, format: "laputa-package-proof-1"})?,
    json.encode({...three, format: "laputa-package-proof-4"})?,
    json.encode({...one, proof_key: digest("wrong")})?,
    json.encode({...one, package_id: "other-1-1"})?,
    json.encode({...one, proof_input_sha256: digest("wrong")})?,
    json.encode({...one, metadata_sha256: digest("wrong")})?,
    json.encode({...one, origin: "built"})?,
    json.encode({...one, format: "laputa-package-proof-3"})?,
    json.encode({...one, format: "laputa-package-proof-4"})?,
  ]
  for i in range(cases.len()) {
    proof_path.write(cases[i])?
    let staged: types.StagedArtifact = {payload: gzip, payload_sha256: hash.sha256(gzip)?.hex(), metadata, proof: proof_path, executor_sha256: digest("executor")}
    let bad = remote_publication(root / f"store-{i}", node, staged)?
    assert catalog.publication_row(bad, encoded) is Err(_), f"invalid proof case {i}"
    let bad_object = release_head.StoredObject(sha256: hash.sha256(proof_path)?.hex(), size: proof_path.metadata()?.size)
    proof_path.copy(to: objects / bad_object.sha256, overwrite: true)?
    let bad_catalog: catalog.PackageCatalog = {format: catalog.format, target: "x86_64-linux-musl", packages: [{...row, proof: bad_object}]}
    assert fetch.package_fetch_stage(bad_catalog, .X86_64LinuxMusl, node, root / "repository", root / f"cache-{i}", root / f"stage-{i}") is Err(_), f"invalid fetched proof case {i}"
  }
  proof_path.write(json.encode(one)?)?
  let remote_stage: types.StagedArtifact = {payload: gzip, payload_sha256: hash.sha256(gzip)?.hex(), metadata, proof: proof_path, executor_sha256: digest("executor")}
  let built_receipt = store.commit(.X86_64LinuxMusl, root / "built-proof-1", node, remote_stage)?
  let built_publication: types.RepoPublication = {node, receipt: built_receipt, payload: gzip, metadata, proof: proof_path, kind: .Payload}
  assert catalog.publication_row(built_publication, encoded) is Err(_)
  # Receipt identity must be checked even if the supplied proof matches the node.
  proof.write_artifact_receipt(proof_path, node, hash.sha256(gzip)?.hex())?
  let staged: types.StagedArtifact = {payload: gzip, payload_sha256: hash.sha256(gzip)?.hex(), metadata, proof: proof_path, executor_sha256: digest("executor")}
  let wrong_receipt = remote_publication(root / "wrong-receipt", {...node, proof_key: digest("wrong")}, staged)?
  assert catalog.publication_row({...wrong_receipt, node}, encoded) is Err(_)
}

test test_publication_checks_bytes_and_proof [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "package-catalog-publication")?
  let node: types.PlanNode = {
    name: "demo", ver: "1", rel: "1", package_id: "demo-1-1", recipe_dir: p"packages/demo",
    recipe_sha256: digest("recipe"), proof_sha256: digest("proof-input"), artifact_key: digest("key"),
    proof_key: digest("proof-key"), action: .Build("test"), level: 0, dependencies: [], remote: null,
  }
  let tar = fp"{root}/payload.tar"
  tar.write("tar bytes")
  let gzip = fp"{root}/payload.tar.gz"
  let zstd = fp"{root}/payload.tar.zst"
  compression.transform(tar, gzip, format: "gzip")?
  compression.transform(tar, zstd, format: "zstd")?
  let metadata = fp"{root}/metadata.json"
  metadata.write("""{"name":"demo","ver":"1","rel":"1"}""")
  let proof_path = fp"{root}/proof.json"
  proof.write_artifact_receipt(proof_path, node, hash.sha256(gzip)?.hex())?
  let staged: types.StagedArtifact = {payload: gzip, payload_sha256: hash.sha256(gzip)?.hex(), metadata, proof: proof_path, executor_sha256: digest("executor")}
  let receipt = store.commit(types.X86_64LinuxMusl, fp"{root}/store", node, staged)?
  let publication: types.RepoPublication = {node, receipt, payload: fp"{receipt.artifact_dir}/payload.tar.gz", metadata: fp"{receipt.artifact_dir}/metadata.json", proof: fp"{receipt.artifact_dir}/proof.json", kind: .Payload}
  let made = catalog.publication_row(publication, zstd)?
  assert catalog.publication_row({...publication, node: {...node, proof_sha256: digest("wrong")}}, zstd) is Err(_)
  assert catalog.publication_row({...publication, node: {...node, ver: "wrong"}}, zstd) is Err(_)
  assert made.tar_sha256 == digest("tar bytes")
  assert made.payload.sha256 == hash.sha256(zstd)?.hex()
  assert made.payload.size == zstd.metadata()?.size
  catalog.verify_object(made.payload, zstd)?
  tar.write("changed bytes")
  compression.transform(tar, zstd, format: "zstd", overwrite: true)?
  assert catalog.verify_object(made.payload, zstd) is Err(_)
  assert catalog.publication_row(publication, zstd) is Err(_)
  tar.write("tar bytes")
  compression.transform(tar, zstd, format: "zstd", overwrite: true)?
  publication.proof.remove()?
  assert catalog.publication_row(publication, zstd) is Err(_)
}
