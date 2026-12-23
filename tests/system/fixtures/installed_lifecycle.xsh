##! Drive the installed generation operations over files. The caller puts the stand-in `system.installed_disk` before the real one on the module path and runs one scenario in an empty directory that holds `stub.efi`.
use system.activation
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
  boot_directory().mkdir()
  let cmdline = installed_loader.loader_cmdline(installed_loader.LoaderTarget(root_partuuid: "uuid-a", generation: first.id))
  fp"{boot_directory()}/{installed_loader.live_loader_name}".write(efi.efi_bundle(p"stub.efi".read_bytes()?, p"bundle-a/vmlinuz".read_bytes()?, cmdline)?)
}

proc live() -> Result[installed_loader.LoaderTarget, Error] {
  installed_loader.live_loader_target(boot_directory())
}

proc require_live(name: Str) {
  let target = live()?
  assert target.generation == receipt(name)?.id, f"the live loader does not name {name}"
  assert target.root_partuuid == f"uuid-{name}", f"the live loader names {target.root_partuuid}"
  let bundle = fp"{boot_directory()}/{installed_loader.live_loader_name}".read_bytes()?
  assert efi.efi_bundle_kernel(bundle)? == fp"bundle-{name}/vmlinuz".read_bytes()?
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

proc activates() {
  let second = receipt("b")?
  assert activate("b")? == second.id
  require_live("b")
  assert record()?.pending == second
  assert installed_activation.slot_generation(state, slot("b")?)? == second.id
  assert bytes.read_at(slot("b")?.device, 0, 64KiB)? == root_image("b")?
  assert p"slot-b.grown".exists()?
  assert activate("b")? == second.id, "running it again finishes the work"

  assert settle("b")?.reboot == false
  assert installed_activation.confirm_running(running(second.id, "b")?)? == second.id
  assert record()?.current == second

  assert installed_activation.roll_back(running(second.id, "b")?)? == receipt("a")?.id
  require_live("a")
  assert record()?.pending == receipt("a")?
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
  require_live("b")
}

proc live_slot_is_not_overwritten() {
  let _ = activate("b")?
  activation.activation_abandon(state)
  fp"{state}/slots/uuid-b".remove()
  let before = p"slot-b".read_bytes()?
  require_refused(activate("c"), "which this would overwrite")
  assert p"slot-b".read_bytes()? == before
}

proc fallback_without_images() {
  let _ = activate("b")?
  damage_images()
  for attempt in [1, 2] {
    assert settle("b")?.reboot == false
    assert record()?.boot_attempts == attempt, "a damaged image stopped the count"
  }

  let third = settle("b")?
  assert third.reboot
  assert third.notices == [f"LAPUTA_GENERATION_FELL_BACK {receipt("a")?.id}"]
  require_live("a")
  assert record()?.current == receipt("a")?
  assert settle("a")? == installed_activation.BootSettled(reboot: false, notices: [])
}

proc fallback_interrupted() {
  let _ = activate("b")?
  for _ in range(3) { let _ = activation.activation_count_boot(state)? }
  assert record()?.pending == null
  require_live("b")
  let settled = settle("b")?
  assert settled.reboot
  assert settled.notices == [f"LAPUTA_GENERATION_RESTORED {receipt("a")?.id}"]
  require_live("a")
}

proc uncounted_boot() {
  let _ = activate("b")?
  state.chmod(0o500)
  let settled = settle("b")
  state.chmod(0o700)
  assert settled?.reboot, "a boot that was not counted goes on"
  assert settled?.notices[0].starts_with("LAPUTA_GENERATION_UNCOUNTED ")
  require_live("a")
  assert record()?.boot_attempts == 0
}

proc rollback_interrupted() {
  require_refused(installed_activation.roll_back(running(receipt("a")?.id, "a")?), "no earlier generation is retained")
  let _ = activate("b")?
  activation.activation_abandon(state)
  require_live("b")
  for name in ["b", "a"] {
    assert installed_activation.roll_back(running(receipt(name)?.id, name)?)? == receipt("a")?.id
    require_live("a")
  }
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
  require_live("b")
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
    "fallback-without-images" => fallback_without_images()
    "fallback-interrupted" => fallback_interrupted()
    "uncounted-boot" => uncounted_boot()
    "rollback-interrupted" => rollback_interrupted()
    "one-operation" => one_operation_at_a_time()
    else => fail f"unknown scenario {argv[0]}"
  }
}
