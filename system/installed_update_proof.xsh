##! Host proof that an installed disk updates over HTTP: by a delta, by the whole release, with the new release's own client, after a power cut at each stage, from another copy of the store, with a new release key, and within its memory limit. It refuses what is damaged, old or unsigned.
use system.build as system_build
use system.image
use system.installed_generation_proof
use system.publisher
use system.release_head
use pm.distribution
use pm.signed_head
use system.update_pack
use system.updater
use vmlib.vm

const head_name = "stable"
const month = 2592000
const host_in_guest = "10.0.2.2"
const block_bytes = 4096
const settings_mib = 16
# Nothing on this host listens there.
const unused_address = "http://127.0.0.1:1"
const highest_serial = 9223372036854775807
const said_marker = "LAPUTA_UPDATE_SAID "
const stalled_bytes = 100000
const peak_limit = 256MiB
const peak_marker = "LAPUTA_UPDATE_PEAK "

## The installed disk, the profile build it came from, an XSH that runs the store's server, and how to boot the disk.
export type InstalledUpdateRequest = {plan: installed_generation_proof.InstalledGenerationRequest, built: system_build.ProfileOutputs, checkout: Path, xsh: Path}

## The most memory that one update in the guest took, and how many bytes each kind of update downloaded.
export type InstalledUpdateResult = {peak_bytes: Int, delta_bytes: Int, full_bytes: Int}

# The guest runs under the host's own virtualization.
proc guest_arch() -> Result[Str, Error] { vm.host_target()?.arch }

type Store = {root: Path, signer: publisher.Signer}
type Release = {files: update_pack.Release, row: release_head.ReleaseRow}
type Origin = {heads: Str, objects: Str}
type Settings = {head: Str, origins: List[Origin], roots: List[signed_head.PublicKey]}
type Refusal = {name: Str, says: Str, settings: Settings}

# The files of the profile build BUILT as NAME. A LAST byte of white space other than a line feed in the receipt, also inside the root, makes them another generation.
proc release_files(built: system_build.ProfileOutputs, work: Path, name: Str, last: Bytes) -> Result[update_pack.Release, Error] {
  let dir = fp"{work}/{name}"
  dir.mkdir()
  let files = update_pack.Release(root: fp"{dir}/root", kernel: fp"{dir}/kernel", receipt: fp"{dir}/receipt")
  image.extract_root_partition(built.disk, files.root)
  let _ = fs.copy_file(built.kernel, files.kernel)?
  let _ = fs.copy_file(built.generation, files.receipt)?
  return files when last == b"\n"

  let receipt = files.receipt.read_bytes()?
  let end = receipt.len() - 1
  guard receipt[end..] == b"\n" else { fail f"{built.generation} cannot be changed in place" }
  let tail = end / block_bytes * block_bytes
  let tail_at = installed_generation_proof.only_block(files.root, "the receipt's last block", receipt[tail..])?
  let _ = bytes.write_at(files.root, tail_at + end - tail, last, create: false)?
  let _ = bytes.write_at(files.receipt, end, last, create: false)?
  files
}

# Make the client in FILES the next version.
proc raise_client(files: update_pack.Release, checkout: Path) {
  let source = fp"{checkout}/system/updater.xsh".read_bytes()?
  let line = bytes.from_text(f"export const client_version = {updater.client_version}\n")
  let changed = bytes.from_text(f"export const client_version = {updater.client_version + 1}\n")
  let at = source.find(line) ?? 0
  guard at > 0 and line.len() == changed.len() and at / block_bytes == (at + line.len()) / block_bytes else { fail "the client's version cannot be changed in place" }
  let block = at / block_bytes * block_bytes
  let end = if block + block_bytes < source.len() { block + block_bytes } else { source.len() }
  let block_at = installed_generation_proof.only_block(files.root, "the client's version", source[block..end])?
  let _ = bytes.write_at(files.root, block_at + at - block, changed, create: false)?
}

proc publish(store: Store, files: update_pack.Release, earlier: List[Release], facts: publisher.ReleaseFacts, work: Path) -> Result[Release, Error] {
  let bases = [publisher.EarlierRelease(generation: old.row.generation, files: update_pack.Base(root: old.files.root, kernel: old.files.kernel)) for old in earlier]
  let staged = publisher.stage(files, facts, bases, work)?
  publisher.upload(store.root, staged)
  work.remove()
  Release(files:, row: staged.row)
}

proc announce(store: Store, releases: List[release_head.ReleaseRow], signer: publisher.Signer? = null) {
  let request = publisher.HeadRequest(name: head_name, arch: guest_arch()?, now: time.now() / 1000 - 60, valid_seconds: month)
  let _ = publisher.announce(store.root, request, releases, signer ?? store.signer)?
}

