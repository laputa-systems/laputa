##! Publish releases into a store of static files: objects named by their digest, and signed heads.
use pm.distribution
use system.installed_activation
use system.release_head
use pm.signed_head
use system.update_pack

## Publication refused.
export error PublishError = Refused(message: Str)

## An earlier release that machines may run, as its generation and the files that a delta starts from.
export type EarlierRelease = {generation: Str, files: update_pack.Base}

## What a release is besides its files. CLIENT is the version of the update client in it, and NEEDS_CLIENT the oldest that can install it.
export type ReleaseFacts = {client: Int, needs_client: Int}

## A release made ready to publish: its row for the head, and the directory with its objects.
export type StagedRelease = {row: release_head.ReleaseRow, objects: Path}

## Whose head to write, and until when it is valid.
export type HeadRequest = {name: Str, arch: Str, now: Int, valid_seconds: Int}

## The release key's seed and the statement that a root key signed about it.
export type Signer = {statement: signed_head.Signed, release_seed: Bytes, roots: List[signed_head.PublicKey]}

## The largest object, below what Cloudflare caches on its Free plan.
export const part_limit = 256MiB

pure refuse(message: Str) -> Error {
  PublishError.Refused(message)
}

# Give the bytes of FILE from OFFSET on their name in OBJECTS.
proc stage_object(file: Path, offset: Int, length: Int, objects: Path) -> Result[distribution.StoredObject, Error] {
  let part = fp"{objects}/.part"
  part.remove(missing_ok: true)
  let _ = bytes.copy_file(file, part, source_offset: offset, length:)?
  let sha256 = hash.sha256(part)?.hex()
  part.rename(to: fp"{objects}/{sha256}")
  distribution.StoredObject(size: length, sha256:)
}

# Make a pack, apply it, and compare what it gives with TARGET.
proc proven_pack(base: update_pack.Base?, target: update_pack.Release, expected: List[update_pack.FileDigest], work: Path, jobs: Int) -> Result[Path, Error] {
  let pack = fp"{work}/pack"
  let _ = update_pack.make(base, target, pack, jobs:)?
  let rebuilt = fp"{work}/rebuilt"
  rebuilt.remove(missing_ok: true)
  rebuilt.mkdir()
  defer rebuilt.remove(missing_ok: true)
  let made = update_pack.apply(pack, base, update_pack.Release(root: fp"{rebuilt}/root", kernel: fp"{rebuilt}/kernel", receipt: fp"{rebuilt}/receipt"))?
  guard made == expected else { return Err(refuse("a pack does not rebuild the release")) }
  pack
}

## Make the packs of TARGET in the empty directory WORK, one from each of EARLIER and one full pack, and prove each by applying it.
export proc stage(target: update_pack.Release, facts: ReleaseFacts, earlier: List[EarlierRelease], work: Path, jobs: Int = 4) [fs, error] -> Result[StagedRelease, Error] {
  let objects = fp"{work}/objects"
  objects.mkdir()
  let files = update_pack.digests(target)?
  let generation = installed_activation.installed_generation(files[2].sha256, files[1].sha256).id
  let state_format = installed_activation.receipt_state_format(target.receipt.read_bytes()?, generation)?

  var deltas: List[release_head.DeltaPack] = []
  for release in earlier {
    continue when release.generation == generation
    let pack = proven_pack(release.files, target, files, work, jobs)?
    deltas += [release_head.DeltaPack(base: release.generation, pack: stage_object(pack, 0, pack.metadata()?.size, objects)?)]
  }

  let pack = proven_pack(null, target, files, work, jobs)?
  let size = pack.metadata()?.size
  var full: List[distribution.StoredObject] = []
  var offset = 0
  while offset < size {
    let length = if size - offset < part_limit { size - offset } else { part_limit }
    full += [stage_object(pack, offset, length, objects)?]
    offset += length
  }
  pack.remove()

  let row = release_head.ReleaseRow(
    generation:,
    state_format:,
    client: facts.client,
    needs_client: facts.needs_client,
    root: files[0],
    kernel: files[1],
    receipt: files[2],
    full:,
    deltas:,
  )
  StagedRelease(row:, objects:)
}

proc store_file(source: Path, target: Path) {
  target.parent().mkdir()
  let partial = fs.temp_sibling(target)?
  defer partial.remove(missing_ok: true)
  let _ = bytes.copy_file(source, partial)?
  fs.fsync(partial)
  partial.rename(to: target)
  fs.fsync(target.parent())
}

