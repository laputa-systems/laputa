use pm.distribution
use pm.package_catalog as catalog
use pm.package_fetch
use pm.package_head
use pm.package_publish
use pm.payload_archive
use pm.proof
use pm.signed_head
use pm.store
use pm.types

pure digest(value: Str) -> Str { bytes.from_text(value).sha256().hex() }
pure seed(fill: Int) -> Result[Bytes, Error] { bytes.from_ints([fill for _ in range(32)]) }

type Fixture = {primary: Path, secondary: Path, node: types.PlanNode, catalog: catalog.PackageCatalog, roots: List[signed_head.PublicKey], tarball: Path}

proc fixture(root: Path) -> Result[Fixture, Error] {
  let tree = root / "tree"
  tree.mkdir()?
  (tree / "file").write("independent payload")?
  let tarball = root / "payload.tar.gz"
  payload_archive.create(tarball, tree, [p"file"])?
  let node: types.PlanNode = {
    name: "fixture", ver: "1", rel: "1", package_id: "fixture-1-1", recipe_dir: p"packages/fixture",
    recipe_sha256: digest("recipe"), proof_sha256: digest("proof-input"), artifact_key: digest("key"),
    proof_key: digest("proof-key"), action: .Build("fixture"), level: 0, dependencies: [], remote: null,
  }
  let metadata = root / "metadata.json"
  metadata.write("""{"name":"fixture","ver":"1","rel":"1"}""")?
  let proof_path = root / "proof.json"
  let payload_sha256 = hash.sha256(tarball)?.hex()
  proof.write_artifact_receipt(proof_path, node, payload_sha256)?
  let receipt = store.commit(.X86_64LinuxMusl, root / "store", node, {payload: tarball, payload_sha256, metadata, proof: proof_path, executor_sha256: digest("executor")})?
  let publication: types.RepoPublication = {node, receipt, payload: receipt.artifact_dir / "payload.tar.gz", metadata: receipt.artifact_dir / "metadata.json", proof: receipt.artifact_dir / "proof.json", kind: .Payload}
  let primary = root / "primary"
  let secondary = root / "secondary"
  secondary.mkdir()?
  let value = package_publish.publish(primary, .X86_64LinuxMusl, [publication], null)?
  let _ = package_publish.package_publish_catalog(primary, value)?
  {primary, secondary, node, catalog: value, roots: [signed_head.public_key(seed(1)?)?], tarball}
}

proc candidate(value: catalog.PackageCatalog, serial: Int, issued: Int) -> Result[Bytes, Error] {
  let packed = package_head.package_head_pack_catalog(value)?
  let label: signed_head.HeadLabel = {format: package_head.package_head_format, repository: distribution.repository, name: "packages", arch: "x86_64", epoch: 1, serial, issued_at: issued, expires_at: 3000}
  let payload = package_head.package_head_payload(label, packed.object)?
  let release = seed(2)?
  let statement = signed_head.sign_statement(distribution.repository, 1, signed_head.public_key(release)?, seed(1)?)?
  signed_head.seal(statement, payload, release)
}

proc open_copy(repository: Path, roots: List[signed_head.PublicKey]) -> Result[catalog.PackageCatalog, Error] {
  let head = package_head.package_head_open(distribution.head_path(repository, "packages", "x86_64").read_bytes()?, .X86_64LinuxMusl, roots, null, 1500)?
  let object = package_head.package_head_object(head, .X86_64LinuxMusl)?
  package_head.package_head_catalog(head, .X86_64LinuxMusl, distribution.object_path(repository, object.sha256).read_bytes()?)
}

test both_copies_are_independently_readable_and_recovery_is_idempotent [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "package-promotion")?
  let f = fixture(root)?
  let data = candidate(f.catalog, 1, 1000)?
  package_publish.promote(f.primary, f.secondary, .X86_64LinuxMusl, data, f.roots, 1500)?
  let first_head = distribution.head_path(f.primary, "packages", "x86_64")
  let second_head = distribution.head_path(f.secondary, "packages", "x86_64")
  assert first_head.read_bytes()? == data and second_head.read_bytes()? == data
  assert open_copy(f.primary, f.roots)? == f.catalog
  assert open_copy(f.secondary, f.roots)? == f.catalog
  first_head.remove()?
  package_publish.promote(f.primary, f.secondary, .X86_64LinuxMusl, data, f.roots, 1500)?
  assert first_head.read_bytes()? == data and second_head.read_bytes()? == data
  f.primary.remove()?
  let value = open_copy(f.secondary, f.roots)?
  let staged = package_fetch.package_fetch_stage(value, .X86_64LinuxMusl, f.node, f.secondary, root / "cache", root / "download")?
  assert staged.files.payload.read_bytes()? == f.tarball.read_bytes()?
  proof.verify_artifact_receipt(staged.files.proof, f.node, staged.files.payload_sha256)?
}

