##! Update an installed machine made of files from a store on loopback. The caller puts the stand-in `system.installed_disk` before the real one on the module path and runs one scenario in an empty directory that holds `stub.efi` and the store's server.
use pm.distribution
use system.activation
use system.boot_next
use system.efi
use system.installed_activation
use system.installed_loader
use system.publisher
use system.release_head
use pm.signed_head
use system.update_pack
use system.updater

const state = p"state/generations"
const store = p"store"
const now = 1000000
const month = 2592000
const root_bytes = 20MiB
const slot_bytes = 24MiB
const arch = "x86_64"
const shipped_files = ["root/.keep", "opt/.keep", "usr/local/bin/.keep", "usr/lib/laputa-lifecycle/installed-state-boot.xsh"]

type Tools = {xsh: Path, mkfs: Path}
type Published = {row: release_head.ReleaseRow, files: update_pack.Release}

pure seed(fill: Int) -> Result[Bytes, Error] { bytes.from_ints([fill for _ in range(32)]) }

# The release key of EPOCH, named by the root key.
proc signer(epoch: Int = 1) -> Result[publisher.Signer, Error] {
  let release_seed = seed(2 + epoch)?
  let statement = signed_head.sign_statement(distribution.repository, epoch, signed_head.public_key(release_seed)?, seed(1)?)?
  publisher.Signer(statement:, release_seed:, roots: [signed_head.public_key(seed(1)?)?])
}

# The release NAME, as the files a build makes. The first bytes of its root name the directory that the stand-in reads.
proc make_release(name: Str, tools: Tools) -> Result[update_pack.Release, Error] {
  let root = fp"roots/{name}"
  for file in [@shipped_files, efi.efi_stub_path] {
    fp"{root}/{file}".parent().mkdir()
    fp"{root}/{file}".write("")
  }
  fp"{root}/usr/words".write(f"{name} words ".repeat(20000)?)
  let receipt = json.encode({profile: name, state_format: activation.ACTIVATION_STATE_FORMAT})? + "\n"
  fp"{root}/var/lib/laputa".mkdir()
  fp"{root}/var/lib/laputa/generation.json".write(receipt)
  let base = path.absolute(root)?
  p"roots/shipped".write_lines([entry.path.strip_prefix(base)?.display() for entry in fs.walk(base, hidden: true)])

  let built = fp"built/{name}"
  built.mkdir()
  let files = update_pack.Release(root: fp"{built}/root", kernel: fp"{built}/kernel", receipt: fp"{built}/receipt")
  files.root.write(b"")
  files.root.truncate(root_bytes)
  let image = files.root
  let {xsh, mkfs} = tools
  run $xsh $mkfs -- -d $root $image
  let _ = bytes.write_at(files.root, 0, bytes.from_text(f"{name}\n"), create: false)?
  files.kernel.write(f"kernel {name}")
  files.receipt.write(receipt)
  files
}

proc publish(name: Str, tools: Tools, earlier: List[Published], client: Int) -> Result[Published, Error] {
  let files = make_release(name, tools)?
  let bases = [publisher.EarlierRelease(generation: old.row.generation, files: update_pack.Base(root: old.files.root, kernel: old.files.kernel)) for old in earlier]
  let staged = publisher.stage(files, publisher.ReleaseFacts(client:, needs_client: 1), bases, fp"staged-{name}")?
  publisher.upload(store, staged)
  Published(row: staged.row, files:)
}

proc announce(at: Path, releases: List[Published], epoch: Int = 1) {
  let _ = publisher.announce(at, publisher.HeadRequest(name: "stable", arch:, now:, valid_seconds: month), [release.row for release in releases], signer(epoch:)?)?
}

# A head of the first key epoch that the publisher would not make.
proc forge(at: Path, releases: List[Published], serial: Int, expires_at: Int) {
  let label = signed_head.HeadLabel(format: release_head.head_format, repository: distribution.repository, name: "stable", arch:, epoch: 1, serial:, issued_at: now, expires_at:)
  let owner = signer()?
  distribution.head_path(at, "stable", arch).write(signed_head.seal(owner.statement, release_head.payload(label, [release.row for release in releases])?, owner.release_seed)?)
}

proc slot(name: Str) -> Result[installed_activation.Slot, Error] {
  installed_activation.Slot(device: path.absolute(fp"slot-{name}")?, partuuid: f"uuid-{name}", bytes: slot_bytes)
}

