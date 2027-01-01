use pm.package_catalog as catalog
use pm.package_head
use pm.package_publish
use pm.payload_archive
use pm.proof
use pm.store
use pm.types
use system.publisher
use system.release_head
use system.signed_head

type HeadCatalog = {catalog: release_head.StoredObject}

pure digest(value: Str) -> Str { bytes.from_text(value).sha256().hex() }

proc fixture(root: Path, tarball: Path, key: Str) -> Result[types.RepoPublication, Error] {
  let node: types.PlanNode = {
    name: "fixture", ver: "1", rel: "1", package_id: "fixture-1-1",
    recipe_dir: p"tests/pm/fixtures/recipe-valid-payload", recipe_sha256: digest("recipe"),
    proof_sha256: digest("proof-input"), artifact_key: digest(key), proof_key: digest("proof-key"),
    action: .Build("fixture"), level: 0, dependencies: [], remote: null,
  }
  let metadata = fp"{root}/metadata.json"
  metadata.write("""{"name":"fixture","ver":"1","rel":"1"}""")
  let proof_path = fp"{root}/proof.json"
  proof.write_artifact_receipt(proof_path, node, hash.sha256(tarball)?.hex())?
  let receipt = store.commit(.X86_64LinuxMusl, fp"{root}/store", node, {
    payload: tarball, payload_sha256: hash.sha256(tarball)?.hex(), metadata, proof: proof_path,
    executor_sha256: digest("executor"),
  })?
  {node, receipt, payload: fp"{receipt.artifact_dir}/payload.tar.gz", metadata: fp"{receipt.artifact_dir}/metadata.json", proof: fp"{receipt.artifact_dir}/proof.json", kind: .Payload}
}

test test_publish_reuses_an_existing_payload_for_a_new_key [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "package-publish")?
  let tree = fp"{root}/tree"
  tree.mkdir()
  fp"{tree}/file".write("payload contents")
  let tarball = fp"{root}/payload.tar.gz"
  payload_archive.create(tarball, tree, [p"file"])
  let first = fixture(root, tarball, "first")?
  let second = fixture(root, tarball, "second")?
  fp"{tree}/file".write("different contents")
  let different_tarball = fp"{root}/different.tar.gz"
  payload_archive.create(different_tarball, tree, [p"file"])
  let third = fixture(root, different_tarball, "third")?
  let repository = fp"{root}/repository"
  let combined = package_publish.publish(fp"{root}/combined", .X86_64LinuxMusl, [first, second, third], null)?
  assert combined.packages[0].payload == combined.packages[1].payload
  assert combined.packages[0].tar_sha256 != combined.packages[2].tar_sha256
  assert combined.packages[0].payload != combined.packages[2].payload
  let combined_objects = [entry for entry in fs.children(fp"{root}/combined/v3/objects")?]
  assert combined_objects.len() == 6
  let initial = package_publish.publish(repository, .X86_64LinuxMusl, [first], null)?
  let row = initial.packages[0]
  let stored = publisher.object_path(repository, row.payload.sha256)
  catalog.verify_object(row.payload, stored)?
  stored.chmod(0o444)
  let before = fs.stat(stored)?
  let events = fs.watch([], [stored], 100ms)?
  let again = package_publish.publish(repository, .X86_64LinuxMusl, [first], initial)?
  assert again == initial
  let next = package_publish.publish(repository, .X86_64LinuxMusl, [second], initial)?
  assert next.packages[0].artifact_key != row.artifact_key
  assert next.packages[0].tar_sha256 == row.tar_sha256
  assert next.packages[0].payload == row.payload
  let after = fs.stat(stored)?
  assert before.dev == after.dev and before.ino == after.ino and before.mtime_ns == after.mtime_ns
  for changed in events {
    assert !changed
    break
  }
  assert stored.metadata()?.mode.bit_and(0o777) == 0o444
  for object in [next.packages[0].payload, next.packages[0].metadata, next.packages[0].proof] {
    catalog.verify_object(object, publisher.object_path(repository, object.sha256))?
  }
  let saved = fp"{root}/saved"
  stored.copy(to: saved)
  stored.chmod(0o644)
  stored.write("corrupt", mode: 0o644)
  assert package_publish.publish(repository, .X86_64LinuxMusl, [second], initial) is Err(_)
  assert stored.read_text()? == "corrupt"
  assert package_publish.publish(repository, .X86_64LinuxMusl, [first], null) is Err(_)
  assert stored.read_text()? == "corrupt"
  stored.remove()
  stored.symlink(to: saved)
  assert package_publish.publish(repository, .X86_64LinuxMusl, [second], initial) is Err(_)
  assert stored.readlink()? == saved
}