## Put the objects of STAGED into STORE and read each one back. An object that is there already is only read.
export proc upload(store: Path, staged: StagedRelease) [fs, error] -> Result[Unit, Error] {
  for object in [@staged.row.full, @[delta.pack for delta in staged.row.deltas]] {
    let target = distribution.object_path(store, object.sha256)
    store_file(fp"{staged.objects}/{object.sha256}", target) unless target.exists()?
  }
  require_objects(store, [staged.row])
}

# Refuse to name an object that a reader could not fetch.
proc require_objects(store: Path, releases: List[release_head.ReleaseRow], check_size: Bool = false) -> Result[Unit, Error] {
  for row in releases {
    for object in [@row.full, @[delta.pack for delta in row.deltas]] {
      let path = distribution.object_path(store, object.sha256)
      guard path.exists()? and (!check_size or path.metadata()?.size == object.size) and hash.sha256(path)?.hex() == object.sha256 else {
        return Err(refuse(f"the store has no sound object {object.sha256}"))
      }
    }
  }
  Ok()
}

# Every release the current head names can be running somewhere, and must reach the newest one, directly or through others.
proc require_ways_on(current: List[release_head.ReleaseRow], next: List[release_head.ReleaseRow]) -> Result[Unit, Error] {
  for row in current {
    var at = row
    for _ in next {
      let machine = release_head.Installed(generation: at.generation, state_format: at.state_format, client: at.client)
      at = release_head.newest_for(next, machine) ?? at
    }
    guard at.generation == next[0].generation else {
      return Err(refuse(f"a machine that runs {row.generation} could not reach {next[0].generation}; name a release between them that it can install"))
    }
  }
  Ok()
}

type CurrentHead = {accepted: signed_head.AcceptedHead, releases: List[release_head.ReleaseRow]}

pure expectation(request: HeadRequest, roots: List[signed_head.PublicKey], now: Int, accepted: signed_head.AcceptedHead? = null) -> signed_head.HeadExpectation {
  signed_head.HeadExpectation(format: release_head.head_format, repository: distribution.repository, name: request.name, arch: request.arch, roots:, accepted:, now:)
}

# The head that is published now. It is read as of its issue time, because an expired head must stay replaceable.
proc current_head(data: Bytes, request: HeadRequest, roots: List[signed_head.PublicKey]) -> Result[CurrentHead, Error] {
  let issued_at = signed_head.issue_time(data)?
  let head = signed_head.open_head(data, expectation(request, roots, issued_at))?
  CurrentHead(accepted: head.accepted, releases: release_head.releases(head)?)
}

## The releases that the head REQUEST names in STORE has now, newest first.
export proc published_releases(store: Path, request: HeadRequest, roots: List[signed_head.PublicKey]) [fs, error] -> Result[List[release_head.ReleaseRow], Error] {
  current_head(distribution.head_path(store, request.name, request.arch).read_bytes()?, request, roots)?.releases
}

type PreparedHead = {label: signed_head.HeadLabel, sealed: Bytes}

proc prepare_head(request: HeadRequest, releases: List[release_head.ReleaseRow], signer: Signer, previous: Bytes?) -> Result[PreparedHead, Error] {
  let statement = signed_head.open_statement(signer.statement, distribution.repository, signer.roots)?
  var serial = 1
  var accepted: signed_head.AcceptedHead? = null
  if let data = previous {
    let current = current_head(data, request, signer.roots)?
    accepted = current.accepted
    guard statement.epoch >= current.accepted.epoch else { return Err(refuse("the published head has a newer key epoch")) }
    # A new epoch can follow a stolen key, so it neither counts on from the thief's serial nor owes the thief's releases a way on.
    if statement.epoch == current.accepted.epoch {
      serial = current.accepted.serial + 1
      require_ways_on(current.releases, releases)
    }
  }

  let label = signed_head.HeadLabel(
    format: release_head.head_format,
    repository: distribution.repository,
    name: request.name,
    arch: request.arch,
    epoch: statement.epoch,
    serial:,
    issued_at: request.now,
    expires_at: request.now + request.valid_seconds,
  )
  let sealed = signed_head.seal(signer.statement, release_head.payload(label, releases)?, signer.release_seed)?
  let _ = signed_head.open_head(sealed, expectation(request, signer.roots, request.now, accepted:))?
  PreparedHead(label:, sealed:)
}

