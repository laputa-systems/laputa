##! Find, check, and mount the state partition of an installed disk.
use system.rescue

## Where the state filesystem is mounted before its trees are bound over the root's.
export const installed_state_root = p"/run/laputa-state"
## The GPT name of the state partition.
export const state_partition_name = "LAPUTA_STATE"
## The GPT name of root slot B, which only an installed disk has.
export const second_slot_name = "LAPUTA_ROOT_B"
## The state contract an installed disk shares with the maintained VM images.
export const installed_state_format = "laputa-maintained-state-1"
## The trees a state partition holds.
export const installed_state_trees = ["etc", "home", "var"]
const installed_packages_name = "var/lib/xsh-pm"
## The space left after the state filesystem, which an in-place LUKS2 conversion needs for its header.
export const state_reserved_tail_bytes = 32MiB
## The smallest state partition: mkfs.xfs refuses less than 300 MiB.
export const state_minimum_bytes = 512MiB

## The state partition cannot be used and the system must not start services.
export error InstalledStateError = Unusable(message: Str)

## What the superblock of a state partition says it holds.
export enum StateContent { Ext4State, XfsState, LuksState, UnknownState }

## The partitions of the disk that holds a root partition, by GPT name.
export type InstalledDisk = {disk: Str, partitions: Map[Str]}

## Classify the first 4 KiB of a partition.
export proc state_content(head: Bytes) [error] -> Result[StateContent, Error] {
  return Ok(XfsState) when head[..4] == b"XFSB"
  return Ok(LuksState) when head[..4] == b"LUKS"
  return Ok(Ext4State) when bytes.unpack_le(head, 2, offset: 1080)? == 61267
  Ok(UnknownState)
}

## Name CONTENT in a rescue message.
export pure state_content_text(content: StateContent) -> Str {
  match content {
    Ext4State => "ext4"
    XfsState => "XFS"
    LuksState => "a LUKS volume"
    UnknownState => "no filesystem this system recognizes"
  }
}

## The kernel's MAJOR:MINOR for the filesystem mounted on "/".
export pure root_device_number(mountinfo: Str) -> Result[Str, Error] {
  for line in mountinfo.lines() {
    let fields = line.split(" ")
    return Ok(fields[2]) when fields.len() > 4 and fields[4] == "/"
  }

  Err(InstalledStateError.Unusable("no mounted root filesystem"))
}

## The value NAME has in the sysfs UEVENT text, or an empty string.
export pure uevent_value(uevent: Str, name: Str) -> Str {
  for line in uevent.lines() {
    return line.replace(f"{name}=", with: "") when line.starts_with(f"{name}=")
  }

  ""
}

## The named partitions on the disk that holds partition NUMBER, read from the sysfs tree at SYS.
export proc installed_disk(sys: Path, number: Str) [fs, error] -> Result[InstalledDisk, Error] {
  let partition = fp"{sys}/dev/block/{number}".resolve()?
  guard fp"{partition}/partition".exists()? else {
    return Ok(InstalledDisk(disk: partition.name(), partitions: {}))
  }

  let disk = partition.parent()
  var partitions: Map[Str] = {}
  for entry in fs.children(disk)? {
    if entry.kind == "dir" and fp"{entry.path}/partition".exists()? {
      let label = uevent_value(fp"{entry.path}/uevent".read_text()?, "PARTNAME")
      guard label == "" or label not in partitions else {
        return Err(InstalledStateError.Unusable(f"{disk.name()} has two partitions named {label}"))
      }
      partitions[label] = entry.name
    }
  }

  Ok(InstalledDisk(disk: disk.name(), partitions:))
}

## The state device of an installed disk, or null for a VM image, which has one root and no state partition.
export pure installed_state_device(disk: InstalledDisk) -> Result[Path?, Error] {
  if state_partition_name in disk.partitions {
    let name = disk.partitions.get(state_partition_name)?
    return Ok(fp"/dev/{name}")
  }

  guard second_slot_name not in disk.partitions else {
    return Err(InstalledStateError.Unusable(f"{disk.disk} has no {state_partition_name} partition"))
  }

  Ok(null)
}

proc check_state(device: Path) {
  let content = state_content(bytes.read_at(device, 0, 4096)?)?
  guard content == .Ext4State else {
    return Err(InstalledStateError.Unusable(f"{device} holds {state_content_text(content)}, not ext4"))
  }

  let status = process.run(process.command_argv(p"/usr/bin/e2fsck", ["e2fsck", "-p", device], p"/"))?
  let code = if status.exited() { status.exit_code()? } else { 8 }
  let class = rescue.rescue_classify(code, rescue.RescueUnmounted)?
  guard class == rescue.RescueClean or class == rescue.RescueRepaired else {
    return Err(InstalledStateError.Unusable(f"{device} needs manual repair: e2fsck -p exited {code}"))
  }
}

