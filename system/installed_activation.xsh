##! Activate, confirm, and roll back whole generations on an installed disk: the root slots, the loader that selects one, and the activation record that decides between them.
use system.activation
use system.efi
use system.image
use system.installed_loader
use system.installed_state

const esp_mount = p"/run/laputa-esp"
const slot_mount = p"/run/laputa-slot"
const kernel_name = "vmlinuz"
const receipt_path = "var/lib/laputa/generation.json"
const lifecycle_path = "usr/lib/laputa-lifecycle/installed-state-boot.xsh"
const slot_directory = "slots"
const incoming_name = "incoming"
const copy_chunk_bytes = 16MiB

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

## Where the activation record and images of the state filesystem mounted at STATE are.
export pure generations_directory(state: Path) -> Path {
  fp"{state}/generations"
}

## The identity of the generation with generation receipt digest RECEIPT_SHA256 and kernel digest KERNEL_SHA256. Two generations with the same root and different kernels are different generations.
export pure installed_generation(receipt_sha256: Str, kernel_sha256: Str) -> activation.GenerationReceipt {
  let id = bytes.from_text(f"laputa-installed-generation-1\nreceipt\t{receipt_sha256}\nkernel\t{kernel_sha256}\n").sha256().hex()
  activation.GenerationReceipt(id:, kernel: kernel_sha256, root_digest: receipt_sha256)
}

