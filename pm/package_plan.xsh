##! Select package catalog objects for an existing PM build plan.
use pm.digest as pm_digest
use pm.package_catalog as catalog
use pm.package_download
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

proc index(value: types.BuildPlan, remote: catalog.PackageCatalog) [error] -> Result[Map[catalog.PackageRow], Error] {
  plan.validate(value)
  catalog.validate(remote)
  guard remote.target == types.target_text(value.target) else {
    return Err(types.PmError.PackageContract("package catalog target differs from build plan"))
  }
  var by_key: Map[catalog.PackageRow] = {}
  for row in remote.packages { by_key[row.artifact_key] = row }
  by_key
}

## Check remote identities without opening payloads or touching the builder cache.
export proc remote_rows(value: types.BuildPlan, remote: catalog.PackageCatalog) [error] -> Result[Map[catalog.PackageRow], Error] {
  let by_key = index(value, remote)?
  for node in value.nodes {
    continue when types.plan_action_is_build(node.action)
    if let Ok(row) = by_key.get(node.artifact_key) {
      continue when matches(node, row)
    }
    return Err(types.PmError.PackageContract("remote plan node differs from package catalog"))
  }
  by_key
}

## Select from an authenticated catalog and verify present objects in CACHE.
export proc package_plan_select(value: types.BuildPlan, remote: catalog.PackageCatalog, cache: Path) [fs, error] -> Result[PackagePlanSelection, Error] {
  let by_key = index(value, remote)?
  var matched: List[catalog.PackageRow] = []
  var missing: List[types.PlanNode] = []
  for node in value.nodes {
    let candidate = by_key.get(node.artifact_key)
    if let Ok(row) = candidate {
      if matches(node, row) { matched += [row]; continue }
    }
    missing += [node]
  }
  let objects = package_download.package_download_missing(remote, [row.artifact_key for row in matched], cache)?
  PackagePlanSelection(matched:, missing:, objects:)
}

## Whether a node was selected for object storage instead of the legacy repository.
export pure static_retrieval(node: types.PlanNode) -> Bool {
  if node.action != .ReuseRemote("exact static package") or node.remote == null { return false }
  let remote = node.remote
  let payload = types.remote_payload_sha256(remote.payload)
  ! types.remote_payload_is_metadata_only(remote.payload)
    and remote.metadata == f"v3/objects/{remote.metadata_sha256}"
    and types.remote_payload_tarball(remote.payload) == f"v3/objects/{payload}"
    and pm_digest.digest_is_sha256(remote.metadata_sha256) and pm_digest.digest_is_sha256(payload)
}

## Bind exact catalog rows to a validated plan without changing package identities.
## Existing static bindings may be rebound; legacy or unmatched remote nodes are refused.
export proc package_plan_bind(value: types.BuildPlan, remote: catalog.PackageCatalog, index_sha256: Str) [error] -> Result[types.BuildPlan, Error] {
  let by_key = index(value, remote)?
  guard pm_digest.digest_is_sha256(index_sha256) else {
    return Err(types.PmError.PackageContract("invalid package catalog object digest"))
  }
  var nodes: List[types.PlanNode] = []
  for node in value.nodes {
    let was_remote = ! types.plan_action_is_build(node.action)
    if was_remote and (! static_retrieval(node) or ! pm_digest.digest_is_sha256(value.remote_index_sha256)) {
      return Err(types.PmError.PackageContract(f"plan node {node.name} is not a static catalog binding"))
    }
    let candidate = by_key.get(node.artifact_key)
    if let Ok(row) = candidate {
      guard matches(node, row) else {
        return Err(types.PmError.PackageContract(f"catalog identity differs from plan node {node.name}"))
      }
      let retrieval: types.RemoteRetrieval = {
        arch: types.pm_target_arch(value.target),
        payload: .RemoteArchive({tarball: f"v3/objects/{row.payload.sha256}", sha256: row.payload.sha256}),
        metadata: f"v3/objects/{row.metadata.sha256}", metadata_sha256: row.metadata.sha256,
      }
      nodes += [{...node, action: .ReuseRemote("exact static package"), remote: retrieval}]
    } else {
      guard ! was_remote else { return Err(types.PmError.PackageContract(f"remote plan node {node.name} is absent from catalog")) }
      nodes += [node]
    }
  }
  let unsealed = {...value, nodes, remote_index_sha256: index_sha256, plan_sha256: ""}
  let bound = {...unsealed, plan_sha256: plan.fingerprint(unsealed)?}
  plan.validate(bound)?
  bound
}
