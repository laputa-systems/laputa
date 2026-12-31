##! Host proof that an installed disk updates over HTTP: by a delta, by the whole release, with the new release's own client, after a power cut at each stage, and within its memory limit.
use system.build as system_build
use system.image
use system.installed_generation_proof
use system.publisher
use system.release_head
use system.signed_head
use system.update_pack

const arch = "x86_64"
const head_name = "stable"
const month = 2592000
const host_in_guest = "10.0.2.2"
const block_bytes = 4096
const settings_mib = 16
const stalled_bytes = 100000
const peak_limit = 256MiB
const peak_marker = "LAPUTA_UPDATE_PEAK "

## The installed disk, the profile build it came from, an XSH that runs the store's server, and how to boot the disk.
export type InstalledUpdateRequest = {plan: installed_generation_proof.InstalledGenerationRequest, built: system_build.ProfileOutputs, checkout: Path, xsh: Path}

## The most memory that one update in the guest took, and how many bytes each kind of update downloaded.
export type InstalledUpdateResult = {peak_bytes: Int, delta_bytes: Int, full_bytes: Int}

type Store = {root: Path, signer: publisher.Signer}
type Release = {files: update_pack.Release, row: release_head.ReleaseRow}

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

proc publish(store: Store, files: update_pack.Release, earlier: List[Release], work: Path) -> Result[Release, Error] {
  let facts = publisher.ReleaseFacts(client: 1, needs_client: 1)
  let bases = [publisher.EarlierRelease(generation: old.row.generation, files: update_pack.Base(root: old.files.root, kernel: old.files.kernel)) for old in earlier]
  let staged = publisher.stage(files, facts, bases, work)?
  publisher.upload(store.root, staged)
  work.remove()
  Release(files:, row: staged.row)
}

proc announce(store: Store, releases: List[release_head.ReleaseRow]) {
  let request = publisher.HeadRequest(name: head_name, arch:, now: time.now() / 1000 - 60, valid_seconds: month)
  let _ = publisher.announce(store.root, request, releases, store.signer)?
}

proc new_signer() -> Result[publisher.Signer, Error] {
  let root_seed = random.secure_bytes(32)?
  let release_seed = random.secure_bytes(32)?
  let statement = signed_head.sign_statement(release_head.repository, 1, signed_head.public_key(release_seed)?, root_seed)?
  publisher.Signer(statement:, release_seed:, roots: [signed_head.public_key(root_seed)?])
}

# The disk with the settings of a machine that follows the store at URL on this host.
proc settings_disk(url: Str, store: Store, work: Path) -> Result[Path, Error] {
  let files = fp"{work}/settings"
  files.mkdir()
  let base = url.replace("127.0.0.1", with: host_in_guest)
  let origins = [{heads: f"{base}/v3/heads/", objects: f"{base}/v3/objects/"}]
  fp"{files}/update.json".write(json.encode({head: head_name, origins, roots: store.signer.roots})?)
  let disk = fp"{work}/settings.qcow2"
  installed_generation_proof.write_directory_disk(files, disk, settings_mib)
  disk
}

# The bytes of objects the store served since the last call.
proc downloaded(store: Store) -> Result[Int, Error] {
  let journal = fp"{store.root}.log"
  let lines = journal.read_lines()?
  journal.write("")
  let names = [line.split(" ")[1].split("/")[-1] for line in lines if line.starts_with("200 /v3/objects/")]
  names |> map { |name| publisher.object_path(store.root, name).metadata()?.size } |> sum()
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

## Publish the installed profile build and two later releases to a store, serve it on loopback, and prove each way to update on copies of the installed disk BASE.
export proc prove_installed_update(request: InstalledUpdateRequest, base: Path) [fs, net, process, env, time, error] -> Result[InstalledUpdateResult, Error] {
  let work = fp"{request.plan.plan.work}/update"
  work.mkdir()
  let store = Store(root: fp"{work}/store", signer: new_signer()?)
  fp"{store.root}.faults".mkdir()
  let first = publish(store, release_files(request.built, work, "first", b"\n")?, [], fp"{work}/staged")?
  let second = publish(store, release_files(request.built, work, "second", b" ")?, [first], fp"{work}/staged")?
  let third = publish(store, release_files(request.built, work, "third", b"\t")?, [second], fp"{work}/staged")?
  announce(store, [second.row, first.row])

  let server = request.checkout / "tests/system/fixtures/static_store.xsh"
  let _server = spawn process.command_argv(request.xsh, [request.xsh, server, "--", store.root], stderr: fp"{store.root}.err")?
  let address = fp"{store.root}.url"
  within 10s { while ! address.exists()? { time.sleep(20ms) } }
  let prepared = {...request, plan: {...request.plan, bundle_disk: settings_disk(address.read_text()?, store, work)?}}

  survives_cuts(prepared, store, base, first, second)
  survives_a_cut_first_boot(prepared, base, first, second)

  # The next release is installed by the second one's client.
  let disk = installed_generation_proof.fork_machine(prepared.plan, base, "deltas")?
  let _ = downloaded(store)?
  let by_delta = updates_to(prepared, disk, "delta", first, second)?
  let delta_bytes = downloaded(store)?
  guard delta_bytes == second.row.deltas[0].pack.size else { fail f"an update by a delta downloaded {delta_bytes} bytes" }
  announce(store, [third.row, second.row])
  let by_new_client = updates_to(prepared, disk, "new-client", second, third)?
  installed_generation_proof.remove_machine(disk)

  let damaged = installed_generation_proof.fork_machine(prepared.plan, base, "damaged")?
  let _ = downloaded(store)?
  let by_full = updates_to(prepared, damaged, "damaged", first, third, "update-from-damage")?
  let full_bytes = downloaded(store)?
  guard full_bytes == (third.row.full |> map .size |> sum()) else { fail f"an update without a base downloaded {full_bytes} bytes" }
  installed_generation_proof.remove_machine(damaged)

  let peaks = [by_delta, by_new_client, by_full] |> sort
  InstalledUpdateResult(peak_bytes: peaks[-1], delta_bytes:, full_bytes:)
}
