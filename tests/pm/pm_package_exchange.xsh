use pm.package_fetch
use pm.package_head
use pm.package_publish
use pm.payload_archive
use pm.proof
use pm.store
use pm.types
use system.publisher
use system.release_head
use system.signed_head

pure digest(value: Str) -> Str { bytes.from_text(value).sha256().hex() }

pure node(key: Str) -> types.PlanNode {
  {
    name: "fixture", ver: "1", rel: "1", package_id: "fixture-1-1",
    recipe_dir: p"tests/pm/fixtures/recipe-valid-payload", recipe_sha256: digest("recipe"),
    proof_sha256: digest(f"proof-input-{key}"), artifact_key: digest(key),
    proof_key: digest(f"proof-key-{key}"), action: .Build("fixture"),
    level: 0, dependencies: [], remote: null,
  }
}

proc publication(root: Path, tarball: Path, value: types.PlanNode) -> Result[types.RepoPublication, Error] {
  let dir = root / value.artifact_key
  dir.mkdir()?
  let metadata = dir / "metadata.json"
  metadata.write("""{"name":"fixture","ver":"1","rel":"1"}""")?
  let proof_path = dir / "proof.json"
  let payload_sha256 = hash.sha256(tarball)?.hex()
  proof.write_artifact_receipt(proof_path, value, payload_sha256)?
  let receipt = store.commit(.X86_64LinuxMusl, root / "producer", value, {
    payload: tarball, payload_sha256, metadata, proof: proof_path, executor_sha256: digest("executor"),
  })?
  {node: value, receipt, payload: receipt.artifact_dir / "payload.tar.gz", metadata: receipt.artifact_dir / "metadata.json", proof: receipt.artifact_dir / "proof.json", kind: .Payload}
}

test test_signed_published_packages_restore_on_fresh_builder [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "package-exchange")?
  let tree = root / "tree"
  tree.mkdir()?
  (tree / "file").write("payload contents")?
  let tarball = root / "payload.tar.gz"
  payload_archive.create(tarball, tree, [p"file"])?
  let first = node("first")
  let second = node("second")
  let one = publication(root, tarball, first)?
  let two = publication(root, tarball, second)?
  let repository = root / "repository"
  let published = package_publish.publish(repository, .X86_64LinuxMusl, [one, two], null)?
  assert published.packages.len() == 2
  assert published.packages[0].artifact_key != published.packages[1].artifact_key
  assert published.packages[0].proof != published.packages[1].proof
  assert published.packages[0].payload == published.packages[1].payload
  let packed = package_head.package_head_pack_catalog(published)?
  let label: signed_head.HeadLabel = {format: package_head.package_head_format, repository: release_head.repository, name: "packages", arch: "x86_64", epoch: 1, serial: 1, issued_at: 1000, expires_at: 2000}
  let payload = package_head.package_head_payload(label, packed.object)?
  let root_key = bytes.from_ints([1 for _ in range(32)])?
  let release_key = bytes.from_ints([2 for _ in range(32)])?
  let statement = signed_head.sign_statement(release_head.repository, 1, signed_head.public_key(release_key)?, root_key)?
  let sealed = signed_head.seal(statement, payload, release_key)?
  let head = package_head.package_head_open(sealed, .X86_64LinuxMusl, [signed_head.public_key(root_key)?], null, 1500)?
  let value = package_head.package_head_catalog(head, .X86_64LinuxMusl, packed.bytes)?
  assert value == published
  assert package_head.package_head_catalog(head, .X86_64LinuxMusl, bytes.from_text("tampered")) is Err(_)
  let builder = root / "builder"
  builder.mkdir()?
  let cache = builder / "cache"
  let cold = package_fetch.package_fetch_stage(value, .X86_64LinuxMusl, first, repository, cache, builder / "first")?
  assert cold.files.payload_sha256 == hash.sha256(tarball)?.hex()
  proof.verify_artifact_receipt(cold.files.proof, first, cold.files.payload_sha256)?
  let stored_payload = publisher.object_path(repository, value.packages[0].payload.sha256)
  stored_payload.write("tampered")?
  assert package_fetch.package_fetch_stage(value, .X86_64LinuxMusl, first, repository, builder / "bad-cache", builder / "bad") is Err(_)
  assert ! (builder / "bad").exists()?
  stored_payload.remove()?
  let next = package_fetch.package_fetch_stage(value, .X86_64LinuxMusl, second, repository, cache, builder / "second")?
  assert next.files.payload_sha256 == cold.files.payload_sha256
  proof.verify_artifact_receipt(next.files.proof, second, next.files.payload_sha256)?
  assert proof.verify_artifact_receipt(next.files.proof, first, next.files.payload_sha256) is Err(_)
  repository.remove()?
  let warm = package_fetch.package_fetch_stage(value, .X86_64LinuxMusl, second, repository, cache, builder / "warm")?
  assert warm.files.payload.read_bytes()? == tarball.read_bytes()?
  let extracted = builder / "extracted"
  extracted.mkdir()?
  archive.extract(warm.files.payload, extracted, .Tar, modes: .Exact)?
  assert (extracted / "file").read_text()? == "payload contents"
}
