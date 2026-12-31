##! Update an installed machine from static storage: read the signed head, get one pack, rebuild the release and hand it to activation.
use system.activation
use system.installed_activation
use system.release_head
use system.signed_head
use system.update_pack

## An update that cannot go on: nothing usable was served, or this machine must not install what was.
export error UpdateError = Refused(message: Str)

## One copy of the store. The name of a head or the digest of an object follows the prefix.
export type Origin = {heads: Str, objects: Str}

## Where this machine gets releases: the head it follows, the copies of the store in order of preference, and the root keys it trusts.
export type UpdateConfig = {head: Str, origins: List[Origin], roots: List[signed_head.PublicKey]}

## What the head offers this machine. RELEASE is null when there is nothing to install.
export type Offer = {release: release_head.ReleaseRow?, note: Str}

## The version of this client. A release that an older client cannot install says so with a higher one.
export const client_version = 1
## Where an image keeps its update settings, and where an administrator can replace them.
export const config_paths = [p"/etc/laputa/update.json", p"/usr/lib/laputa/update.json"]

const directory_name = "update"
const attempted_name = "attempted.json"
const retries = 4
const read_bytes = 1MiB
const longest_wait = 60
const retryable = [408, 429, 500, 502, 503, 504]

type Header = {name: Str, value: Str}
type CachedHead = {etag: Str, text: Str}
type Attempted = {generations: List[Str]}
# What came of one request for a body: done, worth another try after so many seconds, or useless.
enum Received { Done, Again(Str, Int), Useless(Str) }

pure refuse(message: Str) -> Error {
  UpdateError.Refused(message)
}

## Whether this machine has update settings.
export proc has_config() [fs, error] -> Result[Bool, Error] {
  Ok(! [file for file in config_paths if file.exists()?].is_empty())
}

## The update settings of this machine.
export proc load_config() [fs, error] -> Result[UpdateConfig, Error] {
  for file in config_paths {
    return json.read(file)?.require_exact(UpdateConfig) when file.exists()?
  }
  Err(refuse(f"this system has no update settings; {config_paths[0]} can name them"))
}

## Where the update of a system with activation state in STATE_DIR keeps what it accepted and what it downloads. Activation has its own directory, where it removes what it does not know.
export pure update_directory(state_dir: Path) -> Path {
  fp"{state_dir}/{directory_name}"
}