proc running(release: Published, in_slot: Str) -> Result[installed_activation.InstalledSystem, Error] {
  p"running".write(f"slot-{in_slot}\n")
  installed_activation.InstalledSystem(
    generation: release.row.generation,
    running: slot(in_slot)?,
    other: slot(if in_slot == "a" { "b" } else { "a" })?,
    esp: p"esp",
    esp_partition: boot_next.LoaderPartition(number: 1, first_sector: 2048, sectors: 98304, partuuid: "11111111-1111-1111-1111-111111111111"),
    state_dir: state,
  )
}

# What the installer leaves: RELEASE in slot a, current, kept and live.
proc install_machine(release: Published) {
  let generation = installed_activation.installed_generation(release.row.receipt.sha256, release.row.kernel.sha256)
  let _ = installed_activation.create_generations_directory(state.parent())?
  let admission = installed_activation.publish_generation(state, generation, release.files.kernel, release.files.root, activation.ACTIVATION_STATE_FORMAT)?
  activation.activation_install(state, generation, activation.AdmissionPolicy(revision: 1, images: [admission]))
  installed_activation.record_slot(state, slot("a")?, generation.id)
  for name in ["a", "b"] {
    slot(name)?.device.write(b"")
    slot(name)?.device.truncate(slot_bytes)
  }
  let _ = bytes.copy_file(release.files.root, slot("a")?.device, dest_offset: 0, create: false)?
  p"variables".mkdir()
  p"esp/EFI/BOOT".mkdir()
  let cmdline = installed_loader.loader_cmdline(installed_loader.LoaderTarget(root_partuuid: "uuid-a", generation: generation.id))
  fp"esp/EFI/BOOT/{installed_loader.live_loader_name}".write(efi.efi_bundle(p"stub.efi".read_bytes()?, release.files.kernel.read_bytes()?, cmdline)?)
}

# The settings of a machine that knows the store and, after it, the copy in `mirror`.
proc config() -> Result[updater.UpdateConfig, Error] {
  let origins = collect {
    for at in [store, p"mirror"] {
      let url = fp"{at}.url".read_text()?
      yield distribution.Origin(heads: f"{url}/v3/heads/", objects: f"{url}/v3/objects/")
    }
  }
  updater.UpdateConfig(head: "stable", origins:, roots: signer()?.roots)
}

# What the server of AT answered since the last call, as "STATUS NAME RANGE".
proc answers(at: Path) -> Result[List[Str], Error] {
  let journal = fp"{at}.log"
  let lines = journal.read_lines()?
  journal.write("")
  [f"{line.split(" ")[0]} {line.split("/")[-1].trim()}" for line in lines]
}

proc spoil(at: Path, sha256: Str, faults: List[Str]) {
  fp"{at}.faults".mkdir()
  fp"{at}.faults/{sha256}".write_lines(faults)
}

proc offered(system: installed_activation.InstalledSystem, wanted: Str = "") -> Result[release_head.ReleaseRow, Error] {
  let offer = updater.check(system, config()?, arch, now + 10, wanted:)?
  guard offer.release != null else { fail f"nothing was offered: {offer.note}" }
  offer.release
}

proc said(system: installed_activation.InstalledSystem) -> Result[Str, Error] {
  match updater.check(system, config()?, arch, now + 10) {
    Ok(offer) => if offer.release == null { offer.note } else { "offered" }
    Err(problem) => problem.message
  }
}

# RELEASE is pending, whole in slot b and kept, and nothing of the download stayed.
proc require_started(release: Published) {
  let id = release.row.generation
  assert activation.activation_status(state)?.pending?.id == id
  assert installed_activation.slot_generation(state, slot("b")?)? == id
  assert bytes.read_at(slot("b")?.device, 0, root_bytes)?.sha256() == hash.sha256(release.files.root)?
  assert hash.sha256(fp"{state}/images/{id}/disk")? == hash.sha256(release.files.root)?
  assert hash.sha256(fp"{state}/images/{id}/kernel")? == hash.sha256(release.files.kernel)?
  assert [entry.name for entry in fs.children(updater.update_directory(state))? if entry.name not in ["accepted", "attempted.json", "objects"]] == []
  assert [entry.name for entry in fs.children(fp"{updater.update_directory(state)}/objects")?] == []
}

