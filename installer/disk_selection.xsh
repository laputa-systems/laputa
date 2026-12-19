##! Inspect CI target partitions through the Linux block-device sysfs tree.
## The device node of the partition with PARTUUID on any disk under SYS_BLOCK. It is an error when no partition has it.
export proc partition_device(sys_block: Path, partuuid: Str) [fs, error] -> Result[Path, Error] {
  for disk in fs.children(sys_block)? {
    for entry in fs.children(disk.path)? {
      let uevent = fp"{entry.path}/uevent"

      if entry.kind == "dir" and entry.name.starts_with(disk.name) and fp"{entry.path}/partition".exists() and uevent.exists() {
        return fp"/dev/{entry.name}" when f"PARTUUID={partuuid}" in uevent.read_text()?
      }
    }
  }

  Err(error.failure(f"no partition has PARTUUID {partuuid}"))
}

## Report whether any disk has a partition with the target PARTUUID.
export proc ci_target_installed(
  sys_block: Path,
  disks: List[Path],
  target_partuuid: Str,
) [fs, error] -> Result[Bool, Error] {
  for disk in disks {
    let block = fp"{sys_block}/{disk.name}"
    for entry in fs.children(block)? {
      if entry.kind == "dir" and entry.name.starts_with(disk.name) {
        let partition_marker = fp"{block}/{entry.name}/partition"
        let uevent = fp"{block}/{entry.name}/uevent"

        if partition_marker.exists() and uevent.exists() {
          return true when f"PARTUUID={target_partuuid}" in uevent.read_text()?
        }
      }
    }
  }

  false
}
