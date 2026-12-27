##! USB drives of the running system: which ones a desktop user may mount, and mounting and ejecting them. Every fact comes from what the kernel reports.

## Where drives are mounted. Only root writes there.
export const MEDIA = p"/run/media"
const DISPLAY_BYTES = 32
const SYSTEM_PARTITION = "LAPUTA_ESP"
const HEAD_BYTES = 68KiB

## One thing on a drive that can hold a file system: a partition, or the whole drive when it has none. DEVICE is major:minor. LABEL is the drive's own text, so show it only through `shown_text`.
export type Volume = {name: Str, device: Str, bytes: Int, label: Str, holders: List[Str]}

## One disk. PORT is the USB device it belongs to, and null for a disk that isn't connected by USB. SEQUENCE is the kernel's number for this disk and medium, which no other gets until the next boot.
export type Drive = {name: Str, device: Str, sequence: Str, bytes: Int, model: Str, readonly: Bool, port: Path?, holders: List[Str], volumes: List[Volume]}

## One mounted file system.
export type Mount = {device: Str, place: Path, source: Str}

## What the kernel reports at one moment. SWAPS are the names of the devices swapped to.
export type System = {drives: List[Drive], mounts: List[Mount], swaps: List[Str]}

## What a user asks for. An empty NAME means every drive.
export enum Request { ListDrives, MountVolume(Str), EjectDrive(Str) }

## Parse the whole input of the root step.
export pure parse_request(text: Str) -> Result[Request, Error] {
  let words = text.trim().split(" ")
  let name = words.get(1) ?? ""
  guard words.len() <= 2 and (words.len() == 1 or rx"^sd[a-z]{1,3}[0-9]{0,3}$".matches(name)) else { fail "a drive has a name such as sdb or sdb1" }
  match words[0] {
    "list" => if words.len() == 1 { Ok(ListDrives) } else { Err(error.failure("list takes no name")) }
    "mount" => Ok(MountVolume(name))
    "eject" => Ok(EjectDrive(name))
    else => Err(error.failure("the request is list, mount or eject"))
  }
}

## TEXT from a drive, made safe to show: printable ASCII only, and short. It is never part of a path.
export pure shown_text(text: Str) -> Str {
  let plain = rx"[^ -~]+".replace(text, with: " ").words().join(" ")
  if plain.byte_len() > DISPLAY_BYTES { f"{plain.byte_slice(0, DISPLAY_BYTES)}..." } else { plain }
}

proc fact(file: Path) -> Str {
  (file.read_text() ?? "").trim()
}

proc uevent(directory: Path, key: Str) -> Str {
  for line in fact(fp"{directory}/uevent").lines() {
    return line[key.byte_len() + 1..] when line.starts_with(f"{key}=")
  }
  ""
}

proc names_in(directory: Path) -> Result[List[Str], Error] {
  return [] unless directory.exists()?
  [entry.name for entry in fs.children(directory)?] |> sort-by .
}

proc sector_bytes(directory: Path) -> Int {
  (fact(fp"{directory}/size").parse_int() ?? 0) * 512
}

proc read_volume(directory: Path) -> Result[Volume, Error] {
  Volume(
    name: directory.name(),
    device: fact(fp"{directory}/dev"),
    bytes: sector_bytes(directory),
    label: uevent(directory, "PARTNAME"),
    holders: names_in(fp"{directory}/holders")?,
  )
}

proc usb_port(directory: Path) -> Path? {
  var port: Path? = null
  var at = directory
  while at.name() != "" {
    port = at when port == null and rx"^[0-9]+-[0-9]+([.][0-9]+)*$".matches(at.name())
    return port when rx"^usb[0-9]+$".matches(at.name())
    at = at.parent()
  }
  null
}

proc read_drive(directory: Path) -> Result[Drive, Error] {
  let name = directory.name()
  let partitions: List[Volume] = collect {
    for entry in names_in(directory)? {
      yield read_volume(fp"{directory}/{entry}")? when entry.starts_with(name) and fp"{directory}/{entry}/partition".exists()?
    }
  }
  let whole = read_volume(directory)?
  Drive(
    name:,
    device: whole.device,
    sequence: fact(fp"{directory}/diskseq"),
    bytes: whole.bytes,
    model: shown_text(f"{fact(fp"{directory}/device/vendor")} {fact(fp"{directory}/device/model")}"),
    readonly: fact(fp"{directory}/ro") == "1",
    port: usb_port(directory),
    holders: whole.holders,
    volumes: if partitions.is_empty() { [whole] } else { partitions },
  )
}

