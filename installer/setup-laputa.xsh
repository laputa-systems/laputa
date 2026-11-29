##! Laputa target installer: partition a disk, compose the target root, and write its boot configuration.
use disk_selection
use rootfs_size
use trust.store as trust_store

error InstallerError = Failed(kind: Str, message: Str)

type DiskParts = {esp: Path, swap: Path, root: Path}

type InstallerNetwork = {iface: Str, address: Str, netmask: Str, gateway: Str}

const ESP_TYPE = "C12A7328-F81F-11D2-BA4B-00A0C93EC93B"
const SWAP_TYPE = "0657FD6D-A4AB-43C4-84E5-0933C84B4F4F"
const LINUX_TYPE = "0FC63DAF-8483-4772-8E79-3D69D8477DE4"
const TARGET_ROOT_PARTUUID = "33333333-3333-3333-3333-333333333333"

pure ceil_div(value: Int, divisor: Int) -> Int {
  (value + divisor - 1) / divisor
}

pure align_up(value: Int, alignment: Int) -> Int {
  ceil_div(value, alignment) * alignment
}

pure is_disk_name(name: Str) -> Bool {
  ! name.starts_with("loop") and ! name.starts_with("ram") and ! name.starts_with("dm-")
}

pure partition_path(disk: Path, index: Int) -> Path {
  let name = disk.name

  return fp"{disk}p{index}" when name.starts_with("nvme") or name.starts_with("mmcblk")

  fp"{disk}{index}"
}

pure prefix_octet(bits: Int) -> Int {
  if bits <= 0 {
    0
  } else if bits >= 8 {
    255
  } else if bits == 7 {
    254
  } else if bits == 6 {
    252
  } else if bits == 5 {
    248
  } else if bits == 4 {
    240
  } else if bits == 3 {
    224
  } else if bits == 2 {
    192
  } else {
    128
  }
}

pure prefix_to_netmask(prefix_len: Int) -> Str {
  f"{prefix_octet(prefix_len)}.{prefix_octet(prefix_len - 8)}.{prefix_octet(prefix_len - 16)}.{prefix_octet(prefix_len - 24)}"
}

# The serial console the QEMU harness reads, and the one the installed
# system's login runs on: the PL011 UART on aarch64 virt, the 16550 UART on
# x86_64 pc. The kernel's /dev/console may be tty0 instead.
proc serial_console_name() -> Result[Str] {
  return "ttyAMA0" when p"/dev/ttyAMA0".exists()

  "ttyS0"
}

proc write_text(text: Str) {
  let serial = fp"/dev/{serial_console_name()?}"

  if serial.exists() {
    serial.write(text)
  } else {
    io.write_stdout(text)
  }
}

proc write_stdout_line(line: Str) {
  write_text(f"""{line}
""")
}

proc usage() {
  write_stdout_line("usage: setup-laputa [--auto] [--ci] [--disk DEV]")
}

proc require_file(path_value: Path) {
  guard path_value.exists() else {
    return Err(InstallerError.Failed(kind: "missing-file", message: path_value.display()))
  }
}

proc run_argv(target: Path, argv: List[Str]) [fs, process, error] {
  let status = process.run(process.command_argv(target, argv, p"/", {}))?

  return when status.ok

  if status.exited() {
    exit status.exit_code()?
  }

  return Err(InstallerError.Failed(kind: "command-signaled", message: argv[0]))
}

proc write_file(path_value: Path, body: Str) {
  path_value.parent.mkdir()
  path_value.write(body)
}

proc normalize_target_ownership(root: Path) {
  let root_user = user.by_uid(0)?
  let root_group = group.by_gid(0)?
  fs.chown(root, root_user)
  fs.chgrp(root, root_group)

  for entry in fs.walk(root, gitignore: false)? {
    if entry.kind != "symlink" {
      fs.chown(entry.path, root_user)
      fs.chgrp(entry.path, root_group)
    }
  }

  for path_value in [
    fp"{root}/usr/bin/passwd",
    fp"{root}/usr/bin/su",
    fp"{root}/usr/bin/doas",
    fp"{root}/usr/bin/unix_chkpwd",
  ] {
    if path_value.exists() {
      path_value.chmod(0o4755)
    }
  }
}

