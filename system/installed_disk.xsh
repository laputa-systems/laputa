##! The devices of an installed disk: its ESP, its root slots, and the loader stub of the running generation.
use system.efi
use system.saved_files

const esp_mount = p"/run/laputa-esp"
const slot_mount = p"/run/laputa-slot"
const root_mount = p"/run/laputa-root"
const variables_mount = p"/run/laputa-efivars"

## A slot device that does not hold a sound filesystem.
export error InstalledDiskError = Failed(message: Str)

## Mount ESP and return its loader directory. The caller closes it with `close_esp`.
export proc open_esp(esp: Path, options: List[Str]) [fs, process, error] -> Result[Path, Error] {
  esp_mount.mkdir()
  linux.mount(esp.bytes(), esp_mount, fstype: "vfat", options:)
  fp"{esp_mount}/EFI/BOOT"
}

## Unmount ESP and write out what its device holds.
export proc close_esp(esp: Path) [fs, process, error] -> Result[Unit, Error] {
  let written = write_out(esp_mount)
  linux.umount(esp_mount)
  written?
  flush_device(esp)
}

## Mount the firmware's variables and return where. The caller closes them with `close_variables`.
export proc open_variables() [fs, process, error] -> Result[Path, Error] {
  guard p"/sys/firmware/efi/efivars".exists()? else {
    return Err(InstalledDiskError.Failed("this system was not started by UEFI firmware that offers its variables"))
  }
  variables_mount.mkdir()
  if let Err(problem) = linux.mount(b"efivarfs", variables_mount, fstype: "efivarfs") {
    return Err(InstalledDiskError.Failed(f"the firmware's variables are not available: {problem.message}"))
  }
  variables_mount
}

## Unmount what `open_variables` mounted.
export proc close_variables() [process, error] -> Result[Unit, Error] {
  linux.umount(variables_mount)
}

## Mount the root filesystem on DEVICE read-only and return where. The caller closes it with `close_slot`.
export proc open_slot(device: Path) [fs, process, error] -> Result[Path, Error] {
  slot_mount.mkdir()
  linux.mount(device.bytes(), slot_mount, fstype: "ext4", options: ["ro"])
  slot_mount
}

## Unmount what `open_slot` mounted.
export proc close_slot() [process, error] -> Result[Unit, Error] {
  linux.umount(slot_mount)
}

## Mount the running root filesystem a second time, without anything that is mounted over its folders, and return where. The caller closes it with `close_root`.
export proc open_root() [fs, process, error] -> Result[Path, Error] {
  root_mount.mkdir()
  linux.mount(b"/", root_mount, options: ["bind"])
  root_mount
}

## Unmount what `open_root` mounted.
export proc close_root() [process, error] -> Result[Unit, Error] {
  linux.umount(root_mount)
}

## When the inode of FILE last changed. No program can set that time.
export proc changed_ns(file: Path) [fs, error] -> Result[Int, Error] {
  fs.stat(file)?.ctime_ns
}

## Every file and folder below FOLDER, a folder of the root filesystem mounted at ROOT, each folder before what it holds.
export proc root_entries(root: Path, folder: Path) [fs, error] -> Result[List[saved_files.RootEntry], Error] {
  collect {
    for file in saved_files.tree(folder)? {
      let stat = fs.stat(file)?
      yield saved_files.RootEntry(path: file.strip_prefix(root)?, kind: stat.kind, changed_ns: stat.ctime_ns, inode: stat.ino)
    }
  }
}

## How many bytes can still be written to the filesystem that holds DIRECTORY.
export proc free_bytes(directory: Path) [fs, error] -> Result[Int, Error] {
  let space = fs.statvfs(directory)?
  Ok(space.blocks_available * space.fragment_size)
}

## Write out what the filesystem mounted at MOUNT still holds. Nothing after its unmount says that the device refused a file, so call it before.
export proc write_out(mount: Path) [fs, error] -> Result[Unit, Error] {
  if let Err(problem) = fs.sync_path(mount, mode: "filesystem") {
    return Err(InstalledDiskError.Failed(f"the device of {mount} did not take everything that was written to it: {problem.message}"))
  }
}

## Write DEVICE out and drop what the kernel caches of it, so the next read comes from the device. The ioctl that drops the cache also writes it out, but doesn't say when the device refuses a write. The sync does, once, so it comes first.
export proc flush_device(device: Path) [fs, process, error] -> Result[Unit, Error] {
  if let Err(problem) = fs.fsync(device) {
    return Err(InstalledDiskError.Failed(f"{device} did not take everything that was written to it: {problem.message}"))
  }
  linux.blockdev_flush(device)
}

## Grow the unmounted filesystem on DEVICE to fill it.
export proc grow_filesystem(device: Path) [process, error] -> Result[Unit, Error] {
  let grown = process.run(process.command_argv(p"/usr/bin/resize2fs", ["resize2fs", device], p"/", {}))?
  guard grown.ok else { return Err(InstalledDiskError.Failed(f"resize2fs failed on {device}")) }
}

## Require a clean unmounted filesystem on DEVICE without changing it.
export proc check_filesystem(device: Path) [process, error] -> Result[Unit, Error] {
  let checked = process.run(process.command_argv(p"/usr/bin/e2fsck", ["e2fsck", "-fn", device], p"/", {}))?
  guard checked.ok else { return Err(InstalledDiskError.Failed(f"e2fsck found damage on {device}")) }
}

## The EFI stub of the running generation.
export proc running_stub() [fs, error] -> Result[efi.EfiStub, Error] {
  let stub = efi.efi_find_stub(fp"/{efi.efi_stub_directory}")?
  guard stub != null else { return Err(InstalledDiskError.Failed("the running generation has no EFI stub")) }
  stub
}
