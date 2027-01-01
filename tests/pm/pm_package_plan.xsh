use pm.catalog as recipes
use pm.package_catalog as packages
use pm.package_plan
use pm.plan
use pm.plan_json
use pm.policy
use pm.store
use pm.types
use system.release_head

pure digest(value: Str) -> Str { bytes.from_text(value).sha256().hex() }
pure object(value: Str) -> release_head.StoredObject { {size: value.byte_len(), sha256: digest(value)} }

proc local_plan(ctx: TestContext, label: Str, version: Str = "1", root_name: Str = "runtime-lib", target: types.Target = .Aarch64LinuxMusl) [fs, env, error] -> Result[types.BuildPlan, Error] {
  let root = test.temp_dir(ctx, name: label)?
  let _ = fs.copy_tree(p"tests/pm/fixtures/graph-catalog/packages", root / "packages", parents: true, overwrite: true)?
  if version != "1" {
    let recipe = root / "packages/runtime-lib/PKGBUILD.xsh"
    recipe.write(recipe.read_text()?.replace("ver = \"1\"", with: f"ver = \"{version}\""))
  }
  (root / "pm").mkdir()
  p"tests/pm/fixtures/fingerprint-executor/pm/proof.xsh".copy(to: root / "pm/proof.xsh")
  let catalog = recipes.load(root)?
  let snapshot: types.RemoteSnapshot = {target, index_sha256: "empty", packages: []}
  let build_policy = if target == .X86_64LinuxMusl { policy.x86_64_docker() } else { policy.aarch64_docker() }
  plan.resolve(catalog, snapshot, build_policy, [root_name], false)?
}

pure row(node: types.PlanNode) -> packages.PackageRow {
  let payload = object("payload")
  let metadata = object("metadata")
  let proof = object("proof")
  {
    name: node.name, ver: node.ver, rel: node.rel, artifact_key: node.artifact_key,
    recipe_sha256: node.recipe_sha256, executor_sha256: digest("executor"),
    proof_key: node.proof_key, proof_sha256: node.proof_sha256,
    legacy_payload_sha256: digest("legacy"), tar_sha256: digest("tar"), payload, metadata, proof,
    dependency_keys: store.receipt_dependency_keys(node), runtime_dependency_keys: store.receipt_runtime_dependency_keys(node),
  }
}

test selects_exact_planned_artifacts_and_missing_objects [fs, env, error] { |ctx|
  let plan_value = local_plan(ctx, "select")?
  assert plan_value.nodes.len() == 1
  let node = plan_value.nodes[0]
  let exact = row(node)
  let previous = {...exact, artifact_key: digest("old artifact")}
  let catalog: packages.PackageCatalog = {format: packages.format, target: "aarch64-linux-musl", packages: [previous, exact]}
  let cache = test.temp_dir(ctx, name: "cache")? / "objects"
  let cold = package_plan.package_plan_select(plan_value, catalog, cache)?
  assert cold.matched == [exact] and cold.missing == []
  assert cold.objects == [exact.payload, exact.metadata, exact.proof]
  assert !cache.exists()?
  cache.mkdir()?
  for text in ["payload", "metadata", "proof"] { (cache / digest(text)).write(text)? }
  let warm = package_plan.package_plan_select(plan_value, catalog, cache)?
  assert warm.matched == [exact] and warm.missing == [] and warm.objects == []
  let absent = package_plan.package_plan_select(plan_value, {...catalog, packages: [previous]}, cache)?
  assert absent.matched == [] and absent.missing == [node] and absent.objects == []
}

test rejects_wrong_target_and_refuses_mismatched_identities [fs, env, error] { |ctx|
  let plan_value = local_plan(ctx, "identity")?
  let node = plan_value.nodes[0]
  let good = row(node)
  let catalog: packages.PackageCatalog = {format: packages.format, target: "aarch64-linux-musl", packages: [good]}
  let cache = test.temp_dir(ctx, name: "identity-cache")? / "absent"
  assert package_plan.package_plan_select(plan_value, {...catalog, target: "x86_64-linux-musl"}, cache) is Err(_)
  for changed in [
    {...good, name: "other"}, {...good, ver: "other"}, {...good, rel: "other"},
    {...good, recipe_sha256: digest("other recipe")}, {...good, proof_key: digest("other proof key")},
    {...good, proof_sha256: digest("other proof input")}, {...good, dependency_keys: [digest("other dependency")]},
  ] {
    let selected = package_plan.package_plan_select(plan_value, {...catalog, packages: [changed]}, cache)?
    assert selected.matched == [] and selected.missing == [node]
  }
}

