##! Shared transport and immutable object identities for package and release catalogs.
use pm.signed_head

## The repository of Laputa's own releases.
export const repository = "laputa"

## An object in the store, named by the digest of its bytes.
export type StoredObject = {size: Int, sha256: Str}

## An update that cannot go on. `Unreachable` means that no copy of the store answered with a head, and `Refused` that this machine must not use what was served or cannot go on by itself.
export error UpdateError = Refused(message: Str) | Unreachable(message: Str)

## One copy of the store. The name of a head or the digest of an object follows the prefix.
export type Origin = {heads: Str, objects: Str}

## How often a request is tried before the client gives up.
export const most_tries = 5
const read_bytes = 1MiB
const longest_wait = 60
# A try gets a second for each of these bytes that is missing, and a minute more. The next one goes on where it stopped.
const slowest_rate = 131072
const retryable = [408, 429, 500, 502, 503, 504]

type Header = {name: Str, value: Str}
## One unsuccessful head request and the retry policy from its origin.
export type FailedAnswer = {problem: Str, retryable: Bool, wait: Int}

## A bounded head response or one request failure.
export enum Answer { Head(Bytes), Failed(FailedAnswer) }
# What came of one request for a body: done, and whether all of it came in this request, worth another try after so many seconds, or useless.
enum Received { Done(Bool), Again(Str, Int), Useless(Str) }

pure refuse(message: Str) -> Error {
  UpdateError.Refused(message)
}

## Where STORE keeps the object with digest SHA256.
export pure object_path(store: Path, sha256: Str) -> Path {
  fp"{store}/v3/objects/{sha256}"
}

## Where STORE keeps the head NAME for ARCH.
export pure head_path(store: Path, name: Str, arch: Str) -> Path {
  fp"{store}/v3/heads/{name}-{arch}"
}

pure header(headers: List[Header], name: Str) -> Str? {
  for item in headers { return item.value when item.name.lower() == name }
  null
}

# How long to wait before try number ATTEMPT + 1: what the server asks for, or twice as long each time, spread so that many machines do not come back together.
proc wait_seconds(headers: List[Header], attempt: Int) -> Int {
  if let asked = header(headers, "retry-after") {
    if let Ok(seconds) = asked.parse_int_decimal() {
      return if seconds < longest_wait { seconds } else { longest_wait } when seconds >= 0
    }
  }
  var base = 1
  for _ in range(attempt) { base *= 2 }
  base + (time.now() % (base + 1))
}

## Ask once for the head at URL. ATTEMPT is the number of earlier tries.
export proc request_head(url: Str, attempt: Int) [net, time, error] -> Result[Answer, Error] {
  match net.request({method: "GET", url: url, headers: [], redirects: 5, timeout: 60s, connect_timeout: 15s, max_body_bytes: signed_head.head_limit, fail_status: false}) {
    Ok(response) => {
      return Ok(Head(response.body)) when response.status == 200
      Failed(FailedAnswer(problem: f"{url} answered {response.status}", retryable: response.status in retryable, wait: wait_seconds(response.headers, attempt)))
    }
    Err(failure) if failure is Canceled => Err(failure),
    Err(failure) => Failed(FailedAnswer(problem: f"{url}: {failure.message}", retryable: true, wait: wait_seconds([], attempt)))
  }
}

proc transfer_failure(url: Str, failure: Error, attempt: Int) -> Result[Received, Error] {
  return Err(failure) when failure is Canceled
  Ok(Again(f"{url}: {failure.message}", wait_seconds([], attempt)))
}

# Append what URL still has to FILE, up to SIZE bytes.
proc receive(url: Str, size: Int, file: Path, attempt: Int) -> Result[Received, Error] {
  var offset = if file.exists()? { file.metadata()?.size } else { 0 }
  return Ok(Done(false)) when offset == size
  var from_start = offset == 0
  let condition = if offset > 0 { [{name: "Range", value: f"bytes={offset}-"}] } else { [] }
  let opened = net.open({method: "GET", url: url, headers: condition, redirects: 5, timeout: (60 + (size - offset) / slowest_rate) * 1s, connect_timeout: 15s, headers_timeout: 60s, body_idle_timeout: 60s, max_body_bytes: size})
  if let Err(failure) = opened { return transfer_failure(url, failure, attempt) }
  let response = opened?
  defer response.close()
  if response.status == 416 or (response.status == 206 and ! (header(response.headers, "content-range") ?? "").starts_with(f"bytes {offset}-")) {
    file.remove()
    return Ok(Again(f"{url} does not continue the download", 0))
  }
  if response.status not in [200, 206] {
    return Ok(Again(f"{url} answered {response.status}", wait_seconds(response.headers, attempt))) when response.status in retryable
    return Ok(Useless(f"{url} answered {response.status}"))
  }
  if response.status == 200 {
    file.write(b"")
    offset = 0
    from_start = true
  }
  while true {
    match response.read(read_bytes) {
      Ok(part) => {
        break when part == null
        let _ = bytes.write_at(file, offset as UInt, part)?
        offset += part.len()
      }
      Err(failure) => return transfer_failure(url, failure, attempt)
    }
  }
  return Ok(Again(f"{url} ended early", wait_seconds([], attempt))) when offset < size
  Ok(Done(from_start))
}

proc is_sound(file: Path, object: StoredObject) -> Result[Bool, Error] {
  Ok(file.exists()? and hash.sha256(file)?.hex() == object.sha256)
}

## Get OBJECT into DIRECTORY from the first of ORIGINS that has it, going on where an earlier run stopped.
export proc fetch_object(origins: List[Origin], object: StoredObject, directory: Path) [fs, net, time, error] -> Result[Path, Error] {
  let done = fp"{directory}/{object.sha256}"
  return Ok(done) when is_sound(done, object)?
  done.remove(missing_ok: true)
  let part = fp"{done}.part"
  if part.exists()? { part.remove() when part.metadata()?.size > object.size }
  var problems: List[Str] = []
  for origin in origins {
    var problem = ""
    for attempt in range(most_tries) {
      match receive(f"{origin.objects}{object.sha256}", object.size, part, attempt)? {
        Done(from_start) => {
          if is_sound(part, object)? {
            fs.fsync(part)
            part.rename(to: done)
            return Ok(done)
          }
          # What an earlier request left may be the damaged part, so this copy gets another try unless all of it came from here.
          part.remove()
          problem = f"{origin.objects}{object.sha256} is damaged"
          break when from_start
        }
        Again(message, seconds) => {
          problem = message
          time.sleep(seconds * 1s) when attempt + 1 < most_tries
        }
        Useless(message) => {
          problem = message
          break
        }
      }
    }
    problems += [f"\n  {problem}"]
  }
  Err(refuse(f"the update could not be downloaded:{problems.join("")}"))
}
