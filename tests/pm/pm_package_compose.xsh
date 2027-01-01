use pm.catalog as recipes
use pm.execute
use pm.generation
use pm.package_download
use pm.package_fetch
use pm.package_head
use pm.package_plan
use pm.package_publish
use pm.package_remote
use pm.plan
use pm.policy
use pm.repo
use pm.root as package_root
use pm.store
use pm.types
use system.publisher
use system.release_head
use system.signed_head
use system.updater

test test_signed_catalog_builds_root_from_empty_store [fs, net, process, env, time, error] { |ctx|
  test.timeout(ctx, 60s)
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
  let head_file = publisher.head_path(repository, "packages", "x86_64")
  head_file.parent().mkdir()
  head_file.write(sealed)
  let script = path.absolute(p"tests/system/fixtures/static_store.xsh")?
  let xsh = ctx.xsh_bin
  let server = spawn run $xsh $script -- $repository ?
  defer { let _ = process.kill(server.pid, signal: "KILL"); let _ = process.wait_any([server]) }
  let url_file = fp"{repository}.url"
  wait until url_file.exists() within 10s every 20ms
  let url = url_file.read_text()?
  let origins: List[updater.Origin] = [{heads: f"{url}/v3/heads/", objects: f"{url}/v3/objects/"}]
  let builder = scratch / "builder"
  builder.mkdir()
  let remote = package_remote.package_remote_read(origins, target, [signed_head.public_key(root_key)?], null, 1500, fs.open_root(builder)?)?
  let value = remote.catalog
  assert value == published
  assert package_head.package_head_catalog(remote.head, target, bytes.from_text("tampered")) is Err(_)
  let journal = fp"{repository}.log"
  assert journal.read_lines()? == ["200 /v3/heads/packages-x86_64 ", f"200 /v3/objects/{object.sha256} "]
  let cache = builder / "cache"
  let selection = package_plan.package_plan_select(build, value, cache)?
  assert selection.missing.is_empty() and selection.matched.len() == build.nodes.len()
  let expected_objects = set.from([object.sha256 for row in published.packages for object in [row.payload, row.metadata, row.proof]])
  assert set.from([item.sha256 for item in selection.objects]) == expected_objects
  assert selection.objects.len() == expected_objects.len()
  assert journal.read_lines()?.len() == 2
  let keys = [node.artifact_key for node in build.nodes]
  let acquired = package_download.package_download_acquire(value, keys, origins, cache)?
  assert acquired.len() == expected_objects.len()
  let requests = journal.read_lines()?
  assert requests.len() == expected_objects.len() + 2
  assert set.from(requests[2..]) == set.from([f"200 /v3/objects/{digest} " for digest in expected_objects])
  let warm = package_plan.package_plan_select(build, value, cache)?
  assert warm.objects.is_empty() and warm.missing.is_empty()
  assert package_download.package_download_acquire(value, keys, origins, cache)? == acquired
  assert journal.read_lines()? == requests
  let destination = builder / "store"
  assert store.verify_all(destination)?.is_empty()
  var restored: List[types.ArtifactReceipt] = []
  for node in build.nodes {
    let stage = package_fetch.package_fetch_stage(value, target, node, builder / "no-repository", cache, builder / node.artifact_key)?
    let receipt = store.commit_remote_staged(target, destination, node, stage)?
    assert receipt.origin == .Remote
    assert receipt.key == node.artifact_key
    assert receipt.recipe_sha256 == node.recipe_sha256
    assert receipt.proof_key == node.proof_key
    restored += [store.verify_artifact(destination, node.artifact_key)?]
  }
  assert store.verify_all(destination)?.len() == 3
  assert journal.read_lines()? == requests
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
