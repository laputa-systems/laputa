##! Resolve authenticated static package sources for PM commands.
use pm.distribution
use pm.package_catalog
use pm.package_head
use pm.package_plan
use pm.package_remote
use pm.types
use pm.util
use pm.signed_head

type Config = {origins: List[distribution.Origin], roots: List[signed_head.PublicKey]}

## Selected catalog, its signed compressed object identity and the builder cache.
export type Source = {origins: List[distribution.Origin], catalog: package_catalog.PackageCatalog, sha256: Str, cache: Path}

## Read an optional configured path. Only an unset variable disables this mode.
export proc configured_path(name: Str) [env, error] -> Result[Path?, Error] {
  let value = env.get_or(name)?
  if value == "" and env.get(name) is Err(_) { return Ok(null) }
  guard value.trim() != "" else { return Err(types.PmError.Usage(f"{name} must name a path")) }
  Ok(fp"{value}")
}

## Refuse to mix the static protocol with legacy publication or acquisition.
export proc require_static_settings() [env, error] {
  if env.get_or("XSH_PM_REPO")?.trim() != "" or env.get_or("XSH_PM_REPO_KEY_FILE")?.trim() != "" {
    return Err(types.PmError.Usage("static XSH_PM_PACKAGE_CONFIG or XSH_PM_PACKAGE_OUTPUT cannot be combined with legacy repository settings"))
  }
}

## Check saved package identities and the signed catalog digest before use.
export proc verify_plan(value: types.BuildPlan, source: Source) [error] {
  let bound = package_plan.package_plan_bind(value, source.catalog, source.sha256)?
  guard bound == value else {
    return Err(types.PmError.PackageContract("package catalog or plan binding changed, run repo plan again"))
  }
}

## Refuse to consume a static plan without its source.
export proc require_no_bindings(value: types.BuildPlan) [error] {
  for node in value.nodes {
    if node.action == .ReusePackage {
      return Err(types.PmError.Auth("a static package plan requires XSH_PM_PACKAGE_CONFIG"))
    }
  }
}

## Read the current packages head and catalog only when explicitly configured.
export proc load(target: types.Target) [fs, env, net, time, error] -> Result[Source?, Error] {
  guard let file = configured_path("XSH_PM_PACKAGE_CONFIG")? else { return Ok(null) }
  require_static_settings()
  let state = (e"XSH_PM_REPO_STATE_DIR" ?? "").trim()
  guard state.starts_with("/") else {
    return Err(types.PmError.Usage("static packages require a config file and an absolute XSH_PM_REPO_STATE_DIR"))
  }
  let config = json.read(file)?.require_exact(Config)?
  if config.roots.is_empty() or config.origins.is_empty() {
    return Err(types.PmError.Auth("a package source requires trusted roots and at least one origin"))
  }
  for origin in config.origins {
    for url in [origin.heads, origin.objects] {
      guard url.starts_with("https://") or (url.starts_with("http://") and util.is_local_repo_url(url)) else {
        return Err(types.PmError.Auth("package origins require HTTPS or loopback HTTP"))
      }
    }
  }

  let scratch = fs.tempdir()?
  let selected = package_remote.package_remote_read(config.origins, target, config.roots, fp"{state}", time.now() / 1000, scratch)?
  let object = package_head.package_head_object(selected.head, target)?
  Ok(Source(origins: selected.object_origins, catalog: selected.catalog, sha256: object.sha256, cache: fp"{state}/package-objects"))
}
