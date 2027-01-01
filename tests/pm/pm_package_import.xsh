use pm.catalog as recipes
use pm.execute
use pm.package_catalog as catalog
use pm.package_import
use pm.package_publish
use pm.plan
use pm.policy
use pm.repo
use pm.store
use pm.types
use system.updater

proc remote_plan(build: types.BuildPlan, remote: catalog.PackageCatalog) -> Result[types.BuildPlan, Error] {
  let nodes = collect {
    for index in range(build.nodes.len()) {
      let node = build.nodes[index]
      if index < 2 {
        let row = [row for row in remote.packages if row.artifact_key == node.artifact_key][0]
        let retrieval: types.RemoteRetrieval = {arch: "x86_64", payload: .MetadataOnly, metadata: "metadata.json", metadata_sha256: row.metadata.sha256}
        yield {...node, action: types.plan_action_reuse_remote("catalog"), remote: retrieval}
      } else {
        yield node
      }
    }
  }
  let result = {...build, nodes}
  {...result, plan_sha256: plan.fingerprint(result)?}
}

test imports_only_remote_nodes_and_reuses_verified_receipts [fs, net, process, env, time, error] { |ctx|
  test.timeout(ctx, 60s)
  let scratch = test.temp_dir(ctx, name: "package-import")?
  let source = scratch / "source"
  let _ = fs.copy_tree(p"tests/pm/fixtures/execute/packages", source / "packages")?
  (source / "pm").mkdir()
  p"pm/proof.xsh".copy(to: source / "pm/proof.xsh")
  let target = types.X86_64LinuxMusl
  let snapshot: types.RemoteSnapshot = {target, index_sha256: "empty", packages: []}
  let build = plan.resolve(recipes.load_for_target(source, target)?, snapshot, policy.x86_64_docker(), ["execute-app"], false)?
  assert build.nodes.len() == 3
  let producer = scratch / "producer"
  let _ = execute.build_plan(build, source, producer, "", 1)?
  let repository = scratch / "repository"
  let published = package_publish.publish(repository, target, repo.snapshot(build, producer)?.packages, null)?
  let remote_build = remote_plan(build, published)?
  let local_only_cache = scratch / "local-only-cache"
  package_import.package_import_cached(build, published, [], local_only_cache, scratch / "local-only-store")?
  assert !local_only_cache.exists()?
  assert !(scratch / "local-only-store").exists()?
  let script = path.absolute(p"tests/system/fixtures/static_store.xsh")?
  let xsh = ctx.xsh_bin
  let server = spawn run $xsh $script -- $repository ?
  defer { let _ = process.kill(server.pid, signal: "KILL"); let _ = process.wait_any([server]) }
  let url_file = fp"{repository}.url"
  wait until url_file.exists() within 10s every 20ms
  let url = url_file.read_text()?
  let origins: List[updater.Origin] = [{heads: f"{url}/v3/heads/", objects: f"{url}/v3/objects/"}]
  let cache = scratch / "cache"
  let destination = scratch / "destination"
  let nodes = remote_build.nodes[..2]
  let rows = [row for row in published.packages if row.artifact_key in [node.artifact_key for node in nodes]]
  let expected = set.from([object.sha256 for row in rows for object in [row.payload, row.metadata, row.proof]])
  package_import.package_import_cached(remote_build, published, origins, cache, destination)?
  let log = fp"{repository}.log"
  let requests = log.read_lines()?
  assert requests.len() == expected.len()
  assert set.from(requests) == set.from([f"200 /v3/objects/{digest} " for digest in expected])
  for node in nodes { assert store.verify_artifact(destination, node.artifact_key)?.origin == .Remote }
  assert !store.artifact_available(destination, build.nodes[2].artifact_key)?
  package_import.package_import_cached(remote_build, published, [], scratch / "empty-cache", destination)?
  assert log.read_lines()? == requests
  let wrong = {...rows[1], recipe_sha256: bytes.from_text("wrong").sha256().hex()}
  let bad_catalog = {...published, packages: [row for row in published.packages if row.artifact_key != wrong.artifact_key] + [wrong]}
  assert package_import.package_import_cached(remote_build, bad_catalog, origins, scratch / "bad-cache", scratch / "bad-store") is Err(_)
  assert package_import.package_import_cached(remote_build, {...published, target: "aarch64-linux-musl"}, origins, scratch / "wrong-target-cache", scratch / "wrong-target-store") is Err(_)
  assert log.read_lines()? == requests
  let conflict = {...rows[0], executor_sha256: bytes.from_text("wrong executor").sha256().hex()}
  let conflicting_catalog = {...published, packages: [row for row in published.packages if row.artifact_key != conflict.artifact_key] + [conflict]}
  assert package_import.package_import_cached(remote_build, conflicting_catalog, [], scratch / "empty-cache", destination) is Err(_)
  let bad_plan = {...remote_build, plan_sha256: "wrong"}
  assert package_import.package_import_cached(bad_plan, published, origins, cache, destination) is Err(_)
  let first = nodes[0]
  (store.artifact_path(destination, first.artifact_key) / "payload.tar.gz").write("corrupt")?
  assert package_import.package_import_cached(remote_build, published, [], scratch / "empty-cache", destination) is Err(_)
  assert log.read_lines()? == requests
  let missing = rows[1].proof
  (repository / "v3/objects" / missing.sha256).remove()?
  let partial_store = scratch / "partial-store"
  assert package_import.package_import_cached(remote_build, published, origins, scratch / "partial-cache", partial_store) is Err(_)
  for node in nodes { assert !store.artifact_available(partial_store, node.artifact_key)? }
}