test test_publish_rejects_changed_publication_bytes [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "package-publish-corruption")?
  let tree = fp"{root}/tree"
  tree.mkdir()
  fp"{tree}/file".write("payload contents")
  let tarball = fp"{root}/payload.tar.gz"
  payload_archive.create(tarball, tree, [p"file"])
  let value = fixture(root, tarball, "first")?
  assert package_publish.publish(fp"{root}/wrong-target", .Aarch64LinuxMusl, [value], null) is Err(_)
  value.metadata.write("corrupt")
  assert package_publish.publish(fp"{root}/repository", .X86_64LinuxMusl, [value], null) is Err(_)
  let bad_proof = fixture(root, tarball, "bad-proof")?
  bad_proof.proof.write("corrupt")
  assert package_publish.publish(fp"{root}/repository", .X86_64LinuxMusl, [bad_proof], null) is Err(_)
  let bad_payload = fixture(root, tarball, "bad-payload")?
  bad_payload.payload.write("corrupt")
  assert package_publish.publish(fp"{root}/repository", .X86_64LinuxMusl, [bad_payload], null) is Err(_)
}

test test_publish_catalog_verifies_objects_and_immutable_retries [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "package-publish-catalog")?
  let tree = root / "tree"
  tree.mkdir()
  (tree / "file").write("catalog payload")
  let tarball = root / "payload.tar.gz"
  payload_archive.create(tarball, tree, [p"file"])
  let publication = fixture(root, tarball, "catalog")?
  let repository = root / "repository"
  let value = package_publish.publish(repository, .X86_64LinuxMusl, [publication], null)?
  let expected = package_head.package_head_pack_catalog(value)?
  let target = publisher.object_path(repository, expected.object.sha256)
  let row = value.packages[0]
  for object in [row.payload, row.metadata, row.proof] {
    let stored = publisher.object_path(repository, object.sha256)
    let saved = root / "saved"
    stored.rename(to: saved)
    assert package_publish.package_publish_catalog(repository, value) is Err(_)
    assert ! target.exists()?
    saved.rename(to: stored)
  }
  let metadata = publisher.object_path(repository, row.metadata.sha256)
  let metadata_bytes = metadata.read_bytes()?
  metadata.write("corrupt")
  assert package_publish.package_publish_catalog(repository, value) is Err(_)
  assert ! target.exists()?
  metadata.write(metadata_bytes)
  assert package_publish.package_publish_catalog(repository, {...value, packages: [row, row]}) is Err(_)
  assert ! target.exists()?
  let descriptor = package_publish.package_publish_catalog(repository, value)?
  assert descriptor == expected.object
  let label = signed_head.HeadLabel(format: package_head.package_head_format, repository: release_head.repository, name: "packages", arch: "x86_64", epoch: 1, serial: 1, issued_at: 1000, expires_at: 2000)
  let head_payload = package_head.package_head_payload(label, descriptor)?
  assert json.decode(head_payload)?.require(HeadCatalog)?.catalog == descriptor
  assert target.read_bytes()? == expected.bytes
  let decoded = compression.decompress(target.read_bytes()?, .Zstd, max_bytes: 256MiB)?
  assert catalog.decode(decoded as Str)? == value
  target.chmod(0o444)
  assert package_publish.package_publish_catalog(repository, value)? == descriptor
  assert target.metadata()?.mode.bit_and(0o777) == 0o444
  target.chmod(0o644)
  target.write("corrupt", mode: 0o644)
  assert package_publish.package_publish_catalog(repository, value) is Err(_)
  assert target.read_text()? == "corrupt"
}
