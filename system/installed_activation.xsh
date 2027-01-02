##! Activate, confirm, and roll back whole generations on an installed disk: the root slots, the loader that selects one, and the activation record that decides between them.
use system.activation
use system.boot_next
use system.efi
use system.image
use system.installed_disk
use system.installed_loader
use system.installed_state
use system.kept_files
use system.saved_files

const kernel_name = "vmlinuz"
const disk_name = "disk.img"
const receipt_name = "generation.json"
## The `sha256sum` file of a published profile bundle.
export const bundle_sums_name = "SHA256SUMS"
## The files of a published profile bundle that an activation reads.
export const bundle_file_names = [receipt_name, kernel_name, disk_name]
## Where a generation's root filesystem holds its receipt.
export const installed_receipt_path = "var/lib/laputa/generation.json"
const lifecycle_path = "usr/lib/laputa-lifecycle/installed-state-boot.xsh"
const esp_name = "LAPUTA_ESP"
const slot_directory = "slots"
const incoming_name = "incoming"
const copy_chunk_bytes = 16MiB
# What an update leaves free on the state partition for the record and for running programs.
const spare_bytes = 64MiB
const next_loader_path = "\\EFI\\BOOT\\NEXT.EFI"
const slot_stop_name = "slot-partial"
# Names the boot in which the firmware was found to have lost the boot entry of an earlier activation.
const lost_entry_name = "boot-entry-lost"
# Where the folders live that updates keep, below the state filesystem.
const kept_path = "var/laputa-kept"
# Where `--save-files` puts copies, below the state filesystem.
const saved_files_path = "var/laputa-saved"
# Folders of the root that hold no file a person keeps there: the state trees, which are mounted over the root's, and those that are empty after every restart.
const passed_over = [@installed_state.installed_state_trees, "dev", "proc", "run", "sys", "tmp"]
# Programs of the boot and of root write these by themselves, and every program can fill its cache again.
const caches = [p".cache", p"root/.cache"]
const listed_files = 20
const boot_id_path = p"/proc/sys/kernel/random/boot_id"

## An activation the installed system refuses.
export error InstalledActivationError = Refused(message: Str)

## One root slot.
export type Slot = {device: Path, partuuid: Str, bytes: Int}

## The running generation and the disk it was booted from.
export type InstalledSystem = {generation: Str, running: Slot, other: Slot, esp: Path, esp_partition: boot_next.LoaderPartition, state_dir: Path}

## The files of a generation: its bare root filesystem image, kernel and receipt.
export type GenerationFiles = {root: Path, kernel: Path, receipt: Path}

## What to say after an update when running_image_damaged is true.
export const damaged_copy_warning = "The stored copy of the running generation is damaged. If the new one does not work, the machine still returns to this one by itself, but after laputa-generation confirm there is no way back to it."

## What early boot has to do about the generation it is running.
export enum BootStanding {
  Settled,
  Attempt,
  Unconfirmed(Str),
  Unselected(Str),
  Restore(Str),
}

## What early boot did about the generation it is running: whether the machine must reboot into the one the live loader names, and what to say on the console.
export type BootSettled = {reboot: Bool, notices: List[Str]}

## Where a proof can cut the power: halfway through a slot, or at a step of writing or replacing a loader.
export enum ActivationStop { SlotPartial, Loader(installed_loader.LoaderStep) }

## The stop NAME names.
export pure parse_activation_stop(name: Str) -> Result[ActivationStop, Error] {
  return Ok(SlotPartial) when name == slot_stop_name
  Ok(Loader(installed_loader.parse_loader_step(name)?))
}

pure loader_stop(stop_at: ActivationStop?) -> installed_loader.LoaderStep? {
  return null when stop_at == null

  match stop_at {
    Loader(step) => step
    SlotPartial => null
  }
}

type DeclaredState = {state_format: Str?}

## Where the activation record and images of the state filesystem mounted at STATE are.
export pure generations_directory(state: Path) -> Path {
  fp"{state}/generations"
}

## The identity of the generation with generation receipt digest RECEIPT_SHA256 and kernel digest KERNEL_SHA256. Two generations with the same root and different kernels are different generations.
export pure installed_generation(receipt_sha256: Str, kernel_sha256: Str) -> activation.GenerationReceipt {
  let id = bytes.from_text(f"laputa-installed-generation-1\nreceipt\t{receipt_sha256}\nkernel\t{kernel_sha256}\n").sha256().hex()
  activation.GenerationReceipt(id:, kernel: kernel_sha256, root_digest: receipt_sha256)
}

## Create the generations directory of the state filesystem mounted at STATE for root alone, because whoever can open it can hold its locks.
export proc create_generations_directory(state: Path) [fs, error] -> Result[Path, Error] {
  let generations = generations_directory(state)
  generations.mkdir()
  generations.chmod(0o700)
  generations
}

pure refuse(message: Str) -> Error {
  InstalledActivationError.Refused(message)
}

