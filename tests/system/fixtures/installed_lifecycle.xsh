##! Drive the installed generation operations over files. The caller puts the stand-in `system.installed_disk` before the real one on the module path and runs one scenario in an empty directory that holds `stub.efi`.
use system.activation
use system.boot_next
use system.container_output
use system.efi
use system.image
use system.installed_activation
use system.installed_loader

const state = p"state/generations"
const esp = p"esp"
const slot_bytes = 1MiB

proc boot_directory() -> Path { fp"{esp}/EFI/BOOT" }

proc slot(name: Str) -> Result[installed_activation.Slot, Error] {
  installed_activation.Slot(device: path.absolute(fp"slot-{name}")?, partuuid: f"uuid-{name}", bytes: slot_bytes)
}

proc running(id: Str, in_slot: Str) -> Result[installed_activation.InstalledSystem, Error] {
  installed_activation.InstalledSystem(
    generation: id,
    running: slot(in_slot)?,
    other: slot(if in_slot == "a" { "b" } else { "a" })?,
    esp:,
    esp_partition: boot_next.LoaderPartition(number: 1, first_sector: 2048, sectors: 98304, partuuid: "11111111-1111-1111-1111-111111111111"),
    state_dir: state,
  )
}

proc receipt(name: Str) -> Result[activation.GenerationReceipt, Error] {
  installed_activation.installed_generation(hash.sha256(fp"bundle-{name}/generation.json")?.hex(), hash.sha256(fp"bundle-{name}/vmlinuz")?.hex())
}

proc root_image(name: Str) -> Result[Bytes, Error] {
  let label = bytes.from_text(f"{name}\n")
  bytes.concat([label, bytes.zero(32KiB - label.len())?, b"root data", bytes.zero(32KiB - 9)?])
}

# A profile bundle and the directory its root filesystem stands for.
proc make_bundle(name: Str) {
  let bundle = fp"bundle-{name}"
  bundle.mkdir()
  fp"{bundle}/generation.json".write(f"receipt {name}\n")
  fp"{bundle}/vmlinuz".write(f"kernel {name}")
  let rootfs = fp"rootfs-{name}"
  rootfs.write(root_image(name)?)
  image.write_disk(rootfs, fp"{bundle}/disk.img")
  container_output.write_bundle_sums(
    fp"{bundle}/{installed_activation.bundle_sums_name}",
    [container_output.BundleFile(name: item, source: fp"{bundle}/{item}") for item in installed_activation.bundle_file_names],
  )

  let root = fp"roots/{name}"
  for needed in ["var/lib/laputa/generation.json", "usr/lib/laputa-lifecycle/installed-state-boot.xsh", efi.efi_stub_path] {
    fp"{root}/{needed}".parent().mkdir()
    fp"{root}/{needed}".write(f"receipt {name}\n")
  }
}

# What the installer leaves: generation a in slot a, current, retained, and live.
proc install() {
  for name in ["a", "b", "c"] { make_bundle(name) }
  let _ = installed_activation.create_generations_directory(state.parent())?
  let first = receipt("a")?
  let admission = installed_activation.publish_generation(state, first, p"bundle-a/vmlinuz", p"rootfs-a")?
  activation.activation_install(state, first, activation.AdmissionPolicy(revision: 1, images: [admission]))
  installed_activation.record_slot(state, slot("a")?, first.id)
  for name in ["a", "b"] { slot(name)?.device.write(bytes.zero(slot_bytes)?) }
  let _ = bytes.write_at(slot("a")?.device, 0, root_image("a")?, create: false)?
  p"variables".mkdir()
  boot_directory().mkdir()
  let cmdline = installed_loader.loader_cmdline(installed_loader.LoaderTarget(root_partuuid: "uuid-a", generation: first.id))
  fp"{boot_directory()}/{installed_loader.live_loader_name}".write(efi.efi_bundle(p"stub.efi".read_bytes()?, p"bundle-a/vmlinuz".read_bytes()?, cmdline)?)
}

