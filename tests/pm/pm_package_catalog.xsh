use pm.package_catalog as catalog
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
