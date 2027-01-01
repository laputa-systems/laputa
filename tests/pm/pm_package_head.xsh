use pm.package_catalog as catalog
use pm.package_head
use pm.proof
use pm.store
use pm.types
use system.release_head
use system.signed_head

pure digest(value: Str) -> Str { bytes.from_text(value).sha256().hex() }

pure object(value: Str) -> release_head.StoredObject { {size: value.byte_len(), sha256: digest(value)} }

pure sample_catalog(target: Str) -> catalog.PackageCatalog {
  let row = catalog.PackageRow(
    name: "demo", ver: "1", rel: "1", artifact_key: digest("key"),
    recipe_sha256: digest("recipe"), executor_sha256: digest("executor"),
    proof_key: digest("proof-key"), proof_sha256: digest("proof-input"),
    legacy_payload_sha256: digest("legacy"), tar_sha256: digest("tar"),
    payload: object("payload"), metadata: object("metadata"), proof: object("proof"),
    dependency_keys: [], runtime_dependency_keys: [],
  )
  {format: catalog.format, target, packages: [row]}
}

pure seed(fill: Int) -> Result[Bytes, Error] { bytes.from_ints([fill for _ in range(32)]) }

pure label(name: Str, arch: Str) -> signed_head.HeadLabel {
  {format: package_head.package_head_format, repository: release_head.repository, name, arch, epoch: 1, serial: 1, issued_at: 1000, expires_at: 2000}
}

proc sealed(payload: Str) -> Result[Bytes, Error] {
  let root = seed(1)?
  let release = seed(2)?
  let statement = signed_head.sign_statement(release_head.repository, 1, signed_head.public_key(release)?, root)?
  signed_head.seal(statement, payload, release)
}

proc opened(data: Bytes, target: types.Target) -> Result[signed_head.VerifiedHead, Error] {
  package_head.package_head_open(data, target, [signed_head.public_key(seed(1)?)?], null, 1500)
}

test test_signed_catalog_roundtrip [error] {
  let value = sample_catalog("x86_64-linux-musl")
  let packed = package_head.package_head_pack_catalog(value)?
  let payload = package_head.package_head_payload(label("packages", "x86_64"), packed.object)?
  let head = opened(sealed(payload)?, .X86_64LinuxMusl)?
  assert package_head.package_head_object(head, .X86_64LinuxMusl)? == packed.object
  assert package_head.package_head_catalog(head, .X86_64LinuxMusl, packed.bytes)? == value
}

test test_published_package_catalog_roundtrip [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "package-head-publication")?
  let node = types.PlanNode(
    name: "demo", ver: "1", rel: "1", package_id: "demo-1-1", recipe_dir: p"packages/demo",
    recipe_sha256: digest("recipe"), proof_sha256: digest("proof-input"), artifact_key: digest("key"),
    proof_key: digest("proof-key"), action: .Build("test"), level: 0, dependencies: [], remote: null,
  )
  let tar = root / "payload.tar"
  let gzip = root / "payload.tar.gz"
  let zstd = root / "payload.tar.zst"
  tar.write("tar bytes")
  compression.transform(tar, gzip, format: "gzip")
  compression.transform(tar, zstd, format: "zstd")
  let metadata = root / "metadata.json"
  metadata.write("""{"name":"demo","ver":"1","rel":"1"}""")
  let proof_path = root / "proof.json"
  proof.write_artifact_receipt(proof_path, node, hash.sha256(gzip)?.hex())
  let staged = types.StagedArtifact(payload: gzip, payload_sha256: hash.sha256(gzip)?.hex(), metadata:, proof: proof_path, executor_sha256: digest("executor"))
  let receipt = store.commit(types.X86_64LinuxMusl, root / "store", node, staged)?
  let publication = types.RepoPublication(node:, receipt:, payload: fp"{receipt.artifact_dir}/payload.tar.gz", metadata: fp"{receipt.artifact_dir}/metadata.json", proof: fp"{receipt.artifact_dir}/proof.json", kind: .Payload)
  let row = catalog.publication_row(publication, zstd)?
  let value = catalog.PackageCatalog(format: catalog.format, target: "x86_64-linux-musl", packages: [row])
  let packed = package_head.package_head_pack_catalog(value)?
  let head = opened(sealed(package_head.package_head_payload(label("packages", "x86_64"), packed.object)?)?, .X86_64LinuxMusl)?
  assert package_head.package_head_catalog(head, .X86_64LinuxMusl, packed.bytes)? == value
}

test test_wrong_name_target_and_changed_object_are_rejected [error] {
  let value = sample_catalog("x86_64-linux-musl")
  let packed = package_head.package_head_pack_catalog(value)?
  assert package_head.package_head_payload(label("stable", "x86_64"), packed.object) is Err(_)
  let foreign = json.encode({...label("stable", "x86_64"), catalog: packed.object})?
  assert opened(sealed(foreign)?, .X86_64LinuxMusl) is Err(_)
  let head_data = sealed(package_head.package_head_payload(label("packages", "x86_64"), packed.object)?)?
  let head = opened(head_data, .X86_64LinuxMusl)?
  assert opened(head_data, .Aarch64LinuxMusl) is Err(_)
  assert package_head.package_head_catalog(head, .Aarch64LinuxMusl, packed.bytes) is Err(_)
  assert package_head.package_head_catalog(head, .X86_64LinuxMusl, bytes.from_text("modified")) is Err(_)
  let other = package_head.package_head_pack_catalog(sample_catalog("aarch64-linux-musl"))?
  let mismatched = opened(sealed(package_head.package_head_payload(label("packages", "x86_64"), other.object)?)?, .X86_64LinuxMusl)?
  assert package_head.package_head_catalog(mismatched, .X86_64LinuxMusl, other.bytes) is Err(_)
  assert package_head.package_head_payload(label("packages", "x86_64"), {size: 0, sha256: ""}) is Err(_)
  let malformed = bytes.from_text("not zstd")
  let bad_object = release_head.StoredObject(malformed.len(), malformed.sha256().hex())
  let bad_head = opened(sealed(package_head.package_head_payload(label("packages", "x86_64"), bad_object)?)?, .X86_64LinuxMusl)?
  assert package_head.package_head_catalog(bad_head, .X86_64LinuxMusl, malformed) is Err(_)
}
