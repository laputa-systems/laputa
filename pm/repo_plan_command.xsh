##! Implementation of the package manager's repo plan command.
use catalog
use graph
use package_plan
use package_source
use plan as build_plan
use plan_json as pm_plan_json
use policy
use remote
use repo_root
use repo_snapshot
use types
use util

## Typed arguments for the repo plan command.
export type PmRepoPlanCommandArgs = {repo: Str, all: Bool, roots: List[Str], without: List[Str], target: Str, output: Path}

proc remote_snapshot_for_plan(cache_root: Path, target: types.Target) -> Result[types.RemoteSnapshot] {
  cache_root.mkdir()
  let held = fs.lock(fp"{cache_root}/index.lock", shared: false, nonblocking: true)?
  defer fs.unlock(held)
  var index: List[types.RemotePackage] = []
  let cache = util.remote_index_cache_path(cache_root)
  let repo_url = remote.repo_url()
  let key_file = (e"XSH_PM_REPO_KEY_FILE" ?? "").trim()

  if repo_url != "" and (key_file != "" or ! util.is_local_repo_url(repo_url)) {
    guard key_file != "" else {
      return Err(
        types.PmError.Auth("planning from a production repository needs XSH_PM_REPO_KEY_FILE naming the provisioned snapshot keys; refusing to use the unsigned index"),
      )
    }

    let keys = repo_snapshot.snapshot_load_keys(fp"{key_file}")?
    let now = time.now() / 1000
    let state_dir = (e"XSH_PM_REPO_STATE_DIR" ?? "").trim()
    index = remote.load_verified_remote_index(repo_url, cache_root, keys, now, state_dir)?
  } else if repo_url != "" {
    for entry in remote.load_remote_index_from_repo(repo_url, cache_root)? {
      index = remote.upsert_remote_package(index, entry)?
    }

    remote.write_remote_index_cache(cache_root, index)
  }

  let index_sha256 = if cache.exists() { hash.sha256(cache)?.hex() } else { bytes.from_text("[]\n").sha256().hex() }
  var packages: List[types.RemotePlanArtifact] = [
    remote.plan_artifact_from_package_at_repo(entry, repo_url, cache_root)?
    for entry in index
    if entry.arch == types.pm_target_arch(target)
  ]
  {target, index_sha256, packages}
}

## Execute the typed repo plan command.
export proc pm_repo_plan_command(args: PmRepoPlanCommandArgs) [fs, net, process, env, time, error] -> Result[Unit, Error] {
  if args.all == ! args.roots.is_empty() {
    return Err(types.PmError.Usage("pm repo plan requires exactly one of --all or one-or-more --root"))
  }

  if ! args.without.is_empty() and ! args.all {
    return Err(types.PmError.Usage("pm repo plan --without requires --all"))
  }

  let target_name = if args.target == "" { f"{util.host_arch()?}-linux-musl" } else { args.target }
  let target = types.parse_target(target_name)?
  let repo_root = repo_root.pm_resolve_repo_root(args.repo)?
  let policy_value = if target == .Aarch64LinuxMusl { policy.aarch64_docker() } else { policy.x86_64_docker() }

  let cache_handle = fs.tempdir()?
  let cache_root = cache_handle.host_path()?
  let catalog_value = catalog.load_for_target(repo_root, target)?
  var roots = args.roots
  var all = args.all

  if ! args.without.is_empty() {
    roots = graph.packages_buildable_without(catalog_value, args.without, policy_value)?
    all = false

    if roots.is_empty() {
      return Err(types.PmError.Usage(f"no package builds without {args.without.join(", ")}"))
    }
  }

  if let source = package_source.load(target)? {
    let empty: types.RemoteSnapshot = {target, index_sha256: source.sha256, packages: []}
    let local_plan = build_plan.resolve(catalog_value, empty, policy_value, roots, all)?
    let bound = package_plan.package_plan_bind(local_plan, source.catalog, source.sha256)?
    print (pm_plan_json.write_plan_and_render(args.output, bound, colors: false)?)
    return Ok(())
  }

  print (pm_plan_json.resolve_write_and_render_plan(
    args.output,
    catalog_value,
    remote_snapshot_for_plan(cache_root, target)?,
    policy_value,
    roots,
    all,
    colors: false,
  )?)
}
