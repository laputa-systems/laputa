##! Activate, confirm, and roll back whole generations on an installed disk: the root slots, the loader that selects one, and the activation record that decides between them.
use system.activation
use system.efi
use system.image
use system.installed_disk
use system.installed_loader
use system.installed_state

const kernel_name = "vmlinuz"
const disk_name = "disk.img"
const receipt_name = "generation.json"
## The `sha256sum` file of a published profile bundle.
export const bundle_sums_name = "SHA256SUMS"
## The files of a published profile bundle that an activation reads.
export const bundle_file_names = [receipt_name, kernel_name, disk_name]
const receipt_path = "var/lib/laputa/generation.json"
const lifecycle_path = "usr/lib/laputa-lifecycle/installed-state-boot.xsh"
const slot_directory = "slots"
const incoming_name = "incoming"
const copy_chunk_bytes = 16MiB
const slot_stop_name = "slot-partial"
const fallback_stop_name = "fallback-recorded"

## An activation the installed system refuses.
export error InstalledActivationError = Refused(message: Str)

## One root slot.
export type Slot = {device: Path, partuuid: Str, bytes: Int}

## The running generation and the disk it was booted from.
export type InstalledSystem = {generation: Str, running: Slot, other: Slot, esp: Path, state_dir: Path}

## What early boot has to do about the generation it is running.
export enum BootStanding {
  Settled,
  Attempt,
  Unselected(Str),
  Restore(Str),
}

## What early boot did about the generation it is running: whether the live loader now names another one, so the machine must reboot, and what to say on the console.
export type BootSettled = {reboot: Bool, notices: List[Str]}

## Where a proof can cut the power: halfway through a slot, between recording a fallback and selecting it, or at a step of the loader replacement.
export enum ActivationStop { SlotPartial, FallbackRecorded, Loader(installed_loader.LoaderStep) }

## The stop NAME names.
export pure parse_activation_stop(name: Str) -> Result[ActivationStop, Error] {
  return Ok(SlotPartial) when name == slot_stop_name
  return Ok(FallbackRecorded) when name == fallback_stop_name
  Ok(Loader(installed_loader.parse_loader_step(name)?))
}

pure loader_stop(stop_at: ActivationStop?) -> installed_loader.LoaderStep? {
  return null when stop_at == null

  match stop_at {
    Loader(step) => step
    SlotPartial | FallbackRecorded => null
  }
}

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
  for part in table.partitions {
    continue unless part.name in ["LAPUTA_ROOT", installed_state.second_slot_name]
    let name = disk.partitions.get(part.name)?
    let slot = Slot(device: fp"/dev/{name}", partuuid: part.uuid.lower(), bytes: part.size * table.sector_size)
    if name == running_name { running = slot } else { other = slot }
  }

  guard running != null and other != null else { return Err(refuse(f"{disk.disk} does not have two root slots")) }
  Ok(InstalledSystem(
    generation: target.generation,
    running:,
    other:,
    esp: fp"/dev/{disk.partitions.get("LAPUTA_ESP")?}",
    state_dir: generations_directory(installed_state.installed_state_root),
  ))
}

## Decide what a boot of generation RUNNING means for RECORD, when the live loader names LOADER. A loader that names another generation means the operator started PREVIOUS.EFI, which early boot leaves alone.
export pure boot_standing(record: activation.ActivationRecord, running: Str, loader: Str) -> BootStanding {
  if let pending = record.pending {
    return Attempt when pending.id == running
    return Unselected(f"generation {pending.id} is pending but the loader does not select it; run the interrupted laputa-generation command again")
  }

  return Settled when record.current.id == running
  return Restore(record.current.id) when loader == running
  Unselected(f"generation {running} was started by hand; the live loader names {loader}")
}

