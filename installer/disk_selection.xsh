##! Tell which disks an installation may erase, from the Linux block-device sysfs tree.
use system.installed_state

## A disk the installer refuses to write to.
export error DiskSelectionError = Refused(message: Str)

## What a disk holds. Occupied names its contents, and Busy who uses it.
export enum DiskUse { Blank, Occupied(Str), Medium, Busy(Str) }

## One disk and what it holds.
export type DiskCandidate = {device: Path, use: DiskUse}

## The next step towards a target: install on a disk, ask before erasing one that holds something, or ask for one, offering a blank default.
export enum DiskChoice { Install(Path), Confirm(DiskCandidate), Ask(Path?) }

proc partition_directory(sys_block: Path, partuuid: Str) -> Result[Path, Error] {
  return Err(error.failure("empty PARTUUID")) when partuuid == ""
  var found: Path? = null
  for disk in fs.children(sys_block)? {
    for entry in fs.children(disk.path)? {
      let uevent = fp"{entry.path}/uevent"
      if entry.kind == "dir" and entry.name.starts_with(disk.name) and fp"{entry.path}/partition".exists() and uevent.exists() {
        if f"PARTUUID={partuuid}" in uevent.read_lines()? {
          return Err(error.failure(f"multiple partitions have PARTUUID {partuuid}")) when found != null
          found = entry.path
        }
      }
    }
  }
  return Ok(found) when found != null
  Err(error.failure(f"no partition has PARTUUID {partuuid}"))
}

## The device node of the unique partition with PARTUUID under SYS_BLOCK.
export proc partition_device(sys_block: Path, partuuid: Str) [fs, error] -> Result[Path, Error] {
  let partition = partition_directory(sys_block, partuuid)?
  fp"/dev/{partition.name()}"
}

## The unique PARTUUID partition on the disk containing the unique ROOT_PARTUUID partition.
export proc partition_device_on_medium(sys_block: Path, root_partuuid: Str, partuuid: Str) [fs, error] -> Result[Path, Error] {
  let root = partition_directory(sys_block, root_partuuid)?
  let partition = partition_directory(sys_block, partuuid)?
  return Err(error.failure(f"PARTUUID {partuuid} is not on the installer medium")) when partition.parent() != root.parent()
  fp"/dev/{partition.name()}"
}

## Report whether any disk has a partition named LAPUTA_ROOT, the finished target root.
export proc ci_target_installed(
  sys_block: Path,
  disks: List[Path],
) [fs, error] -> Result[Bool, Error] {
  for disk in disks {
    let block = fp"{sys_block}/{disk.name}"
    for entry in fs.children(block)? {
      if entry.kind == "dir" and entry.name.starts_with(disk.name) {
        let partition_marker = fp"{block}/{entry.name}/partition"
        let uevent = fp"{block}/{entry.name}/uevent"

        if partition_marker.exists() and uevent.exists() {
          return true when "PARTNAME=LAPUTA_ROOT" in uevent.read_lines()?
        }
      }
    }
  }

  false
}

proc partition_directories(block: Path) -> Result[List[Path], Error] {
  [
    entry.path
    for entry in fs.children(block)?
    if entry.kind == "dir" and entry.name.starts_with(block.name()) and fp"{entry.path}/partition".exists()?
  ]
}

proc device_user(directory: Path, mounted: List[Str], swaps: List[Path]) -> Result[Str?, Error] {
  return Ok("it is mounted") when fp"{directory}/dev".read_text()?.trim() in mounted
  return Ok("it holds swap in use") when fp"/dev/{directory.name()}" in swaps

  let holders = fp"{directory}/holders"
  if holders.exists()? {
    for holder in fs.children(holders)? { return Ok(f"{holder.name} uses it") }
  }
  null
}

## The device numbers of the mounted filesystems in MOUNTINFO.
export pure mounted_numbers(mountinfo: Str) -> List[Str] {
  [fields[2] for fields in [line.split(" ") for line in mountinfo.lines()] if fields.len() > 4]
}

## The swap devices in SWAPS, the text of /proc/swaps.
export pure swap_devices(swaps: Str) -> List[Path] {
  [fp"{line.words()[0]}" for line in swaps.lines() if line.starts_with("/")]
}

## Describe DEVICE from its directory under SYS_BLOCK. MEDIUM_PARTUUIDS identifies installer partitions, and SIGNATURES the kinds of partition table or filesystem on the whole disk.
export proc disk_candidate(
  sys_block: Path,
  device: Path,
  medium_partuuids: List[Str],
  mounted: List[Str],
  swaps: List[Path],
  signatures: List[Str],
) [fs, error] -> Result[DiskCandidate, Error] {
  let block = fp"{sys_block}/{device.name()}"
  let partitions = partition_directories(block)?
  var names: List[Str] = []
  for partition in partitions {
    let uevent = fp"{partition}/uevent".read_text()?
    return Ok(DiskCandidate(device:, use: Medium)) when installed_state.uevent_value(uevent, "PARTUUID") in medium_partuuids
    let label = installed_state.uevent_value(uevent, "PARTNAME")
    names += [if label == "" { partition.name() } else { label }]
  }

  for directory in [block, @partitions] {
    if let user = device_user(directory, mounted, swaps)? {
      return Ok(DiskCandidate(device:, use: Busy(f"{directory.name()}: {user}")))
    }
  }

  return Ok(DiskCandidate(device:, use: Occupied(f"partitions {names.join(", ")}"))) when ! names.is_empty()
  return Ok(DiskCandidate(device:, use: Occupied(signatures.join(", ")))) when ! signatures.is_empty()
  DiskCandidate(device:, use: Blank)
}

## Say what CANDIDATE holds.
export pure disk_use_text(candidate: DiskCandidate) -> Str {
  match candidate.use {
    Blank => "blank"
    Occupied(contents) => f"holds {contents}"
    Medium => "holds this installer"
    Busy(user) => f"in use, {user}"
  }
}

pure refuse(message: Str) -> Error {
  DiskSelectionError.Refused(message)
}

## Choose the disk to install on. A disk with contents is erased only when ERASE is set or the operator confirms it by name, which an unattended installation, AUTO, cannot. The installer medium and a disk in use are always refused.
export pure choose_disk(candidates: List[DiskCandidate], requested: Path?, auto: Bool, erase: Bool) -> Result[DiskChoice, Error] {
  if requested != null {
    for candidate in candidates {
      continue unless candidate.device == requested

      return match candidate.use {
        Blank => Ok(Install(candidate.device))
        Occupied(contents) => if erase {
          Ok(Install(candidate.device))
        } else if auto {
          Err(refuse(f"{candidate.device} holds {contents}; pass --erase to destroy it"))
        } else {
          Ok(Confirm(candidate))
        }
        Medium | Busy(_) => Err(refuse(f"{candidate.device} {disk_use_text(candidate)}"))
      }
    }
    return Err(refuse(f"{requested} is not an installable disk"))
  }

  for candidate in candidates {
    if candidate.use == Blank {
      return Ok(if auto { Install(candidate.device) } else { Ask(candidate.device) })
    }
  }
  return Ok(Ask(null)) when ! auto

  if erase {
    for candidate in candidates {
      if candidate.use is Occupied(_) { return Ok(Install(candidate.device)) }
    }
  }
  Err(refuse("no blank disk found; pass --erase to destroy the contents of another one"))
}
