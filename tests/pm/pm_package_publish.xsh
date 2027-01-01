use pm.package_catalog as catalog
use pm.package_publish
use pm.payload_archive
use pm.proof
use pm.store
use pm.types
use system.publisher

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
  let repository = fp"{root}/repository"
  let combined = package_publish.publish(fp"{root}/combined", .X86_64LinuxMusl, [first, second], null)?
  assert combined.packages[0].payload == combined.packages[1].payload
  let initial = package_publish.publish(repository, .X86_64LinuxMusl, [first], null)?
  let row = initial.packages[0]
  let stored = publisher.object_path(repository, row.payload.sha256)
  catalog.verify_object(row.payload, stored)?
  stored.chmod(0o444)
  let again = package_publish.publish(repository, .X86_64LinuxMusl, [first], initial)?
  assert again == initial
  let next = package_publish.publish(repository, .X86_64LinuxMusl, [second], initial)?
  assert next.packages[0].artifact_key != row.artifact_key
  assert next.packages[0].tar_sha256 == row.tar_sha256
  assert next.packages[0].payload == row.payload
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