# One operation at a time: activate, rollback, confirm, and early boot each read the record and act on it under this lock. It is the state directory's own, so it needs no space on a full state filesystem.
proc hold_operations(state_dir: Path) -> Result[FsLock, Error] {
  match fs.lock(state_dir, shared: false, nonblocking: true) {
    Ok(lock) => lock
    Err(failure) => {
      return Err(refuse("another laputa-generation command is running")) when failure.errno == 11
      Err(failure)
    }
  }
}

proc slot_record(state_dir: Path, slot: Slot) -> Path {
  fp"{state_dir}/{slot_directory}/{slot.partuuid}"
}

## The generation SLOT holds completely, or null while it holds none or was being written.
export proc slot_generation(state_dir: Path, slot: Slot) [fs, error] -> Result[Str?, Error] {
  let record = slot_record(state_dir, slot)
  if record.exists()? { Ok(record.read_text()?.trim()) } else { Ok(null) }
}

## Record that SLOT completely holds generation ID.
export proc record_slot(state_dir: Path, slot: Slot, id: Str) [fs, error] -> Result[Unit, Error] {
  let record = slot_record(state_dir, slot)
  record.parent().mkdir()
  record.write_atomic(f"{id}\n")
  fs.fsync(record)
  fs.fsync(record.parent())
  fs.fsync(state_dir)
}

proc forget_slot(state_dir: Path, slot: Slot) {
  let record = slot_record(state_dir, slot)
  return unless record.exists()?

  record.remove()
  fs.fsync(record.parent())
}

## The installed system that is running, or null for a system that was not booted by an installed loader.
export proc installed_system() [fs, process, error] -> Result[InstalledSystem?, Error] {
  let target = installed_loader.loader_target(p"/proc/cmdline".read_text()?.trim())
  return Ok(null) when target == null

  let number = installed_state.root_device_number(p"/proc/self/mountinfo".read_text()?)?
  let disk = installed_state.installed_disk(p"/sys", number)?
  let table = linux.partition_table(fp"/dev/{disk.disk}")?
  let running_name = fp"/sys/dev/block/{number}".resolve()?.name()
  var running: Slot? = null
  var other: Slot? = null
  var esp_partition: boot_next.LoaderPartition? = null
  for part in table.partitions {
    esp_partition = boot_next.LoaderPartition(number: part.index, first_sector: part.start, sectors: part.size, partuuid: part.uuid.lower()) when part.name == esp_name
    continue unless part.name in ["LAPUTA_ROOT", installed_state.second_slot_name]
    let name = disk.partitions.get(part.name)?
    let slot = Slot(device: fp"/dev/{name}", partuuid: part.uuid.lower(), bytes: part.size * table.sector_size)
    if name == running_name { running = slot } else { other = slot }
  }

  guard running != null and other != null else { return Err(refuse(f"{disk.disk} does not have two root slots")) }
  guard esp_partition != null else { return Err(refuse(f"{disk.disk} has no {esp_name} partition")) }
  Ok(InstalledSystem(
    generation: target.generation,
    running:,
    other:,
    esp: fp"/dev/{disk.partitions.get(esp_name)?}",
    esp_partition:,
    state_dir: generations_directory(installed_state.installed_state_root),
  ))
}

## Decide what a boot of generation RUNNING means for RECORD, when the live loader names LOADER. The firmware starts a pending generation once, so the current one runs again when the pending one was not confirmed. A generation that is neither was started by hand, which early boot leaves alone, unless the live loader names it: then a confirmation was cut before it reached the loader.
export pure boot_standing(record: activation.ActivationRecord, running: Str, loader: Str) -> BootStanding {
  if let pending = record.pending {
    return Attempt when pending.id == running
    return Unconfirmed(pending.id) when record.current.id == running
    return Unselected(f"generation {running} was started by hand; generation {pending.id} is pending")
  }

  return Settled when record.current.id == running
  return Restore(record.current.id) when loader == running
  Unselected(f"generation {running} was started by hand; the live loader names {loader}")
}

proc live_target(system: InstalledSystem) -> Result[installed_loader.LoaderTarget, Error] {
  let live_name = efi.efi_fallback_name(installed_disk.running_stub()?.machine)
  let boot = installed_disk.open_esp(system.esp, ["ro"])?
  let live = installed_loader.loader_contents(boot, live_name)
  installed_disk.close_esp(system.esp)
  live?.target
}

# Make sure the firmware can start a loader once, before anything on the disk changes. Some firmware accepts a variable and loses it at power-off, which shows only after a boot. Once early boot has seen that, a boot entry has to outlive a restart before it is trusted again.
proc claim_boot_entry(system: InstalledSystem) {
  let lost = fp"{system.state_dir}/{lost_entry_name}"
  let boot_id = boot_id_path.read_text()?
  let variables = installed_disk.open_variables()?
  let claimed = try {
    let _ = boot_next.withdraw(variables)?
    let doubted = lost.exists()? and (lost.read_text()? == boot_id or ! boot_next.has_entry(variables)?)
    boot_next.set_entry(variables, system.esp_partition, next_loader_path)
    if doubted { lost.write(boot_id) } else { lost.remove() }
    doubted
  }
  let closed = installed_disk.close_variables()
  let doubted = claimed?
  closed?
  guard ! doubted else {
    return Err(refuse("this firmware lost the boot entry of an earlier activation, so it cannot start a generation once; the entry was written again: reboot and try once more, and if this message returns, the firmware does not keep its variables"))
  }
}