# A head for RELEASES that the publisher would not make: with SERIAL, and valid for VALID seconds from now.
proc forged_head(signer: publisher.Signer, releases: List[release_head.ReleaseRow], serial: Int, valid: Int) -> Result[Bytes, Error] {
  let now = time.now() / 1000
  let label = signed_head.HeadLabel(format: release_head.head_format, repository: distribution.repository, name: head_name, arch: guest_arch()?, epoch: 1, serial:, issued_at: now - 60, expires_at: now + valid)
  signed_head.seal(signer.statement, release_head.payload(label, releases)?, signer.release_seed)
}

# The release key of EPOCH, named by the root key ROOT_SEED.
proc new_signer(root_seed: Bytes, epoch: Int) -> Result[publisher.Signer, Error] {
  let release_seed = random.secure_bytes(32)?
  let statement = signed_head.sign_statement(distribution.repository, epoch, signed_head.public_key(release_seed)?, root_seed)?
  publisher.Signer(statement:, release_seed:, roots: [signed_head.public_key(root_seed)?])
}

# The settings of a machine that trusts ROOTS and follows the stores at ADDRESSES on this host, in this order.
pure settings(addresses: List[Str], roots: List[signed_head.PublicKey]) -> Settings {
  let bases = [address.replace("127.0.0.1", with: host_in_guest) for address in addresses]
  Settings(head: head_name, origins: [Origin(heads: f"{base}/v3/heads/", objects: f"{base}/v3/objects/") for base in bases], roots:)
}

# The disk NAME with SETTINGS, and those of REFUSALS in their order.
proc settings_disk(work: Path, name: Str, used: Settings, refusals: List[Refusal] = []) -> Result[Path, Error] {
  let files = fp"{work}/{name}"
  fp"{files}/refusals".mkdir()
  fp"{files}/update.json".write(json.encode(used)?)
  for index, refusal in refusals { fp"{files}/refusals/{index}.{refusal.name}.json".write(json.encode(refusal.settings)?) }
  let disk = fp"{work}/{name}.qcow2"
  installed_generation_proof.write_directory_disk(files, disk, settings_mib)
  disk
}

# The bytes of objects the store served since the last call.
proc downloaded(store: Store) -> Result[Int, Error] {
  let journal = fp"{store.root}.log"
  let lines = journal.read_lines()?
  journal.write("")
  let names = [line.split(" ")[1].split("/")[-1] for line in lines if line.starts_with("200 /v3/objects/")]
  names |> map { |name| distribution.object_path(store.root, name).metadata()?.size } |> sum()
}

proc peak(request: InstalledUpdateRequest, label: Str) -> Result[Int, Error] {
  let console = system_build.outputs(fp"{request.plan.plan.work}/{label}").console_log.read_text()?.replace("\r", with: "")
  let reports = [line for line in console.lines() if peak_marker in line]
  guard reports.len() == 1 else { fail f"{label} reported its memory {reports.len()} times" }
  let bytes_used = reports[0].split(peak_marker)[1].trim() as Int
  guard bytes_used < peak_limit else { fail f"{label} took {bytes_used} bytes of memory" }
  bytes_used
}

# The running release on DISK installs TARGET, which then boots.
proc updates_to(request: InstalledUpdateRequest, disk: Path, label: Str, from: Release, target: Release, action = "update", words: List[Str] = []) -> Result[Int, Error] {
  let before = installed_generation_proof.run_action(request.plan, label, disk, action, words)?
  guard before.generation == from.row.generation else { fail f"{label} ran on {before.generation}" }
  let used = peak(request, label)?
  let after = installed_generation_proof.run_action(request.plan, f"{label}-booted", disk, "confirm")?
  guard after.generation == target.row.generation and after.root != before.root else { fail f"{label} booted {json.encode(after)?}" }
  used
}

# Cut the power when the console or the store's log shows that the update is at one stage. The machine still runs FIRST, and the next attempt gets it to SECOND.
proc survives_cuts(request: InstalledUpdateRequest, store: Store, base: Path, first: Release, second: Release) {
  let pack = second.row.deltas[0].pack
  for stage in [
    {name: "download", marker: "downloading ", faults: [f"stall {stalled_bytes}"], words: []},
    {name: "rebuild", marker: "rebuilding the release", faults: [], words: []},
    {name: "slot", marker: "LAPUTA_LOADER_STOPPED slot-partial", faults: [], words: ["LAPUTA_GENERATION_PROOF_STOP_AT=slot-partial"]},
  ] {
    let disk = installed_generation_proof.fork_machine(request.plan, base, f"cut-{stage.name}")?
    fp"{store.root}.faults/{pack.sha256}".write_lines(stage.faults) when ! stage.faults.is_empty()
    installed_generation_proof.cut_action(request.plan, f"cut-{stage.name}", disk, "update", stage.words, stage.marker)
    let _ = updates_to(request, disk, f"after-{stage.name}", first, second)?
    installed_generation_proof.remove_machine(disk)
  }
}