## Read the disks below ROOT/sys, and the mounts and swaps below ROOT/proc. A disk that goes away meanwhile is left out.
export proc read_system(root: Path = p"/") [fs, error] -> Result[System, Error] {
  let blocks = fp"{root}/sys/class/block"
  let drives: List[Drive] = collect {
    for name in names_in(blocks)? {
      continue unless rx"^sd[a-z]+$".matches(name)
      if let Ok(directory) = fp"{blocks}/{name}".resolve() {
        if let Ok(drive) = read_drive(directory) { yield drive when drive.device != "" }
      }
    }
  }
  let mounts: List[Mount] = collect {
    for line in fp"{root}/proc/self/mountinfo".read_text()?.lines() {
      let words = line.split(" ")
      let after = [index for index in range(words.len()) if words[index] == "-"]
      yield Mount(device: words[2], place: Path(words[4]), source: words[after[0] + 2]) when words.len() > 6 and ! after.is_empty()
    }
  }
  let swaps = [Path(line.words()[0]).name() for line in fp"{root}/proc/swaps".read_text()?.lines() |> drop(1) if ! line.words().is_empty()]
  System(drives:, mounts:, swaps:)
}

# The mount point of the volume that the kernel calls NAME, below the mount parent.
pure point_of(name: Str) -> Result[RelPath, Error] {
  guard rx"^sd[a-z]{1,3}[0-9]{0,3}$".matches(name) else { fail "the kernel gave the drive an unexpected name" }
  fp"{name}".require(RelPath)?
}

# The path of POINT for the calls that mount and unmount, which take no descriptor.
pure target_of(point: RelPath) -> Path {
  fp"{MEDIA}/{point}"
}

## Open the directory that holds the mount points, which belongs to root alone, and make it first if it is missing.
export proc open_media() [fs, error] -> Result[FsRoot, Error] {
  let runtime = fs.open_root(MEDIA.parent())?
  defer runtime.close()
  let name = fp"{MEDIA.name()}".require(RelPath)?
  runtime.mkdir(name, mode: 0o755) unless runtime.exists(name, follow_symlinks: false)?
  let found = runtime.stat(name)?
  guard found.kind == "dir" and found.uid == 0 and found.mode.bit_and(0o022) == 0 else { fail f"{MEDIA} isn't a directory that only root writes" }
  runtime.open_root(name)?
}

# Make sure POINT is an empty directory of root's, and not a link.
proc make_point(media: FsRoot, point: RelPath) {
  media.mkdir(point, mode: 0o755) unless media.exists(point, follow_symlinks: false)?
  let found = media.stat(point)?
  guard found.kind == "dir" and found.uid == 0 and media.children(point, max_entries: 1)?.children.is_empty() else {
    fail f"{MEDIA}/{point} is in the way"
  }
}

pure is_ours(mounted: Mount, name: Str) -> Bool {
  mounted.place == fp"{MEDIA}/{name}"
}

## Whether VOLUME is mounted where this module mounts it.
export pure is_mounted(system: System, volume: Volume) -> Bool {
  ! [mounted for mounted in system.mounts if mounted.device == volume.device and is_ours(mounted, volume.name)].is_empty()
}

## Why the system keeps DRIVE to itself, or null for a drive that a user may mount and eject.
export pure kept_back(system: System, drive: Drive) -> Str? {
  return "it isn't connected by USB" when drive.port == null
  let parts = [{name: drive.name, device: drive.device, label: "", holders: drive.holders}, @[{name: part.name, device: part.device, label: part.label, holders: part.holders} for part in drive.volumes if part.name != drive.name]]
  for part in parts {
    return f"{part.name} starts a Laputa system" when part.label == SYSTEM_PARTITION
    return f"{part.name} is swap space" when part.name in system.swaps
    return f"{part.name} belongs to {part.holders.join(", ")}" when ! part.holders.is_empty()
    for mounted in system.mounts {
      continue when is_ours(mounted, part.name) and mounted.device == part.device
      return f"{part.name} is in use at {mounted.place}" when mounted.device == part.device or Path(mounted.source).name() == part.name
    }
  }
  null
}