# Have the firmware start the next loader at the next boot only. The record already names its generation as pending, so a failure gives it up again.
proc start_next(system: InstalledSystem) {
  let variables = installed_disk.open_variables()?
  let started = boot_next.start_next(variables)
  let closed = installed_disk.close_variables()
  activation.activation_abandon(system.state_dir) when started is Err(_)
  started?
  closed?
}

proc withdraw_next() -> Result[boot_next.BootNextOutcome, Error] {
  let variables = installed_disk.open_variables()?
  let outcome = boot_next.withdraw(variables)
  let closed = installed_disk.close_variables()
  let seen = outcome?
  closed?
  seen
}

# The retained kernel, or the one inside the loader that was live before this one when the retained copy is missing or damaged.
proc generation_kernel(system: InstalledSystem, receipt: activation.GenerationReceipt, boot: Path) -> Result[Bytes, Error] {
  if let Ok(kernel) = fp"{system.state_dir}/images/{receipt.id}/kernel".read_bytes() {
    return Ok(kernel) when kernel.sha256().hex() == receipt.kernel
  }

  let previous = fp"{boot}/{installed_loader.previous_loader_name}"
  if previous.exists()? {
    if let Ok(kernel) = efi.efi_bundle_kernel(previous.read_bytes()?) {
      return Ok(kernel) when kernel.sha256().hex() == receipt.kernel
    }
  }

  Err(refuse(f"no sound kernel of {receipt.id} is retained"))
}

proc write_next(system: InstalledSystem, slot: Slot, receipt: activation.GenerationReceipt, stop_at: ActivationStop?) {
  let stub = installed_disk.running_stub()?.file.read_bytes()?
  let target = installed_loader.LoaderTarget(root_partuuid: slot.partuuid, generation: receipt.id)
  let boot = installed_disk.open_esp(system.esp, [])?
  let written = try {
    let kernel = generation_kernel(system, receipt, boot)?
    let bundle = efi.efi_bundle(stub, kernel, installed_loader.loader_cmdline(target))?
    installed_loader.write_next_loader(boot, bundle, loader_stop(stop_at))
  }
  let closed = installed_disk.close_esp(system.esp)
  written?
  closed?
}

# Make RECEIPT's loader the live one, first recording RECEIPT as confirmed while it is pending. The firmware has already started the next loader, so it is promoted as it is. A cut after the record leaves the old loader live, and the old generation's early boot finishes the replacement.
proc adopt(system: InstalledSystem, pending: Bool, receipt: activation.GenerationReceipt, stop_at: ActivationStop?) {
  let machine = installed_disk.running_stub()?.machine
  let boot = installed_disk.open_esp(system.esp, [])?
  let adopted = try {
    let finished = if let Ok(live) = installed_loader.loader_contents(boot, efi.efi_fallback_name(machine)) { live.target.generation == receipt.id } else { false }
    if ! finished {
      let next = installed_loader.loader_contents(boot, installed_loader.next_loader_name)?
      guard next.target.generation == receipt.id and next.kernel_sha256 == receipt.kernel else {
        return Err(refuse(f"{installed_loader.next_loader_name} is not the loader of {receipt.id}"))
      }
    }
    activation.activation_confirm_health(system.state_dir, receipt.id) when pending
    if ! finished { installed_loader.promote_next_loader(boot, machine, loader_stop(stop_at)) } else { Ok() }
  }
  let closed = installed_disk.close_esp(system.esp)
  adopted?
  closed?
}

proc check_slot(slot: Slot, receipt: activation.GenerationReceipt) {
  let stub_path = f"{efi.efi_stub_directory}/{efi.efi_stub_name(installed_disk.running_stub()?.machine)}"
  let root = installed_disk.open_slot(slot.device)?
  let checked = try {
    guard hash.sha256(fp"{root}/{installed_receipt_path}")?.hex() == receipt.root_digest else {
      return Err(refuse(f"{slot.device} does not hold the generation written to it"))
    }
    for needed in [lifecycle_path, stub_path] {
      guard fp"{root}/{needed}".exists()? else {
        return Err(refuse(f"the generation has no {needed}, so it cannot run from an installed disk"))
      }
    }
  }
  let closed = installed_disk.close_slot()
  checked?
  closed?
}

pure chunk_bytes(offset: Int, length: Int) -> Int {
  if length - offset < copy_chunk_bytes { length - offset } else { copy_chunk_bytes }
}