proc configure_qemu_smoke_ssh(root: Path) -> Result[Bool] {
  let public_key_path = fp"{root}/etc/laputa-installer/qemu-smoke-authorized-key.pub"

  return false unless public_key_path.exists()

  let public_key = public_key_path.read_text()?.trim()

  return false when public_key == ""

  let accounts = fp"{root}/etc/oxish/accounts"
  accounts.parent.mkdir()
  accounts.parent.chmod(0o755)

  # oxish-server reads this root-owned file, never ~/.ssh; the pazu account is in /etc/passwd.
  accounts.write(
    f"""# account  key
pazu {public_key}
""",
    mode: 0o644,
  )

  fs.chown(fp"{root}/home/pazu", user.by_uid(1000)?)
  fs.chgrp(fp"{root}/home/pazu", group.by_gid(1000)?)
  true
}

proc list_disks() -> Result[List[Path]] {
  var blank = []
  var partitioned = []
  let devices = linux.block_devices()?

  for device in devices {
    if is_disk_name(device.name) {
      if device.partitioned {
        partitioned += [device.path]
      } else {
        blank += [device.path]
      }
    }
  }

  blank.extend(partitioned)
}

proc print_disks(disks: List[Path]) {
  write_stdout_line("Available disks:")

  for disk in disks {
    write_stdout_line(f"  {disk}")
  }
}

proc disk_has_partitions(disk: Path) -> Result[Bool] {
  for entry in fs.children(fp"/sys/block/{disk.name}")? {
    if entry.kind == "dir" and entry.name.starts_with(disk.name) and fp"/sys/block/{disk.name}/{entry.name}/partition".exists() {
      return true
    }
  }

  false
}

proc ci_default_disk(disks: List[Path]) -> Result[Path] {
  for disk in disks {
    guard disk_has_partitions(disk) else {
      return disk
    }
  }

  Err(InstallerError.Failed(kind: "no-blank-disk", message: "no blank CI install disk found"))
}

proc prompt_disk(default_disk: Path) [fs, process, error, io] -> Result[Path] {
  write_text(f"Install to disk [{default_disk}]: ")
  let answer = io.stdin_line()?
  let trimmed = answer.trim()

  return default_disk when trimmed == ""

  fp"{trimmed}"
}

proc wait_for(path_value: Path) {
  var tries = 50

  while tries > 0 {
    return when path_value.exists()

    time.sleep(100ms)
    tries -= 1
  }

  return Err(InstallerError.Failed(kind: "device-timeout", message: path_value.display()))
}

proc installer_network_interfaces() -> Result[InstallerNetwork] {
  let dump = linux.network_dump()?
  guard dump.state == "complete" else {
    return Err(error.failure(f"route netlink dump is {dump.state}"))
  }
  var iface = ""
  var address = ""
  var netmask = "255.255.255.0"
  var gateway = "10.0.2.2"

  let names = [link.name ?? "" for link in dump.links] |> sort
  for name in names {
    if name != "lo" and address == "" {
      for item in [link for link in dump.links if (link.name ?? "") == name] {
        for addr in dump.addresses {
          let text = addr.local ?? addr.address ?? ""
          if addr.ifindex == item.ifindex and addr.family == "inet" and text != "" and address == "" {
            iface = name
            address = text
            netmask = prefix_to_netmask(addr.prefix_length)
          }
        }
      }
    }
  }

  for route in dump.routes {
    if route.table == 254 and route.family == "inet" and route.destination_prefix_length == 0 and route.flags.bit_and(512) == 0 {
      let hops = if route.nexthops.is_empty() { [route.gateway] } else { [hop.gateway for hop in route.nexthops] }
      for hop_gateway in hops {
        if hop_gateway != null {
          gateway = hop_gateway ?? gateway
        }
      }
    }
  }

  if iface == "" {
    iface = "eth0"
  }

  if address == "" {
    address = "10.0.2.15"
  }

  {iface, address, netmask, gateway}
}

