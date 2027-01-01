##! Retrieve an authenticated package catalog from static origins.
use pm.distribution
use pm.package_catalog
use pm.package_head
use pm.package_state
use pm.types
use pm.signed_head

## A verified head, its catalog and the order for fetching the objects it names.
export type PackageRemote = {head: signed_head.VerifiedHead, catalog: package_catalog.PackageCatalog, object_origins: List[distribution.Origin]}

## A package catalog that no origin could supply or that could not be verified.
export error PackageRemoteError = Unreachable(message: Str) | Refused(message: Str)

proc catalog_from_head(head: signed_head.VerifiedHead, target: types.Target, origins: List[distribution.Origin], destination: FsRoot) -> Result[Result[package_catalog.PackageCatalog, Error], Error] {
  let descriptor = package_head.package_head_object(head, target)
  if let Err(problem) = descriptor { return Ok(Err(problem)) }
  let object = descriptor?
  let scratch = destination.tempdir(prefix: ".package-catalog-")?
  let directory = scratch.host_path()?
  defer directory.remove()
  let downloaded = distribution.fetch_object(origins, object, directory)
  if let Err(problem) = downloaded {
    return Ok(Err(problem)) when problem is distribution.UpdateError.Refused
    return Err(problem)
  }
  let name: RelPath = fp"{object.sha256}".require()?
  var chunks: List[Bytes] = []
  var size = 0
  for chunk in scratch.read_chunks(name)? {
    guard chunk.len() <= object.size - size else {
      return Ok(Err(types.PmError.PackageContract("package catalog exceeds its signed size")))
    }
    size += chunk.len()
    chunks += [chunk]
  }
  guard size == object.size else { return Ok(Err(types.PmError.PackageContract("package catalog is shorter than its signed size"))) }
  Ok(package_head.package_head_catalog(head, target, bytes.concat(chunks)))
}

## Persist the verified package head in STATE_DIR before fetching its catalog.
## DESTINATION is a caller-owned root for temporary downloads.
export proc package_remote_read(
  origins: List[distribution.Origin], target: types.Target, roots: List[signed_head.PublicKey],
  state_dir: Path, now: Int, destination: FsRoot,
) [fs, net, time, error] -> Result[PackageRemote, Error] {
  let arch = types.pm_target_arch(target)
  guard arch != "" else { return Err(types.PmError.PackageContract("unsupported package head target")) }
  var waiting = origins
  var problems: List[Str] = []
  var refused = false
  var older = false
  for attempt in range(distribution.most_tries) {
    var again: List[distribution.Origin] = []
    var longest = 0
    for origin in waiting {
      let url = f"{origin.heads}packages-{arch}"
      let data = match distribution.request_head(url, attempt)? {
        distribution.Head(body) => body,
        distribution.Failed(answer) => {
          problems += [answer.problem]
          if answer.retryable {
            again += [origin]
            if answer.wait > longest { longest = answer.wait }
          }
          continue
        }
      }
      let opened = package_state.package_state_accept(state_dir, data, target, roots, now)?
      if let Err(problem) = opened {
        return Err(problem) when problem is Canceled
        refused = true
        older = true when problem is signed_head.HeadError.Older
        problems += [f"{url}: {problem.message}"]
        continue
      }
      let head = opened?
      let object_origins = [origin] + [other for other in origins if other != origin]
      let read = catalog_from_head(head, target, object_origins, destination)?
      match read {
        Ok(value) => return Ok(PackageRemote(head:, catalog: value, object_origins:))
        Err(problem) => {
          return Err(problem) when problem is Canceled
          refused = true
          problems += [f"{url}: {problem.message}"]
        }
      }
    }
    break when older or again.is_empty()
    waiting = again
    time.sleep(longest * 1s) when attempt + 1 < distribution.most_tries
  }
  let detail = problems.join("; ")
  return Err(signed_head.HeadError.Older("no current package head was available")) when older
  return Err(PackageRemoteError.Refused(f"no package catalog could be verified: {detail}")) when refused
  Err(PackageRemoteError.Unreachable(f"no package head could be read: {detail}"))
}