# Fill SLOT from the root filesystem image DISK, compare what the device holds with it, and grow and check the filesystem.
proc write_slot(slot: Slot, disk: Path, stop_at: ActivationStop?) {
  let length: Int = disk.metadata()?.size
  guard length <= slot.bytes else {
    return Err(refuse(f"the root image needs {length} bytes and {slot.device} has {slot.bytes}"))
  }

  var offset = 0
  while offset < length {
    let want = chunk_bytes(offset, length)
    let block = bytes.read_at(disk, offset, want)?
    let written = bytes.write_at(slot.device, offset, block, create: false)?
    guard block.len() == want and written == want else {
      return Err(refuse(f"short copy to {slot.device} at byte {offset}"))
    }
    offset += want
    if stop_at == SlotPartial and offset >= length / 2 {
      installed_disk.flush_device(slot.device)
      installed_loader.halt_at(slot_stop_name)
    }
  }

  installed_disk.flush_device(slot.device)
  offset = 0
  while offset < length {
    let want = chunk_bytes(offset, length)
    guard bytes.read_at(slot.device, offset, want)? == bytes.read_at(disk, offset, want)? else {
      return Err(refuse(f"{slot.device} does not read back what was written at byte {offset}"))
    }
    offset += want
  }

  installed_disk.grow_filesystem(slot.device)
  installed_disk.flush_device(slot.device)
  installed_disk.check_filesystem(slot.device)
}

# Give RECEIPT a complete slot: the running one if it holds RECEIPT, or the other one, written from the retained image unless it already holds it. The live loader must not name a slot that is about to be written.
proc prepare_slot(system: InstalledSystem, receipt: activation.GenerationReceipt, stop_at: ActivationStop?) -> Result[Slot, Error] {
  return Ok(system.running) when system.generation == receipt.id
  return Ok(system.other) when slot_generation(system.state_dir, system.other)? == receipt.id

  let live = live_target(system)?
  guard live.root_partuuid == system.running.partuuid else {
    return Err(refuse(f"the live loader names {system.other.device}, which this would overwrite; reboot into it first"))
  }

  let image = activation.activation_verify_image(system.state_dir, receipt)?
  forget_slot(system.state_dir, system.other)
  write_slot(system.other, image.disk_file, stop_at)
  check_slot(system.other, receipt)
  record_slot(system.state_dir, system.other, receipt.id)
  Ok(system.other)
}

pure whole_mib(count: Int) -> Int { (count + 1MiB - 1) / 1MiB }

# Whether the image of CANDIDATE is already here, after removing the images that no generation needs, because the next update removes them anyway.
proc is_retained(state_dir: Path, candidate: activation.GenerationReceipt) -> Result[Bool, Error] {
  let _ = activation.activation_collect_images(state_dir)?
  clear_leftovers(state_dir)
  fp"{state_dir}/images/{candidate.id}".exists()
}

proc bundle_bytes(bundle: Path, digests: Map[Str]) -> Result[Int, Error] {
  let _ = bundle_file(bundle, digests, disk_name)?
  Ok(image.root_partition_data(fp"{bundle}/{disk_name}")? + fp"{bundle}/{kernel_name}".metadata()?.size)
}

# How much an update that writes WRITTEN bytes to the state partition needs there, with what it leaves free. Refused unless it has the room.
proc require_room(state_dir: Path, written: Int) -> Result[Int, Error] {
  let needed = written + spare_bytes
  let free = installed_disk.free_bytes(state_dir)?
  guard free >= needed else {
    return Err(refuse(f"the state partition has {free / 1MiB} MiB free and this update needs {whole_mib(needed)} MiB, so {whole_mib(needed - free)} MiB in /home or /var have to be freed first; nothing was changed"))
  }
  Ok(needed)
}

pure file_list(names: List[Path]) -> Str {
  let lines = [f"\n  /{name}" for name in names |> take(listed_files)]
  let more = if names.len() > listed_files { f"\n  and {names.len() - listed_files} more" } else { "" }
  f"{lines.join("")}{more}"
}

# The files that people saved in the root filesystem mounted at ROOT, and that the state filesystem mounted at STATE has no copy of from GENERATION.
proc files_saved_in(root: Path, state: Path, generation: Str) -> Result[List[Path], Error] {
  let image_ns = installed_disk.changed_ns(fp"{root}/{installed_receipt_path}")?
  var entries: List[saved_files.RootEntry] = []
  for child in fs.children(root)? {
    continue when child.name in passed_over
    entries += installed_disk.root_entries(root, child.path)?
  }
  let taken = kept_files.taken_from(state / kept_path, generation)?
  let own = [entry for entry in entries if (taken.get(entry.path.display()) ?? -1) != entry.changed_ns]
  let names = [name for name in saved_files.saved_entries(own, image_ns) if name not in caches]
  saved_files.without_copy(root, names, state / saved_files_path, generation)
}

# Refuse to go on while the root filesystem mounted at ROOT holds files that nothing else does, unless SAVE copies them first. WHERE says which system they are in.
proc require_saved(root: Path, state_dir: Path, generation: Str, where: Str, save: Bool, update_bytes: Int) {
  let store = fp"{state_dir.parent()}/{saved_files_path}"
  let names = files_saved_in(root, state_dir.parent(), generation)?
  return when names.is_empty()
  guard save else {
    return Err(refuse(f"{where}, and an update does not keep them:{file_list(names)}\nNothing was changed. Move them, or add --save-files to copy them to /{saved_files_path} first"))
  }

  let needed = saved_files.copy_bytes(root, names)? + update_bytes
  let free = installed_disk.free_bytes(state_dir)?
  guard free >= needed else {
    return Err(refuse(f"{where}. The state partition has {free / 1MiB} MiB free, and with their copies the update needs {whole_mib(needed)} MiB, so it was not started:{file_list(names)}"))
  }
  let folder = saved_files.copy_saved(root, names, store, generation) ?? { |problem|
    return Err(refuse(f"{where} and could not be copied to /{saved_files_path}, so the update was not started: {problem.message}{file_list(names)}"))
  }
  let missed = files_saved_in(root, state_dir.parent(), generation)?
  guard missed.is_empty() else { return Err(refuse(f"these files changed while they were copied:{file_list(missed)}\nNothing else was changed")) }
  print f"copied to /{saved_files_path}/{folder.name()}:{file_list(names)}"
}