# The power goes as the firmware starts the candidate. The machine returns to FIRST, does not try SECOND again by itself, and installs it when someone names it.
proc survives_a_cut_first_boot(request: InstalledUpdateRequest, base: Path, first: Release, second: Release) {
  let disk = installed_generation_proof.fork_machine(request.plan, base, "cut-boot")?
  let _ = installed_generation_proof.run_action(request.plan, "cut-boot-update", disk, "update")?
  installed_generation_proof.cut_action(request.plan, "cut-boot", disk, "report", [], "BdsDxe: starting ")
  let returned = installed_generation_proof.run_action(request.plan, "cut-boot-return", disk, "report")?
  guard returned.generation == first.row.generation else { fail f"a cut first boot ended on {returned.generation}" }
  let _ = updates_to(request, disk, "cut-boot-named", first, second, words: [f"LAPUTA_GENERATION_PROOF_NAMED={second.row.generation}"])?
  installed_generation_proof.remove_machine(disk)
}

# A copy of the store below it, as another address of it, whose head is HEAD.
proc other_copy(store: Store, name: Str, head: Bytes) -> Result[Path, Error] {
  let copy = fp"{store.root}/{name}"
  let target = distribution.head_path(copy, head_name, guest_arch()?)
  target.parent().mkdir()
  target.write(head)
  copy
}

# BYTES with another byte at AT.
proc flipped(data: Bytes, at: Int) -> Result[Bytes, Error] {
  let other = if data[at..at + 1] == b"x" { b"y" } else { b"x" }
  bytes.concat([data[0..at], other, data[at + 1..data.len()]])
}

# What must not change a machine, in the order in which it tries them. OLD is an earlier head of the store at ADDRESS.
proc refusal_cases(store: Store, address: Str, old: Bytes, release: Release) -> Result[List[Refusal], Error] {
  let roots = store.signer.roots
  let head = distribution.head_path(store.root, head_name, guest_arch()?).read_bytes()?
  let _ = other_copy(store, "changed", flipped(head, head.len() / 2)?)?
  let _ = other_copy(store, "old", old)?
  let _ = other_copy(store, "expired", forged_head(store.signer, [release.row], 1, -5)?)?
  let damaged = other_copy(store, "damaged", head)?
  # The recipe is at the start of a pack, and frames follow it to the end.
  for pack in [release.row.deltas[0].pack, release.row.full[0]] {
    let data = distribution.object_path(store.root, pack.sha256).read_bytes()?
    let target = distribution.object_path(damaged, pack.sha256)
    target.parent().mkdir()
    target.write(flipped(data, if pack == release.row.full[0] { data.len() - 1 } else { 10 })?)
  }
  Ok([
    Refusal(name: "changed-head", says: "no copy of the release head can be used", settings: settings([f"{address}/changed"], roots)),
    Refusal(name: "unknown-key", says: "no copy of the release head can be used", settings: settings([address], new_signer(random.secure_bytes(32)?, 1)?.roots)),
    Refusal(name: "expired", says: "no copy of the release head can be used", settings: settings([f"{address}/expired"], roots)),
    Refusal(name: "no-connection", says: "no copy of the release head could be read", settings: settings([unused_address], roots)),
    Refusal(name: "changed-objects", says: f"{release.row.full[0].sha256} is damaged", settings: settings([f"{address}/damaged"], roots)),
    Refusal(name: "full", says: "MiB free and this update needs", settings: settings([address], roots)),
    Refusal(name: "old", says: "only an older head", settings: settings([f"{address}/old"], roots)),
  ])
}

# The machine says why it refuses each of TRIED, stays as it is, and can then update from FIRST to SECOND.
proc survives_refusals(request: InstalledUpdateRequest, base: Path, tried: List[Refusal], first: Release, second: Release) {
  let disk = installed_generation_proof.fork_machine(request.plan, base, "refusals")?
  let before = installed_generation_proof.run_action(request.plan, "refusals", disk, "update-refusals")?
  guard before.generation == first.row.generation else { fail f"the refusals ran on {before.generation}" }
  let console = system_build.outputs(fp"{request.plan.plan.work}/refusals").console_log.read_text()?
  for refusal in tried {
    let said = [line for line in console.lines() if f"{said_marker}{refusal.name} " in line]
    guard said.len() == 1 and refusal.says in said[0] else { fail f"{refusal.name} ended with {said.join(" ")}" }
  }
  let _ = updates_to(request, disk, "after-refusals", first, second)?
  installed_generation_proof.remove_machine(disk)
}

