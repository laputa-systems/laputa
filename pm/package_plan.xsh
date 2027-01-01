##! Select package catalog objects for an existing PM build plan.
use pm.digest as pm_digest
use pm.package_catalog as catalog
use pm.plan
use pm.store
use pm.types
use system.release_head

## Matched rows, unmatched plan nodes, and uncached immutable objects.
export type PackagePlanSelection = {
  matched: List[catalog.PackageRow],
  missing: List[types.PlanNode],
  objects: List[release_head.StoredObject],
}

pure matches(node: types.PlanNode, row: catalog.PackageRow) -> Bool {
  row.artifact_key == node.artifact_key and row.name == node.name and row.ver == node.ver and row.rel == node.rel
    and row.recipe_sha256 == node.recipe_sha256 and row.proof_key == node.proof_key and row.proof_sha256 == node.proof_sha256
    and row.dependency_keys == store.receipt_dependency_keys(node)
    and row.runtime_dependency_keys == store.receipt_runtime_dependency_keys(node)
}

## Select from an authenticated catalog; PRESENT names objects already verified in the local cache.
export proc package_plan_select(value: types.BuildPlan, remote: catalog.PackageCatalog, present: List[Str]) [error] -> Result[PackagePlanSelection, Error] {
  plan.validate(value)
  catalog.validate(remote)
  guard remote.target == types.target_text(value.target) else {
    return Err(types.PmError.PackageContract("package catalog target differs from build plan"))
  }
  for digest in present {
    guard pm_digest.digest_is_sha256(digest) else { return Err(types.PmError.PackageContract("invalid cached object digest")) }
  }
  var by_key: Map[catalog.PackageRow] = {}
  for row in remote.packages { by_key[row.artifact_key] = row }
  var matched: List[catalog.PackageRow] = []
  var missing: List[types.PlanNode] = []
  for node in value.nodes {
    let candidate = by_key.get(node.artifact_key)
    if let Ok(row) = candidate {
      if matches(node, row) { matched += [row]; continue }
    }
    missing += [node]
  }
  let objects = catalog.acquisition(remote, [row.artifact_key for row in matched], present)?
  PackagePlanSelection(matched:, missing:, objects:)
}