proc write_state(file: Path, text: Str) {
  file.parent().mkdir()
  file.write_atomic(f"{text}\n")
  fs.fsync(file)
  fs.fsync(file.parent())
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

# Ask for the head at URL, unless CACHED is still current.
proc request_head(url: Str, cached: CachedHead?) -> Result[CachedHead, Error] {
  let condition = if cached == null { [] } else { [{name: "If-None-Match", value: cached.etag}] }
  var problem = ""
  for attempt in range(retries + 1) {
    var waited = 0
    match net.request({method: "GET", url: url, headers: condition, redirects: 5, timeout: 60s, connect_timeout: 15s, max_body_bytes: signed_head.head_limit, fail_status: false}) {
      Ok(response) => {
        return cached when response.status == 304 and cached != null
        if response.status == 200 {
          return Ok(CachedHead(etag: header(response.headers, "etag") ?? "", text: response.body as Str))
        }
        problem = f"{url} answered {response.status}"
        break unless response.status in retryable
        waited = wait_seconds(response.headers, attempt)
      }
      Err(failure) => {
        problem = f"{url}: {failure.message}"
        waited = wait_seconds([], attempt)
      }
    }
    time.sleep(waited * 1s) when attempt < retries
  }
  Err(refuse(problem))
}

proc read_accepted(file: Path) -> Result[signed_head.AcceptedHead?, Error] {
  if file.exists()? { Ok(json.read(file)?.require_exact(signed_head.AcceptedHead)?) } else { Ok(null) }
}

# The head ORIGIN serves, verified and accepted. The answer is cached, so that an unchanged head costs one empty answer.
proc accepted_head(config: UpdateConfig, origin: Origin, directory: Path, arch: Str, now: Int) -> Result[signed_head.VerifiedHead, Error] {
  let url = f"{origin.heads}{config.head}-{arch}"
  let cache = fp"{directory}/heads/{bytes.from_text(url).sha256().hex()}.json"
  let cached: CachedHead? = if cache.exists()? { json.read(cache)?.require_exact(CachedHead)? } else { null }
  let found = request_head(url, cached)?
  let accepted_file = fp"{directory}/accepted/{config.head}-{arch}.json"
  let head = signed_head.open_head(bytes.from_text(found.text), signed_head.HeadExpectation(
    format: release_head.head_format,
    repository: release_head.repository,
    name: config.head,
    arch:,
    roots: config.roots,
    accepted: read_accepted(accepted_file)?,
    now:,
  ))?
  write_state(accepted_file, json.encode(head.accepted)?)
  write_state(cache, json.encode(found)?) when found.etag != ""
  head
}

# The newest head of all copies that this machine accepts, from the first copy that has one. Null means that every copy that answered is older than what this machine has seen.
proc current_head(config: UpdateConfig, directory: Path, arch: Str, now: Int) -> Result[signed_head.VerifiedHead?, Error] {
  var problems: List[Str] = []
  var older = false
  for origin in config.origins {
    match accepted_head(config, origin, directory, arch, now) {
      Ok(head) => return Ok(head)
      Err(failure) => {
        older = true when failure is signed_head.HeadError.Older
        problems += [f"\n  {origin.heads}: {failure.message}"]
      }
    }
  }
  return Ok(null) when older
  Err(refuse(f"no copy of the release head can be used:{problems.join("")}"))
}

# The generations this machine was told to start and that did not stay.
proc given_up(system: installed_activation.InstalledSystem) -> Result[List[Str], Error] {
  let file = fp"{update_directory(system.state_dir)}/{attempted_name}"
  return Ok([]) unless file.exists()?
  let pending = activation.activation_status(system.state_dir)?.pending
  let kept = [system.generation, if pending == null { "" } else { pending.id }]
  Ok([id for id in json.read(file)?.require_exact(Attempted)?.generations if id not in kept])
}

# Remember that GENERATION is about to be started. The generation that runs now stayed, so going back to it later is allowed.
proc record_attempt(system: installed_activation.InstalledSystem, generation: Str) {
  let earlier = [id for id in given_up(system)? if id != generation]
  write_state(fp"{update_directory(system.state_dir)}/{attempted_name}", json.encode(Attempted(generations: [@earlier, generation]))?)
}

## What the current head offers SYSTEM. A generation that did not stay before is offered only when WANTED names it.
export proc check(system: installed_activation.InstalledSystem, config: UpdateConfig, arch: Str, now: Int, wanted: Str = "") [fs, net, time, error] -> Result[Offer, Error] {
  let head = current_head(config, update_directory(system.state_dir), arch, now)?
  return Ok(Offer(release: null, note: "the copies that answered have only an older head than this machine has seen")) when head == null
  let releases = release_head.releases(head)?
  let machine = release_head.Installed(generation: system.generation, state_format: activation.ACTIVATION_STATE_FORMAT, client: client_version)
  let named = [row for row in releases if row.generation == wanted]
  guard wanted == "" or ! named.is_empty() else { return Err(refuse(f"the head has no generation {wanted}")) }
  let release = if wanted == "" { release_head.newest_for(releases, machine) } else { named[0] }
  guard release != null and release_head.can_install(release, machine) else {
    return Err(refuse("the head has no release that this machine's client and state can use; install from new media"))
  }
  return Ok(Offer(release: null, note: f"generation {release.generation} is the newest and is running")) when release.generation == system.generation
  if wanted == "" and release.generation in given_up(system)? {
    return Ok(Offer(release: null, note: f"generation {release.generation} was started before and did not stay; name it to try it again"))
  }
  Ok(Offer(release:, note: ""))
}

# Append what URL still has to FILE, up to SIZE bytes.
proc receive(url: Str, size: Int, file: Path, attempt: Int) -> Result[Received, Error] {
  var offset = if file.exists()? { file.metadata()?.size } else { 0 }
  return Ok(Done) when offset == size
  let condition = if offset > 0 { [{name: "Range", value: f"bytes={offset}-"}] } else { [] }
  let opened = net.open({method: "GET", url: url, headers: condition, redirects: 5, connect_timeout: 15s, headers_timeout: 60s, body_idle_timeout: 60s, max_body_bytes: size})
  if let Err(failure) = opened { return Ok(Again(f"{url}: {failure.message}", wait_seconds([], attempt))) }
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
  }
  while true {
    match response.read(read_bytes) {
      Ok(part) => {
        break when part == null
        let _ = bytes.write_at(file, offset as UInt, part)?
        offset += part.len()
      }
      Err(failure) => return Ok(Again(f"{url}: {failure.message}", wait_seconds([], attempt)))
    }
  }
  return Ok(Again(f"{url} ended early", wait_seconds([], attempt))) when offset < size
  Ok(Done)
}