proc write_head(store: Path, target: Path, sealed: Bytes) -> Result[Unit, Error] {
  # Kept as an object too, so that a year of heads can say which objects are still needed.
  let kept = distribution.object_path(store, sealed.sha256().hex())
  kept.write_atomic(sealed)
  fs.fsync(kept)
  fs.fsync(kept.parent())
  target.write_atomic(sealed)
  fs.fsync(target)
  fs.fsync(target.parent())
  Ok()
}

## Sign RELEASES, newest first, as the head REQUEST names, and put it in place of the current one. Its objects must be in STORE already. This is the only step that readers see.
export proc announce(store: Path, request: HeadRequest, releases: List[release_head.ReleaseRow], signer: Signer) [fs, error] -> Result[signed_head.HeadLabel, Error] {
  require_objects(store, releases)
  let target = distribution.head_path(store, request.name, request.arch)
  target.parent().mkdir()
  let held = fs.lock(target.parent(), shared: false, nonblocking: true)?
  defer fs.unlock(held)
  let previous = if target.exists()? { target.read_bytes()? } else { null }
  let prepared = prepare_head(request, releases, signer, previous)?
  write_head(store, target, prepared.sealed)
  prepared.label
}

## Publish one signed head to SECONDARY, read it back, then publish it to PRIMARY. Both stores must already contain every referenced object. An interrupted attempt may be retried with the same request and signer.
export proc announce_mirrored(primary: Path, secondary: Path, request: HeadRequest, releases: List[release_head.ReleaseRow], signer: Signer) [fs, error] -> Result[signed_head.HeadLabel, Error] {
  let first = fs.stat(primary, follow_symlinks: true)?
  let second = fs.stat(secondary, follow_symlinks: true)?
  guard first.kind == "dir" and second.kind == "dir" and (first.dev != second.dev or first.ino != second.ino) else {
    return Err(refuse("the two stores must be different directories"))
  }
  let primary_target = distribution.head_path(primary, request.name, request.arch)
  let secondary_target = distribution.head_path(secondary, request.name, request.arch)
  primary_target.parent().mkdir()
  secondary_target.parent().mkdir()
  let primary_lock = fs.lock(primary_target.parent(), shared: false, nonblocking: true)?
  defer fs.unlock(primary_lock)
  let secondary_lock = fs.lock(secondary_target.parent(), shared: false, nonblocking: true)?
  defer fs.unlock(secondary_lock)
  require_objects(primary, releases, check_size: true)
  require_objects(secondary, releases, check_size: true)
  for row in releases {
    for next in releases {
      if row.generation == next.generation {
        guard row.root == next.root and row.kernel == next.kernel and row.receipt == next.receipt and row.state_format == next.state_format and row.client == next.client and row.needs_client == next.needs_client else {
          return Err(refuse("a generation has conflicting files or state format"))
        }
      }
    }
  }
  let before = if primary_target.exists()? { primary_target.read_bytes()? } else { null }
  let other = if secondary_target.exists()? { secondary_target.read_bytes()? } else { null }
  if let data = before {
    let current = current_head(data, request, signer.roots)?
    for row in current.releases {
      for next in releases {
        if row.generation == next.generation {
          guard row.root == next.root and row.kernel == next.kernel and row.receipt == next.receipt and row.state_format == next.state_format and row.client == next.client and row.needs_client == next.needs_client else {
            return Err(refuse("a generation has conflicting files or state format"))
          }
        }
      }
    }
    for row in current.releases[1..] {
      guard releases.is_empty() or releases[0].generation != row.generation else { return Err(refuse("the requested generation is older than the current one")) }
    }
  }
  if let data = other { let _ = current_head(data, request, signer.roots)? }
  let prepared = prepare_head(request, releases, signer, before)?
  guard other == before or other == prepared.sealed else {
    return Err(refuse("the stores have different previous heads"))
  }
  if other != prepared.sealed { write_head(secondary, secondary_target, prepared.sealed) }
  guard secondary_target.read_bytes()? == prepared.sealed else { return Err(refuse("the secondary head did not read back")) }
  write_head(primary, primary_target, prepared.sealed)
  guard primary_target.read_bytes()? == prepared.sealed else { return Err(refuse("the primary head did not read back")) }
  prepared.label
}
