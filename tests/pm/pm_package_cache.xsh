use pm.package_catalog as catalog
use pm.package_download
use pm.package_fetch
use pm.package_publish
use pm.payload_archive
use pm.proof
use pm.store
use pm.types
use system.release_head
use system.updater

pure digest(value: Str) -> Str { bytes.from_text(value).sha256().hex() }
pure object(value: Str) -> release_head.StoredObject { {sha256: digest(value), size: value.byte_len()} }

pure row(key: Str, proof: Str) -> catalog.PackageRow {
  {
    name: "fixture", ver: "1", rel: "1", artifact_key: digest(key),
    recipe_sha256: digest("recipe"), executor_sha256: digest("executor"),
    proof_key: digest(f"proof-key-{key}"), proof_sha256: digest(f"proof-input-{key}"),
    legacy_payload_sha256: digest("legacy"), tar_sha256: digest("same tar"),
    payload: object("fake package payload"), metadata: object("fake metadata"), proof: object(proof),
    dependency_keys: [], runtime_dependency_keys: [],
  }
}

test downloaded_objects_stage_without_a_repository [fs, process, net, time, error] { |ctx|
  test.timeout(ctx, 60s)
  let root = test.temp_dir(ctx, name: "package-cache-stage")?
  let tree = root / "tree"
  tree.mkdir()?
  (tree / "file").write("package data")?
  let payload = root / "payload.tar.gz"
  payload_archive.create(payload, tree, [p"file"])?
  let node: types.PlanNode = {
    name: "fixture", ver: "1", rel: "1", package_id: "fixture-1-1",
    recipe_dir: p"tests/pm/fixtures/recipe-valid-payload", recipe_sha256: digest("recipe"),
    proof_sha256: digest("proof-input"), artifact_key: digest("key"), proof_key: digest("proof-key"),
    action: .Build("fixture"), level: 0, dependencies: [], remote: null,
  }
  let metadata = root / "metadata.json"
  metadata.write("""{"name":"fixture","ver":"1","rel":"1"}""")?
  let proof_file = root / "proof.json"
  let payload_sha256 = hash.sha256(payload)?.hex()
  proof.write_artifact_receipt(proof_file, node, payload_sha256)?
  let receipt = store.commit(.X86_64LinuxMusl, root / "producer", node, {
    payload, payload_sha256, metadata, proof: proof_file, executor_sha256: digest("executor"),
  })?
  let source: types.RepoPublication = {
    node, receipt, payload: receipt.artifact_dir / "payload.tar.gz", metadata: receipt.artifact_dir / "metadata.json",
    proof: receipt.artifact_dir / "proof.json", kind: .Payload,
  }
  let repository = root / "repository"
  let value = package_publish.publish(repository, .X86_64LinuxMusl, [source], null)?
  let script = path.absolute(p"tests/system/fixtures/static_store.xsh")?
  let xsh = ctx.xsh_bin
  let server = spawn run $xsh $script -- $repository ?
  defer { let _ = process.kill(server.pid, signal: "KILL"); let _ = process.wait_any([server]) }
  let url_file = fp"{repository}.url"
  wait until url_file.exists() within 10s every 20ms
  let url = url_file.read_text()?
  let origins: List[updater.Origin] = [{heads: f"{url}/v3/heads/", objects: f"{url}/v3/objects/"}]
  let cache = root / "cache"
  let _ = package_download.package_download_acquire(value, [node.artifact_key], origins, cache)?
  let staged = package_fetch.package_fetch_stage(value, .X86_64LinuxMusl, node, root / "absent", cache, root / "staged")?
  assert staged.files.payload_sha256 == payload_sha256
  proof.verify_artifact_receipt(staged.files.proof, node, payload_sha256)?
  let extracted = root / "extracted"
  extracted.mkdir()?
  archive.extract(staged.files.payload, extracted, .Tar, modes: .Exact)?
  assert (extracted / "file").read_text()? == "package data"
}