proc require_nothing_changed() {
  assert activation.activation_status(state)?.pending == null
  assert installed_activation.slot_generation(state, slot("b")?)? == null
}

proc updates(first: Published, second: Published) {
  let machine = running(first, "a")?
  let release = offered(machine)?
  assert release.generation == second.row.generation
  assert offered(machine)? == release
  assert answers(store)? == ["200 stable-x86_64", "200 stable-x86_64"]

  assert updater.install(machine, config()?, release)? == release.generation
  assert answers(store)? == [f"200 {second.row.deltas[0].pack.sha256}"], "an update takes one download"
  require_started(second)
  assert updater.install(machine, config()?, release)? == release.generation, "running it again finishes the work"
  assert answers(store)? == []

  # It did not stay: the machine runs the first one again, and is not offered the same release until someone names it.
  p"variables/BootNext-8be4df61-93ca-11d2-aa0d-00e098032b8c".remove()
  let _ = installed_activation.settle_boot(running(second, "b")?)?
  let _ = installed_activation.settle_boot(running(first, "a")?)?
  assert activation.activation_status(state)?.pending == null
  let back = running(first, "a")?
  assert "did not stay" in said(back)?
  let again = offered(back, wanted: release.generation)?
  let _ = answers(store)?
  let _ = updater.install(back, config()?, again)?
  let _ = installed_activation.settle_boot(running(second, "b")?)?
  let _ = installed_activation.confirm_running(running(second, "b")?)?
  assert "is the newest and is running" in said(running(second, "b")?)?
}

proc goes_on_after_faults(first: Published, second: Published) {
  let machine = running(first, "a")?
  let release = offered(machine)?
  let pack = release.deltas[0].pack
  let _ = answers(store)?
  spoil(store, pack.sha256, ["status 503", "cut 100"])
  let _ = updater.install(machine, config()?, release)?
  assert answers(store)? == [f"503 {pack.sha256}", f"200 {pack.sha256}", f"206 {pack.sha256} bytes=100-"]
  assert answers(p"mirror")? == []
  require_started(second)
}

proc takes_the_second_copy(first: Published, second: Published) {
  let machine = running(first, "a")?
  let release = offered(machine)?
  let pack = release.deltas[0].pack
  let _ = answers(store)?
  spoil(store, pack.sha256, ["damage"])
  let _ = updater.install(machine, config()?, release)?
  assert answers(store)? == [f"200 {pack.sha256}"]
  assert answers(p"mirror")? == [f"200 {pack.sha256}"]
  require_started(second)
}

# What an earlier run left is used, and is thrown away when it is damaged or the server does not go on with it.
proc goes_on_after_an_interruption(first: Published, second: Published) {
  let machine = running(first, "a")?
  let release = offered(machine)?
  let pack = release.deltas[0].pack
  let data = distribution.object_path(store, pack.sha256).read_bytes()?
  let part = fp"{updater.update_directory(state)}/objects/{pack.sha256}.part"
  let _ = answers(store)?
  for left in [data[0..500], bytes.zero(500)?] {
    part.parent().mkdir()
    part.write(left)
    let file = distribution.fetch_object(config()?.origins, pack, part.parent())?
    assert hash.sha256(file)?.hex() == pack.sha256
    file.remove()
  }
  assert answers(store)? == [f"206 {pack.sha256} bytes=500-", f"206 {pack.sha256} bytes=500-", f"200 {pack.sha256}"]
  part.write(data[0..500])
  spoil(store, pack.sha256, ["whole"])
  let _ = updater.install(machine, config()?, release)?
  assert answers(store)? == [f"200 {pack.sha256} bytes=500-"]
  require_started(second)
}

proc takes_the_whole_release(first: Published, second: Published) {
  let machine = running(first, "a")?
  let release = offered(machine)?
  for at in [store, p"mirror"] { distribution.object_path(at, release.deltas[0].pack.sha256).remove() }
  let _ = answers(store)?
  let _ = updater.install(machine, config()?, release)?
  assert answers(store)? == [f"404 {release.deltas[0].pack.sha256}", f"200 {release.full[0].sha256}"]
  require_started(second)
}

proc does_not_start_from_a_damaged_image(first: Published, second: Published) {
  let machine = running(first, "a")?
  let release = offered(machine)?
  fp"{state}/images/{first.row.generation}/disk".write("damaged")
  let _ = answers(store)?
  let _ = updater.install(machine, config()?, release)?
  assert answers(store)? == [f"200 {release.full[0].sha256}"]
  require_started(second)
}