pure bytes_at(head: Bytes, offset: Int, expected: Bytes) -> Bool {
  head.len() >= offset + expected.len() and head.slice(offset, expected.len()) == expected
}

## The names of the file systems whose signatures are in HEAD, the first 68 KiB of a volume.
export pure file_systems(head: Bytes) -> List[Str] {
  let signatures = [
    {name: "exfat", offset: 3, magic: b"EXFAT   "},
    {name: "ntfs", offset: 3, magic: b"NTFS    "},
    {name: "vfat", offset: 54, magic: b"FAT1"},
    {name: "vfat", offset: 82, magic: b"FAT32"},
    {name: "xfs", offset: 0, magic: b"XFSB"},
    {name: "ext4", offset: 1080, magic: b"\x53\xef"},
    {name: "luks", offset: 0, magic: b"LUKS\xba\xbe"},
    {name: "iso9660", offset: 32769, magic: b"CD001"},
    {name: "btrfs", offset: 65600, magic: b"_BHRfS_M"},
    {name: "swap", offset: 4086, magic: b"SWAPSPACE2"},
  ]
  [entry.name for entry in signatures if bytes_at(head, entry.offset, entry.magic)]
}

## The mount options for the file system KIND, which belongs to UID and GID when it can't record owners itself.
export pure mount_options(kind: Str, uid: Int, gid: Int, readonly: Bool) -> Result[List[Str], Error] {
  let own = [f"uid={uid}", f"gid={gid}", "umask=077"]
  let particular = (match kind {
    "vfat" => Ok([@own, "utf8", "errors=remount-ro"])
    "exfat" => Ok([@own, "errors=remount-ro"])
    "ext4" => Ok(["errors=remount-ro"])
    "xfs" => Ok([])
    else => Err(error.failure(f"it holds {kind}, and only vfat, exfat, ext4 and xfs can be mounted"))
  })?
  ["nosuid", "nodev", "noexec", @if readonly { ["ro"] } else { [] }, @particular]
}

proc read_head(fd: Int) -> Result[Bytes, Error] {
  var head = b""
  while head.len() < HEAD_BYTES {
    let part = unix.read_fd(fd, HEAD_BYTES - head.len())?
    break when part.is_empty()
    head = bytes.concat([head, part])
  }
  head
}

pure device_number(rdev: Int) -> Str {
  let major = rdev / 256 % 4096
  f"{major}:{rdev % 256 + rdev / 1048576 * 256}"
}

type Found = {drive: Drive, volume: Volume}

type Opened = {fd: Int, found: Found}

proc find_volume(name: Str) -> Result[Found, Error] {
  let system = read_system()?
  for drive in system.drives {
    for volume in drive.volumes {
      continue unless volume.name == name
      if let reason = kept_back(system, drive) { fail reason }
      return Found(drive:, volume:)
    }
  }
  fail "there is no such partition on a USB drive"
}

# Open the volume NAME and return its descriptor. The device number decides whether the name in /dev is still the right one. While it is open, the kernel gives neither the name nor the device number to another disk.
proc open_volume(name: Str) -> Result[Opened, Error] {
  let before = find_volume(name)?
  let fd = unix.open_fd(fp"/dev/{name}")?
  let checked = try {
    let opened = fs.stat(fp"/proc/self/fd/{fd}", follow_symlinks: true)?
    let found = find_volume(name)?
    guard opened.kind == "block" and device_number(opened.rdev) == found.volume.device and found.volume == before.volume else { fail "the drive changed" }
    found
  }
  match checked {
    Ok(found) => Ok(Opened(fd:, found:))
    Err(problem) => {
      unix.close_fd(fd)
      Err(problem)
    }
  }
}

## The file system on the volume NAME, or an error that says why it can't be mounted.
export proc volume_kind(name: Str) [fs, net, process, error] -> Result[Str, Error] {
  let opened = open_volume(name)?
  defer unix.close_fd(opened.fd)
  one_kind(read_head(opened.fd)?)
}

