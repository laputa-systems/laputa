##! Retrieve an authenticated package catalog from static origins.
use pm.package_catalog
use pm.package_head
use pm.types
use system.signed_head
use system.updater

## A verified head and the catalog named by it.
export type PackageRemote = {head: signed_head.VerifiedHead, catalog: package_catalog.PackageCatalog}

## A package catalog that no origin could supply or that could not be verified.
export error PackageRemoteError = Unreachable(message: Str) | Refused(message: Str)

type Header = {name: Str, value: Str}
const retryable = [408, 429, 500, 502, 503, 504]

proc retry_after(headers: List[Header], attempt: Int) -> Result[Int, Error] {
  for header in headers {
    if header.name.lower() == "retry-after" {
      if let Ok(seconds) = header.value.parse_int_decimal() {
        if seconds >= 0 { return if seconds < 60 { seconds } else { 60 } }
      }
    }
  }
  var base = 1
  for _ in range(attempt) { base *= 2 }
  base + time.now() % (base + 1)
}

proc catalog_from_head(head: signed_head.VerifiedHead, target: types.Target, origins: List[updater.Origin], destination: FsRoot) -> Result[Result[package_catalog.PackageCatalog, Error], Error] {
  let descriptor = package_head.package_head_object(head, target)
  if let Err(problem) = descriptor { return Ok(Err(problem)) }
  let object = descriptor?
  let scratch = destination.tempdir(prefix: ".package-catalog-")?
  let directory = scratch.host_path()?
  defer directory.remove()
  let downloaded = updater.fetch_object(origins, object, directory)
  if let Err(problem) = downloaded {
    return Ok(Err(problem)) when problem is updater.UpdateError.Refused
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

## Read a verified package head and its catalog; the caller owns acceptance state.
## DESTINATION is a caller-owned root for temporary downloads. No acceptance state is written.
export proc package_remote_read(
  origins: List[updater.Origin], target: types.Target, roots: List[signed_head.PublicKey],
  accepted: signed_head.AcceptedHead?, now: Int, destination: FsRoot,
) [fs, net, time, error] -> Result[PackageRemote, Error] {
  let arch = types.pm_target_arch(target)
  guard arch != "" else { return Err(types.PmError.PackageContract("unsupported package head target")) }
  var waiting = origins
  var problems: List[Str] = []
  var refused = false
  var older = false
  var floor = accepted
  for attempt in range(updater.most_tries) {
    var again: List[updater.Origin] = []
    var longest = 0
    for origin in waiting {
      let url = f"{origin.heads}packages-{arch}"
      let answer = net.request({method: "GET", url, headers: [], redirects: 5, timeout: 60s, connect_timeout: 15s, max_body_bytes: signed_head.head_limit, fail_status: false})
      if let Err(problem) = answer {
        return Err(problem) when problem is Canceled
        problems += [f"{url}: {problem.message}"]
        again += [origin]
        let delay = retry_after([], attempt)?
        if delay > longest { longest = delay }
        continue
      }
      let response = answer?
      if response.status != 200 {
        problems += [f"{url} answered {response.status}"]
        if response.status in retryable {
          again += [origin]
          let delay = retry_after(response.headers, attempt)?
          if delay > longest { longest = delay }
        }
        continue
      }
      let opened = package_head.package_head_open(response.body, target, roots, floor, now)
      if let Err(problem) = opened {
        return Err(problem) when problem is Canceled
        refused = true
        older = true when problem is signed_head.HeadError.Older
        problems += [f"{url}: {problem.message}"]
        continue
      }
      let head = opened?
      floor = head.accepted
      let read = catalog_from_head(head, target, origins, destination)?
      match read {
        Ok(value) => return Ok(PackageRemote(head:, catalog: value))
        Err(problem) => {
          return Err(problem) when problem is Canceled
          refused = true
          problems += [f"{url}: {problem.message}"]
        }
      }
    }
    break when older or again.is_empty()
    waiting = again
    time.sleep(longest * 1s) when attempt + 1 < updater.most_tries
  }
  let detail = problems.join("; ")
  return Err(signed_head.HeadError.Older("no current package head was available")) when older
  return Err(PackageRemoteError.Refused(f"no package catalog could be verified: {detail}")) when refused
  Err(PackageRemoteError.Unreachable(f"no package head could be read: {detail}"))
}