## Publish the installed profile build and two later releases to a store, serve it on loopback, and prove each way to update on copies of the installed disk BASE.
export proc prove_installed_update(request: InstalledUpdateRequest, base: Path) [fs, net, process, env, time, error] -> Result[InstalledUpdateResult, Error] {
  let work = fp"{request.plan.plan.work}/update"
  work.mkdir()
  let root_seed = random.secure_bytes(32)?
  let store = Store(root: fp"{work}/store", signer: new_signer(root_seed, 1)?)
  fp"{store.root}.faults".mkdir()
  let client = updater.client_version
  let staged = fp"{work}/staged"
  let first = publish(store, release_files(request.built, work, "first", b"\n")?, [], publisher.ReleaseFacts(client:, needs_client: client), staged)?
  let second_files = release_files(request.built, work, "second", b" ")?
  raise_client(second_files, request.checkout)
  let second = publish(store, second_files, [first], publisher.ReleaseFacts(client: client + 1, needs_client: client), staged)?
  let third_files = release_files(request.built, work, "third", b"\t")?
  raise_client(third_files, request.checkout)
  let third = publish(store, third_files, [second], publisher.ReleaseFacts(client: client + 1, needs_client: client + 1), staged)?
  announce(store, [second.row, first.row])
  let old_head = distribution.head_path(store.root, head_name, guest_arch()?).read_bytes()?

  let server = request.checkout / "tests/system/fixtures/static_store.xsh"
  let _server = spawn process.command_argv(request.xsh, [request.xsh, server, "--", store.root], stderr: fp"{store.root}.err")?
  let address_file = fp"{store.root}.url"
  within 10s { while ! address_file.exists()? { time.sleep(20ms) } }
  let address = address_file.read_text()?
  let roots = store.signer.roots
  # The third release needs a newer client than the first one has, so a machine with the first gets the second.
  announce(store, [third.row, second.row, first.row])
  let refused = refusal_cases(store, address, old_head, second)?
  let prepared = {...request, plan: {...request.plan, bundle_disk: settings_disk(work, "settings", settings([address], roots), refused)?}}
  let elsewhere = settings([unused_address, f"{address}/expired", address], roots)
  let moved = {...request, plan: {...request.plan, bundle_disk: settings_disk(work, "elsewhere", elsewhere)?}}

  survives_cuts(prepared, store, base, first, second)
  survives_a_cut_first_boot(prepared, base, first, second)
  survives_refusals(prepared, base, refused, first, second)

  let disk = installed_generation_proof.fork_machine(prepared.plan, base, "deltas")?
  let _ = downloaded(store)?
  let by_delta = updates_to(prepared, disk, "delta", first, second)?
  let delta_bytes = downloaded(store)?
  guard delta_bytes == second.row.deltas[0].pack.size else { fail f"an update by a delta downloaded {delta_bytes} bytes" }
  let by_new_client = updates_to(prepared, disk, "new-client", second, third)?
  installed_generation_proof.remove_machine(disk)

  # The first address does not answer, and the second has an expired head and no objects.
  let damaged = installed_generation_proof.fork_machine(prepared.plan, base, "damaged")?
  let _ = downloaded(store)?
  let by_full = updates_to(moved, damaged, "damaged", first, second, "update-from-damage")?
  let full_bytes = downloaded(store)?
  guard full_bytes == (second.row.full |> map .size |> sum()) else { fail f"an update without a base downloaded {full_bytes} bytes" }
  installed_generation_proof.remove_machine(damaged)

  # A thief's head hides every update, until the root key names another release key.
  let robbed = installed_generation_proof.fork_machine(prepared.plan, base, "robbed")?
  distribution.head_path(store.root, head_name, guest_arch()?).write(forged_head(store.signer, [first.row], highest_serial, month)?)
  let _ = installed_generation_proof.run_action(prepared.plan, "robbed", robbed, "update", also: ["is the newest and is running"])?
  announce(store, [{...third.row, needs_client: client}, first.row], new_signer(root_seed, 2)?)
  let by_new_key = updates_to(prepared, robbed, "new-key", first, third)?
  installed_generation_proof.remove_machine(robbed)

  let peaks = [by_delta, by_new_client, by_full, by_new_key] |> sort
  InstalledUpdateResult(peak_bytes: peaks[-1], delta_bytes:, full_bytes:)
}
