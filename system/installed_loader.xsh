##! The boot loader bundle of an installed x86_64 disk: which root slot and generation it names, and how one bundle replaces another.
use system.efi

## The live loader, which the firmware boots.
export const live_loader_name = "BOOTX64.EFI"
## The loader that was live before the last replacement.
export const previous_loader_name = "PREVIOUS.EFI"
const next_loader_name = "NEXT.EFI"
const previous_copy_name = "PREVIOUS.NEW"
const generation_word = "LAPUTA_INSTALLED_GENERATION="
const root_word = "root=PARTUUID="

## The slot and generation a loader's command line names.
export type LoaderTarget = {root_partuuid: Str, generation: Str}

## Each point in a replacement after which the disk holds something new.
export enum LoaderStep { ReplaceStarted, PreviousCopied, PreviousKept, NextPartial, NextWritten, LoaderRenamed, LoaderSynced, OldLoaderReleased }

## A loader that cannot be read or replaced.
export error LoaderError = Refused(message: Str)

## Every step in the order a replacement reaches them.
export pure loader_steps() -> List[LoaderStep] {
  [.ReplaceStarted, .PreviousCopied, .PreviousKept, .NextPartial, .NextWritten, .LoaderRenamed, .LoaderSynced, .OldLoaderReleased]
}

## The name of STEP on a command line or console.
export pure loader_step_name(step: LoaderStep) -> Str {
  match step {
    ReplaceStarted => "started"
    PreviousCopied => "previous-copied"
    PreviousKept => "previous-kept"
    NextPartial => "next-partial"
    NextWritten => "next-written"
    LoaderRenamed => "renamed"
    LoaderSynced => "synced"
    OldLoaderReleased => "released"
  }
}

## The step NAME names.
export pure parse_loader_step(name: Str) -> Result[LoaderStep, Error] {
  for step in loader_steps() {
    return Ok(step) when loader_step_name(step) == name
  }

  Err(LoaderError.Refused(f"unknown loader step {name}"))
}

## The kernel command line that boots TARGET.
export pure loader_cmdline(target: LoaderTarget) -> Str {
  f"{root_word}{target.root_partuuid} {generation_word}{target.generation}"
}

pure word_value(cmdline: Str, prefix: Str) -> Str? {
  for word in cmdline.split(" ") {
    return word.replace(prefix, with: "") when word.starts_with(prefix)
  }

  null
}

## The slot and generation CMDLINE names, or null when it does not name both.
export pure loader_target(cmdline: Str) -> LoaderTarget? {
  let root_partuuid = word_value(cmdline, root_word)
  let generation = word_value(cmdline, generation_word)
  if root_partuuid == null or generation == null { null } else { LoaderTarget(root_partuuid:, generation:) }
}

## The target of the live loader in BOOT, the ESP's EFI/BOOT directory.
export proc live_loader_target(boot: Path) [fs, error] -> Result[LoaderTarget, Error] {
  let live = fp"{boot}/{live_loader_name}"
  guard live.exists()? else { return Err(LoaderError.Refused("the ESP has no live loader")) }
  let target = loader_target(efi.efi_bundle_cmdline(live.read_bytes()?)?)
  guard target != null else { return Err(LoaderError.Refused("the live loader names no installed generation")) }
  target
}

## Stop for good at the point NAME. A proof cuts the machine's power here, so nothing after this point may run.
export proc halt_at(name: Str) [fs, time, error] -> Result[Unit, Error] {
  p"/dev/console".write(f"LAPUTA_LOADER_STOPPED {name}\n")
  loop { time.sleep(3600s) }
}

proc reached(step: LoaderStep, stop_at: LoaderStep?) {
  halt_at(loader_step_name(step)) when stop_at == step
}

# FAT's syncfs writes everything out but leaves it in the drive's volatile cache. Only an fsync on the filesystem flushes that cache.
proc persist(boot: Path) {
  fs.sync_path(boot, mode: "filesystem")
  fs.fsync(boot)
}

## Make BUNDLE the live loader in BOOT, a directory on a mounted FAT filesystem, and keep the loader it replaces as PREVIOUS.EFI. Power loss at any point leaves one complete live loader, the old one or the new one. STOP_AT halts at one step so a proof can cut the power there.
export proc replace_loader(boot: Path, bundle: Bytes, stop_at: LoaderStep? = null) [fs, time, error] -> Result[Unit, Error] {
  let live = fp"{boot}/{live_loader_name}"
  let next = fp"{boot}/{next_loader_name}"
  let copy = fp"{boot}/{previous_copy_name}"
  for leftover in [next, copy] {
    leftover.remove(missing_ok: true)
  }

  let old = live.read_bytes()?
  return when old == bundle
  reached(.ReplaceStarted, stop_at)

  copy.write(old)
  persist(boot)
  reached(.PreviousCopied, stop_at)
  copy.rename(to: fp"{boot}/{previous_loader_name}", overwrite: true)
  persist(boot)
  reached(.PreviousKept, stop_at)

  if stop_at == .NextPartial {
    next.write(bundle[..bundle.len() / 2])
    persist(boot)
    reached(.NextPartial, stop_at)
  }

  next.write(bundle)
  persist(boot)
  guard next.read_bytes()? == bundle else { return Err(LoaderError.Refused("the new loader does not read back")) }
  reached(.NextWritten, stop_at)

  # FAT frees a replaced file's clusters when its last user closes it. Holding the old loader open until the rename is on disk keeps its clusters intact for as long as the disk's directory entry can still name them.
  let held = fs.lock(live, shared: true)?
  next.rename(to: live, overwrite: true)
  reached(.LoaderRenamed, stop_at)
  persist(boot)
  reached(.LoaderSynced, stop_at)
  fs.unlock(held)
  persist(boot)
  reached(.OldLoaderReleased, stop_at)
}