pure refuse(message: Str) -> Error {
  InstalledActivationError.Refused(message)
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

proc with_loader_target(system: InstalledSystem) -> Result[installed_loader.LoaderTarget, Error] {
  esp_mount.mkdir()
  linux.mount(system.esp.bytes(), esp_mount, fstype: "vfat", options: ["ro"])
  defer linux.umount(esp_mount)
  installed_loader.live_loader_target(fp"{esp_mount}/EFI/BOOT")?
}

proc select_slot(system: InstalledSystem, slot: Slot, receipt: activation.GenerationReceipt, stop_at: installed_loader.LoaderStep?) {
  let stub = fp"/{efi.efi_stub_path}".read_bytes()?
  let kernel = fp"{system.state_dir}/images/{receipt.id}/kernel".read_bytes()?
  guard kernel.sha256().hex() == receipt.kernel else { return Err(refuse(f"the retained kernel of {receipt.id} is damaged")) }
  let target = installed_loader.LoaderTarget(root_partuuid: slot.partuuid, generation: receipt.id)
  let bundle = efi.efi_bundle(stub, kernel, installed_loader.loader_cmdline(target))?

  esp_mount.mkdir()
  linux.mount(system.esp.bytes(), esp_mount, fstype: "vfat")
  let replaced = installed_loader.replace_loader(fp"{esp_mount}/EFI/BOOT", bundle, stop_at)
  let unmounted = linux.umount(esp_mount)
  replaced?
  unmounted?
  linux.blockdev_flush(system.esp)
}

proc check_slot(slot: Slot, receipt: activation.GenerationReceipt) {
  slot_mount.mkdir()
  linux.mount(slot.device.bytes(), slot_mount, fstype: "ext4", options: ["ro"])
  defer linux.umount(slot_mount)
  guard hash.sha256(fp"{slot_mount}/{receipt_path}")?.hex() == receipt.root_digest else {
    return Err(refuse(f"{slot.device} does not hold the generation written to it"))
  }
  for needed in [lifecycle_path, efi.efi_stub_path] {
    guard fp"{slot_mount}/{needed}".exists()? else {
      return Err(refuse(f"the generation has no {needed}, so it cannot run from an installed disk"))
    }
  }
}

proc write_slot(slot: Slot, disk: Path) {
  let length: Int = disk.metadata()?.size
  guard length <= slot.bytes else {
    return Err(refuse(f"the root image needs {length} bytes and {slot.device} has {slot.bytes}"))
  }

  var offset = 0
  while offset < length {
    let want: Int = if length - offset < copy_chunk_bytes { length - offset } else { copy_chunk_bytes }
    let block = bytes.read_at(disk, offset, want)?
    let written = bytes.write_at(slot.device, offset, block, create: false)?
    guard block.len() == want and written == want else {
      return Err(refuse(f"short copy to {slot.device} at byte {offset}"))
    }
    offset += want
  }

  linux.blockdev_flush(slot.device)
  let grown = process.run(process.command_argv(p"/usr/bin/resize2fs", ["resize2fs", slot.device], p"/", {}))?
  guard grown.ok else { return Err(refuse(f"resize2fs failed on {slot.device}")) }
  linux.blockdev_flush(slot.device)
}

# Give RECEIPT a complete slot: the running one if it holds RECEIPT, or the other one, written from the retained image unless it already holds it. The live loader must not name a slot that is about to be written.
proc prepare_slot(system: InstalledSystem, receipt: activation.GenerationReceipt) -> Result[Slot, Error] {
  return Ok(system.running) when system.generation == receipt.id
  return Ok(system.other) when slot_generation(system.state_dir, system.other)? == receipt.id

  let live = with_loader_target(system)?
  guard live.root_partuuid == system.running.partuuid else {
    return Err(refuse(f"the live loader names {system.other.device}, which this would overwrite; run laputa-generation rollback first"))
  }

  let image = activation.activation_verify_image(system.state_dir, receipt)?
  forget_slot(system.state_dir, system.other)
  write_slot(system.other, image.disk_file)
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

proc bundle_generation(bundle: Path) -> Result[activation.GenerationReceipt, Error] {
  for name in ["generation.json", kernel_name, "disk.img"] {
    guard fp"{bundle}/{name}".is_file()? else { return Err(refuse(f"{bundle} has no {name}")) }
  }
  installed_generation(hash.sha256(fp"{bundle}/generation.json")?.hex(), hash.sha256(fp"{bundle}/{kernel_name}")?.hex())
}

proc admit_bundle(system: InstalledSystem, record: activation.ActivationRecord, candidate: activation.GenerationReceipt, bundle: Path) {
  let state_dir = system.state_dir
  let _ = activation.activation_collect_images(state_dir)?
  clear_leftovers(state_dir)
  let incoming = fp"{state_dir}/{incoming_name}"
  incoming.mkdir()
  let root_image = fp"{incoming}/root.ext4"
  if ! fp"{state_dir}/images/{candidate.id}".exists()? {
    image.extract_root_partition(fp"{bundle}/disk.img", root_image)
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
export proc activate_bundle(system: InstalledSystem, bundle: Path, stop_at: installed_loader.LoaderStep? = null) [fs, process, time, error] -> Result[Str, Error] {
  let candidate = bundle_generation(bundle)?
  let record = activation.activation_status(system.state_dir)?
  guard candidate.id != record.current.id else { return Err(refuse(f"generation {candidate.id} is already current")) }
  guard candidate.id != system.generation else { return Err(refuse(f"generation {candidate.id} is already running; confirm it or roll back")) }
  if let pending = record.pending {
    guard pending.id == candidate.id else {
      return Err(refuse(f"generation {pending.id} is pending; confirm it or roll back first"))
    }
  } else {
    admit_bundle(system, record, candidate, bundle)
  }

  let slot = prepare_slot(system, candidate)?
  activation.activation_stage(system.state_dir, candidate) when record.pending == null
  select_slot(system, slot, candidate, stop_at)
  candidate.id
}

## Make the running candidate current and keep the generation it replaces as the fallback.
export proc confirm_running(system: InstalledSystem) [fs, time, error] -> Result[Str, Error] {
  activation.activation_confirm_health(system.state_dir, system.generation)
  system.generation
}

## Return to the previous generation: abandon a candidate, or stage the retained fallback of a confirmed one. Running it again after an interruption finishes the work.
export proc roll_back(system: InstalledSystem, stop_at: installed_loader.LoaderStep? = null) [fs, process, time, error] -> Result[Str, Error] {
  let record = activation.activation_status(system.state_dir)?
  let interrupted = record.last_operation == activation.ACTIVATION_ROLLBACK_STAGED
  let target = if let pending = record.pending {
    if interrupted { pending } else { record.current }
  } else {
    guard record.fallback.id != record.current.id else { return Err(refuse("no earlier generation is retained")) }
    record.fallback
  }

  let slot = prepare_slot(system, target)?
  if record.pending == null {
    activation.activation_stage_fallback(system.state_dir)
  } else if ! interrupted {
    activation.activation_abandon(system.state_dir)
  }
  select_slot(system, slot, target, stop_at)
  target.id
}

## Count this boot of a pending generation. True means the live loader now names another generation and the machine must reboot into it.
export proc settle_boot(system: InstalledSystem) [fs, process, time, error] -> Result[Bool, Error] {
  let record = activation.activation_status(system.state_dir)?
  match boot_standing(record, system.generation, with_loader_target(system)?.generation) {
    Settled => false
    Unselected(message) => {
      p"/dev/console".write(f"LAPUTA_GENERATION_NOTICE {message}\n")
      false
    }
    Attempt => match activation.activation_begin_boot(system.state_dir)? {
      activation.PendingBoot(boot) => {
        p"/dev/console".write(f"LAPUTA_GENERATION_ATTEMPT {boot.id} {boot.serial}\n")
        false
      }
      activation.FellBack(_) => {
        select_slot(system, prepare_slot(system, record.fallback)?, record.fallback, null)
        p"/dev/console".write(f"LAPUTA_GENERATION_FELL_BACK {record.fallback.id}\n")
        true
      }
    }
    Restore(_) => {
      select_slot(system, prepare_slot(system, record.current)?, record.current, null)
      p"/dev/console".write(f"LAPUTA_GENERATION_RESTORED {record.current.id}\n")
      true
    }
  }
}