proc target_static_interfaces() -> Result[Str] {
  let netcfg = installer_network_interfaces()?

  f"""auto lo
iface lo inet loopback

auto {netcfg.iface}
iface {netcfg.iface} inet static
    address {netcfg.address}
    netmask {netcfg.netmask}
    gateway {netcfg.gateway}
"""
}

proc target_dhcp_interfaces() -> Result[Str] {
  let netcfg = installer_network_interfaces()?

  f"""auto lo
iface lo inet loopback

auto {netcfg.iface}
iface {netcfg.iface} inet dhcp
"""
}

proc target_interfaces(network_method: Str) -> Result[Str] {
  return target_static_interfaces()? when network_method == "static"

  target_dhcp_interfaces()?
}

proc prompt_network_method(ci: Bool) -> Result[Str] {
  return "static" when ci

  write_text("Network configuration - [d]hcp or [s]tatic? [dhcp]: ")
  let answer = io.stdin_line()?.trim().lower()

  return "static" when answer == "s" or answer == "static"

  "dhcp"
}

## The target's group database. `xinit-admin` has baselayout's gid: the boot scanner refuses to start without it.
export pure installer_target_group() -> Str {
  """root:x:0:
wheel:x:4:pazu
tty:x:5:
disk:x:9:
dialout:x:11:
audio:x:12:
video:x:13:
network:x:21:
kvm:x:24:
input:x:25:
seat:x:26:
nogroup:x:99:
users:x:100:
pazu:x:1000:
xinit-admin:x:124:
"""
}

## The normal installed target's inittab: one boot scanner and the operator logins.
export pure normal_target_inittab(serial_console: Str) -> Str {
  f"""::sysinit:/usr/lib/init/rc.boot
::respawn:/usr/bin/xinit scan boot
{serial_console}::respawn:/usr/bin/login -f pazu
tty1::respawn:/usr/bin/login -f pazu
::restart:/usr/bin/xinit /etc/inittab
::shutdown:/usr/lib/init/rc.shutdown
"""
}

## The CI target's inittab: one boot scanner and the idle keepalive.
export pure ci_target_inittab() -> Str {
  """::sysinit:/usr/lib/init/rc.boot
::respawn:/usr/bin/xinit scan boot
::respawn:/usr/local/bin/laputa-ci-idle
::shutdown:/usr/lib/init/rc.shutdown
"""
}

proc write_target_config(root: Path, esp_part: Path, swap_part: Path, root_part: Path, ci: Bool, network_method: Str) {
  let fstab_root = if ci { "/dev/vda3" } else { root_part.display() }
  let fstab_esp = if ci { "/dev/vda1" } else { esp_part.display() }
  let fstab_swap = if ci { "/dev/vda2" } else { swap_part.display() }

  write_file(
    fp"{root}/etc/hostname",
    """laputa
""",
  )

  write_file(
    fp"{root}/etc/fstab",
    f"""proc /proc proc defaults 0 0
sysfs /sys sysfs defaults 0 0
devtmpfs /dev devtmpfs defaults 0 0
tmpfs /run tmpfs mode=0755,nosuid,nodev 0 0
tmpfs /dev/shm tmpfs mode=1777,nosuid,nodev 0 0
{fstab_root} / ext4 rw,noatime 0 1
{fstab_esp} /boot vfat rw,noatime 0 2
{fstab_swap} none swap sw 0 0
""",
  )

  write_file(
    fp"{root}/etc/passwd",
    """root:x:0:0:root:/root:/usr/bin/xsh-login
pazu:x:1000:1000:Pazu:/home/pazu:/usr/bin/xsh-login
nobody:x:99:99:Unprivileged User:/dev/null:/bin/false
""",
  )

  write_file(
    fp"{root}/etc/shadow",
    """root:*:0:0:99999:7:::
pazu:*:0:0:99999:7:::
nobody:*:0:0:99999:7:::
""",
  )
  fp"{root}/etc/shadow".chmod(0o600)

  write_file(fp"{root}/etc/group", installer_target_group())

  write_file(fp"{root}/etc/network/interfaces", target_interfaces(network_method)?)

  if ci {
    write_file(
      fp"{root}/usr/local/bin/laputa-ci-idle",
      """#!/bin/xsh
proc main() [time, error] {
while true {
  time.sleep(60s)?
}
}

main()?
""",
    )

    fp"{root}/usr/local/bin/laputa-ci-idle".chmod(0o755)
  } else {
    write_file(fp"{root}/etc/inittab", normal_target_inittab(serial_console_name()?))
  }

  fp"{root}/home/pazu".mkdir()
  fp"{root}/home/pazu".chmod(0o755)
  if ci {
    let _ = configure_qemu_smoke_ssh(root)?

    write_file(fp"{root}/etc/inittab", ci_target_inittab())

    fs.install(
      p"/usr/lib/init/rc.d/laputa-ci-smoke.boot",
      fp"{root}/usr/lib/init/rc.d/laputa-ci-smoke.boot",
      0o755,
      parents: true,
      overwrite: true,
    )
  }
}