## Require the format file and the trees of a mounted state filesystem before any of it is bound.
export proc check_state_trees(state: Path) [fs, error] -> Result[Unit, Error] {
  let format = fp"{state}/format"
  guard format.exists()? and format.read_text()?.trim() == installed_state_format else {
    return Err(InstalledStateError.Unusable(f"its format is not {installed_state_format}"))
  }

  for name in installed_state_trees {
    guard fp"{state}/{name}".is_dir()? else {
      return Err(InstalledStateError.Unusable(f"it has no {name} directory"))
    }
  }
}

proc make_mount_point(target: Path, directory: Bool) -> Result[Unit, Error] {
  return Ok() when target.exists()?
  return target.mkdir() when directory

  target.parent().mkdir()
  target.write(b"")
}

# Create the mount point TARGET, a file or a directory, unless it is there. A full state filesystem refuses, and the message then says what the running system goes without.
proc missing_mount_point(target: Path, directory: Bool) -> Str? {
  if let Err(problem) = make_mount_point(target, directory) { f"{target} is not available: {problem.message}" } else { null }
}

proc bind_over(source: Path, target: Path) {
  linux.mount(source.bytes(), target, options: ["bind"])
}

# Unmount TARGETS in the reverse of the order they were mounted in, and say which would not go.
proc unmount_all(targets: List[Path]) -> List[Str] {
  collect {
    for index in range(targets.len()) {
      let target = targets[targets.len() - 1 - index]
      if let Err(problem) = linux.umount(target) { yield f"{target} is still mounted: {problem.message}" }
    }
  }
}

## Bind the trees of the state filesystem mounted at STATE over those of the root at ROOT. The generation's own records under /var stay those of the root: its package database, which describes files beside it, and its receipts, which are bound from copies under /run. Nothing is written to a state filesystem that has their mount points, so a full one still binds. Returns what the running system goes without. Nothing stays bound after a failure.
export proc bind_state(state: Path, root: Path) [fs, process, error] -> Result[List[Str], Error] {
  let packages = root / installed_packages_name
  let kept_packages = root / "run/laputa-packages"
  let kept_records = root / "run/laputa-records"
  var bound: List[Path] = []
  var notices: List[Str] = []
  let binding = try {
    let has_packages = packages.exists()?
    if has_packages {
      kept_packages.mkdir()
      bind_over(packages, kept_packages)
      bound += [kept_packages]
    }

    kept_records.mkdir()
    let records = [name for name in ["generation.json", "root.json"] if (root / "var/lib/laputa" / name).exists()?]
    for name in records {
      (root / "var/lib/laputa" / name).copy(to: kept_records / name, overwrite: true)
    }

    for name in installed_state_trees {
      let target = root / name
      target.mkdir()
      bind_over(state / name, target)
      bound += [target]
    }

    if has_packages {
      let missing = missing_mount_point(packages, true)
      if missing == null {
        bind_over(kept_packages, packages)
        bound += [packages]
      } else {
        notices += [missing]
      }
      linux.umount(kept_packages)
      bound = [target for target in bound if target != kept_packages]
    }

    for name in records {
      let target = root / "var/lib/laputa" / name
      let missing = missing_mount_point(target, false)
      if missing == null {
        bind_over(kept_records / name, target)
        bound += [target]
      } else {
        notices += [missing]
      }
    }
  }

  if let Err(problem) = binding {
    return Err(InstalledStateError.Unusable([problem.message, @unmount_all(bound)].join("; ")))
  }

  notices
}

## Check and mount DEVICE, then bind its trees over the root's. Returns what the running system goes without. A failure leaves nothing mounted, or says what is.
export proc mount_installed_state(device: Path) [fs, process, error] -> Result[List[Str], Error] {
  check_state(device)
  installed_state_root.mkdir()
  linux.mount(device.bytes(), installed_state_root, fstype: "ext4", options: ["nosuid", "nodev"])
  let bound = try {
    check_state_trees(installed_state_root)
    bind_state(installed_state_root, p"/")?
  }
  if let Err(problem) = bound {
    return Err(InstalledStateError.Unusable([f"{device}: {problem.message}", @unmount_all([installed_state_root])].join("; ")))
  }

  bound?
}
