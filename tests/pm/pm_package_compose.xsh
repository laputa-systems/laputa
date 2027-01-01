use pm.catalog as recipes
use pm.execute
use pm.generation
use pm.package_fetch
use pm.package_head
use pm.package_publish
use pm.plan
use pm.policy
use pm.repo
use pm.root as package_root
use pm.store
use pm.types
use system.publisher
use system.release_head
use system.signed_head

test test_signed_catalog_builds_root_from_empty_store [fs, net, process, env, time, error] { |ctx|
  let scratch = test.temp_dir(ctx, name: "package-compose")?
  let source = scratch / "source"
  let _ = fs.copy_tree(p"tests/pm/fixtures/execute/packages", source / "packages")?
  (source / "pm").mkdir()
  p"pm/proof.xsh".copy(to: source / "pm/proof.xsh")
  let target = types.X86_64LinuxMusl
  let available: types.RemoteSnapshot = {target, index_sha256: "empty", packages: []}
  let build = plan.resolve(recipes.load_for_target(source, target)?, available, policy.x86_64_docker(), ["execute-app"], false)?
  assert build.nodes.len() == 3
  let producer = scratch / "producer-store"
  let built = execute.build_plan(build, source, producer, "", 1)?
  assert built.plan_sha256 == build.plan_sha256
  let snapshot = repo.snapshot(build, producer)?
  let repository = scratch / "repository"
  let published = package_publish.publish(repository, target, snapshot.packages, null)?
  let object = package_publish.package_publish_catalog(repository, published)?
  let label = signed_head.HeadLabel(format: package_head.package_head_format, repository: release_head.repository, name: "packages", arch: "x86_64", epoch: 1, serial: 1, issued_at: 1000, expires_at: 2000)
  let payload = package_head.package_head_payload(label, object)?
  let root_key = bytes.from_ints([1 for _ in range(32)])?
  let release_key = bytes.from_ints([2 for _ in range(32)])?
  let statement = signed_head.sign_statement(release_head.repository, 1, signed_head.public_key(release_key)?, root_key)?
  let sealed = signed_head.seal(statement, payload, release_key)?
  let head = package_head.package_head_open(sealed, target, [signed_head.public_key(root_key)?], null, 1500)?
  assert package_head.package_head_catalog(head, target, bytes.from_text("tampered")) is Err(_)
  let value = package_head.package_head_catalog(head, target, publisher.object_path(repository, object.sha256).read_bytes()?)?
  assert value == published
  let builder = scratch / "builder"
  builder.mkdir()
  let destination = builder / "store"
  assert store.verify_all(destination)?.is_empty()
  var restored: List[types.ArtifactReceipt] = []
  for node in build.nodes {
    let stage = package_fetch.package_fetch_stage(value, target, node, repository, builder / "cache", builder / node.artifact_key)?
    let receipt = store.commit_remote_staged(target, destination, node, stage)?
    assert receipt.origin == .Remote
    assert receipt.key == node.artifact_key
    assert receipt.recipe_sha256 == node.recipe_sha256
    assert receipt.proof_key == node.proof_key
    restored += [store.verify_artifact(destination, node.artifact_key)?]
  }
  assert store.verify_all(destination)?.len() == 3
  let baseline_artifacts = [receipt for receipt in built.artifacts if receipt.package_name != "execute-tool"]
  let runtime_artifacts = [receipt for receipt in restored if receipt.package_name != "execute-tool"]
  assert package_root.preflight(target, [receipt for receipt in restored if receipt.package_name == "execute-app"]) is Err(_)
  let baseline = package_root.preflight(target, baseline_artifacts)?
  let plan_value = package_root.preflight(target, runtime_artifacts)?
  assert plan_value == baseline
  let output = builder / "root"
  let overlay = scratch / "overlay"
  overlay.mkdir()
  let generation_plan = generation.plan(build, ["execute-app"], generation.overlay_digest(overlay)?)?
  let receipt = generation.compose(generation_plan, destination, output, overlay)?
  let producer_receipt = generation.compose(generation_plan, producer, scratch / "producer-root", overlay)?
  assert receipt == producer_receipt
  generation.verify_generation(output, receipt, plan: plan_value)
  assert (output / "usr/share/execute-dep.txt").read_bytes()? == bytes.from_text("dependency\n")
  assert (output / "usr/share/execute-app.txt").read_bytes()? == bytes.from_text("application v1\n")
  assert ! (output / "usr/share/execute-tool.txt").exists()?
  assert receipt.root_sha256 == plan_value.root_sha256
  assert receipt.artifacts.len() == 2
  assert receipt.generation_sha256 == generation_plan.generation_sha256
  assert receipt.build_plan_sha256 == build.plan_sha256
}