pure one_kind(head: Bytes) -> Result[Str, Error] {
  let kinds = file_systems(head)
  guard ! kinds.is_empty() else { fail "it holds no file system that can be mounted" }
  guard kinds.len() == 1 else { fail f"it looks like {kinds.join(" and ")}" }
  kinds[0]
}

## Mount the volume NAME below MEDIA for the user UID with the group GID, and return where. Nothing on the volume is written or changes its owner here.
export proc mount_volume(media: FsRoot, name: Str, uid: Int, gid: Int) [fs, net, process, error] -> Result[Path, Error] {
  let point = point_of(name)?
  let place = target_of(point)
  let opened = open_volume(name)?
  defer unix.close_fd(opened.fd)
  return place when is_mounted(read_system()?, opened.found.volume)

  let kind = one_kind(read_head(opened.fd)?)?
  let options = mount_options(kind, uid, gid, opened.found.drive.readonly)?
  make_point(media, point)
  if let Err(problem) = linux.mount(bytes.from_text(f"/dev/{name}"), place, fstype: kind, options:) {
    media.remove(point, dir: true)
    fail f"the kernel didn't mount it as {kind}: {problem.message}"
  }
  guard is_mounted(read_system()?, opened.found.volume) else {
    linux.umount(place, lazy: true)
    fail "the drive changed"
  }
  place
}

## Take away mounts whose drive was pulled out, and return the names they had.
export proc clear_pulled(media: FsRoot) [fs, process, error] -> Result[List[Str], Error] {
  let gone = [mounted.place.name() for mounted in read_system()?.mounts if mounted.place.parent() == MEDIA and ! fp"/sys/dev/block/{mounted.device}".exists()?]
  for name in gone {
    let point = point_of(name)?
    linux.umount(target_of(point), lazy: true)
    media.remove(point, dir: true)
  }
  gone
}

# The programs that keep the file system at PLACE busy, each with its process.
proc holders(place: Path) -> Result[List[Str], Error] {
  let device = fs.stat(place)?.dev
  let programs = [f"{shown_text(entry.command)} ({entry.pid})" for entry in linux.open_files()? if entry.dev == device]
  programs.to_set().to_list() |> sort-by .
}

pure is_storage(port: Path, classes: List[Str]) -> Bool {
  ! classes.is_empty() and [class for class in classes if class != "08"].is_empty()
}

# Detach DRIVE, which first writes what the drive itself still caches. The USB port goes too, unless something else uses it.
proc detach(drive: Drive) {
  guard let port = drive.port else { fail "it isn't connected by USB" }
  let others = [other for other in read_system()?.drives if other.port == port and other.name != drive.name]
  let classes = [fact(fp"{port}/{entry}/bInterfaceClass") for entry in names_in(port)? if ":" in entry and fp"{port}/{entry}/bInterfaceClass".exists()?]
  fp"/sys/class/block/{drive.name}/device/delete".write("1")
  if others.is_empty() and is_storage(port, classes) and fp"{port}/remove".exists()? { fp"{port}/remove".write("1") }
}

## Write everything to the drive that NAME is or is part of, unmount it and detach it. Returns the drive's name.
export proc eject_drive(media: FsRoot, name: Str) [fs, process, error] -> Result[Str, Error] {
  let system = read_system()?
  let found = [drive for drive in system.drives if drive.name == name or ! [part for part in drive.volumes if part.name == name].is_empty()]
  guard found.len() == 1 else { fail "there is no such USB drive" }
  let drive = found[0]
  if let reason = kept_back(system, drive) { fail reason }

  var unwritten = false
  for volume in drive.volumes {
    continue unless is_mounted(system, volume)
    let point = point_of(volume.name)?
    let place = target_of(point)
    unwritten = fs.sync_path(place, mode: "filesystem") is Err(_) or unwritten
    if let Err(problem) = linux.umount(place) {
      let busy = holders(place)?
      fail if busy.is_empty() { f"{volume.name} didn't unmount: {problem.message}" } else { f"{volume.name} is used by {busy.join(", ")}" }
    }
    media.remove(point, dir: true)
  }
  unwritten = linux.blockdev_flush(fp"/dev/{drive.name}") is Err(_) or unwritten
  detach(drive)
  guard ! unwritten else { fail "it is detached, but not everything reached it" }
  drive.name
}
