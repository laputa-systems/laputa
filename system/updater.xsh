##! Update an installed machine from static storage: read the signed head, get one pack, rebuild the release and hand it to activation.
use system.activation
use system.installed_activation
use system.release_head
use system.signed_head
use system.update_pack

## An update that cannot go on. `Unreachable` means that no copy of the store answered with a head, and `Refused` that this machine must not use what was served or cannot go on by itself.
export error UpdateError = Refused(message: Str) | Unreachable(message: Str)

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
## How often a request is tried before the client gives up.
export const most_tries = 5
const read_bytes = 1MiB
const longest_wait = 60
# A copy that sends less than this many bytes in a second is given up for the next try, which goes on where this one stopped.
const slowest_rate = 131072
const retryable = [408, 429, 500, 502, 503, 504]

type Header = {name: Str, value: Str}
type FailedAnswer = {problem: Str, retryable: Bool, wait: Int}
type Attempted = {generations: List[Str]}
# What came of one request for a head.
enum Answer { Head(Bytes), Failed(FailedAnswer) }
# What came of one request for a body: done, and whether all of it came in this request, worth another try after so many seconds, or useless.
enum Received { Done(Bool), Again(Str, Int), Useless(Str) }

pure refuse(message: Str) -> Error {
  UpdateError.Refused(message)
}