# A copy of the store that stands still, one that an attacker rolled back, and one that serves nonsense.
proc old_heads_change_nothing(first: Published, second: Published) {
  let machine = running(first, "a")?
  let head = distribution.head_path(store, "stable", arch)
  let mirrored = distribution.head_path(p"mirror", "stable", arch)
  let old = head.read_bytes()?
  announce(store, [second, first])
  assert said(machine)? == "offered"

  head.write(old)
  assert "only an older head" in said(machine)?
  mirrored.write("nonsense")
  assert "only an older head" in said(machine)?
  head.remove()
  assert "no copy of the release head can be used" in said(machine)?
  require_nothing_changed()
  assert [entry.name for entry in fs.children(updater.update_directory(state))?] == ["accepted"]
}

# The first copy answers with an expired head and has lost its objects.
proc goes_on_without_the_first_copy(first: Published, second: Published) {
  let machine = running(first, "a")?
  forge(store, [second, first], 1, now + 5)
  p"store/v3/objects".remove()
  let release = offered(machine)?
  let _ = updater.install(machine, config()?, release)?
  assert [line for line in answers(p"mirror")? if line.starts_with("200 ")].len() == 2
  require_started(second)
}

proc a_new_key_ends_a_theft(first: Published, second: Published) {
  let machine = running(first, "a")?
  for at in [store, p"mirror"] { forge(at, [first], 9223372036854775807, now + month) }
  assert "is the newest and is running" in said(machine)?
  announce(store, [second, first], epoch: 2)
  let release = offered(machine)?
  # The mirror still has the thief's head, which no longer counts.
  distribution.head_path(store, "stable", arch).remove()
  assert "only an older head" in said(machine)?
  let _ = updater.install(machine, config()?, release)?
  require_started(second)
}

# The newest release needs a newer client, and the one before it brings that client.
proc goes_through_the_release_between(first: Published, second: Published) {
  let machine = running(first, "a")?
  assert second.row.client == updater.client_version + 1
  let newest = Published(row: {...first.row, generation: "f".repeat(64)?, client: updater.client_version + 1, needs_client: updater.client_version + 1}, files: first.files)
  announce(store, [newest, second, first])
  let release = offered(machine)?
  assert release.generation == second.row.generation
  match updater.check(machine, config()?, arch, now + 10, wanted: newest.row.generation) {
    Ok(_) => fail "a release for a newer client was offered"
    Err(problem) => assert "client or state cannot use" in problem.message, problem.message
  }
  let _ = updater.install(machine, config()?, release)?
  let _ = installed_activation.settle_boot(running(second, "b")?)?
  let _ = installed_activation.confirm_running(running(second, "b")?)?
  assert "cannot use the newer generation" in said(running(second, "b")?)?
}

proc a_release_that_never_ran_stays_on_offer(first: Published, second: Published) {
  let machine = running(first, "a")?
  let release = offered(machine)?
  p"slot-b.corrupt".write("")
  assert updater.install(machine, config()?, release) is Err(_)
  p"slot-b.corrupt".remove()
  let again = offered(machine)?
  let _ = answers(store)?
  let _ = updater.install(machine, config()?, again)?
  assert answers(store)? == []
  require_started(second)
}

# Damage on the state filesystem costs a download, or stops with the name of the file.
proc damaged_state_is_replaced_or_named(first: Published, second: Published) {
  let machine = running(first, "a")?
  let release = offered(machine)?
  let directory = updater.update_directory(state)
  fp"{directory}/attempted.json".write("")
  assert offered(machine)? == release
  let accepted = fp"{directory}/accepted/stable-x86_64.json"
  let sound = accepted.read_bytes()?
  accepted.write("")
  assert f"{accepted}" in said(machine)?
  accepted.write(sound)

  let pack = release.deltas[0].pack
  fp"{directory}/objects".mkdir()
  fp"{directory}/objects/{pack.sha256}".write("rotten")
  let _ = answers(store)?
  let _ = updater.install(machine, config()?, release)?
  assert answers(store)? == [f"200 {pack.sha256}"]
  require_started(second)
}