proc require_running_saved(system: InstalledSystem, save: Bool, update_bytes: Int) {
  let root = installed_disk.open_root()?
  let checked = require_saved(root, system.state_dir, system.generation, "these files are only in the running system", save, update_bytes)
  let closed = installed_disk.close_root()
  checked?
  closed?
}

# The slot that is not running keeps what people saved in it until something is written there.
proc require_other_saved(system: InstalledSystem, target: Str, save: Bool, update_bytes: Int) {
  let held = slot_generation(system.state_dir, system.other)?
  return when held == null or held == target or system.generation == target
  let root = installed_disk.open_slot(system.other.device) ?? { |problem|
    return Err(refuse(f"{system.other.device} has to be overwritten and cannot be read, so files saved in it are not known: {problem.message}"))
  }
  let checked = require_saved(root, system.state_dir, held, f"these files are only on {system.other.device}, in the system before this one, which has to be overwritten", save, update_bytes)
  let closed = installed_disk.close_slot()
  checked?
  closed?
}

# Remove what an interrupted publication left. A published image is a directory named by its generation, and everything else under images is a temporary.
proc clear_leftovers(state_dir: Path) {
  fp"{state_dir}/{incoming_name}".remove(missing_ok: true)
  for entry in fs.children(fp"{state_dir}/images")? {
    entry.path.remove() when entry.name.starts_with(".")
  }
}

## The state format the generation receipt RECEIPT declares, refused unless it is this system's. The caller has checked the receipt's digest. GENERATION names it in the refusal.
export proc receipt_state_format(receipt: Bytes, generation: Str) [error] -> Result[Str, Error] {
  activation.activation_require_state_format(generation, json.decode(receipt as Str)?.require(DeclaredState)?.state_format)
}

## Publish the kernel and root filesystem image of a generation that expects STATE_FORMAT into STATE_DIR unless they are already there, and return their admission. With TAKE_ROOT the image, a synced file on the filesystem of STATE_DIR, is moved there instead of copied.
export proc publish_generation(state_dir: Path, receipt: activation.GenerationReceipt, kernel: Path, root_image: Path, state_format: Str, take_root: Bool = false) [fs, error] -> Result[activation.ImageAdmission, Error] {
  if fp"{state_dir}/images/{receipt.id}".exists()? {
    return activation.activation_image_admission(state_dir, receipt)
  }

  activation.activation_publish_image(state_dir, receipt, kernel, root_image, state_format, take_disk: take_root)
}

# The digests a bundle was published with. Without them damage to the bundle could not be told from another generation.
proc bundle_digests(bundle: Path) -> Result[Map[Str], Error] {
  let sums = fp"{bundle}/{bundle_sums_name}"
  guard sums.exists()? else { return Err(refuse(f"{bundle} has no {bundle_sums_name}; build the bundle again")) }
  var digests: Map[Str] = {}
  for line in sums.read_lines()? {
    let fields = line.split("  ", maxsplit: 1)
    guard fields.len() == 2 else { return Err(refuse(f"{sums} is malformed")) }
    digests[fields[1]] = fields[0]
  }

  for name in bundle_file_names {
    guard name in digests and fp"{bundle}/{name}".exists()? else { return Err(refuse(f"{bundle} has no {name}")) }
  }
  digests
}

proc bundle_file(bundle: Path, digests: Map[Str], name: Str) -> Result[Str, Error] {
  let actual = hash.sha256(fp"{bundle}/{name}")?.hex()
  guard actual == digests.get(name)? else { return Err(refuse(f"{bundle}/{name} is damaged")) }
  actual
}

# The receipt is read once, so the state format comes from the bytes whose digest was checked.
proc bundle_receipt(bundle: Path, digests: Map[Str]) -> Result[Bytes, Error] {
  let receipt = fp"{bundle}/{receipt_name}".read_bytes()?
  guard receipt.sha256().hex() == digests.get(receipt_name)? else { return Err(refuse(f"{bundle}/{receipt_name} is damaged")) }
  receipt
}

proc unpack_bundle(state_dir: Path, candidate: activation.GenerationReceipt, state_format: Str, bundle: Path) -> Result[activation.ImageAdmission, Error] {
  let incoming = fp"{state_dir}/{incoming_name}"
  incoming.mkdir()
  let root_image = fp"{incoming}/root.ext4"
  image.extract_root_partition(fp"{bundle}/{disk_name}", root_image) unless fp"{state_dir}/images/{candidate.id}".exists()?
  publish_generation(state_dir, candidate, fp"{bundle}/{kernel_name}", root_image, state_format, take_root: true)
}