test package_cache_acquires_reuses_and_fails_over [fs, process, net, time, error] { |ctx|
  test.timeout(ctx, 60s)
  let root = test.temp_dir(ctx, name: "package-cache")?
  let store = root / "store"
  let mirror = root / "mirror"
  for dir in [store, mirror] {
    (dir / "v3/objects").mkdir(parents: true)?
    for value in ["fake package payload", "fake metadata", "first proof", "second proof"] {
      (dir / "v3/objects" / digest(value)).write(value)?
    }
  }
  let script = path.absolute(p"tests/system/fixtures/static_store.xsh")?
  let xsh = ctx.xsh_bin
  let first_server = spawn run $xsh $script -- $store ?
  defer { let _ = process.kill(first_server.pid, signal: "KILL"); let _ = process.wait_any([first_server]) }
  let second_server = spawn run $xsh $script -- $mirror ?
  defer { let _ = process.kill(second_server.pid, signal: "KILL"); let _ = process.wait_any([second_server]) }
  let first_url = fp"{store}.url"
  let second_url = fp"{mirror}.url"
  wait until first_url.exists() and second_url.exists() within 10s every 20ms
  let url = first_url.read_text()?
  let backup = second_url.read_text()?
  let origins: List[updater.Origin] = [
    {heads: f"{url}/v3/heads/", objects: f"{url}/v3/objects/"},
    {heads: f"{backup}/v3/heads/", objects: f"{backup}/v3/objects/"},
  ]
  let one = row("first", "first proof")
  let two = row("second", "second proof")
  let value: catalog.PackageCatalog = {format: catalog.format, target: "x86_64-linux-musl", packages: [one, two]}
  let cache = root / "cache"
  let log = fp"{store}.log"
  let backup_log = fp"{mirror}.log"
  let cold = package_download.package_download_acquire(value, [one.artifact_key, one.artifact_key], origins, cache)?
  assert cold == [cache / one.payload.sha256, cache / one.metadata.sha256, cache / one.proof.sha256]
  assert log.read_lines()?.len() == 3
  let next = package_download.package_download_acquire(value, [two.artifact_key], origins, cache)?
  assert next == [cache / two.payload.sha256, cache / two.metadata.sha256, cache / two.proof.sha256]
  assert log.read_lines()?.len() == 4
  let _ = package_download.package_download_acquire(value, [one.artifact_key, two.artifact_key], [], cache)?
  assert log.read_lines()?.len() == 4
  assert backup_log.read_lines()?.is_empty()
  assert package_download.package_download_acquire(value, [digest("missing")], origins, cache) is Err(_)
  assert log.read_lines()?.len() == 4
  let wrong_size = {...one, payload: {...one.payload, size: one.payload.size + 1}}
  let wrong_catalog: catalog.PackageCatalog = {...value, packages: [wrong_size]}
  assert package_download.package_download_acquire(wrong_catalog, [one.artifact_key], origins, cache) is Err(_)
  assert log.read_lines()?.len() == 4

  let faults = fp"{store}.faults"
  faults.mkdir()?
  let fault = faults / one.payload.sha256
  let isolated = root / "isolated"
  fault.write("damage\n")?
  assert package_download.package_download_acquire(value, [one.artifact_key], [origins[0]], isolated) is Err(_)
  assert ! (isolated / one.payload.sha256).exists()?
  assert [entry.name for entry in fs.children(isolated)? if entry.name.starts_with(".package-download-") or entry.name.ends_with(".part")].is_empty()
  fault.write("damage\n")?
  let recovered = package_download.package_download_acquire(value, [one.artifact_key], origins, isolated)?
  assert recovered[0].read_text()? == "fake package payload"
  assert backup_log.read_lines()? == [f"200 /v3/objects/{one.payload.sha256} "]
  let truncated = root / "truncated"
  fault.write("cut 6\nstatus 404\n")?
  assert package_download.package_download_acquire(value, [one.artifact_key], [origins[0]], truncated) is Err(_)
  assert ! (truncated / one.payload.sha256).exists()?
  assert [entry.name for entry in fs.children(truncated)? if entry.name.starts_with(".package-download-") or entry.name.ends_with(".part")].is_empty()

  let before_corrupt = log.read_lines()?.len()
  (cache / one.payload.sha256).write("damaged")?
  assert package_download.package_download_acquire(value, [one.artifact_key], origins, cache) is Err(_)
  (cache / one.payload.sha256).remove()?
  (cache / one.payload.sha256).symlink(to: store / "v3/objects" / one.payload.sha256)?
  assert package_download.package_download_acquire(value, [one.artifact_key], origins, cache) is Err(_)
  (cache / one.payload.sha256).remove()?
  (cache / one.payload.sha256).symlink(to: root / "missing")?
  assert package_download.package_download_acquire(value, [one.artifact_key], origins, cache) is Err(_)
  assert log.read_lines()?.len() == before_corrupt

  var batch: List[catalog.PackageRow] = []
  for i in range(12) {
    let proof_text = f"batch proof {i}"
    let item = row(f"batch-{i}", proof_text)
    (store / "v3/objects" / item.proof.sha256).write(proof_text)?
    batch += [item]
  }
  let batch_catalog: catalog.PackageCatalog = {...value, packages: batch}
  let batch_cache = root / "batch-cache"
  let before_batch = log.read_lines()?.len()
  let fetched = package_download.package_download_acquire(batch_catalog, [item.artifact_key for item in batch], origins, batch_cache)?
  assert fetched.len() == 14
  for i in range(batch.len()) { assert (batch_cache / batch[i].proof.sha256).read_text()? == f"batch proof {i}" }
  assert log.read_lines()?.len() == before_batch + 14
}