proc require_loader(file: Str, name: Str) {
  let contents = installed_loader.loader_contents(boot_directory(), file)?
  assert contents.target.generation == receipt(name)?.id, f"{file} does not name {name}"
  assert contents.target.root_partuuid == f"uuid-{name}", f"{file} names {contents.target.root_partuuid}"
  assert contents.kernel_sha256 == receipt(name)?.kernel
}

proc require_live(name: Str) {
  require_loader(installed_loader.live_loader_name, name)
}

proc boot_next_variable() -> Path { p"variables/BootNext-8be4df61-93ca-11d2-aa0d-00e098032b8c" }

# Power on: the firmware starts the entry BootNext names and forgets BootNext, or starts the live loader. The loader it starts has to be NAME's.
proc require_boots(name: Str) {
  let request = boot_next_variable()
  if request.exists()? {
    let number = request.read_bytes()?
    assert number == b"\x07\x00\x00\x00\x80\x00", "BootNext names another entry"
    request.remove()
    let option = p"variables/Boot0080-8be4df61-93ca-11d2-aa0d-00e098032b8c".read_bytes()?
    assert option[..8] == b"\x07\x00\x00\x00\x01\x00\x00\x00"
    require_loader(installed_loader.next_loader_name, name)
  } else {
    require_live(name)
  }
}

proc record() -> Result[activation.ActivationRecord, Error] {
  activation.activation_status(state)
}

proc activate(name: Str) -> Result[Str, Error] {
  installed_activation.activate_bundle(running(receipt("a")?.id, "a")?, fp"bundle-{name}")
}

proc require_refused(outcome: Result[Str, Error], reason: Str) {
  match outcome {
    Ok(_) => fail f"accepted, though {reason}"
    Err(problem) => assert reason in problem.message, problem.message
  }
}

proc require_untouched() {
  assert record()?.pending == null
  assert installed_activation.slot_generation(state, slot("b")?)? == null, "an incomplete slot is recorded as complete"
  require_live("a")
}

proc damage_images() {
  for name in ["a", "b"] {
    for item in ["disk", "kernel"] { fp"{state}/images/{receipt(name)?.id}/{item}".write("damaged") }
  }
}

proc settle(name: Str) -> Result[installed_activation.BootSettled, Error] {
  installed_activation.settle_boot(running(receipt(name)?.id, name)?)
}

proc require_settled(name: Str) {
  assert settle(name)? == installed_activation.BootSettled(reboot: false, notices: [])
}

# The current generation a runs again and gives b up for REASON.
proc require_given_up(reason: Str) {
  let settled = settle("a")?
  assert ! settled.reboot
  assert settled.notices == [f"LAPUTA_GENERATION_FELL_BACK {receipt("a")?.id}", f"LAPUTA_GENERATION_NOTICE {reason}"], settled.notices.join("; ")
  assert record()?.pending == null
  assert record()?.current == receipt("a")?
  assert ! boot_next_variable().exists()?
  require_live("a")
  require_settled("a")
}

proc activates() {
  let second = receipt("b")?
  assert activate("b")? == second.id
  assert record()?.pending == second
  assert installed_activation.slot_generation(state, slot("b")?)? == second.id
  assert bytes.read_at(slot("b")?.device, 0, 64KiB)? == root_image("b")?
  assert p"slot-b.grown".exists()?
  require_live("a")
  assert activate("b")? == second.id, "running it again finishes the work"
  require_live("a")

  require_boots("b")
  assert settle("b")?.reboot == false
  assert installed_activation.confirm_running(running(second.id, "b")?)? == second.id
  assert record()?.current == second
  require_boots("b")
  require_loader(installed_loader.previous_loader_name, "a")
  assert installed_activation.confirm_running(running(second.id, "b")?)? == second.id, "confirming again changes nothing"
  require_loader(installed_loader.previous_loader_name, "a")
  require_settled("b")

  assert installed_activation.roll_back(running(second.id, "b")?)? == receipt("a")?.id
  assert installed_activation.roll_back(running(second.id, "b")?)? == receipt("a")?.id, "running it again finishes the work"
  assert record()?.pending == receipt("a")?
  require_live("b")
  require_boots("a")
  assert settle("a")?.reboot == false
  let _ = installed_activation.confirm_running(running(receipt("a")?.id, "a")?)?
  require_boots("a")
  require_settled("a")
}

