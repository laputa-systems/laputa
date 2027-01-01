##! Implementation of the package manager's repo build command.
use execute as pm_execute
use package_import
use package_plan
use package_source
use plan
use plan_json as pm_plan_json
use remote
use repo_root
use types
use util

## Typed arguments for the repo build command.
export type PmRepoBuildCommandArgs = {input: Path, store: Path, jobs: Int, logs: Path}

## Execute the typed repo build command.
export proc pm_repo_build_command(args: PmRepoBuildCommandArgs) [fs, net, process, env, time, error] -> Result[Unit, Error] {
  let value = pm_plan_json.read(args.input)?
  if value.target == .X86_64LinuxMusl and (system.uname()?.sysname != "Linux" or util.host_arch()? != "x86_64") {
    return Err(types.PmError.PackageContract("repo build requires a native Linux x86_64 runner for x86_64-linux-musl"))
  }

  plan.require_current_build_epoch(value)
  if args.jobs < 1 { return Err(types.PmError.Usage("build jobs must be at least one")) }
  if let source = package_source.load(value.target)? {
    let bound = package_plan.package_plan_bind(value, source.catalog, source.sha256)?
    guard bound == value else {
      return Err(types.PmError.PackageContract("package catalog or plan binding changed, run repo plan again"))
    }
    package_import.package_import_cached(value, source.catalog, source.origins, source.cache, args.store)
  } else {
    for node in value.nodes {
      if package_plan.static_retrieval(node) {
        return Err(types.PmError.Auth("a static package plan requires XSH_PM_PACKAGE_CONFIG"))
      }
    }
  }
  let result = pm_execute.build_plan(value, repo_root.pm_build_repo_root()?, args.store, remote.repo_url(), args.jobs, args.logs)?
  print "repo" "build" $result.plan_sha256 result.artifacts.len() "artifacts"
}
