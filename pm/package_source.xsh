##! Resolve authenticated static package sources for PM commands.
use pm.distribution
use pm.package_catalog
use pm.package_head
use pm.package_remote
use pm.remote
use pm.types
use pm.util
use pm.signed_head

type Config = {origins: List[distribution.Origin], roots: List[signed_head.PublicKey]}

## Selected catalog, its signed compressed object identity and the builder cache.
export type Source = {origins: List[distribution.Origin], catalog: package_catalog.PackageCatalog, sha256: Str, cache: Path}

## Read the current packages head and catalog only when explicitly configured.
export proc load(target: types.Target) [fs, env, net, time, error] -> Result[Source?, Error] {
  guard let file = e"XSH_PM_PACKAGE_CONFIG" else { return Ok(null) }
  if remote.repo_url() != "" or (e"XSH_PM_REPO_KEY_FILE" ?? "").trim() != "" {
    return Err(types.PmError.Usage("XSH_PM_PACKAGE_CONFIG cannot be combined with legacy repository settings"))
  }
  let state = (e"XSH_PM_REPO_STATE_DIR" ?? "").trim()
  guard state.starts_with("/") and file.trim() != "" else {
    return Err(types.PmError.Usage("static packages require a config file and an absolute XSH_PM_REPO_STATE_DIR"))
  }
  let config = json.read(fp"{file}")?.require_exact(Config)?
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
  Ok(Source(origins: config.origins, catalog: selected.catalog, sha256: object.sha256, cache: fp"{state}/package-objects"))
}