proc private_lock() {
  assert state.metadata()?.mode % 512 == 0o700
  assert fp"{state}/{activation.ACTIVATION_LOCK_NAME}".metadata()?.mode % 512 == 0o600
}

proc damaged_bundle() {
  for name in installed_activation.bundle_file_names {
    let file = fp"bundle-b/{name}"
    let whole = file.read_bytes()?
    let offset = if name == "disk.img" { 1MiB + 32KiB } else { 0 }
    let _ = bytes.write_at(file, offset, b"X", create: false)?
    require_refused(activate("b"), f"{name} is damaged")
    require_untouched()
    file.write(whole)
  }

  p"bundle-b/SHA256SUMS".remove()
  require_refused(activate("b"), "has no SHA256SUMS")
  require_untouched()
}

proc damaged_slot() {
  p"slot-b.corrupt".write("")
  require_refused(activate("b"), "does not read back")
  require_untouched()
  p"slot-b.corrupt".remove()
  p"slot-b.unsound".write("")
  require_refused(activate("b"), "unsound")
  require_untouched()
  p"slot-b.unsound".remove()
  let _ = activate("b")?
  require_boots("b")
}

proc confirm_b() {
  let _ = activate("b")?
  require_boots("b")
  let _ = settle("b")?
  let _ = installed_activation.confirm_running(running(receipt("b")?.id, "b")?)?
}

proc live_slot_is_not_overwritten() {
  confirm_b()
  fp"{state}/slots/uuid-b".remove()
  let before = p"slot-b".read_bytes()?
  require_refused(activate("c"), "is current and not running")
  assert p"slot-b".read_bytes()? == before
  require_live("b")
}

proc candidate_dies_early() {
  for _ in range(2) {
    let _ = activate("b")?
    require_boots("b")
    require_boots("a")
    require_given_up(f"generation {receipt("b")?.id} did not reach its early userspace")
    assert record()?.failure == null
  }
}

proc fallback_without_images() {
  let _ = activate("b")?
  require_boots("b")
  damage_images()
  assert settle("b")?.reboot == false
  assert record()?.boot_attempts == 1, "a damaged image stopped the count"
  require_boots("a")
  require_given_up(f"generation {receipt("b")?.id} was not confirmed")
  assert record()?.failure == activation.ActivationFailure(receipt("b")?, 1)
}

proc variables_ignored() {
  let _ = activate("b")?
  require_given_up(f"the firmware did not start generation {receipt("b")?.id} although BootNext asked for it")
  let _ = activate("b")?
  require_boots("b")
}

proc variables_lost() {
  let _ = activate("b")?
  for entry in fs.children(p"variables")? { entry.path.remove() }
  require_given_up(f"the firmware lost the boot entry of generation {receipt("b")?.id}; it does not keep its variables")
  let lost = "this firmware lost the boot entry of an earlier activation"
  for _ in range(2) {
    require_refused(activate("b"), lost)
    assert record()?.pending == null
    assert ! boot_next_variable().exists()?
  }

  let doubt = fp"{state}/boot-entry-lost"
  doubt.write("an earlier boot\n")
  for entry in fs.children(p"variables")? { entry.path.remove() }
  require_refused(activate("b"), lost)
  doubt.write("an earlier boot\n")
  let _ = activate("b")?
  assert ! doubt.exists()?
  require_boots("b")
}