# What the first copy left does not count against the second one.
proc a_bad_start_does_not_spoil_the_next_copy(first: Published, second: Published) {
  let machine = running(first, "a")?
  let pack = offered(machine)?.deltas[0].pack
  p"downloads".mkdir()
  let _ = answers(store)?
  spoil(store, pack.sha256, ["zeros 100", "status 404"])
  spoil(p"mirror", pack.sha256, ["status 503"])
  let _ = distribution.fetch_object(config()?.origins, pack, p"downloads")?
  assert answers(p"mirror")? == [f"503 {pack.sha256} bytes=100-", f"206 {pack.sha256} bytes=100-", f"200 {pack.sha256}"]
}

proc downloaded_parts_need_no_more_room(first: Published, second: Published) {
  let machine = running(first, "a")?
  let release = offered(machine)?
  let full = release.full[0]
  let objects = fp"{updater.update_directory(state)}/objects"
  objects.mkdir()
  let _ = distribution.fetch_object(config()?.origins, full, objects)?
  p"free".write(f"{full.size + release.root.size + release.kernel.size + 64MiB}")
  let _ = updater.install(machine, config()?, release)?
  require_started(second)
}

proc without_a_network_nothing_is_refused(first: Published) {
  let nowhere = distribution.Origin(heads: "http://127.0.0.1:1/", objects: "http://127.0.0.1:1/")
  let checked = updater.check(running(first, "a")?, {...config()?, origins: [nowhere, nowhere]}, arch, now + 10, tries: 1)
  assert checked is Err(distribution.UpdateError.Unreachable)
}

proc refusals_come_before_the_download(first: Published, second: Published) {
  let machine = running(first, "a")?
  let release = offered(machine)?
  let _ = answers(store)?
  p"free".write(f"{80MiB}")
  match updater.install(machine, config()?, release) {
    Ok(_) => fail "an update without room went on"
    Err(problem) => assert "MiB free and this update needs" in problem.message, problem.message
  }
  p"free".remove()
  fp"roots/first/root/notes".write("mine")
  match updater.install(machine, config()?, release) {
    Ok(_) => fail "an update left files behind"
    Err(problem) => assert "/root/notes" in problem.message, problem.message
  }
  assert answers(store)? == []
  require_nothing_changed()
}

proc main(scenario: Str, checkout: Path, xsh: Path) [fs, net, process, time, io, error] {
  let tools = Tools(xsh:, mkfs: checkout / "packages/laputa-fs/files/mkfs.ext4.xsh")
  let first = publish("first", tools, [], 1)?
  let second = publish("second", tools, [first], if scenario == "between" { updater.client_version + 1 } else { 1 })?
  announce(store, [second, first])
  let base = path.absolute(store)?
  for entry in fs.walk(base)? {
    fs.install(entry.path, p"mirror" / entry.path.strip_prefix(base)?, 0o644, parents: true) when entry.kind == "file"
  }
  install_machine(first)
  let server = checkout / "tests/system/fixtures/static_store.xsh"
  let _store_server = spawn process.command_argv(xsh, [xsh, server, "--", store], stderr: p"store.err")?
  let _mirror_server = spawn process.command_argv(xsh, [xsh, server, "--", "mirror"], stderr: p"mirror.err")?
  within 10s { while ! (p"store.url".exists()? and p"mirror.url".exists()?) { time.sleep(20ms) } }

  match scenario {
    "updates" => updates(first, second)
    "faults" => goes_on_after_faults(first, second)
    "second-copy" => takes_the_second_copy(first, second)
    "interrupted" => goes_on_after_an_interruption(first, second)
    "whole-release" => takes_the_whole_release(first, second)
    "damaged-image" => does_not_start_from_a_damaged_image(first, second)
    "old-heads" => old_heads_change_nothing(first, second)
    "refusals" => refusals_come_before_the_download(first, second)
    "without-first-copy" => goes_on_without_the_first_copy(first, second)
    "theft" => a_new_key_ends_a_theft(first, second)
    "between" => goes_through_the_release_between(first, second)
    "never-ran" => a_release_that_never_ran_stays_on_offer(first, second)
    "damaged-state" => damaged_state_is_replaced_or_named(first, second)
    "bad-start" => a_bad_start_does_not_spoil_the_next_copy(first, second)
    "room" => downloaded_parts_need_no_more_room(first, second)
    "offline" => without_a_network_nothing_is_refused(first)
    else => fail f"unknown scenario {scenario}"
  }
}