proc configured_ci_esp_bytes() -> Result[Int] {
  let path_value = p"/etc/laputa-installer/target-esp-mb"

  return 16MiB unless path_value.exists()

  let mb = path_value.read_text()?.trim() as Int
  mb * 1024 * 1024
}

proc wipe_and_partition(disk: Path, ci: Bool) -> Result[DiskParts] {
  let sector_size = fp"/sys/block/{disk.name}/queue/logical_block_size".read_text()?.trim() as Int
  if sector_size != 512 {
    return Err(InstallerError.Failed(kind: "unsupported-sector-size", message: f"{disk} has {sector_size}-byte logical sectors; the installer lays out 512-byte sectors"))
  }

  let total_sectors = fp"/sys/block/{disk.name}/size".read_text()?.trim() as Int
  let esp_bytes = if ci { configured_ci_esp_bytes()? } else { 128MiB }
  let swap_bytes = if ci { 8MiB } else { linux.meminfo()?.total * 2 }
  let esp_sectors = ceil_div(esp_bytes, 512) |> align_up(_, 2048)
  let swap_sectors = ceil_div(swap_bytes, 512) |> align_up(_, 2048)
  let first = 2048
  let esp_start = first
  let esp_end = esp_start + esp_sectors - 1
  let swap_start = align_up(esp_end + 1, 2048)
  let swap_end = swap_start + swap_sectors - 1
  let root_start = align_up(swap_end + 1, 2048)
  let root_sectors = rootfs_size.ext4_partition_sectors(total_sectors - 2048 - root_start + 1)
  let root_end = root_start + root_sectors - 1

  if root_sectors <= 0 or root_end <= root_start {
    return Err(InstallerError.Failed(kind: "disk-too-small", message: f"{disk} is too small for Laputa"))
  }

  let table = {
    id: "11111111-2222-3333-4444-555555555555",
    label: "gpt",
    sector_size: sector_size,
    partitions: [
      {index: 1, start: esp_start, end: esp_end, size: esp_end - esp_start + 1, type: ESP_TYPE, uuid: "11111111-1111-1111-1111-111111111111", name: "LAPUTA_ESP"},
      {index: 2, start: swap_start, end: swap_end, size: swap_end - swap_start + 1, type: SWAP_TYPE, uuid: "22222222-2222-2222-2222-222222222222", name: "LAPUTA_SWAP"},
      {index: 3, start: root_start, end: root_end, size: root_sectors, type: LINUX_TYPE, uuid: TARGET_ROOT_PARTUUID, name: "LAPUTA_ROOT"},
    ],
  }

  linux.write_partition_table(disk, table)
  DiskParts(esp: partition_path(disk, 1), swap: partition_path(disk, 2), root: partition_path(disk, 3))
}