proc variables_absent() {
  p"variables.absent".write("")
  require_refused(activate("b"), "offers no variables")
  require_untouched()
}

proc confirm_interrupted() {
  let _ = activate("b")?
  require_boots("b")
  let _ = settle("b")?
  activation.activation_confirm_health(state, receipt("b")?.id)
  require_boots("a")
  let settled = settle("a")?
  assert settled == installed_activation.BootSettled(reboot: true, notices: [f"LAPUTA_GENERATION_RESTORED {receipt("b")?.id}"])
  require_boots("b")
  require_settled("b")
}

proc confirm_needs_the_started_loader() {
  let _ = activate("b")?
  require_boots("b")
  let _ = settle("b")?
  fp"{boot_directory()}/{installed_loader.next_loader_name}".remove()
  require_refused(installed_activation.confirm_running(running(receipt("b")?.id, "b")?), "the ESP has no NEXT.EFI")
  assert record()?.current == receipt("a")?
  require_boots("a")
}

proc uncounted_boot() {
  let _ = activate("b")?
  require_boots("b")
  state.chmod(0o500)
  let candidate = settle("b")
  let returned = settle("a")
  state.chmod(0o700)
  assert candidate?.reboot, "a boot that was not counted goes on"
  assert candidate?.notices[0].starts_with("LAPUTA_GENERATION_UNCOUNTED ")
  assert ! returned?.reboot, "a full state filesystem keeps the current generation from booting"
  assert returned?.notices[-1].starts_with("LAPUTA_GENERATION_UNRECORDED ")
  require_boots("a")
  assert record()?.boot_attempts == 0
}

proc rollback_interrupted() {
  let none = "no earlier generation is retained"
  require_refused(installed_activation.roll_back(running(receipt("a")?.id, "a")?), none)
  let _ = activate("b")?
  assert installed_activation.roll_back(running(receipt("a")?.id, "a")?)? == receipt("a")?.id
  require_boots("a")
  require_settled("a")

  let _ = activate("b")?
  require_boots("b")
  let _ = settle("b")?
  for _ in range(2) {
    assert installed_activation.roll_back(running(receipt("b")?.id, "b")?)? == receipt("a")?.id
    require_live("a")
  }
  require_boots("a")
  require_settled("a")
  require_refused(installed_activation.roll_back(running(receipt("a")?.id, "a")?), none)
}

proc one_operation_at_a_time() {
  let _ = activate("b")?
  let before = record()?
  let second = running(before.pending?.id ?? "", "b")?
  let held = fs.lock(state)?
  let busy = "another laputa-generation command is running"
  require_refused(activate("b"), busy)
  require_refused(installed_activation.roll_back(second), busy)
  require_refused(installed_activation.confirm_running(second), busy)
  assert installed_activation.settle_boot(second) is Err(_)
  assert record()? == before
  require_live("a")
  fs.unlock(held)
  assert installed_activation.roll_back(second)? == receipt("a")?.id
}

proc main(...argv: List[Str]) [fs, process, time, error] {
  install()
  match argv[0] {
    "activates" => activates()
    "private-lock" => private_lock()
    "damaged-bundle" => damaged_bundle()
    "damaged-slot" => damaged_slot()
    "live-slot" => live_slot_is_not_overwritten()
    "candidate-dies-early" => candidate_dies_early()
    "fallback-without-images" => fallback_without_images()
    "variables-ignored" => variables_ignored()
    "variables-lost" => variables_lost()
    "variables-absent" => variables_absent()
    "confirm-interrupted" => confirm_interrupted()
    "confirm-needs-the-started-loader" => confirm_needs_the_started_loader()
    "uncounted-boot" => uncounted_boot()
    "rollback-interrupted" => rollback_interrupted()
    "one-operation" => one_operation_at_a_time()
    else => fail f"unknown scenario {argv[0]}"
  }
}
