##! What a release head says: the releases a machine can install, and the packs that make them.
use system.signed_head
use system.update_pack

## An object in the store, named by the digest of its bytes.
export type StoredObject = {size: Int, sha256: Str}

## The pack that turns generation BASE into the release.
export type DeltaPack = {base: Str, pack: StoredObject}

## One release. CLIENT is the client version in it, and NEEDS_CLIENT the oldest one that can install it. FULL lists the parts of its full pack in order.
export type ReleaseRow = {
  generation: Str,
  state_format: Str,
  client: Int,
  needs_client: Int,
  root: update_pack.FileDigest,
  kernel: update_pack.FileDigest,
  receipt: update_pack.FileDigest,
  full: List[StoredObject],
  deltas: List[DeltaPack],
}

## What a machine has: the generation it runs and what its client understands.
export type Installed = {generation: Str, state_format: Str, client: Int}

type ReleasePayload = {
  format: Str,
  repository: Str,
  name: Str,
  arch: Str,
  epoch: Int,
  serial: Int,
  issued_at: Int,
  expires_at: Int,
  releases: List[ReleaseRow],
}

type Releases = {releases: List[ReleaseRow]}

## The format of a release head.
export const head_format = "laputa-release-head-1"
## The repository of Laputa's own releases.
export const repository = "laputa"
const most_releases = 16

pure is_digest(text: Str) -> Bool { text.byte_len() == 64 and text.delete("0123456789abcdef") == "" }

pure is_object(object: StoredObject) -> Bool { object.size > 0 and is_digest(object.sha256) }

pure is_release(row: ReleaseRow) -> Bool {
  let digests = [row.root, row.kernel, row.receipt] |> all { |file| file.size > 0 and is_digest(file.sha256) }
  let packs = row.full |> all { |part| is_object(part) }
  let deltas = row.deltas |> all { |delta| is_digest(delta.base) and is_object(delta.pack) }
  is_digest(row.generation) and row.state_format != "" and row.client > 0 and row.needs_client > 0 and digests and packs and deltas and ! row.full.is_empty()
}

pure check_releases(releases: List[ReleaseRow]) -> Result[Unit, Error] {
  guard ! releases.is_empty() and releases.len() <= most_releases and (releases |> all { |row| is_release(row) }) else {
    return Err(signed_head.HeadError.Refused("the head does not describe releases"))
  }
  Ok()
}

## The payload of a release head with RELEASES, newest first.
export proc payload(label: signed_head.HeadLabel, releases: List[ReleaseRow]) [error] -> Result[Str, Error] {
  check_releases(releases)?
  json.encode(ReleasePayload(
    format: label.format,
    repository: label.repository,
    name: label.name,
    arch: label.arch,
    epoch: label.epoch,
    serial: label.serial,
    issued_at: label.issued_at,
    expires_at: label.expires_at,
    releases:,
  ))
}

## The releases in the verified HEAD, newest first. A field this version doesn't know is ignored, so an old client can still read which release it has to install first.
export proc releases(head: signed_head.VerifiedHead) [error] -> Result[List[ReleaseRow], Error] {
  let found = json.decode(head.payload)?.require(Releases)?.releases
  check_releases(found)?
  found
}

## Whether a machine with MACHINE's client and state can install ROW.
export pure can_install(row: ReleaseRow, machine: Installed) -> Bool {
  row.needs_client <= machine.client and row.state_format == machine.state_format
}

## The newest of RELEASES that MACHINE can install, or null when none fits.
export pure newest_for(releases: List[ReleaseRow], machine: Installed) -> ReleaseRow? {
  for row in releases { return row when can_install(row, machine) }
  null
}