proc admit(system: InstalledSystem, record: activation.ActivationRecord, candidate: activation.GenerationReceipt, published: Result[activation.ImageAdmission, Error]) {
  let state_dir = system.state_dir
  clear_leftovers(state_dir)
  let admission = published?

  let kept = [
    item
    for item in record.admission_policy.images
    if item.generation.id in [record.current.id, record.fallback.id] and item.generation.id != candidate.id
  ]
  activation.activation_update_policy(state_dir, activation.AdmissionPolicy(revision: record.admission_policy.revision + 1, images: [@kept, admission]))
}

# Everything the firmware needs to start RECEIPT once, except the request itself.
proc prepare_next(system: InstalledSystem, receipt: activation.GenerationReceipt, stop_at: ActivationStop?) {
  write_next(system, prepare_slot(system, receipt, stop_at)?, receipt, stop_at)
}

# The activation record, which must allow SYSTEM to install CANDIDATE now.
proc require_startable(system: InstalledSystem, candidate: activation.GenerationReceipt) -> Result[activation.ActivationRecord, Error] {
  let record = activation.activation_settled_status(system.state_dir)?
  guard candidate.id != record.current.id else { return Err(refuse(f"generation {candidate.id} is already current")) }
  guard candidate.id != system.generation else { return Err(refuse(f"generation {candidate.id} is already running; confirm it or roll back")) }
  if let pending = record.pending {
    guard pending.id == candidate.id else {
      return Err(refuse(f"generation {pending.id} is pending; confirm it or roll back first"))
    }
  }
  guard record.current.id == system.generation else { return Err(refuse(f"generation {record.current.id} is current and not running; reboot into it first")) }
  Ok(record)
}

# Files that only the disk holds are safe, and the firmware can start a loader once.
proc require_safe(system: InstalledSystem, candidate: activation.GenerationReceipt, save: Bool, update_bytes: Int) {
  require_other_saved(system, candidate.id, save, update_bytes)
  require_running_saved(system, save, update_bytes)
  claim_boot_entry(system)
}

# Have the firmware start CANDIDATE, whose image is admitted, once at the next boot.
proc start_candidate(system: InstalledSystem, record: activation.ActivationRecord, candidate: activation.GenerationReceipt, stop_at: ActivationStop?) {
  prepare_next(system, candidate, stop_at)
  activation.activation_stage(system.state_dir, candidate) when record.pending == null
  start_next(system)
}

## Have the firmware start the generation in BUNDLE, a published profile bundle, once at the next boot. The live loader keeps naming the current generation until the new one is confirmed. Files that people saved outside the state trees stop it before it changes anything, unless SAVE copies them first. Running it again after an interruption finishes the work.
export proc activate_bundle(system: InstalledSystem, bundle: Path, stop_at: ActivationStop? = null, save: Bool = false) [fs, process, time, error] -> Result[Str, Error] {
  let held = hold_operations(system.state_dir)?
  let digests = bundle_digests(bundle)?
  let receipt = bundle_receipt(bundle, digests)?
  let state_format = receipt_state_format(receipt, f"the generation in {bundle}")?
  let candidate = installed_generation(receipt.sha256().hex(), bundle_file(bundle, digests, kernel_name)?)
  let record = require_startable(system, candidate)?
  let update_bytes = if record.pending != null or is_retained(system.state_dir, candidate)? { 0 } else { require_room(system.state_dir, bundle_bytes(bundle, digests)?)? }
  require_safe(system, candidate, save, update_bytes)
  admit(system, record, candidate, unpack_bundle(system.state_dir, candidate, state_format, bundle)) when record.pending == null
  start_candidate(system, record, candidate, stop_at)
  candidate.id
}

## Whether SYSTEM still has to get the files of CANDIDATE before it can start it. Everything that can refuse the update is checked first: the activation record, room for WRITTEN bytes, files people saved outside the state trees, and the firmware.
export proc require_ready(system: InstalledSystem, candidate: activation.GenerationReceipt, written: Int, save: Bool = false) [fs, process, error] -> Result[Bool, Error] {
  let held = hold_operations(system.state_dir)?
  let record = require_startable(system, candidate)?
  let missing = record.pending == null and ! is_retained(system.state_dir, candidate)?
  require_safe(system, candidate, save, if missing { require_room(system.state_dir, written)? } else { 0 })
  Ok(missing)
}

## Have the firmware start CANDIDATE once at the next boot, as activate_bundle does. FILES are its verified files on the filesystem of the state directory, and its root image is moved from there. They are null when the state directory already has them.
export proc activate_release(system: InstalledSystem, candidate: activation.GenerationReceipt, files: GenerationFiles?, stop_at: ActivationStop? = null, save: Bool = false) [fs, process, time, error] -> Result[Str, Error] {
  let held = hold_operations(system.state_dir)?
  let record = require_startable(system, candidate)?
  require_safe(system, candidate, save, 0)
  if record.pending == null {
    let published = if files == null {
      activation.activation_image_admission(system.state_dir, candidate)
    } else {
      let state_format = receipt_state_format(files.receipt.read_bytes()?, f"generation {candidate.id}")?
      publish_generation(system.state_dir, candidate, files.kernel, files.root, state_format, take_root: true)
    }
    admit(system, record, candidate, published)
  }
  start_candidate(system, record, candidate, stop_at)
  candidate.id
}

