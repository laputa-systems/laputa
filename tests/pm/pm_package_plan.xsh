use pm.catalog as recipes
use pm.package_catalog as packages
use pm.package_plan
use pm.plan
use pm.policy
use pm.store
use pm.types
use system.release_head

pure digest(value: Str) -> Str { bytes.from_text(value).sha256().hex() }

proc local_plan(ctx: TestContext, label: Str, version: Str = "1", root_name: Str = "runtime-lib") [fs, env, error] -> Result[types.BuildPlan, Error] {
  let root = test.temp_dir(ctx, name: label)?
  let _ = fs.copy_tree(p"tests/pm/fixtures/graph-catalog/packages", root / "packages", parents: true, overwrite: true)?
  if version != "1" {
    let recipe = root / "packages/runtime-lib/PKGBUILD.xsh"
    recipe.write(recipe.read_text()?.replace("ver = \"1\"", with: f"ver = \"{version}\""))
  }
  (root / "pm").mkdir()
  p"tests/pm/fixtures/fingerprint-executor/pm/proof.xsh".copy(to: root / "pm/proof.xsh")
  let catalog = recipes.load(root)?
  let snapshot: types.RemoteSnapshot = {target: .Aarch64LinuxMusl, index_sha256: "empty", packages: []}
  plan.resolve(catalog, snapshot, policy.aarch64_docker(), [root_name], false)?
}

pure row(node: types.PlanNode) -> packages.PackageRow {
  let payload = release_head.StoredObject(size: 1, sha256: digest("payload"))
  let metadata = release_head.StoredObject(size: 2, sha256: digest("metadata"))
  let proof = release_head.StoredObject(size: 3, sha256: digest("proof"))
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
  let cold = package_plan.package_plan_select(plan_value, catalog, [])?
  assert cold.matched == [exact] and cold.missing == []
  assert cold.objects == [exact.payload, exact.metadata, exact.proof]
  let warm = package_plan.package_plan_select(plan_value, catalog, [exact.payload.sha256, exact.metadata.sha256, exact.proof.sha256])?
  assert warm.matched == [exact] and warm.missing == [] and warm.objects == []
  let absent = package_plan.package_plan_select(plan_value, {...catalog, packages: [previous]}, [])?
  assert absent.matched == [] and absent.missing == [node] and absent.objects == []
}

test rejects_wrong_target_and_refuses_mismatched_identities [fs, env, error] { |ctx|
  let plan_value = local_plan(ctx, "identity")?
  let node = plan_value.nodes[0]
  let good = row(node)
  let catalog: packages.PackageCatalog = {format: packages.format, target: "aarch64-linux-musl", packages: [good]}
  assert package_plan.package_plan_select(plan_value, {...catalog, target: "x86_64-linux-musl"}, []) is Err(_)
  for changed in [
    {...good, name: "other"}, {...good, ver: "other"}, {...good, rel: "other"},
    {...good, recipe_sha256: digest("other recipe")}, {...good, proof_key: digest("other proof key")},
    {...good, proof_sha256: digest("other proof input")}, {...good, dependency_keys: [digest("other dependency")]},
  ] {
    let selected = package_plan.package_plan_select(plan_value, {...catalog, packages: [changed]}, [])?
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
    metadata: release_head.StoredObject(size: 4, sha256: digest("new metadata")),
    proof: release_head.StoredObject(size: 5, sha256: digest("new proof")),
  }
  let catalog: packages.PackageCatalog = {format: packages.format, target: "aarch64-linux-musl", packages: [old, changed]}
  let cold = package_plan.package_plan_select(next_plan, catalog, [])?
  assert cold.matched == [changed] and cold.objects == [changed.payload, changed.metadata, changed.proof]
  let warm = package_plan.package_plan_select(next_plan, catalog, [old.payload.sha256])?
  assert warm.matched == [changed] and warm.objects == [changed.metadata, changed.proof]
  let unlisted = package_plan.package_plan_select(next_plan, {...catalog, packages: [old]}, [])?
  assert unlisted.matched == [] and unlisted.missing == next_plan.nodes
  assert package_plan.package_plan_select(next_plan, catalog, ["invalid"]) is Err(_)
}

test dependency_identity_and_shared_objects_follow_real_plan [fs, env, error] { |ctx|
  let plan_value = local_plan(ctx, "dependencies", root_name: "app")?
  assert plan_value.nodes.len() == 4
  let rows = [row(node) for node in plan_value.nodes]
  let catalog: packages.PackageCatalog = {format: packages.format, target: "aarch64-linux-musl", packages: rows}
  let selected = package_plan.package_plan_select(plan_value, catalog, [])?
  assert selected.missing == [] and selected.matched == rows
  assert selected.objects == [rows[0].payload, rows[0].metadata, rows[0].proof]
  let app = rows[3]
  assert !app.runtime_dependency_keys.is_empty()
  let first_rows = rows[..3]
  let incorrect = [@first_rows, {...app, runtime_dependency_keys: []}]
  let changed = package_plan.package_plan_select(plan_value, {...catalog, packages: incorrect}, [])?
  assert changed.matched == rows[..3] and changed.missing == [plan_value.nodes[3]]
}
