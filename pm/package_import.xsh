##! Import planned static package objects into the artifact store.
use pm.package_catalog as catalog
use pm.package_download
use pm.package_fetch
use pm.package_plan
use pm.store
use pm.types
use system.updater

proc verify_existing(target: types.Target, node: types.PlanNode, row: catalog.PackageRow, destination: Path) {
  let receipt = store.verify_artifact(destination, node.artifact_key)?
  guard receipt.target == target and receipt.key == node.artifact_key
    and receipt.package_name == node.name and receipt.package_id == node.package_id
    and receipt.recipe_sha256 == node.recipe_sha256 and receipt.proof_key == node.proof_key
    and receipt.dependency_keys == store.receipt_dependency_keys(node)
    and receipt.runtime_dependency_keys == store.receipt_runtime_dependency_keys(node)
    and receipt.executor_sha256 == row.executor_sha256 and receipt.payload_sha256 == row.legacy_payload_sha256
    and receipt.metadata_sha256 == row.metadata.sha256 and receipt.proof_sha256 == row.proof.sha256 else {
    return Err(types.PmError.PackageContract("artifact receipt differs from verified package catalog"))
  }
}

## Import exact remote nodes from an authenticated catalog; local build nodes remain untouched.
export proc package_import_cached(
  value: types.BuildPlan, remote: catalog.PackageCatalog, origins: List[updater.Origin], cache: Path, destination: Path,
) [fs, net, time, error] -> Result[Unit, Error] {
  catalog.validate(remote)?
  let nodes = [node for node in value.nodes if !types.plan_action_is_build(node.action)]
  let keys = [node.artifact_key for node in nodes]
  let selected_catalog = {...remote, packages: [row for row in remote.packages if row.artifact_key in keys]}
  let selection = package_plan.package_plan_select(value, selected_catalog, cache)?
  var rows: Map[catalog.PackageRow] = {}
  for row in selection.matched { rows[row.artifact_key] = row }
  var needed: List[types.PlanNode] = []
  for node in nodes {
    guard node.artifact_key in rows else {
      return Err(types.PmError.PackageContract("remote plan node differs from package catalog"))
    }
    let row = rows.get(node.artifact_key)?
    if store.artifact_available(destination, node.artifact_key)? {
      verify_existing(value.target, node, row, destination)?
    } else {
      needed += [node]
    }
  }
  return Ok() if needed.is_empty()
  let _ = package_download.package_download_acquire(remote, [node.artifact_key for node in needed], origins, cache)?
  destination.mkdir(parents: true)?
  let temporary = fs.open_root(destination)?.tempdir(prefix: ".package-import-")?
  let directory = temporary.host_path()?
  defer directory.remove()
  for node in needed {
    let staging = directory / node.artifact_key
    let stage = package_fetch.package_fetch_cached(remote, value.target, node, cache, staging)?
    let _ = store.commit_remote_staged(value.target, destination, node, stage)?
    verify_existing(value.target, node, rows.get(node.artifact_key)?, destination)?
  }
}