## Get OBJECT into DIRECTORY from the first of ORIGINS that has it, going on where an earlier run stopped.
export proc fetch_object(origins: List[Origin], object: release_head.StoredObject, directory: Path) [fs, net, time, error] -> Result[Path, Error] {
  let done = fp"{directory}/{object.sha256}"
  return Ok(done) when done.exists()?
  let part = fp"{done}.part"
  if part.exists()? { part.remove() when part.metadata()?.size > object.size }
  var problems: List[Str] = []
  for origin in origins {
    var problem = ""
    for attempt in range(retries + 1) {
      match receive(f"{origin.objects}{object.sha256}", object.size, part, attempt)? {
        Done => {
          if hash.sha256(part)?.hex() == object.sha256 {
            fs.fsync(part)
            part.rename(to: done)
            return Ok(done)
          }
          # What an earlier run left may be the damaged part, so the same copy gets one more try.
          part.remove()
          problem = f"{origin.objects}{object.sha256} is damaged"
          break when attempt > 0
        }
        Again(message, seconds) => {
          problem = message
          time.sleep(seconds * 1s) when attempt < retries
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

# Rebuild ROW from PACK, and BASE for a delta, in the empty directory OUTPUT.
proc rebuild(row: release_head.ReleaseRow, pack: Path, base: update_pack.Base?, output: Path) -> Result[installed_activation.GenerationFiles, Error] {
  output.remove(missing_ok: true)
  output.mkdir()
  let files = update_pack.Release(root: fp"{output}/root", kernel: fp"{output}/kernel", receipt: fp"{output}/receipt")
  print "rebuilding the release"
  io.flush_stdout()
  let made = update_pack.apply(pack, base, files)?
  guard made == [row.root, row.kernel, row.receipt] else { return Err(refuse("the pack rebuilds something other than the signed release")) }
  installed_activation.GenerationFiles(root: files.root, kernel: files.kernel, receipt: files.receipt)
}

pure total(objects: List[release_head.StoredObject]) -> Int { objects |> map .size |> sum() }

proc announce_download(size: Int, kind: Str) {
  print f"downloading {(size + 999999) / 1000000} MB, {kind}"
  io.flush_stdout()
}

proc from_delta(system: installed_activation.InstalledSystem, config: UpdateConfig, row: release_head.ReleaseRow, delta: release_head.DeltaPack, directory: Path) -> Result[installed_activation.GenerationFiles, Error] {
  let kept = fp"{system.state_dir}/images/{system.generation}"
  announce_download(delta.pack.size, "what changed")
  let pack = fetch_object(config.origins, delta.pack, fp"{directory}/objects")?
  rebuild(row, pack, update_pack.Base(root: fp"{kept}/disk", kernel: fp"{kept}/kernel"), fp"{directory}/new")
}

proc from_full(config: UpdateConfig, row: release_head.ReleaseRow, directory: Path) -> Result[installed_activation.GenerationFiles, Error] {
  announce_download(total(row.full), "the whole release")
  let pack = fp"{directory}/full.pack"
  pack.write(b"")
  var offset = 0
  for part in row.full {
    let file = fetch_object(config.origins, part, fp"{directory}/objects")?
    let _ = bytes.copy_file(file, pack, dest_offset: offset, create: false)?
    offset += part.size
  }
  let files = rebuild(row, pack, null, fp"{directory}/new")
  pack.remove()
  files
}

# The files of ROW, from a delta when there is one and the kept image of the running generation is sound.
proc release_files(system: installed_activation.InstalledSystem, config: UpdateConfig, row: release_head.ReleaseRow, directory: Path) -> Result[installed_activation.GenerationFiles, Error] {
  let deltas = [delta for delta in row.deltas if delta.base == system.generation]
  if ! deltas.is_empty() {
    if installed_activation.running_image_damaged(system)? {
      eprint "The stored copy of the running generation is damaged, so the whole release is needed."
    } else {
      match from_delta(system, config, row, deltas[0], directory) {
        Ok(files) => return Ok(files)
        Err(failure) => eprint f"The small update did not work, so the whole release is needed: {failure.message}"
      }
    }
  }
  from_full(config, row, directory)
}

# Keep only downloads that ROW can still use.
proc clear_downloads(row: release_head.ReleaseRow?, directory: Path) {
  let wanted = if row == null { [] } else { [object.sha256 for object in [@row.full, @[delta.pack for delta in row.deltas]]] }
  let objects = fp"{directory}/objects"
  objects.mkdir()
  for entry in fs.children(objects)? {
    entry.path.remove() unless entry.name.replace(".part", with: "") in wanted
  }
  for name in ["new", "full.pack"] { fp"{directory}/{name}".remove(missing_ok: true) }
}

## Download ROW, rebuild it and have the firmware start it once at the next boot. Everything that can refuse the update is checked before the download. Running it again after an interruption goes on with what is there.
export proc install(system: installed_activation.InstalledSystem, config: UpdateConfig, row: release_head.ReleaseRow, stop_at: installed_activation.ActivationStop? = null, save: Bool = false) [fs, net, process, time, io, error] -> Result[Str, Error] {
  let directory = update_directory(system.state_dir)
  directory.mkdir()
  let held = match fs.lock(directory, shared: false, nonblocking: true) {
    Ok(lock) => lock
    Err(_) => { return Err(refuse("another update is running")) }
  }
  defer fs.unlock(held)

  let candidate = installed_activation.installed_generation(row.receipt.sha256, row.kernel.sha256)
  guard candidate.id == row.generation else { return Err(refuse("the head names a release by another generation than its files have")) }
  clear_downloads(row, directory)
  let written = total(row.full) * 2 + row.root.size + row.kernel.size
  let missing = installed_activation.require_ready(system, candidate, written, save)?
  let files = if missing { release_files(system, config, row, directory)? } else { null }
  record_attempt(system, row.generation)
  let started = installed_activation.activate_release(system, candidate, files, stop_at, save)?
  clear_downloads(null, directory)
  started
}
