##! The devices of an installed disk: its ESP, its root slots, and the loader stub of the running generation.
use system.efi

const esp_mount = p"/run/laputa-esp"
const slot_mount = p"/run/laputa-slot"

## A slot device that does not hold a sound filesystem.
export error InstalledDiskError = Failed(message: Str)

## Mount ESP and return its loader directory. The caller closes it with `close_esp`.
export proc open_esp(esp: Path, options: List[Str]) [fs, process, error] -> Result[Path, Error] {
  esp_mount.mkdir()
  linux.mount(esp.bytes(), esp_mount, fstype: "vfat", options:)
  fp"{esp_mount}/EFI/BOOT"
}

## Unmount ESP and write out what its device holds.
export proc close_esp(esp: Path) [process, error] -> Result[Unit, Error] {
  linux.umount(esp_mount)
  linux.blockdev_flush(esp)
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

## Write DEVICE out and drop what the kernel caches of it, so the next read comes from the device.
export proc flush_device(device: Path) [process, error] -> Result[Unit, Error] {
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
export proc running_stub() [fs, error] -> Result[Bytes, Error] {
  fp"/{efi.efi_stub_path}".read_bytes()
}