proc install_to_disk(disk: Path, ci: Bool) {
  require_file(p"/usr/bin/mkfs.ext4")
  require_file(p"/usr/bin/mkfs.vfat")
  require_file(p"/usr/share/laputa-installer/target-root.tar.gz")
  let network_method = prompt_network_method(ci)?
  write_stdout_line(f"Installing Laputa to {disk}")
  let parts = wipe_and_partition(disk, ci)?
  wait_for(parts.esp)
  wait_for(parts.swap)
  wait_for(parts.root)
  run_argv(p"/usr/bin/mkfs.vfat", ["mkfs.vfat", "-n", "LAPUTA_ESP", parts.esp.display()])

  run_argv(
    p"/usr/bin/mkfs.ext4",
    [
      "mkfs.ext4",
      "-q",
      "-O",
      "^64bit,^metadata_csum",
      "-E",
      "no_copy_xattrs",
      "-L",
      "LAPUTA_ROOT",
      parts.root.display(),
    ],
  )

  linux.mkswap(parts.swap)
  p"/mnt/target".mkdir()
  linux.mount(parts.root.bytes(), p"/mnt/target", fstype: "ext4")
  archive.extract(p"/usr/share/laputa-installer/target-root.tar.gz", p"/mnt/target", .Tar, collision: .Replace, modes: .Exact, special: .Create)
  normalize_target_ownership(p"/mnt/target")
  p"/mnt/target/boot".mkdir()
  linux.mount(parts.esp.bytes(), p"/mnt/target/boot", fstype: "vfat")

  if p"/usr/share/laputa-installer/esp/EFI/BOOT/BOOTAA64.EFI".exists() {
    fs.install(
      p"/usr/share/laputa-installer/esp/EFI/BOOT/BOOTAA64.EFI",
      p"/mnt/target/boot/EFI/BOOT/BOOTAA64.EFI",
      0o644,
      parents: true,
      overwrite: true,
    )
  }

  if p"/usr/share/laputa-installer/esp/EFI/BOOT/BOOTX64.EFI".exists() {
    fs.install(
      p"/usr/share/laputa-installer/esp/EFI/BOOT/BOOTX64.EFI",
      p"/mnt/target/boot/EFI/BOOT/BOOTX64.EFI",
      0o644,
      parents: true,
      overwrite: true,
    )
  }

  write_target_config(p"/mnt/target", parts.esp, parts.swap, parts.root, ci, network_method)
  seed_target_trust_store(p"/mnt/target")
  linux.umount_all(["vfat", "ext4"])
  write_stdout_line("Laputa install complete. Remove installer media before booting the target disk.")
}

proc seed_target_trust_store(root: Path) {
  let generation = trust_store.trust_store_bootstrap_from_seeds(root)?
  write_stdout_line(f"Trust store seeded at generation {generation} from package seeds.")
}

proc run_installer(argv: List[Str]) {
  var ci = false
  var auto = false
  var disk_text = ""
  var index = 0

  while index < argv.len() {
    let arg = argv[index]

    if arg == "--help" {
      usage()
      return
    } else if arg == "--ci" {
      ci = true
      auto = true
    } else if arg == "--auto" {
      auto = true
    } else if arg == "--disk" {
      index += 1

      if index >= argv.len() {
        return Err(InstallerError.Failed(kind: "usage", message: "--disk requires a device"))
      }

      disk_text = argv[index]
    } else {
      return Err(InstallerError.Failed(kind: "usage", message: f"unknown argument {arg}"))
    }

    index += 1
  }

  let disks = list_disks()?

  if disks.is_empty() {
    return Err(InstallerError.Failed(kind: "no-disks", message: "no installable disks found"))
  }

  print_disks(disks)

  if ci and disk_text == "" and disk_selection.ci_target_installed(p"/sys/block", disks, TARGET_ROOT_PARTUUID) {
    write_stdout_line("Laputa CI target already installed.")
    return
  }

  let disk = if disk_text != "" {
    fp"{disk_text}"
  } else if ci {
    ci_default_disk(disks)?
  } else if auto {
    disks[0]
  } else {
    prompt_disk(disks[0])?
  }

  install_to_disk(disk, ci)
}

## The installer entry point.
export proc main(...argv: List[Str]) [fs, process, time, env, error, io] -> Result[Unit, Error] {
  env ({XSH_LINUX_REAL: "1"}) {
    run_installer(argv)
  }
}