test damaged_secondary_and_missing_source_do_not_promote_heads [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "package-promotion-objects")?
  let f = fixture(root)?
  let data = candidate(f.catalog, 1, 1000)?
  let row = f.catalog.packages[0]
  let secondary_object = distribution.object_path(f.secondary, row.payload.sha256)
  secondary_object.parent().mkdir(parents: true)?
  secondary_object.write("conflicting bytes")?
  assert package_publish.promote(f.primary, f.secondary, .X86_64LinuxMusl, data, f.roots, 1500) is Err(_)
  assert secondary_object.read_text()? == "conflicting bytes"
  assert ! distribution.head_path(f.primary, "packages", "x86_64").exists()?
  assert ! distribution.head_path(f.secondary, "packages", "x86_64").exists()?
  secondary_object.remove()?
  distribution.object_path(f.primary, row.proof.sha256).remove()?
  assert package_publish.promote(f.primary, f.secondary, .X86_64LinuxMusl, data, f.roots, 1500) is Err(_)
  assert ! distribution.head_path(f.primary, "packages", "x86_64").exists()?
  assert ! distribution.head_path(f.secondary, "packages", "x86_64").exists()?
}

test stale_and_conflicting_heads_are_refused_on_each_copy [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "package-promotion-replay")?
  let f = fixture(root)?
  let current = candidate(f.catalog, 2, 1000)?
  package_publish.promote(f.primary, f.secondary, .X86_64LinuxMusl, current, f.roots, 1500)?
  let stale = candidate(f.catalog, 1, 1000)?
  let conflict = candidate(f.catalog, 2, 1001)?
  assert package_publish.promote(f.primary, f.secondary, .X86_64LinuxMusl, stale, f.roots, 1500) is Err(_)
  assert package_publish.promote(f.primary, f.secondary, .X86_64LinuxMusl, conflict, f.roots, 1500) is Err(_)
  assert distribution.head_path(f.primary, "packages", "x86_64").read_bytes()? == current
  assert distribution.head_path(f.secondary, "packages", "x86_64").read_bytes()? == current
  distribution.head_path(f.primary, "packages", "x86_64").write(stale)?
  assert package_publish.promote(f.primary, f.secondary, .X86_64LinuxMusl, stale, f.roots, 1500) is Err(_)
  assert distribution.head_path(f.primary, "packages", "x86_64").read_bytes()? == stale
  assert distribution.head_path(f.secondary, "packages", "x86_64").read_bytes()? == current
  package_publish.promote(f.primary, f.secondary, .X86_64LinuxMusl, current, f.roots, 1500)?
  assert distribution.head_path(f.primary, "packages", "x86_64").read_bytes()? == current
}

test promotion_requires_independent_stores_and_exclusive_head_writers [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "package-lock")?
  let f = fixture(root)?
  let data = candidate(f.catalog, 1, 1000)?
  let main = distribution.head_path(f.primary, "packages", "x86_64")
  let other = distribution.head_path(f.secondary, "packages", "x86_64")
  assert package_publish.promote(f.primary, f.primary, .X86_64LinuxMusl, data, f.roots, 1500) is Err(_)
  other.parent().mkdir(parents: true)?
  let held = fs.lock(other.parent(), shared: false, nonblocking: true)?
  defer fs.unlock(held)
  assert package_publish.promote(f.primary, f.secondary, .X86_64LinuxMusl, data, f.roots, 1500) is Err(_)
  assert ! main.exists()? and ! other.exists()?
}

test promotion_does_not_follow_a_redirected_package_tree [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "package-directory")?
  let f = fixture(root)?
  let data = candidate(f.catalog, 1, 1000)?
  let outside = root / "elsewhere"
  outside.mkdir()?
  (f.secondary / "v3").symlink(to: outside)?
  assert package_publish.promote(f.primary, f.secondary, .X86_64LinuxMusl, data, f.roots, 1500) is Err(_)
  assert ! (outside / "heads").exists()?
  assert ! distribution.head_path(f.primary, "packages", "x86_64").exists()?
}

test corrupt_immutable_head_history_prevents_either_promotion [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "package-retain")?
  let f = fixture(root)?
  let data = candidate(f.catalog, 1, 1000)?
  let retained = distribution.object_path(f.primary, data.sha256().hex())
  retained.write("old contents")?
  assert package_publish.promote(f.primary, f.secondary, .X86_64LinuxMusl, data, f.roots, 1500) is Err(_)
  assert retained.read_text()? == "old contents"
  assert ! distribution.head_path(f.primary, "packages", "x86_64").exists()?
  assert ! distribution.head_path(f.secondary, "packages", "x86_64").exists()?
}