## The update settings of this machine, or null when it has none.
export proc load_config() [fs, error] -> Result[UpdateConfig?, Error] {
  for file in config_paths {
    return Ok(json.read(file)?.require_exact(UpdateConfig)?) when file.exists()?
  }
  Ok(null)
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

# Ask once for the head at URL. ATTEMPT is the number of earlier tries.
proc request_head(url: Str, attempt: Int) -> Answer {
  match net.request({method: "GET", url: url, headers: [], redirects: 5, timeout: 60s, connect_timeout: 15s, max_body_bytes: signed_head.head_limit, fail_status: false}) {
    Ok(response) => {
      return Head(response.body) when response.status == 200
      Failed(FailedAnswer(problem: f"{url} answered {response.status}", retryable: response.status in retryable, wait: wait_seconds(response.headers, attempt)))
    }
    Err(failure) => Failed(FailedAnswer(problem: f"{url}: {failure.message}", retryable: true, wait: wait_seconds([], attempt)))
  }
}

# Accept the head in DATA, and remember it before anything acts on it. Two checks at once take turns, so that neither puts back an older one. The outer result is this machine's own trouble, and the inner one says whether the head can be used.
proc accept_head(config: UpdateConfig, data: Bytes, directory: Path, arch: Str, now: Int) -> Result[Result[signed_head.VerifiedHead, Error], Error] {
  let accepted_directory = fp"{directory}/accepted"
  accepted_directory.mkdir()
  let held = fs.lock(accepted_directory, shared: false)?
  defer fs.unlock(held)
  let file = fp"{accepted_directory}/{config.head}-{arch}.json"
  var accepted: signed_head.AcceptedHead? = null
  if file.exists()? {
    accepted = try { json.read(file)?.require_exact(signed_head.AcceptedHead)? } ?? { |problem|
      return Err(refuse(f"{file} says which release head this machine accepted last, and it is damaged. Without it an old head could pass for the current one. Remove it to go on. {problem.message}"))
    }
  }
  let opened = signed_head.open_head(data, signed_head.HeadExpectation(
    format: release_head.head_format,
    repository: release_head.repository,
    name: config.head,
    arch:,
    roots: config.roots,
    accepted:,
    now:,
  ))
  if let Ok(head) = opened { write_state(file, json.encode(head.accepted)?) }
  Ok(opened)
}

# The head from the first copy that serves one this machine accepts. A copy that is down does not hold up the next one: all of them are asked once before any is asked again, up to TRIES times. Null means that every copy that answered is older than what this machine has seen.
proc current_head(config: UpdateConfig, directory: Path, arch: Str, now: Int, tries: Int) -> Result[signed_head.VerifiedHead?, Error] {
  var waiting = config.origins
  var refused: List[Str] = []
  var problems: List[Str] = []
  var older = false
  for attempt in range(tries) {
    var again: List[Origin] = []
    var longest = 0
    problems = []
    for origin in waiting {
      match request_head(f"{origin.heads}{config.head}-{arch}", attempt) {
        Head(data) => {
          match accept_head(config, data, directory, arch, now)? {
            Ok(head) => return Ok(head)
            Err(failure) => {
              older = true when failure is signed_head.HeadError.Older
              refused += [f"{origin.heads}: {failure.message}"]
            }
          }
        }
        Failed(answer) => {
          problems += [answer.problem]
          if answer.retryable {
            again += [origin]
            longest = answer.wait when answer.wait > longest
          }
        }
      }
    }
    break when older or again.is_empty()
    waiting = again
    time.sleep(longest * 1s) when attempt + 1 < tries
  }
  return Ok(null) when older
  let said = [f"\n  {line}" for line in [@refused, @problems]].join("")
  return Err(UpdateError.Unreachable(f"no copy of the release head could be read:{said}")) when refused.is_empty()
  Err(refuse(f"no copy of the release head can be used:{said}"))
}

# The generations this machine was told to start and that do not run now. A damaged list only costs another offer, so it counts as empty.
proc given_up(system: installed_activation.InstalledSystem) -> Result[List[Str], Error] {
  let file = fp"{update_directory(system.state_dir)}/{attempted_name}"
  return Ok([]) unless file.exists()?
  let attempted = try { json.read(file)?.require_exact(Attempted)? } ?? Attempted(generations: [])
  let pending = activation.activation_status(system.state_dir)?.pending
  let kept = [system.generation, if pending == null { "" } else { pending.id }]
  Ok([id for id in attempted.generations if id not in kept])
}

# Remember that the firmware was told to start GENERATION. The generation that runs now stayed, so going back to it later is allowed.
proc record_attempt(system: installed_activation.InstalledSystem, generation: Str) {
  let earlier = [id for id in given_up(system)? if id != generation]
  write_state(fp"{update_directory(system.state_dir)}/{attempted_name}", json.encode(Attempted(generations: [@earlier, generation]))?)
}

## What the current head offers SYSTEM. A generation that was started before and does not run now is offered only when WANTED names it. The copies are asked up to TRIES times.
export proc check(system: installed_activation.InstalledSystem, config: UpdateConfig, arch: Str, now: Int, wanted: Str = "", tries: Int = most_tries) [fs, net, time, error] -> Result[Offer, Error] {
  let head = current_head(config, update_directory(system.state_dir), arch, now, tries)?
  return Ok(Offer(release: null, note: "the copies that answered have only an older head than this machine has seen")) when head == null
  let releases = release_head.releases(head)?
  let machine = release_head.Installed(generation: system.generation, state_format: activation.ACTIVATION_STATE_FORMAT, client: client_version)

  if wanted != "" {
    let named = [row for row in releases if row.generation == wanted]
    guard ! named.is_empty() else { return Err(refuse(f"the head has no generation {wanted}")) }
    guard release_head.can_install(named[0], machine) else { return Err(refuse(f"this machine's client or state cannot use generation {wanted}")) }
    return Ok(Offer(release: null, note: f"generation {wanted} is running")) when wanted == system.generation
    return Ok(Offer(release: named[0], note: ""))
  }

  let release = release_head.newest_for(releases, machine)
  guard release != null else {
    return Err(refuse("the head has no release that this machine's client and state can use; install from new media"))
  }
  if release.generation == system.generation {
    return Ok(Offer(release: null, note: f"generation {release.generation} is the newest and is running")) when release == releases[0]
    return Ok(Offer(release: null, note: f"generation {release.generation} is running, and this machine's client or state cannot use the newer generation {releases[0].generation}"))
  }
  if release.generation in given_up(system)? {
    return Ok(Offer(release: null, note: f"generation {release.generation} was started before and did not stay; name it to try it again"))
  }
  Ok(Offer(release:, note: ""))
}

# Append what URL still has to FILE, up to SIZE bytes.
proc receive(url: Str, size: Int, file: Path, attempt: Int) -> Result[Received, Error] {
  var offset = if file.exists()? { file.metadata()?.size } else { 0 }
  return Ok(Done(false)) when offset == size
  var from_start = offset == 0
  let condition = if offset > 0 { [{name: "Range", value: f"bytes={offset}-"}] } else { [] }
  let opened = net.open({method: "GET", url: url, headers: condition, redirects: 5, timeout: (60 + (size - offset) / slowest_rate) * 1s, connect_timeout: 15s, headers_timeout: 60s, body_idle_timeout: 60s, max_body_bytes: size})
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
    from_start = true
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
  Ok(Done(from_start))
}

proc is_sound(file: Path, object: release_head.StoredObject) -> Result[Bool, Error] {
  Ok(file.exists()? and hash.sha256(file)?.hex() == object.sha256)
}

## Get OBJECT into DIRECTORY from the first of ORIGINS that has it, going on where an earlier run stopped.
export proc fetch_object(origins: List[Origin], object: release_head.StoredObject, directory: Path) [fs, net, time, error] -> Result[Path, Error] {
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

# How many bytes of ROW's full pack are in DIRECTORY already.
proc downloaded(row: release_head.ReleaseRow, directory: Path) -> Result[Int, Error] {
  var bytes_here = 0
  for part in row.full {
    for file in [fp"{directory}/objects/{part.sha256}", fp"{directory}/objects/{part.sha256}.part"] {
      bytes_here += file.metadata()?.size when file.exists()?
    }
  }
  Ok(bytes_here)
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
    Err(failure) => { return Err(refuse(f"{directory} cannot be locked, so another update may be running: {failure.message}")) }
  }
  defer fs.unlock(held)

  let candidate = installed_activation.installed_generation(row.receipt.sha256, row.kernel.sha256)
  guard candidate.id == row.generation else { return Err(refuse("the head names a release by another generation than its files have")) }
  clear_downloads(row, directory)
  let written = total(row.full) * 2 - downloaded(row, directory)? + row.root.size + row.kernel.size
  let missing = installed_activation.require_ready(system, candidate, written, save)?
  let files = if missing { release_files(system, config, row, directory)? } else { null }
  let started = installed_activation.activate_release(system, candidate, files, stop_at, save)?
  # Only now: a release whose activation was interrupted never ran, and stays on offer.
  record_attempt(system, row.generation)
  clear_downloads(null, directory)
  started
}