## Whether the stored image of the running generation is damaged, so that nothing can return to it once a new one is confirmed.
export proc running_image_damaged(system: InstalledSystem) [fs, error] -> Result[Bool, Error] {
  let current = activation.activation_status(system.state_dir)?.current
  current.id == system.generation and activation.activation_verify_image(system.state_dir, current) is Err(_)
}

## Make the running candidate current and its loader the live one, and keep the generation it replaces as the fallback. Running it again after an interruption finishes the work.
export proc confirm_running(system: InstalledSystem, stop_at: ActivationStop? = null) [fs, process, time, error] -> Result[Str, Error] {
  let held = hold_operations(system.state_dir)?
  let record = activation.activation_settled_status(system.state_dir)?
  let receipt = record.pending ?? record.current
  guard receipt.id == system.generation else { return Err(refuse(f"generation {system.generation} is not pending")) }
  adopt(system, record.pending != null, receipt, stop_at)
  system.generation
}

## Return to the previous generation at the next boot: give up a candidate, or have the firmware start the retained fallback of a confirmed generation once. Files that people saved in a slot it has to overwrite stop it, unless SAVE copies them first. Running it again after an interruption finishes the work.
export proc roll_back(system: InstalledSystem, stop_at: ActivationStop? = null, save: Bool = false) [fs, process, time, error] -> Result[Str, Error] {
  let held = hold_operations(system.state_dir)?
  let record = activation.activation_settled_status(system.state_dir)?
  if record.pending != null and record.last_operation != activation.ACTIVATION_ROLLBACK_STAGED {
    let _ = withdraw_next()?
    activation.activation_abandon(system.state_dir)
    return Ok(record.current.id)
  }

  let target = record.pending ?? record.fallback
  if target.id == record.current.id {
    guard system.generation != record.current.id else { return Err(refuse("no earlier generation is retained")) }
    return Ok(record.current.id)
  }

  require_other_saved(system, target.id, save, 0)
  claim_boot_entry(system)
  prepare_next(system, target, stop_at)
  activation.activation_stage_fallback(system.state_dir) when record.pending == null
  start_next(system)
  target.id
}

## What to tell the person who had GENERATION chosen for the next boot. Any but the confirmed one starts once, and the machine then goes back unless it was confirmed.
export proc next_boot_text(system: InstalledSystem, generation: Str) [fs, error] -> Result[Str, Error] {
  if activation.activation_status(system.state_dir)?.current.id == generation { return Ok(f"generation {generation} boots next") }
  Ok(f"generation {generation} boots next, once; run laputa-generation confirm there to keep it")
}

type Taken = {notices: List[Str], copied: Map[Int]}

# Copy what the kept folders lack from the root filesystem of GENERATION mounted at ROOT. A copy can take minutes, so CONSOLE says so first. COPIED is what this boot copied from the other slot before.
proc take_from(system: InstalledSystem, root: Path, generation: Str, console: Path, copied: Map[Int]) -> Result[Taken, Error] {
  let state = system.state_dir.parent()
  let kept = state / kept_path
  var entries: List[saved_files.RootEntry] = []
  for name in kept_files.kept_folders {
    let found = if (root / name).exists(follow_symlinks: false)? { installed_disk.root_entries(root, root / name)? } else { [] }
    entries += [entry for entry in found if ! (caches |> any { |cache| f"{entry.path}/".starts_with(f"{cache}/") })]
  }

  let plan = kept_files.takeover(root, generation, kept, entries, installed_disk.changed_ns(fp"{root}/{installed_receipt_path}")?, copied)?
  if plan.size > 0 {
    let needed = plan.size + spare_bytes
    let free = installed_disk.free_bytes(state)?
    guard free >= needed else { fail f"the state partition has {free / 1MiB} MiB free and they need {whole_mib(needed)} MiB" }
    let _ = console.write(f"LAPUTA_STATE_NOTICE copying {whole_mib(plan.size)} MiB of files saved in generation {generation} to /{kept_path}; leave the machine on\n")
  }

  kept_files.take_over(root, plan, kept, state / saved_files_path)
  var notices = [f"/{name} is not a folder in generation {generation}, so nothing was copied from it" for name in plan.links]
  let aside = [@plan.newer, @plan.clashes]
  if ! aside.is_empty() {
    notices += [f"these files were changed in two systems; the last change is in place and the other is in /{saved_files_path}:{file_list(aside)}"]
  }
  var times: Map[Int] = {}
  for name in [@plan.files, @plan.newer] { times[name.display()] = plan.taken.get(name.display())? }
  Ok(Taken(notices:, copied: times))
}

