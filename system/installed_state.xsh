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
## The package database of the running generation.
export const installed_packages_root = p"/var/lib/xsh-pm"
const packages_mount = p"/run/laputa-packages"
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

pure uevent_value(uevent: Str, name: Str) -> Str {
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

type RunningRecord = {path: Path, text: Str}

# The generation's own records under /var, which state must not replace with those of the generation it was seeded from. The package database stays on the root slot, next to the files it describes.
proc running_records() -> Result[List[RunningRecord], Error] {
  if installed_packages_root.exists()? {
    packages_mount.mkdir()
    linux.mount(installed_packages_root.bytes(), packages_mount, options: ["bind"])
  }

  let records = [p"/var/lib/laputa/generation.json", p"/var/lib/laputa/root.json"]
  collect {
    for record in records {
      if record.exists()? { yield RunningRecord(path: record, text: record.read_text()?) }
    }
  }
}

## Check and mount DEVICE, then bind its trees over the root's. Nothing stays mounted after a failure.
export proc mount_installed_state(device: Path) [fs, process, error] -> Result[Unit, Error] {
  check_state(device)
  installed_state_root.mkdir()
  linux.mount(device.bytes(), installed_state_root, fstype: "ext4", options: ["nosuid", "nodev"])

  let running = running_records()?
  if let Err(problem) = check_state_trees(installed_state_root) {
    linux.umount(installed_state_root)
    return Err(InstalledStateError.Unusable(f"{device}: {problem.message}"))
  }

  var bound: List[Path] = []
  let binding = try {
    for name in installed_state_trees {
      let target = fp"/{name}"
      target.mkdir()
      linux.mount(fp"{installed_state_root}/{name}".bytes(), target, options: ["bind"])
      bound += [target]
    }

    if packages_mount.exists()? {
      installed_packages_root.mkdir()
      linux.mount(packages_mount.bytes(), installed_packages_root, options: ["bind"])
      linux.umount(packages_mount)
    }

    p"/var/lib/laputa".mkdir()
    for record in running {
      record.path.write_atomic(record.text)
    }
  }

  if let Err(problem) = binding {
    for target in bound {
      let _ = linux.umount(target)
    }
    let _ = linux.umount(installed_state_root)
    return Err(InstalledStateError.Unusable(f"{device}: {problem.message}"))
  }
}