proc live_target(system: InstalledSystem) -> Result[installed_loader.LoaderTarget, Error] {
  let boot = installed_disk.open_esp(system.esp, ["ro"])?
  let target = installed_loader.live_loader_target(boot)
  installed_disk.close_esp(system.esp)
  target?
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

proc select_slot(system: InstalledSystem, slot: Slot, receipt: activation.GenerationReceipt, stop_at: ActivationStop?) {
  let stub = installed_disk.running_stub()?
  let target = installed_loader.LoaderTarget(root_partuuid: slot.partuuid, generation: receipt.id)
  let boot = installed_disk.open_esp(system.esp, [])?
  let replaced = try {
    let kernel = generation_kernel(system, receipt, boot)?
    let bundle = efi.efi_bundle(stub, kernel, installed_loader.loader_cmdline(target))?
    installed_loader.replace_loader(boot, bundle, loader_stop(stop_at))
  }
  let closed = installed_disk.close_esp(system.esp)
  replaced?
  closed?
}

proc check_slot(slot: Slot, receipt: activation.GenerationReceipt) {
  let root = installed_disk.open_slot(slot.device)?
  let checked = try {
    guard hash.sha256(fp"{root}/{receipt_path}")?.hex() == receipt.root_digest else {
      return Err(refuse(f"{slot.device} does not hold the generation written to it"))
    }
    for needed in [lifecycle_path, efi.efi_stub_path] {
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
    return Err(refuse(f"the live loader names {system.other.device}, which this would overwrite; run laputa-generation rollback first"))
  }

  let image = activation.activation_verify_image(system.state_dir, receipt)?
  forget_slot(system.state_dir, system.other)
  write_slot(system.other, image.disk_file, stop_at)
  check_slot(system.other, receipt)
  record_slot(system.state_dir, system.other, receipt.id)
  Ok(system.other)
}

# Remove what an interrupted publication left. A published image is a directory named by its generation, and everything else under images is a temporary.
proc clear_leftovers(state_dir: Path) {
  fp"{state_dir}/{incoming_name}".remove(missing_ok: true)
  for entry in fs.children(fp"{state_dir}/images")? {
    entry.path.remove() when entry.name.starts_with(".")
  }
}

## Publish the kernel and root filesystem image of a generation into STATE_DIR unless they are already there, and return their admission.
export proc publish_generation(state_dir: Path, receipt: activation.GenerationReceipt, kernel: Path, root_image: Path) [fs, error] -> Result[activation.ImageAdmission, Error] {
  if fp"{state_dir}/images/{receipt.id}".exists()? {
    return activation.activation_image_admission(state_dir, receipt)
  }

  activation.activation_publish_image(state_dir, receipt, kernel, root_image, activation.ACTIVATION_STATE_FORMAT)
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

proc admit_bundle(system: InstalledSystem, record: activation.ActivationRecord, candidate: activation.GenerationReceipt, bundle: Path, digests: Map[Str]) {
  let state_dir = system.state_dir
  let _ = activation.activation_collect_images(state_dir)?
  clear_leftovers(state_dir)
  let incoming = fp"{state_dir}/{incoming_name}"
  incoming.mkdir()
  let root_image = fp"{incoming}/root.ext4"
  if ! fp"{state_dir}/images/{candidate.id}".exists()? {
    let _ = bundle_file(bundle, digests, disk_name)?
    image.extract_root_partition(fp"{bundle}/{disk_name}", root_image)
  }
  let admission = publish_generation(state_dir, candidate, fp"{bundle}/{kernel_name}", root_image)?
  incoming.remove()

  let kept = [
    item
    for item in record.admission_policy.images
    if item.generation.id in [record.current.id, record.fallback.id] and item.generation.id != candidate.id
  ]
  activation.activation_update_policy(state_dir, activation.AdmissionPolicy(revision: record.admission_policy.revision + 1, images: [@kept, admission]))
}

## Make the generation in BUNDLE, a published profile bundle, the next one to boot. Running it again after an interruption finishes the work.
export proc activate_bundle(system: InstalledSystem, bundle: Path, stop_at: ActivationStop? = null) [fs, process, time, error] -> Result[Str, Error] {
  let held = hold_operations(system.state_dir)?
  let digests = bundle_digests(bundle)?
  let candidate = installed_generation(bundle_file(bundle, digests, receipt_name)?, bundle_file(bundle, digests, kernel_name)?)
  let record = activation.activation_status(system.state_dir)?
  guard candidate.id != record.current.id else { return Err(refuse(f"generation {candidate.id} is already current")) }
  guard candidate.id != system.generation else { return Err(refuse(f"generation {candidate.id} is already running; confirm it or roll back")) }
  if let pending = record.pending {
    guard pending.id == candidate.id else {
      return Err(refuse(f"generation {pending.id} is pending; confirm it or roll back first"))
    }
  } else {
    admit_bundle(system, record, candidate, bundle, digests)
  }

  let slot = prepare_slot(system, candidate, stop_at)?
  activation.activation_stage(system.state_dir, candidate) when record.pending == null
  select_slot(system, slot, candidate, stop_at)
  candidate.id
}

## Make the running candidate current and keep the generation it replaces as the fallback.
export proc confirm_running(system: InstalledSystem) [fs, time, error] -> Result[Str, Error] {
  let held = hold_operations(system.state_dir)?
  activation.activation_confirm_health(system.state_dir, system.generation)
  system.generation
}

## Return to the previous generation: abandon a candidate, or stage the retained fallback of a confirmed one. Running it again after an interruption finishes the work.
export proc roll_back(system: InstalledSystem, stop_at: ActivationStop? = null) [fs, process, time, error] -> Result[Str, Error] {
  let held = hold_operations(system.state_dir)?
  let record = activation.activation_status(system.state_dir)?
  let staged = record.last_operation == activation.ACTIVATION_ROLLBACK_STAGED
  let given_up = record.last_operation in [activation.ACTIVATION_ABANDONED, activation.ACTIVATION_FELL_BACK]
  guard record.pending != null or record.fallback.id != record.current.id or given_up else {
    return Err(refuse("no earlier generation is retained"))
  }

  let target = if let pending = record.pending {
    if staged { pending } else { record.current }
  } else if given_up {
    record.current
  } else {
    record.fallback
  }

  let slot = prepare_slot(system, target, stop_at)?
  if record.pending != null {
    activation.activation_abandon(system.state_dir) when ! staged
  } else if ! given_up {
    activation.activation_stage_fallback(system.state_dir)
  }
  select_slot(system, slot, target, stop_at)
  target.id
}

proc return_to(system: InstalledSystem, receipt: activation.GenerationReceipt, notices: List[Str]) -> Result[BootSettled, Error] {
  select_slot(system, prepare_slot(system, receipt, null)?, receipt, null)
  BootSettled(reboot: true, notices:)
}

# A boot that cannot be counted falls back at once, because an uncounted candidate would run for good without a confirmation.
proc settle_attempt(system: InstalledSystem, record: activation.ActivationRecord, stop_at: ActivationStop?) -> Result[BootSettled, Error] {
  let fell_back = f"LAPUTA_GENERATION_FELL_BACK {record.fallback.id}"
  let counted = activation.activation_count_boot(system.state_dir)
  if let Err(problem) = counted {
    return return_to(system, record.fallback, [f"LAPUTA_GENERATION_UNCOUNTED {problem.message}", fell_back])
  }

  match counted? {
    activation.PendingBoot(boot) => Ok(BootSettled(reboot: false, notices: [f"LAPUTA_GENERATION_ATTEMPT {boot.id} {boot.serial}"]))
    activation.FellBack(_) => {
      installed_loader.halt_at(fallback_stop_name) when stop_at == FallbackRecorded
      return_to(system, record.fallback, [fell_back])
    }
  }
}

## Count this boot of a pending generation, or return the disk to the generation its record names.
export proc settle_boot(system: InstalledSystem, stop_at: ActivationStop? = null) [fs, process, time, error] -> Result[BootSettled, Error] {
  let held = hold_operations(system.state_dir)?
  let record = activation.activation_status(system.state_dir)?
  let loader = if let Ok(target) = live_target(system) { target.generation } else { "no generation" }
  match boot_standing(record, system.generation, loader) {
    Settled => Ok(BootSettled(reboot: false, notices: []))
    Unselected(message) => Ok(BootSettled(reboot: false, notices: [f"LAPUTA_GENERATION_NOTICE {message}"]))
    Restore(_) => return_to(system, record.current, [f"LAPUTA_GENERATION_RESTORED {record.current.id}"])
    Attempt => settle_attempt(system, record, stop_at)
  }
}
