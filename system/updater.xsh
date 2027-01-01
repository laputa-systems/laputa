##! Update an installed machine from static storage: read the signed head, get one pack, rebuild the release and hand it to activation.
use pm.distribution
use system.activation
use system.installed_activation
use system.release_head
use pm.signed_head
use system.update_pack

## Where this machine gets releases: the head it follows, the copies of the store in order of preference, and the root keys it trusts.
export type UpdateConfig = {head: Str, origins: List[distribution.Origin], roots: List[signed_head.PublicKey]}

## What the head offers this machine. RELEASE is null when there is nothing to install.
export type Offer = {release: release_head.ReleaseRow?, note: Str}

## The version of this client. A release that an older client cannot install says so with a higher one.
export const client_version = 1
## Where an image keeps its update settings, and where an administrator can replace them.
export const config_paths = [p"/etc/laputa/update.json", p"/usr/lib/laputa/update.json"]

const directory_name = "update"
const attempted_name = "attempted.json"
type Attempted = {generations: List[Str]}

pure refuse(message: Str) -> Error {
  distribution.UpdateError.Refused(message)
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
    repository: distribution.repository,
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
    var again: List[distribution.Origin] = []
    var longest = 0
    problems = []
    for origin in waiting {
      match distribution.request_head(f"{origin.heads}{config.head}-{arch}", attempt)? {
        distribution.Head(data) => {
          match accept_head(config, data, directory, arch, now)? {
            Ok(head) => return Ok(head)
            Err(failure) => {
              older = true when failure is signed_head.HeadError.Older
              refused += [f"{origin.heads}: {failure.message}"]
            }
          }
        }
        distribution.Failed(answer) => {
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
  return Err(distribution.UpdateError.Unreachable(f"no copy of the release head could be read:{said}")) when refused.is_empty()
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
export proc check(system: installed_activation.InstalledSystem, config: UpdateConfig, arch: Str, now: Int, wanted: Str = "", tries: Int = distribution.most_tries) [fs, net, time, error] -> Result[Offer, Error] {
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

pure total(objects: List[distribution.StoredObject]) -> Int { objects |> map .size |> sum() }

proc announce_download(size: Int, kind: Str) {
  print f"downloading {(size + 999999) / 1000000} MB, {kind}"
  io.flush_stdout()
}

proc from_delta(system: installed_activation.InstalledSystem, config: UpdateConfig, row: release_head.ReleaseRow, delta: release_head.DeltaPack, directory: Path) -> Result[installed_activation.GenerationFiles, Error] {
  let kept = fp"{system.state_dir}/images/{system.generation}"
  announce_download(delta.pack.size, "what changed")
  let pack = distribution.fetch_object(config.origins, delta.pack, fp"{directory}/objects")?
  rebuild(row, pack, update_pack.Base(root: fp"{kept}/disk", kernel: fp"{kept}/kernel"), fp"{directory}/new")
}

proc from_full(config: UpdateConfig, row: release_head.ReleaseRow, directory: Path) -> Result[installed_activation.GenerationFiles, Error] {
  announce_download(total(row.full), "the whole release")
  let pack = fp"{directory}/full.pack"
  pack.write(b"")
  var offset = 0
  for part in row.full {
    let file = distribution.fetch_object(config.origins, part, fp"{directory}/objects")?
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
