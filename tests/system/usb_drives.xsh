##! Which USB drives a desktop user may mount, decided from a sysfs and procfs tree.
use profiles.qemu-workstation.usr.lib.laputa.usb_drives as usb_drives

const PORT = "sys/devices/pci0000:00/0000:00:05.0/usb2/2-1"

proc add_part(directory: Path, name: Str, device: Str, label: Str) {
  fp"{directory}/holders".mkdir()
  fp"{directory}/dev".write(f"{device}\n")
  fp"{directory}/size".write("2048\n")
  fp"{directory}/uevent".write(f"DEVNAME={name}\nPARTNAME={label}\n")
}

proc add_disk(root: Path, bus: Str, name: Str, minor: Int, labels: List[Str]) {
  let disk = fp"{root}/{bus}/block/{name}"
  add_part(disk, name, f"8:{minor}", "")
  fp"{disk}/ro".write("0\n")
  fp"{disk}/device".mkdir()
  fp"{disk}/device/vendor".write("ACME    \n")
  fp"{disk}/device/model".write("Stick\u{1b}[31m \n")
  for index in range(labels.len()) {
    let part = fp"{disk}/{name}{index + 1}"
    add_part(part, part.name(), f"8:{minor + index + 1}", labels[index])
    fp"{part}/partition".write(f"{index + 1}\n")
  }
  fp"{root}/sys/class/block".mkdir()
  fp"{root}/sys/class/block/{name}".symlink(to: disk)
}

proc a_system(root: Path, mounts: List[Str] = [], swaps: List[Str] = []) -> Result[usb_drives.System, Error] {
  fp"{root}/proc/self".mkdir()
  fp"{root}/proc/self/mountinfo".write([f"{line}\n" for line in ["20 1 254:1 / / rw shared:1 - ext4 /dev/vda1 rw", @mounts]].join(""))
  fp"{root}/proc/swaps".write(["Filename\tType\tSize\tUsed\tPriority\n", @[f"/dev/{name} partition 1 0 -2\n" for name in swaps]].join(""))
  usb_drives.read_system(root)
}

proc reasons(system: usb_drives.System) -> List[Str] {
  [usb_drives.kept_back(system, drive) ?? "free" for drive in system.drives]
}

test test_a_usb_drive_is_free_and_an_internal_disk_is_not [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "usb")?
  add_disk(root, "sys/devices/pci0000:00/0000:00:1f.2/ata1/host0", "sda", 0, ["data"])
  add_disk(root, f"{PORT}/2-1.4/2-1.4:1.0/host1", "sdb", 16, ["one", "two"])
  let system = a_system(root)?
  assert reasons(system) == ["it isn't connected by USB", "free"]
  assert system.drives[1].port?.name() == "2-1.4"
  assert [volume.name for volume in system.drives[1].volumes] == ["sdb1", "sdb2"]
  assert system.drives[1].model == "ACME Stick [31m"
}

test test_a_drive_without_partitions_is_its_own_volume [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "usb")?
  add_disk(root, f"{PORT}/2-1:1.0/host1", "sdb", 16, [])
  let system = a_system(root)?
  assert [volume.name for volume in system.drives[0].volumes] == ["sdb"]
  assert reasons(system) == ["free"]
  let used = a_system(root, mounts: ["30 20 8:16 / /mnt rw - vfat /dev/sdb rw"])?
  assert reasons(used) == ["sdb is in use at /mnt"]
}

test test_a_usb_disk_the_system_uses_is_kept_back [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "usb")?
  add_disk(root, f"{PORT}/2-1:1.0/host1", "sdb", 16, ["one", "two"])
  assert reasons(a_system(root, mounts: ["30 20 8:18 / / rw - ext4 /dev/root rw"])?) == ["sdb2 is in use at /"]
  assert reasons(a_system(root, mounts: ["30 20 0:44 / /home rw - btrfs /dev/disk/sdb1 rw"])?) == ["sdb1 is in use at /home"]
  assert reasons(a_system(root, swaps: ["sdb2"])?) == ["sdb2 is swap space"]
  assert reasons(a_system(root, mounts: ["30 20 8:17 / /run/media/sdb1 rw - vfat /dev/sdb1 rw"])?) == ["free"]
  assert reasons(a_system(root, mounts: ["30 20 8:17 / /run/media/sdb2 rw - vfat /dev/sdb1 rw"])?) == ["sdb1 is in use at /run/media/sdb2"]
  fp"{root}/{PORT}/2-1:1.0/host1/block/sdb/sdb1/holders/dm-0".mkdir()
  assert reasons(a_system(root)?) == ["sdb1 belongs to dm-0"]
}

test test_a_disk_that_starts_laputa_is_kept_back [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "usb")?
  add_disk(root, f"{PORT}/2-1:1.0/host1", "sdb", 16, ["LAPUTA_ESP", "data"])
  assert reasons(a_system(root)?) == ["sdb1 starts a Laputa system"]
}

test test_only_a_kernel_name_is_a_request [error] {
  assert usb_drives.parse_request("list")? == usb_drives.ListDrives
  assert usb_drives.parse_request("mount\n")? == usb_drives.MountVolume("")
  assert usb_drives.parse_request("mount sdb1")? == usb_drives.MountVolume("sdb1")
  assert usb_drives.parse_request("eject sdb")? == usb_drives.EjectDrive("sdb")
  for text in ["", "list sdb", "mount /dev/sdb1", "mount ../sdb1", "mount sdb1 sdc1", "mount sdb1/..", "mount nvme0n1p1", "mount sdb1\nmount sdc1", "mount  sdb1", "format sdb", "mount sdb1\u{0}"] {
    assert usb_drives.parse_request(text) is Err(_), text
  }
}

test test_text_from_a_drive_is_safe_to_show [error] {
  assert usb_drives.shown_text("Holiday photos") == "Holiday photos"
  assert usb_drives.shown_text("a\u{1b}]0;x\u{7}b\nc\u{202e}d") == "a ]0;x b c d"
  assert usb_drives.shown_text("x".repeat(5000) ?? "") == f"{"x".repeat(32) ?? ""}..."
}

test test_only_four_file_systems_are_mounted [error] {
  let blank = bytes.concat([b"\x00" for _ in range(1100)])
  assert usb_drives.file_systems(blank).is_empty()
  let ext4 = bytes.concat([blank.slice(0, 1080), b"\x53\xef"])
  assert usb_drives.file_systems(ext4) == ["ext4"]
  assert usb_drives.file_systems(bytes.concat([b"XFSB", ext4.slice(4)])) == ["xfs", "ext4"]
  for kind in ["vfat", "exfat", "ext4", "xfs"] {
    let options = usb_drives.mount_options(kind, 1000, 1001, false)?
    assert ["nosuid", "nodev", "noexec"] == options[0..3]
    let owned = "uid=1000" in options and "gid=1001" in options
    assert owned == kind in ["vfat", "exfat"]
    assert "ro" not in options and "ro" in usb_drives.mount_options(kind, 1000, 1001, true)?
  }
  for kind in ["ntfs", "btrfs", "iso9660", "luks", "swap"] { assert usb_drives.mount_options(kind, 1000, 1000, false) is Err(_) }
}