## Fill the folders that updates keep with what people saved in either root slot, before early boot binds them. Returns what was not copied and why. It stays where it is, and the next boot tries again.
export proc fill_kept_folders(system: InstalledSystem, console: Path) [fs, process, error] -> Result[List[Str], Error] {
  let kept = system.state_dir.parent() / kept_path
  var notices: List[Str] = []
  var complete = true
  var copied: Map[Int] = {}
  let running = try {
    let root = installed_disk.open_root()?
    let taken = take_from(system, root, system.generation, console, copied)
    let closed = installed_disk.close_root()
    let result = taken?
    closed?
    result
  }
  match running {
    Ok(result) => { notices += result.notices; copied = result.copied }
    Err(problem) => { complete = false; notices += [f"files saved in the running system were not copied to /{kept_path}: {problem.message}"] }
  }

  let recorded = slot_generation(system.state_dir, system.other)
  if let Err(problem) = recorded {
    complete = false
    notices += [f"files saved in the system on {system.other.device} are still only there: {problem.message}"]
  }
  let held = recorded ?? null
  if held != null {
    let other = try {
      let root = installed_disk.open_slot(system.other.device)?
      let taken = take_from(system, root, held, console, copied)
      let closed = installed_disk.close_slot()
      let result = taken?
      closed?
      result
    }
    match other {
      Ok(result) => notices += result.notices
      Err(problem) => { complete = false; notices += [f"files saved in generation {held} are still only on {system.other.device}: {problem.message}"] }
    }
  }

  if complete {
    let settled = try {
      kept_files.create_kept_folders(kept)
      kept_files.forget_others(kept, [system.generation, held ?? system.generation])?
    }
    if let Err(problem) = settled { notices += [f"/{kept_path} is not complete: {problem.message}"] }
  }

  notices
}

# A boot that cannot be counted is given up at once, because a candidate that cannot be recorded cannot be confirmed.
proc settle_attempt(system: InstalledSystem, record: activation.ActivationRecord) -> Result[BootSettled, Error] {
  let fell_back = f"LAPUTA_GENERATION_FELL_BACK {record.current.id}"
  let withdrawn = withdraw_next()
  let counted = activation.activation_count_boot(system.state_dir)
  if let Err(problem) = counted {
    return Ok(BootSettled(reboot: true, notices: [f"LAPUTA_GENERATION_UNCOUNTED {problem.message}", fell_back]))
  }

  match counted? {
    activation.FellBack(_) => Ok(BootSettled(reboot: true, notices: [fell_back]))
    activation.PendingBoot(boot) => {
      let attempt = f"LAPUTA_GENERATION_ATTEMPT {boot.id} {boot.serial}"
      Ok(BootSettled(reboot: false, notices: if let Err(problem) = withdrawn { [attempt, f"LAPUTA_GENERATION_NOTICE {problem.message}"] } else { [attempt] }))
    }
  }
}

pure unconfirmed_reason(pending: Str, attempts: Int, outcome: boot_next.BootNextOutcome) -> Str {
  return f"generation {pending} was not confirmed" when attempts > 0
  match outcome {
    boot_next.Taken => f"generation {pending} did not reach its early userspace"
    boot_next.Ignored => f"the firmware did not start generation {pending} although BootNext asked for it"
    boot_next.Forgotten => f"the firmware lost the boot entry of generation {pending}; it does not keep its variables"
  }
}

# The current generation is live and running, so nothing but the record is left to settle, and a state filesystem that takes no record does not stop the boot.
proc settle_unconfirmed(system: InstalledSystem, record: activation.ActivationRecord, pending: Str) -> Result[BootSettled, Error] {
  var notices = [f"LAPUTA_GENERATION_FELL_BACK {record.current.id}"]
  match withdraw_next() {
    Ok(outcome) => {
      notices += [f"LAPUTA_GENERATION_NOTICE {unconfirmed_reason(pending, record.boot_attempts, outcome)}"]
      if outcome == .Forgotten {
        let _ = fp"{system.state_dir}/{lost_entry_name}".write(boot_id_path.read_text()?)
      }
    }
    Err(problem) => notices += [f"LAPUTA_GENERATION_NOTICE {problem.message}"]
  }
  if let Err(problem) = activation.activation_fall_back(system.state_dir) {
    notices += [f"LAPUTA_GENERATION_UNRECORDED {problem.message}"]
  }
  BootSettled(reboot: false, notices:)
}

## Count this boot of a pending generation, record that one was not confirmed, or finish a confirmation that was cut.
export proc settle_boot(system: InstalledSystem) [fs, process, time, error] -> Result[BootSettled, Error] {
  let held = hold_operations(system.state_dir)?
  let record = activation.activation_status(system.state_dir)?
  let loader = if let Ok(target) = live_target(system) { target.generation } else { "no generation" }
  match boot_standing(record, system.generation, loader) {
    Settled => Ok(BootSettled(reboot: false, notices: []))
    Unselected(message) => Ok(BootSettled(reboot: false, notices: [f"LAPUTA_GENERATION_NOTICE {message}"]))
    Unconfirmed(pending) => settle_unconfirmed(system, record, pending)
    Attempt => settle_attempt(system, record)
    Restore(_) => {
      adopt(system, false, record.current, null)
      Ok(BootSettled(reboot: true, notices: [f"LAPUTA_GENERATION_RESTORED {record.current.id}"]))
    }
  }
}
