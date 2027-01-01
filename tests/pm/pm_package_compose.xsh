use pm.distribution
use pm.catalog as recipes
use pm.execute
use pm.generation
use pm.package_download
use pm.package_catalog
use pm.package_fetch
use pm.package_head
use pm.package_plan
use pm.package_publish
use pm.package_remote
use pm.plan
use pm.plan_json
use pm.policy
use pm.repo
use pm.root as package_root
use pm.store
use pm.types
use pm.signed_head

type PackagePublishResult = {target: Str, catalog: distribution.StoredObject, packages: Int}

proc read_published_catalog(repository: Path, result: PackagePublishResult) [fs, error] -> Result[package_catalog.PackageCatalog, Error] {
  let encoded = distribution.object_path(repository, result.catalog.sha256).read_bytes()?
  assert encoded.len() == result.catalog.size and encoded.sha256().hex() == result.catalog.sha256
  let value = package_catalog.decode(compression.decompress(encoded, .Zstd, max_bytes: 256MiB)? as Str)?
  let packed = package_head.package_head_pack_catalog(value)?
  assert packed.object == result.catalog and packed.bytes == encoded
  assert value.target == result.target and value.packages.len() == result.packages
  value
}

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
  let now = time.now() / 1000
  let label = signed_head.HeadLabel(format: package_head.package_head_format, repository: distribution.repository, name: "packages", arch: "x86_64", epoch: 1, serial: 1, issued_at: now - 60, expires_at: now + 3600)
  let payload = package_head.package_head_payload(label, object)?
  let root_key = bytes.from_ints([1 for _ in range(32)])?
  let release_key = bytes.from_ints([2 for _ in range(32)])?
  let statement = signed_head.sign_statement(distribution.repository, 1, signed_head.public_key(release_key)?, root_key)?
  let sealed = signed_head.seal(statement, payload, release_key)?
  let head_file = distribution.head_path(repository, "packages", "x86_64")
  head_file.parent().mkdir()
  head_file.write(sealed)
  let script = path.absolute(p"tests/system/fixtures/static_store.xsh")?
  let xsh = ctx.xsh_bin
  let server = spawn run $xsh $script -- $repository ?
  var server_running = true
  defer { if server_running { let _ = process.kill(server.pid, signal: "KILL"); let _ = process.wait_any([server]) } }
  let url_file = fp"{repository}.url"
  wait until url_file.exists() within 10s every 20ms
  let url = url_file.read_text()?
  let origins: List[distribution.Origin] = [{heads: f"{url}/v3/heads/", objects: f"{url}/v3/objects/"}]
  let builder = scratch / "builder"
  builder.mkdir()
  let remote = package_remote.package_remote_read(origins, target, [signed_head.public_key(root_key)?], builder / "state", now, fs.open_root(builder)?)?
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
    let stage = package_fetch.package_fetch_cached(value, target, node, cache, builder / node.artifact_key)?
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

  let modules = path.absolute(p".")?
  let config = builder / "packages.json"
  config.write(json.encode({origins, roots: [signed_head.public_key(root_key)?]})?)
  let state = path.absolute(builder / "command-state")?
  let saved = builder / "plan.json"
  let command_store = builder / "command-store"
  let command_root = builder / "command-root"
  let before_plan = journal.read_lines()?.len()
  env ({XSH_HOST: xsh.display(), XSH_MODULE_PATH: modules.display(), XSH_PM_REPO: "", XSH_PM_REPO_KEY_FILE: "", XSH_PM_REPO_STATE_DIR: state.display(), XSH_PM_PACKAGE_CONFIG: config.display()}) {
    let planned = run.capture --text $xsh pm.xsh -- repo plan --repo $source --root execute-app --output $saved
    assert planned.status.ok, planned.stderr
    let bound = plan_json.read(saved)?
    assert bound.remote_index_sha256 == object.sha256
    assert bound.nodes.len() == build.nodes.len()
    for node in bound.nodes { assert node.action == .ReusePackage }
    let metadata_reads = ["200 /v3/heads/packages-x86_64 ", f"200 /v3/objects/{object.sha256} "]
    assert journal.read_lines()?[before_plan..] == metadata_reads
    assert ! command_store.exists()?
    let built_cli = run.capture --text $xsh pm.xsh -- repo build $saved --store $command_store --jobs 2
    assert built_cli.status.ok, built_cli.stderr
    let after_build = journal.read_lines()?
    assert after_build[before_plan + 2..before_plan + 4] == metadata_reads
    assert after_build.len() == before_plan + 4 + expected_objects.len()
    assert set.from(after_build[before_plan + 4..]) == set.from([f"200 /v3/objects/{digest} " for digest in expected_objects])
    for node in bound.nodes { assert store.verify_artifact(command_store, node.artifact_key)?.origin == .Remote }
    let composed = run.capture --text $xsh pm.xsh -- root compose $saved --runtime-root execute-app --store $command_store --output $command_root
    assert composed.status.ok, composed.stderr
    assert receipt.root_sha256 in composed.stdout
    let warm_store = builder / "warm-store"
    let rebuilt = run.capture --text $xsh pm.xsh -- repo build $saved --store $warm_store --jobs 1
    assert rebuilt.status.ok, rebuilt.stderr
    assert journal.read_lines()?[after_build.len()..] == metadata_reads

    let original = run.capture --text $xsh pm.xsh -- repo build $saved --store $producer --jobs 1
    assert original.status.ok, original.stderr
    for node in bound.nodes { assert store.verify_artifact(producer, node.artifact_key)?.origin == .Built }
    assert journal.read_lines()?[after_build.len()..] == metadata_reads + metadata_reads

    let untouched = builder / "refused-store"
    let mixed_mode = run.capture --text XSH_PM_REPO=$url $xsh pm.xsh -- repo build $saved --store $untouched
    assert ! mixed_mode.status.ok and "cannot be combined" in mixed_mode.stderr, mixed_mode.stderr
    let missing_state = run.capture --text XSH_PM_REPO_STATE_DIR="" $xsh pm.xsh -- repo build $saved --store $untouched
    assert ! missing_state.status.ok and "absolute XSH_PM_REPO_STATE_DIR" in missing_state.stderr
    let empty_config = run.capture --text XSH_PM_PACKAGE_CONFIG="" $xsh pm.xsh -- repo build $saved --store $untouched
    assert ! empty_config.status.ok
    assert journal.read_lines()? == after_build + metadata_reads + metadata_reads
    assert ! untouched.exists()?

    let dto = json.read(saved)?.require(plan_json.BuildPlanDto)?
    let first = dto.nodes[0]
    guard let retrieval = first.remote else { fail "expected remote binding" }
    let metadata_only = {...first, remote: {...retrieval, tarball: "", tarball_sha256: ""}}
    let malformed = builder / "metadata-only.json"
    malformed.write(json.encode({...dto, nodes: [metadata_only, @dto.nodes[1..]]})?)?
    let invalid = run.capture --text $xsh pm.xsh -- repo build $malformed --store $untouched
    assert ! invalid.status.ok and "invalid static package coordinates" in invalid.stderr, invalid.stderr
    assert ! untouched.exists()?
    let edited = {...bound, remote_index_sha256: b"other index".sha256().hex()}
    let different = builder / "other-plan.json"
    plan_json.write_plan(different, {...edited, plan_sha256: plan.fingerprint(edited)?})
    let rejected = run.capture --text $xsh pm.xsh -- repo build $different --store $untouched
    assert ! rejected.status.ok and "catalog or plan binding changed" in rejected.stderr, rejected.stderr
    assert ! untouched.exists()?
    assert journal.read_lines()?[after_build.len()..] == metadata_reads + metadata_reads + metadata_reads

    let changed = {...published, packages: [row for row in published.packages if row.name != "execute-app"]}
    let next_object = package_publish.package_publish_catalog(repository, changed)?
    let next_payload = package_head.package_head_payload({...label, serial: 2}, next_object)?
    head_file.write_atomic(signed_head.seal(statement, next_payload, release_key)?)?
    let stale = run.capture --text $xsh pm.xsh -- repo build $saved --store $untouched
    assert ! stale.status.ok and "absent from catalog" in stale.stderr, stale.stderr
    assert ! untouched.exists()?
    let mixed_plan = builder / "mixed.json"
    let replanned = run.capture --text $xsh pm.xsh -- repo plan --repo $source --root execute-app --output $mixed_plan
    assert replanned.status.ok, replanned.stderr
    let mixed = plan_json.read(mixed_plan)?
    assert mixed.remote_index_sha256 == next_object.sha256 and mixed.plan_sha256 != bound.plan_sha256
    assert [node.name for node in mixed.nodes if types.plan_action_is_build(node.action)] == ["execute-app"]
    let mixed_store = builder / "mixed-store"
    p"pm.xsh".copy(to: source / "pm.xsh")
    let invoke = process.command_argv(xsh, [xsh.display(), "pm.xsh", "--", "repo", "build", mixed_plan.display(), "--store", mixed_store.display(), "--jobs", "1"], cwd: source)
    let result = process.capture(invoke)?
    assert result.status.ok, result.stderr.utf8()?
    for node in mixed.nodes {
      let artifact = store.verify_artifact(mixed_store, node.artifact_key)?
      assert (artifact.origin == .Built) == (node.name == "execute-app")
    }
    let fallback = run.capture --text $xsh pm.xsh -- root compose $mixed_plan --runtime-root execute-app --store $mixed_store --output ${builder / "mixed-root"}
    assert fallback.status.ok and receipt.root_sha256 in fallback.stdout, fallback.stderr
    head_file.write_atomic(sealed)?
    let replayed = run.capture --text $xsh pm.xsh -- repo build $saved --store $untouched
    assert ! replayed.status.ok and ! untouched.exists()?
  }
  let no_config = run.capture --text XSH_MODULE_PATH=$modules XSH_PM_REPO=$url $xsh pm.xsh -- repo build $saved --store $command_store
  assert ! no_config.status.ok and "requires XSH_PM_PACKAGE_CONFIG" in no_config.stderr, no_config.stderr

  let secondary = scratch / "secondary"
  secondary.mkdir()
  package_publish.promote(repository, secondary, target, sealed, [signed_head.public_key(root_key)?], now)
  let replica_server = spawn run $xsh $script -- $secondary ?
  defer { let _ = process.kill(replica_server.pid, signal: "KILL"); let _ = process.wait_any([replica_server]) }
  let secondary_url_file = fp"{secondary}.url"
  wait until secondary_url_file.exists() within 10s every 20ms
  let secondary_url = secondary_url_file.read_text()?
  let replicated_origins: List[distribution.Origin] = [@origins, {heads: f"{secondary_url}/v3/heads/", objects: f"{secondary_url}/v3/objects/"}]
  let replica_config = builder / "replicated-packages.json"
  replica_config.write(json.encode({origins: replicated_origins, roots: [signed_head.public_key(root_key)?]})?)
  let replica_state = path.absolute(builder / "replicated-state")?
  let replica_plan = builder / "replicated-plan.json"
  let replica_store = builder / "replicated-store"
  let replica_root = builder / "replicated-root"
  let replica_journal = fp"{secondary}.log"
  let primary_before = journal.read_lines()?.len()
  env ({XSH_HOST: xsh.display(), XSH_MODULE_PATH: modules.display(), XSH_PM_REPO: "", XSH_PM_REPO_KEY_FILE: "", XSH_PM_REPO_STATE_DIR: replica_state.display(), XSH_PM_PACKAGE_CONFIG: replica_config.display()}) {
    let planned = run.capture --text $xsh pm.xsh -- repo plan --repo $source --root execute-app --output $replica_plan
    assert planned.status.ok, planned.stderr
    let bound = plan_json.read(replica_plan)?
    assert bound.remote_index_sha256 == object.sha256
    assert bound.nodes.len() == 3
    for node in bound.nodes { assert node.action == .ReusePackage }
    let metadata_reads = ["200 /v3/heads/packages-x86_64 ", f"200 /v3/objects/{object.sha256} "]
    assert journal.read_lines()?[primary_before..] == metadata_reads
    assert replica_journal.read_lines()?.is_empty()
    assert ! replica_store.exists()?
    let faults = fp"{repository}.faults"
    faults.mkdir()
    (faults / "packages-x86_64").write("status 404\n")
    let primary_only_store = builder / "primary-only-store"
    let unavailable = run.capture --text XSH_PM_PACKAGE_CONFIG=$config $xsh pm.xsh -- repo build $replica_plan --store $primary_only_store --jobs 1
    assert ! unavailable.status.ok and ! primary_only_store.exists()?, unavailable.stderr
    assert journal.read_lines()?[primary_before + 2..] == ["404 /v3/heads/packages-x86_64 "]
    assert replica_journal.read_lines()?.is_empty()
    process.kill(server.pid, signal: "KILL")
    let _ = process.wait_any([server])?
    server_running = false
    let built_cli = run.capture --text $xsh pm.xsh -- repo build $replica_plan --store $replica_store --jobs 2
    assert built_cli.status.ok, built_cli.stderr
    let secondary_reads = replica_journal.read_lines()?
    assert secondary_reads[..2] == metadata_reads
    assert secondary_reads.len() == 2 + expected_objects.len()
    assert set.from(secondary_reads[2..]) == set.from([f"200 /v3/objects/{digest} " for digest in expected_objects])
    for node in bound.nodes { assert store.verify_artifact(replica_store, node.artifact_key)?.origin == .Remote }
    let composed = run.capture --text $xsh pm.xsh -- root compose $replica_plan --runtime-root execute-app --store $replica_store --output $replica_root
    assert composed.status.ok, composed.stderr
    package_root.root_verify_generated_contents(replica_root, baseline.root_sha256, plan: baseline)
    assert (replica_root / "usr/share/execute-dep.txt").read_bytes()? == bytes.from_text("dependency\n")
    assert (replica_root / "usr/share/execute-app.txt").read_bytes()? == bytes.from_text("application v1\n")
    assert ! (replica_root / "usr/share/execute-tool.txt").exists()?
    assert replica_journal.read_lines()? == secondary_reads
  }
}