test changed_plan_reuses_identical_payload_object [fs, env, error] { |ctx|
  let old_plan = local_plan(ctx, "old", "1")?
  let next_plan = local_plan(ctx, "next", "2")?
  let old = row(old_plan.nodes[0])
  let next = row(next_plan.nodes[0])
  assert old.artifact_key != next.artifact_key
  let changed = {...next,
    metadata: object("new metadata"),
    proof: object("new proof"),
  }
  let catalog: packages.PackageCatalog = {format: packages.format, target: "aarch64-linux-musl", packages: [old, changed]}
  let cache = test.temp_dir(ctx, name: "changed-cache")?
  let cold = package_plan.package_plan_select(next_plan, catalog, cache)?
  assert cold.matched == [changed] and cold.objects == [changed.payload, changed.metadata, changed.proof]
  (cache / old.payload.sha256).write("payload")?
  let warm = package_plan.package_plan_select(next_plan, catalog, cache)?
  assert warm.matched == [changed] and warm.objects == [changed.metadata, changed.proof]
  (cache / changed.metadata.sha256).write("new metadata")?
  (cache / changed.proof.sha256).write("new proof")?
  assert package_plan.package_plan_select(next_plan, catalog, cache)?.objects == []
  let unlisted = package_plan.package_plan_select(next_plan, {...catalog, packages: [old]}, cache)?
  assert unlisted.matched == [] and unlisted.missing == next_plan.nodes
}

test dependency_identity_and_shared_objects_follow_real_plan [fs, env, error] { |ctx|
  let plan_value = local_plan(ctx, "dependencies", root_name: "app")?
  assert plan_value.nodes.len() == 4
  let rows = [row(node) for node in plan_value.nodes]
  let catalog: packages.PackageCatalog = {format: packages.format, target: "aarch64-linux-musl", packages: rows}
  let cache = test.temp_dir(ctx, name: "dependency-cache")?
  let selected = package_plan.package_plan_select(plan_value, catalog, cache)?
  assert selected.missing == [] and selected.matched == rows
  assert selected.objects == [rows[0].payload, rows[0].metadata, rows[0].proof]
  let app = rows[3]
  assert !app.runtime_dependency_keys.is_empty()
  let first_rows = rows[..3]
  let incorrect = [@first_rows, {...app, runtime_dependency_keys: []}]
  let changed = package_plan.package_plan_select(plan_value, {...catalog, packages: incorrect}, cache)?
  assert changed.matched == rows[..3] and changed.missing == [plan_value.nodes[3]]
}

test rejects_corrupt_and_linked_cache_objects_without_scanning_unrelated_files [fs, env, error] { |ctx|
  let value = local_plan(ctx, "cache-integrity")?
  let item = row(value.nodes[0])
  let catalog: packages.PackageCatalog = {format: packages.format, target: "aarch64-linux-musl", packages: [item]}
  let cache = test.temp_dir(ctx, name: "integrity-cache")?
  let payload = cache / item.payload.sha256
  (cache / digest("unrelated")).write("wrong")?
  assert package_plan.package_plan_select(value, catalog, cache)?.objects.len() == 3
  payload.write("bad")?
  assert package_plan.package_plan_select(value, catalog, cache) is Err(_)
  payload.write("PAYLOAD")?
  assert package_plan.package_plan_select(value, catalog, cache) is Err(_)
  payload.remove()?
  let target = cache / "target"
  target.write("payload")?
  payload.symlink(to: target)?
  assert package_plan.package_plan_select(value, catalog, cache) is Err(_)
  payload.remove()?
  payload.symlink(to: cache / "missing")?
  assert package_plan.package_plan_select(value, catalog, cache) is Err(_)
  let link = test.temp_dir(ctx, name: "linked-cache-parent")? / "cache"
  link.symlink(to: cache)?
  assert package_plan.package_plan_select(value, catalog, link) is Err(_)
}

test binds_exact_keys_and_roundtrips_a_mixed_plan [fs, env, error] { |ctx|
  let value = local_plan(ctx, "bind-mixed", root_name: "app")?
  assert value.nodes.len() == 4
  let first = row(value.nodes[0])
  let third = row(value.nodes[2])
  let older = {...first, artifact_key: digest("old artifact"), metadata: object("old metadata")}
  let remote: packages.PackageCatalog = {format: packages.format, target: "aarch64-linux-musl", packages: [older, first, third]}
  let bound = package_plan.package_plan_bind(value, remote, digest("catalog"))?
  assert bound.remote_index_sha256 == digest("catalog") and bound.plan_sha256 != value.plan_sha256
  let all_local = package_plan.package_plan_bind(value, {...remote, packages: []}, digest("catalog"))?
  assert all_local.nodes == value.nodes and all_local.remote_index_sha256 == digest("catalog")
  assert package_plan.package_plan_bind(all_local, {...remote, packages: []}, digest("catalog"))? == all_local
  for i in range(value.nodes.len()) {
    let original = value.nodes[i]
    let actual = bound.nodes[i]
    assert actual.artifact_key == original.artifact_key and actual.proof_key == original.proof_key
    assert actual.recipe_sha256 == original.recipe_sha256 and actual.proof_sha256 == original.proof_sha256
    assert actual.dependencies == original.dependencies
    if i == 0 or i == 2 {
      let expected = if i == 0 { first } else { third }
      assert actual.action == .ReuseRemote("exact static package")
      assert actual.remote != null
      let retrieval = actual.remote
      assert retrieval.arch == "aarch64"
      assert retrieval.metadata == f"v3/objects/{expected.metadata.sha256}"
      assert retrieval.metadata_sha256 == expected.metadata.sha256
      assert types.remote_payload_tarball(retrieval.payload) == f"v3/objects/{expected.payload.sha256}"
      assert types.remote_payload_sha256(retrieval.payload) == expected.payload.sha256
    } else {
      assert actual == original
    }
  }
  assert package_plan.package_plan_bind(bound, remote, digest("catalog"))? == bound
  let file = test.temp_dir(ctx, name: "bound-plan")? / "plan.json"
  plan_json.write_plan(file, bound)?
  assert plan_json.read(file)? == bound
}

