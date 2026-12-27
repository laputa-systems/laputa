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
const shipped_files = ["root/.keep", "opt/.keep", "usr/local/bin/.keep", "usr/share/tool/settings"]
const other_format = "laputa-maintained-state-2"

proc boot_directory() -> Path { fp"{esp}/EFI/BOOT" }

proc slot(name: Str) -> Result[installed_activation.Slot, Error] {
  installed_activation.Slot(device: path.absolute(fp"slot-{name}")?, partuuid: f"uuid-{name}", bytes: slot_bytes)
}

proc running(id: Str, in_slot: Str) -> Result[installed_activation.InstalledSystem, Error] {
  p"running".write(f"slot-{in_slot}\n")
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

# Give bundle NAME and its root the generation receipt TEXT, with sums that match it.
proc write_receipt(name: Str, text: Str) {
  let bundle = fp"bundle-{name}"
  for file in [fp"{bundle}/generation.json", fp"roots/{name}/var/lib/laputa/generation.json"] { file.write(text) }
  container_output.write_bundle_sums(
    fp"{bundle}/{installed_activation.bundle_sums_name}",
    [container_output.BundleFile(name: item, source: fp"{bundle}/{item}") for item in installed_activation.bundle_file_names],
  )
}

proc receipt_text(name: Str, state_format: Str) -> Result[Str, Error] {
  json.encode({profile: name, state_format})? + "\n"
}

# A profile bundle and the directory its root filesystem stands for.
proc make_bundle(name: Str) {
  let bundle = fp"bundle-{name}"
  bundle.mkdir()
  fp"{bundle}/vmlinuz".write(f"kernel {name}")
  let rootfs = fp"rootfs-{name}"
  rootfs.write(root_image(name)?)
  image.write_disk(rootfs, fp"{bundle}/disk.img")

  let root = fp"roots/{name}"
  for needed in [@shipped_files, "var/lib/laputa/generation.json", "usr/lib/laputa-lifecycle/installed-state-boot.xsh", efi.efi_stub_path] {
    fp"{root}/{needed}".parent().mkdir()
    fp"{root}/{needed}".write("")
  }
  write_receipt(name, receipt_text(name, activation.ACTIVATION_STATE_FORMAT)?)
  let base = path.absolute(root)?
  p"roots/shipped".write_lines([entry.path.strip_prefix(base)?.display() for entry in fs.walk(base, hidden: true)])
}

# The digest of every file an activation can write: the record, the images, the slots, the ESP, and the firmware variables.
proc disk_contents() -> Result[Map[Str], Error] {
  var contents: Map[Str] = {}
  for tree in [p"state", esp, p"variables"] {
    for entry in fs.walk(tree, hidden: true)? {
      contents[entry.path.display()] = if entry.kind == "file" { hash.sha256(entry.path)?.hex() } else { entry.kind }
    }
  }
  for name in ["a", "b"] { contents[f"slot-{name}"] = hash.sha256(slot(name)?.device)?.hex() }
  contents
}

# What the installer leaves: generation a in slot a, current, retained, and live.
proc install() {
  for name in ["a", "b", "c"] { make_bundle(name) }
  let _ = installed_activation.create_generations_directory(state.parent())?
  let first = receipt("a")?
  let admission = installed_activation.publish_generation(state, first, p"bundle-a/vmlinuz", p"rootfs-a", activation.ACTIVATION_STATE_FORMAT)?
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
  assert installed_activation.next_boot_text(running(second.id, "b")?, receipt("a")?.id)? == f"generation {receipt("a")?.id} boots next, once; run laputa-generation confirm there to keep it"
  assert record()?.pending == receipt("a")?
  require_live("b")
  require_boots("a")
  assert settle("a")?.reboot == false
  let _ = installed_activation.confirm_running(running(receipt("a")?.id, "a")?)?
  require_boots("a")
  require_settled("a")
}

proc save_files(name: Str) {
  for file in ["root/.ssh/authorized_keys", "root/notes", "opt/tool/bin/tool", "usr/share/tool/settings", "home/mine", "tmp/scratch", ".cache/xsh/entry", "root/.cache/entry"] {
    let target = fp"roots/{name}/{file}"
    target.parent().mkdir()
    target.write(f"changed in {name}\n")
  }
  fp"roots/{name}/opt/link".symlink(to: p"tool/bin")
  fp"roots/{name}/opt/dangling".symlink(to: p"nowhere")
  fp"roots/{name}/root/.ssh".chmod(0o700)
  fp"roots/{name}/mnt/backup".mkdir()
}

const saved_names = ["/root/.ssh", "/root/notes", "/opt/tool", "/opt/link", "/opt/dangling", "/usr/share/tool/settings", "/mnt"]

pure copies(name: Str) -> Path { fp"state/var/laputa-saved/{name}" }

proc require_names(outcome: Result[Str, Error], reason: Str) {
  match outcome {
    Ok(_) => fail f"accepted, though {reason}"
    Err(problem) => {
      assert reason in problem.message, problem.message
      let listed = [line.trim() for line in problem.message.lines() if line.starts_with("  /")] |> sort
      assert listed == (saved_names |> sort), problem.message
    }
  }
}

# Files that people saved in the running slot, or in the one an update overwrites, are named before anything changes.
proc saved_files_stop_an_update() {
  save_files("a")
  let before = disk_contents()?
  require_names(activate("b"), "only in the running system")
  assert disk_contents()? == before
  for name in ["root/.ssh", "root/notes", "opt/tool", "opt/link", "opt/dangling", "mnt"] { fp"roots/a/{name}".remove() }
  fp"roots/a/usr/share/tool/settings".write("")
  let _ = activate("b")?
}

proc saved_files_are_copied() {
  save_files("a")
  let first = receipt("a")?.id
  let _ = installed_activation.activate_bundle(running(first, "a")?, p"bundle-b", save: true)?
  let copy = copies(first.byte_slice(0, 12))
  for name in ["root/.ssh/authorized_keys", "root/notes", "opt/tool/bin/tool", "usr/share/tool/settings"] {
    assert (copy / name).read_text()? == "changed in a\n", name
  }
  assert (copy / "opt/link").readlink()? == p"tool/bin"
  assert (copy / "opt/dangling").readlink()? == p"nowhere"
  assert (copy / "mnt/backup").is_dir()?
  assert (copy / "root/.ssh").metadata()?.mode % 512 == 0o700
  for name in ["home", "tmp", ".cache", "root/.cache"] { assert ! (copy / name).exists()?, name }
  assert copies("").metadata()?.mode % 512 == 0o700
  assert [entry.name for entry in fs.children(copies(""))?] == [copy.name()], "copying again made a second copy"

  assert activate("b")? == receipt("b")?.id, "copied files stop the update again"
  p"roots/a/root/notes".write("changed again\n")
  require_refused(activate("b"), "/root/notes")
  let _ = installed_activation.activate_bundle(running(first, "a")?, p"bundle-b", save: true)?
  assert (copies(f"{copy.name()}-2") / "root/notes").read_text()? == "changed again\n"
  assert (copy / "root/notes").read_text()? == "changed in a\n"
}

# The first update that brings the check left files in the old slot. The next one names them before it writes there.
proc saved_files_in_the_other_slot() {
  confirm_b()
  save_files("a")
  let second = running(receipt("b")?.id, "b")?
  let before = disk_contents()?
  require_names(installed_activation.activate_bundle(second, p"bundle-c"), "has to be overwritten")
  assert disk_contents()? == before
  let _ = installed_activation.roll_back(second)?
  assert installed_activation.slot_generation(state, slot("a")?)? == receipt("a")?.id, "a rollback wrote to a slot that was ready"
  require_boots("a")
  let _ = settle("a")?
  require_boots("b")
  let _ = settle("b")?
  let _ = installed_activation.activate_bundle(running(receipt("b")?.id, "b")?, p"bundle-c", save: true)?
  assert (copies(receipt("a")?.id.byte_slice(0, 12)) / "root/notes").read_text()? == "changed in a\n"

  let returned = installed_activation.roll_back(running(receipt("b")?.id, "b")?)?
  assert installed_activation.next_boot_text(running(receipt("b")?.id, "b")?, returned)? == f"generation {receipt("b")?.id} boots next", "the confirmed generation needs no confirmation"
}

# A copy that fails is removed again, and the update has changed nothing.
proc saved_files_without_room() {
  save_files("a")
  p"roots/a/root/film".write(bytes.zero(1MiB)?)
  let before = disk_contents()?
  let limit = process.rlimit("fsize")?
  process.set_rlimit("fsize", soft: 256KiB)
  let refused = installed_activation.activate_bundle(running(receipt("a")?.id, "a")?, p"bundle-b", save: true)
  process.set_rlimit("fsize", soft: limit.soft)
  require_refused(refused, "could not be copied")
  assert [entry.name for entry in fs.children(copies(""))?] == [], "a part of a copy stayed"
  copies("").remove()
  p"state/var".remove()
  assert disk_contents()? == before
}

# An update that has no room says how much is missing before it writes anything.
proc update_without_room() {
  p"free".write(f"{64MiB}")
  require_refused(activate("b"), "has 64 MiB free and this update needs 65 MiB, so 1 MiB in /home or /var")
  require_untouched()
  p"free".remove()
  let _ = activate("b")?
}

# The copies of saved files count too, and are not made when the update then has no room.
proc copies_without_room() {
  save_files("a")
  p"roots/a/root/film".write(bytes.zero(2MiB)?)
  p"free".write(f"{66MiB}")
  let before = disk_contents()?
  let refused = installed_activation.activate_bundle(running(receipt("a")?.id, "a")?, p"bundle-b", save: true)
  require_refused(refused, "has 66 MiB free, and with their copies the update needs 67 MiB, so it was not started")
  assert disk_contents()? == before
}

# One that runs out of room after all removes what it unpacked.
proc update_running_out_of_room() {
  let limit = process.rlimit("fsize")?
  process.set_rlimit("fsize", soft: 16KiB)
  process.set_signal_action("XFSZ", "ignore")
  let failed = activate("b")
  process.set_rlimit("fsize", soft: limit.soft)
  if let Ok(_) = failed { fail "the image did not fit and the update went on" }
  assert ! fp"{state}/incoming".exists()?, "the unpacked image stayed"
  require_untouched()
  let _ = activate("b")?
}

# Files saved in the old slot and in the running one, while its folders were its own, get their place and don't stop the next update.
proc kept_folders() {
  confirm_b()
  save_files("a")
  let second = running(receipt("b")?.id, "b")?
  fp"roots/b/srv".mkdir()
  fp"roots/b/srv/data".write("saved in b\n")
  fp"roots/a/usr/share/tool/settings".write("")
  assert installed_activation.fill_kept_folders(second, p"console")? == []
  let kept = p"state/var/laputa-kept"
  assert (kept / "root/.ssh/authorized_keys").read_text()? == "changed in a\n"
  assert (kept / "srv/data").read_text()? == "saved in b\n"
  assert (kept / "opt/link").readlink()? == p"tool/bin"
  assert (kept / "mnt/backup").is_dir()?
  assert ! (kept / "root/.cache").exists()?
  assert installed_activation.activate_bundle(second, p"bundle-c")? == receipt("c")?.id, "copied files still stop an update"
}

proc kept_conflict() {
  confirm_b()
  save_files("a")
  save_files("b")
  let second = running(receipt("b")?.id, "b")?
  let notices = installed_activation.fill_kept_folders(second, p"console")?
  let kept = p"state/var/laputa-kept/root/notes"
  let saved = fp"state/var/laputa-saved/{receipt("a")?.id.byte_slice(0, 12)}/root/notes"
  assert kept.read_text()? == "changed in b\n"
  assert saved.read_text()? == "changed in a\n"
  assert notices.len() == 1 and "/root/notes" in notices[0] and "slot copies" in notices[0], notices.join("; ")
  kept.remove()
  assert installed_activation.fill_kept_folders(second, p"console")? == []
  assert ! kept.exists()?
  assert saved.read_text()? == "changed in a\n"
}

proc kept_running_without_room() {
  confirm_b()
  save_files("a")
  save_files("b")
  let second = running(receipt("b")?.id, "b")?
  p"free".write(f"{64MiB}")
  let notices = installed_activation.fill_kept_folders(second, p"console")?
  assert notices.len() == 2 and "running system must be copied first" in notices[1], notices.join("; ")
  assert ! p"state/var/laputa-kept/root/notes".exists()?
  p"free".remove()
  let resumed = installed_activation.fill_kept_folders(second, p"console")?
  assert resumed.len() == 1 and "slot copies" in resumed[0], resumed.join("; ")
  assert p"state/var/laputa-kept/root/notes".read_text()? == "changed in b\n"
}

# Not knowing what the other slot holds is no reason to forget what was copied from it, because deleted files would come back.
proc kept_folders_with_an_unreadable_record() {
  confirm_b()
  save_files("a")
  let second = running(receipt("b")?.id, "b")?
  assert installed_activation.fill_kept_folders(second, p"console")? == []
  let kept = p"state/var/laputa-kept"
  (kept / "root/notes").remove()
  let record = fp"{state}/slots/uuid-a"
  let held = record.read_text()?
  record.remove()
  record.mkdir()
  let notices = installed_activation.fill_kept_folders(second, p"console")?
  assert notices.len() == 1 and "are still only there" in notices[0], notices.join("; ")
  record.remove()
  record.write(held)
  assert installed_activation.fill_kept_folders(second, p"console")? == []
  assert ! (kept / "root/notes").exists()?, "a deleted file came back"
}

# Without room nothing is half copied, both slots keep their files, and the next update still names them.
proc kept_folders_without_room() {
  confirm_b()
  save_files("a")
  let second = running(receipt("b")?.id, "b")?
  p"free".write(f"{64MiB}")
  let notices = installed_activation.fill_kept_folders(second, p"console")?
  assert notices.len() == 1 and f"files saved in generation {receipt("a")?.id} are still only on" in notices[0] and "64 MiB free and they need 65 MiB" in notices[0], notices.join("; ")
  assert ! p"state/var/laputa-kept/root".exists()?, "the running system would lose its own folders"
  p"free".remove()
  require_names(installed_activation.activate_bundle(second, p"bundle-c"), "has to be overwritten")
  assert installed_activation.fill_kept_folders(second, p"console")? == []
  assert p"state/var/laputa-kept/root/notes".read_text()? == "changed in a\n"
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

proc other_state_format() {
  let before = disk_contents()?
  let mine = activation.ACTIVATION_STATE_FORMAT
  write_receipt("b", receipt_text("b", other_format)?)
  require_refused(activate("b"), f"expects state format {other_format} and this system has {mine}; nothing was changed")
  assert disk_contents()? == before
  for undeclared in ["{\"profile\":\"b\"}\n", "{\"profile\":\"b\",\"state_format\":null}\n"] {
    write_receipt("b", undeclared)
    require_refused(activate("b"), f"declares no state format and this system has {mine}; nothing was changed")
    assert disk_contents()? == before
  }

  write_receipt("b", receipt_text("b", other_format)?)
  p"bundle-b/generation.json".write(receipt_text("b", mine)?)
  require_refused(activate("b"), "generation.json is damaged")
  assert disk_contents()? == before

  write_receipt("b", receipt_text("b", mine)?)
  confirm_b()
  assert [item.state_format for item in record()?.admission_policy.images] == [mine, mine]
}

# A retained fallback whose admission names another state format is not written back to a slot.
proc rollback_to_other_state_format() {
  confirm_b()
  let file = fp"{state}/{activation.ACTIVATION_RECORD_NAME}"
  let current = record()?
  let images = [if item.generation.id == receipt("a")?.id { {...item, state_format: other_format} } else { item } for item in current.admission_policy.images]
  json.write(file, {...current, admission_policy.images: images})
  fp"{state}/slots/uuid-a".remove()
  let before = disk_contents()?
  require_refused(installed_activation.roll_back(running(receipt("b")?.id, "b")?), f"expects state format {other_format} and this system has {activation.ACTIVATION_STATE_FORMAT}; nothing was changed")
  assert disk_contents()? == before
  require_boots("b")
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

# A damaged copy of the running generation costs the way back to it, not the update.
proc damaged_running_copy() {
  let old = running(receipt("a")?.id, "a")?
  assert installed_activation.running_image_damaged(old)? == false
  fp"{state}/images/{receipt("a")?.id}/disk".write("damaged")
  assert installed_activation.running_image_damaged(old)?
  let _ = activate("b")?
  require_boots("b")
  assert settle("b")?.reboot == false
  let new = running(receipt("b")?.id, "b")?
  let _ = installed_activation.confirm_running(new)?
  assert record()?.fallback == receipt("b")?
  require_refused(installed_activation.roll_back(new), "no earlier generation is retained")
  assert installed_activation.activate_bundle(new, p"bundle-c")? == receipt("c")?.id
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
    "saved-files-stop" => saved_files_stop_an_update()
    "saved-files-copied" => saved_files_are_copied()
    "saved-files-other-slot" => saved_files_in_the_other_slot()
    "saved-files-no-room" => saved_files_without_room()
    "no-room" => update_without_room()
    "no-room-for-copies" => copies_without_room()
    "runs-out-of-room" => update_running_out_of_room()
    "kept-folders" => kept_folders()
    "kept-conflict" => kept_conflict()
    "kept-running-no-room" => kept_running_without_room()
    "kept-folders-unreadable-record" => kept_folders_with_an_unreadable_record()
    "kept-folders-no-room" => kept_folders_without_room()
    "private-lock" => private_lock()
    "damaged-bundle" => damaged_bundle()
    "other-state-format" => other_state_format()
    "rollback-to-other-state-format" => rollback_to_other_state_format()
    "damaged-slot" => damaged_slot()
    "live-slot" => live_slot_is_not_overwritten()
    "candidate-dies-early" => candidate_dies_early()
    "fallback-without-images" => fallback_without_images()
    "damaged-running-copy" => damaged_running_copy()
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