test test_changed_package_key_reuses_payload_across_commands [fs, net, process, env, time, error] { |ctx|
  test.timeout(ctx, 90s)
  let scratch = test.temp_dir(ctx, name: "package-command-reuse")?
  let source = scratch / "source"
  let _ = fs.copy_tree(p"tests/pm/fixtures/execute/packages", source / "packages")?
  (source / "pm").mkdir()
  p"pm/proof.xsh".copy(to: source / "pm/proof.xsh")
  let recipe = source / "packages/execute-dep/PKGBUILD.xsh"
  let original = recipe.read_text()?
  let updated = original.replace("export let deps = []", with: "export let deps = []\n## Runtime-only dependency.\nexport let runtime_only_deps = [\"execute-tool\"]")
  assert updated != original
  let target = types.X86_64LinuxMusl
  let available: types.RemoteSnapshot = {target, index_sha256: "empty", packages: []}
  let first_plan = plan.resolve(recipes.load_for_target(source, target)?, available, policy.x86_64_docker(), ["execute-dep"], false)?
  let first_store = scratch / "producer-first"
  let first_built = execute.build_plan(first_plan, source, first_store, "", 1)?
  let repository = path.absolute(scratch / "repository")?
  let xsh = ctx.xsh_bin
  let modules = path.absolute(p".")?
  let first_plan_file = scratch / "producer-first.json"
  plan_json.write_plan(first_plan_file, first_plan)
  let genesis_command = process.command_argv(xsh, [xsh.display(), "pm.xsh", "--", "repo", "publish", first_plan_file.display(), "--store", first_store.display()], env_clear: true, env: {PATH: e"PATH" ?? "", TMPDIR: e"TMPDIR" ?? "/tmp", XSH_HOST: xsh.display(), XSH_MODULE_PATH: modules.display(), XSH_PM_PACKAGE_OUTPUT: repository.display()})
  let genesis = process.capture(genesis_command)?
  assert genesis.status.ok, genesis.stderr.utf8()?
  let first_result = json.decode(genesis.stdout.utf8()?)?.require(PackagePublishResult)?
  assert first_result.target == "x86_64-linux-musl" and first_result.packages == 1
  let first_object = first_result.catalog
  let first_catalog = read_published_catalog(repository, first_result)?
  assert ! (repository / "v3/heads").exists()?
  let first = first_catalog.packages[0]
  let objects = fs.open_root(repository / "v3/objects")?
  let object_name: RelPath = fp"{first.payload.sha256}".require()?
  let before = objects.stat(object_name)?

  recipe.write(updated)
  let second_plan = plan.resolve(recipes.load_for_target(source, target)?, available, policy.x86_64_docker(), ["execute-dep"], false)?
  let second_store = scratch / "producer-second"
  let second_built = execute.build_plan(second_plan, source, second_store, "", 1)?
  let second_plan_file = scratch / "producer-second.json"
  plan_json.write_plan(second_plan_file, second_plan)
  recipe.write(original)

  let now = time.now() / 1000
  let label = signed_head.HeadLabel(format: package_head.package_head_format, repository: distribution.repository, name: "packages", arch: "x86_64", epoch: 1, serial: 1, issued_at: now - 60, expires_at: now + 3600)
  let root_key = bytes.from_ints([1 for _ in range(32)])?
  let release_key = bytes.from_ints([2 for _ in range(32)])?
  let statement = signed_head.sign_statement(distribution.repository, 1, signed_head.public_key(release_key)?, root_key)?
  let head_file = distribution.head_path(repository, "packages", "x86_64")
  head_file.parent().mkdir()
  head_file.write(signed_head.seal(statement, package_head.package_head_payload(label, first_object)?, release_key)?)
  let script = path.absolute(p"tests/system/fixtures/static_store.xsh")?
  let server = spawn run $xsh $script -- $repository ?
  defer { let _ = process.kill(server.pid, signal: "KILL"); let _ = process.wait_any([server]) }
  let url_file = fp"{repository}.url"
  wait until url_file.exists() within 10s every 20ms
  let url = url_file.read_text()?
  let origins: List[distribution.Origin] = [{heads: f"{url}/v3/heads/", objects: f"{url}/v3/objects/"}]
  let builder = scratch / "builder"
  builder.mkdir()
  let config = builder / "packages.json"
  config.write(json.encode({origins, roots: [signed_head.public_key(root_key)?]})?)
  let state = path.absolute(builder / "state")?
  let journal = fp"{repository}.log"
  var second_catalog = first_catalog
  var second_object = first_object
  env ({XSH_HOST: xsh.display(), XSH_MODULE_PATH: modules.display(), XSH_PM_REPO: "", XSH_PM_REPO_KEY_FILE: "", XSH_PM_REPO_STATE_DIR: state.display(), XSH_PM_PACKAGE_CONFIG: config.display()}) {
    for serial in [1, 2] {
      if serial == 2 {
        recipe.write(updated)
        let old_head = head_file.read_bytes()?
        let published = run.capture --text XSH_PM_PACKAGE_OUTPUT=$repository $xsh pm.xsh -- repo publish $second_plan_file --store $second_store
        assert published.status.ok, published.stderr
        let result = json.decode(published.stdout)?.require(PackagePublishResult)?
        assert result.target == "x86_64-linux-musl" and result.packages == 2
        second_catalog = read_published_catalog(repository, result)?
        second_object = result.catalog
        let second = [row for row in second_catalog.packages if row.name == "execute-dep"][0]
        let after = objects.stat(object_name)?
        assert before.dev == after.dev and before.ino == after.ino and before.mtime_ns == after.mtime_ns
        assert first.artifact_key != second.artifact_key and first.proof_key != second.proof_key
        assert first.payload == second.payload and first.tar_sha256 == second.tar_sha256
        assert first.legacy_payload_sha256 == second.legacy_payload_sha256
        assert first.metadata != second.metadata and first.proof != second.proof
        assert first_built.artifacts[0].payload_sha256 == [item for item in second_built.artifacts if item.package_name == "execute-dep"][0].payload_sha256
        assert head_file.read_bytes()? == old_head
        head_file.write_atomic(signed_head.seal(statement, package_head.package_head_payload({...label, serial: 2}, second_object)?, release_key)?)?
      }
      let row = if serial == 1 { first } else { [item for item in second_catalog.packages if item.name == "execute-dep"][0] }
      let object = if serial == 1 { first_object } else { second_object }
      let expected = if serial == 1 { first_built } else { second_built }
      let saved = fp"{builder}/plan-{serial}.json"
      let destination = fp"{builder}/store-{serial}"
      let output = fp"{builder}/root-{serial}"
      let start = if journal.exists()? { journal.read_lines()?.len() } else { 0 }
      assert ! destination.exists()?
      let planned = run.capture --text $xsh pm.xsh -- repo plan --repo $source --root execute-dep --output $saved
      assert planned.status.ok, planned.stderr
      let bound = plan_json.read(saved)?
      assert bound.remote_index_sha256 == object.sha256
      assert [node for node in bound.nodes if node.name == "execute-dep"][0].artifact_key == row.artifact_key
      for node in bound.nodes { assert node.action == .ReusePackage }
      let built = run.capture --text $xsh pm.xsh -- repo build $saved --store $destination --jobs 1
      assert built.status.ok, built.stderr
      let requests = journal.read_lines()?[start..]
      let headers = ["200 /v3/heads/packages-x86_64 ", f"200 /v3/objects/{object.sha256} "]
      assert requests[0..4] == headers + headers
      let rows = if serial == 1 { first_catalog.packages } else { second_catalog.packages }
      let expected_reads = [item for entry in rows for item in [entry.payload, entry.metadata, entry.proof] if serial == 1 or item != first.payload]
      assert requests.len() == 4 + expected_reads.len()
      assert set.from(requests[4..]) == set.from([f"200 /v3/objects/{item.sha256} " for item in expected_reads])
      let restored = store.verify_artifact(destination, row.artifact_key)?
      assert restored.origin == .Remote and restored.metadata_sha256 == row.metadata.sha256
      assert restored.proof_sha256 == row.proof.sha256 and restored.proof_key == row.proof_key
      assert restored.payload_sha256 == row.legacy_payload_sha256
      assert store.verify_all(destination)?.len() == rows.len()
      let composed = run.capture --text $xsh pm.xsh -- root compose $saved --runtime-root execute-dep --store $destination --output $output
      assert composed.status.ok, composed.stderr
      let expected_root = package_root.preflight(target, expected.artifacts)?
      assert expected_root.root_sha256 in composed.stdout
      package_root.root_verify_generated_contents(output, expected_root.root_sha256, plan: expected_root)?
      assert (output / "usr/share/execute-dep.txt").read_bytes()? == bytes.from_text("dependency\n")
      assert (output / "usr/share/execute-tool.txt").exists()? == (serial == 2)
      assert journal.read_lines()?[start..] == requests
      let current_head = head_file.read_bytes()?
      let republished = run.capture --text XSH_PM_PACKAGE_OUTPUT=$repository $xsh pm.xsh -- repo publish $saved --store $destination
      assert republished.status.ok, republished.stderr
      let receipt = json.decode(republished.stdout)?.require_exact(PackagePublishResult)?
      assert receipt.catalog == object and receipt.packages == rows.len() and receipt.target == "x86_64-linux-musl"
      assert head_file.read_bytes()? == current_head
      let original = objects.stat(object_name)?
      assert original.dev == before.dev and original.ino == before.ino and original.mtime_ns == before.mtime_ns
      assert journal.read_lines()?[start..] == requests + headers
      if serial == 1 {
        destination.remove()
        output.remove()
        saved.remove()
      }
    }
  }
}