test binding_rejects_mismatches_and_unmatched_or_legacy_remote_nodes [fs, env, error] { |ctx|
  let value = local_plan(ctx, "bind-invalid")?
  let node = value.nodes[0]
  let good = row(node)
  let remote: packages.PackageCatalog = {format: packages.format, target: "aarch64-linux-musl", packages: [good]}
  assert package_plan.package_plan_bind(value, remote, "not-a-sha256") is Err(_)
  assert package_plan.package_plan_bind(value, {...remote, target: "x86_64-linux-musl"}, digest("catalog")) is Err(_)
  for changed in [
    {...good, name: "other"}, {...good, ver: "other"}, {...good, rel: "other"},
    {...good, recipe_sha256: digest("other recipe")}, {...good, proof_key: digest("other proof key")},
    {...good, proof_sha256: digest("other proof input")}, {...good, dependency_keys: [digest("other dependency")]},
  ] {
    assert package_plan.package_plan_bind(value, {...remote, packages: [changed]}, digest("catalog")) is Err(_)
  }
  let bound = package_plan.package_plan_bind(value, remote, digest("catalog"))?
  assert package_plan.package_plan_bind(bound, {...remote, packages: []}, digest("catalog")) is Err(_)
  let retrieval: types.RemoteRetrieval = {arch: "aarch64", payload: .RemoteArchive({tarball: "legacy/file", sha256: digest("payload")}), metadata: "legacy/meta", metadata_sha256: digest("metadata")}
  let legacy_node: types.PlanNode = {...node, action: .ReuseRemote("legacy"), remote: retrieval}
  let legacy: types.BuildPlan = {...value, nodes: [legacy_node], remote_index_sha256: digest("legacy"), plan_sha256: ""}
  let valid_legacy = {...legacy, plan_sha256: plan.fingerprint(legacy)?}
  plan.validate(valid_legacy)?
  assert package_plan.package_plan_bind(valid_legacy, remote, digest("catalog")) is Err(_)
  let disguised_node: types.PlanNode = {...legacy_node, action: .ReuseRemote("exact static package")}
  let disguised: types.BuildPlan = {...legacy, nodes: [disguised_node]}
  let valid_disguised = {...disguised, plan_sha256: plan.fingerprint(disguised)?}
  assert package_plan.package_plan_bind(valid_disguised, remote, digest("catalog")) is Err(_)
  let changed_row = {...good, metadata: object("new metadata")}
  let rebound = package_plan.package_plan_bind(bound, {...remote, packages: [changed_row]}, digest("new catalog"))?
  assert rebound != bound and rebound.nodes[0].remote != bound.nodes[0].remote
}

test binds_x86_catalog_with_x86_retrieval [fs, env, error] { |ctx|
  let value = local_plan(ctx, "bind-x86", target: .X86_64LinuxMusl)?
  let item = row(value.nodes[0])
  let remote: packages.PackageCatalog = {format: packages.format, target: "x86_64-linux-musl", packages: [item]}
  let bound = package_plan.package_plan_bind(value, remote, digest("catalog"))?
  let retrieval = bound.nodes[0].remote
  assert retrieval != null and retrieval.arch == "x86_64"
  assert types.remote_payload_sha256(retrieval.payload) == item.payload.sha256
}

test changed_dependencies_never_reuse_a_prior_key [fs, env, error] { |ctx|
  let before = local_plan(ctx, "bind-old", "1", "app")?
  let after = local_plan(ctx, "bind-new", "2", "app")?
  let rows = [row(node) for node in before.nodes]
  let remote: packages.PackageCatalog = {format: packages.format, target: "aarch64-linux-musl", packages: rows}
  let bound = package_plan.package_plan_bind(after, remote, digest("catalog"))?
  assert bound.nodes.len() == after.nodes.len()
  var rebuilt = 0
  for i in range(after.nodes.len()) {
    let node = bound.nodes[i]
    if node.artifact_key in [item.artifact_key for item in rows] {
      assert node.action == .ReuseRemote("exact static package")
    } else {
      assert node == after.nodes[i]
      rebuilt += 1
    }
  }
  assert rebuilt > 0
  let app = rows[3]
  assert ! app.runtime_dependency_keys.is_empty()
  let wrong_runtime = [@rows[..3], {...app, runtime_dependency_keys: []}]
  assert package_plan.package_plan_bind(before, {...remote, packages: wrong_runtime}, digest("catalog")) is Err(_)
}
