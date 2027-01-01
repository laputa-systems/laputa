##! Build installer media from published profile bundles.
#!/bin/xsh
use installer.host
use installer.installation_profile as installation
use installer.package_roots_host
use installer.payload
use installer.rootfs_size
use pm.generation
use pm.types as pm_types
use system.build as system_build
use system.build_store
use system.efi
use system.image as system_image

# The GUID byte of each partition the media's hybrid GPT carries: the installer root and the raw generation image, which payload.xsh spells as text, and the media's ESP.
const installer_root_guid_byte = 85

const image_guid_byte = 102

const esp_guid_byte = 119

const desktop_image_guid_byte = 136

proc run_xsh_tool(root: Path, xsh: Path, tool: Path, argv: List[Str]) [fs, process, env, error] {
  host.installer_run_argv(
    xsh,
    ["xsh", tool.display(), "--"].extend(argv),
    root,
    {XSH_MODULE_PATH: root.display(), XSH_UNIX_REAL: "1"},
  )
}

proc ensure_dev_dirs(rootfs: Path) {
  for sub in ["dev", "dev/pts", "dev/shm", "proc", "run", "sys", "tmp"] {
    let dir = fp"{rootfs}/{sub}"

    if ! dir.exists() {
      dir.mkdir()
    }
  }
}

proc append_inittab_line(rootfs: Path, line: Str) {
  let inittab = fp"{rootfs}/etc/inittab"

  return unless inittab.exists()

  var text = inittab.read_text()?

  return when line in text

  if ! text.ends_with("\n") {
    text = f"""{text}
"""
  }

  inittab.write_atomic(
    f"""{text}{line}
""",
  )
}

# The serial console QEMU's machine model provides: the PL011 UART on aarch64
# virt, the 16550 UART on x86_64 pc.
pure serial_console(arch: Str) -> Str {
  return "ttyS0" when arch == "x86_64"

  "ttyAMA0"
}

proc install_installer_tools(root: Path, rootfs: Path, arch: Str) [fs, env, error] {
  let installer_root = fp"{root}/installer"
  host.install_installer_programs(root, rootfs)

  let shells = fp"{rootfs}/etc/shells"
  let listed = shells.read_text()?
  shells.write(listed + "/usr/bin/xsh-login\n") unless "/usr/bin/xsh-login" in listed.lines()

  fp"{rootfs}/usr/bin/setup-laputa".write(
    """#!/bin/xsh
error WrapperError = Failed(message: Str)

proc main(...argv: List[Str]) [process, env, error] {
  let forwarded = ["/bin/xsh", "/usr/lib/laputa-installer/setup-laputa.xsh", "--"].extend(argv)
  let status = process.run(
    process.command_argv(
      p"/bin/xsh",
      forwarded,
      p"/",
      {XSH_MODULE_PATH: "/usr/lib/laputa-installer"},
    ),
  )?

  if ! status.ok {
    if status.exited() {
      exit status.exit_code()?
    }

    return Err(WrapperError.Failed("setup-laputa was signaled"))
  }
}

main(@args)?
""",
    mode: 0o755,
  )

  fs.install(
    fp"{installer_root}/live_root.xsh",
    fp"{rootfs}/usr/lib/init/rc.early.d/live_root.xsh",
    0o644,
    parents: true,
    overwrite: true,
  )

  fs.install(
    fp"{installer_root}/laputa-live.boot",
    fp"{rootfs}/usr/lib/init/rc.early.d/00-laputa-live.boot",
    0o755,
    parents: true,
    overwrite: true,
  )

  fs.install(
    fp"{installer_root}/laputa-network.boot",
    fp"{rootfs}/usr/lib/init/rc.d/laputa-network.boot",
    0o755,
    parents: true,
    overwrite: true,
  )

  fs.install(
    fp"{installer_root}/setup-laputa-autoinstall.boot",
    fp"{rootfs}/usr/lib/init/rc.d/setup-laputa-autoinstall.boot",
    0o755,
    parents: true,
    overwrite: true,
  )

  append_inittab_line(rootfs, f"{serial_console(arch)}::respawn:/bin/xshi")
}

pure efi_boot_filename(arch: Str) -> Result[Str] {
  return "BOOTAA64.EFI" when arch == "aarch64"

  return "BOOTX64.EFI" when arch == "x86_64"

  Err(error.failure(f"unsupported installer EFI arch {arch}"))
}

proc prune_runtime_root(rootfs: Path, arch: Str) {
  fp"{rootfs}/usr/include".remove()
  fp"{rootfs}/usr/lib/libc.a".remove()
  fp"{rootfs}/usr/lib/libclang_rt.builtins-{arch}.a".remove()
  fp"{rootfs}/usr/lib/libcrypt.a".remove()
  fp"{rootfs}/usr/lib/libdl.a".remove()
  fp"{rootfs}/usr/lib/libm.a".remove()
  fp"{rootfs}/usr/lib/libpthread.a".remove()
  fp"{rootfs}/usr/lib/librt.a".remove()
  fp"{rootfs}/usr/lib/libssp_nonshared.a".remove()
  fp"{rootfs}/usr/lib/libutil.a".remove()
  fp"{rootfs}/usr/lib/libxnet.a".remove()
}

pure ceil_div(value: Int, divisor: Int) -> Int {
  (value + divisor - 1) / divisor
}

proc installer_root_size_mb(rootfs: Path, override_mb: Str) -> Result[Int] {
  guard override_mb == "" else {
    return override_mb as Int
  }

  rootfs_size.image_size_mib(rootfs_size.tree_blocks(rootfs)?)
}

type IsoPartition = {type_guid: Bytes, guid: Bytes, start_lba: Int, end_lba: Int, name: Str}

proc write_iso_hybrid_gpt(image: Path, total_sectors: Int, partitions: List[IsoPartition]) {
  let entry_count = 8
  let entry_size = 128
  let entry_sectors = ceil_div(entry_count * entry_size, 512)
  let first_usable = 4
  let last_usable = total_sectors - entry_sectors - 2
  let primary_entries_lba = 2
  let backup_entries_lba = total_sectors - entry_sectors - 1

  let disk_guid = bytes.zero(16)?

  let encoded: List[Bytes] = collect {
    for part in partitions {
      yield system_image.image_gpt_entry(part.type_guid, part.guid, part.start_lba, part.end_lba, part.name)?
    }
  }

  let entries = bytes.concat([@encoded, bytes.zero(entry_count * entry_size - encoded.len() * entry_size)?])
  let entries_crc = hash.crc32(entries)

  let primary_header = system_image.image_gpt_header(
    1,
    total_sectors - 1,
    first_usable,
    last_usable,
    disk_guid,
    primary_entries_lba,
    entry_count,
    entry_size,
    entries_crc,
  )?

  let backup_header = system_image.image_gpt_header(
    total_sectors - 1,
    1,
    first_usable,
    last_usable,
    disk_guid,
    backup_entries_lba,
    entry_count,
    entry_size,
    entries_crc,
  )?

  let mbr_written = bytes.write_at(image, 0, system_image.protective_mbr(total_sectors)?)?
  let primary_entries_written = bytes.write_at(image, primary_entries_lba * 512, entries)?
  let primary_header_written = bytes.write_at(image, 512, primary_header)?
  let backup_entries_written = bytes.write_at(image, backup_entries_lba * 512, entries)?
  let backup_header_written = bytes.write_at(image, (total_sectors - 1) * 512, backup_header)?
  let _ = [mbr_written, primary_entries_written, primary_header_written, backup_entries_written, backup_header_written]
}

type IsoInput = {source: Path, name: Str}

type IsoFile = {source: Path, name: Str, extent: Int, size: Int}

pure sector_count(size: Int, sector_size: Int) -> Int {
  ceil_div(size, sector_size)
}

proc put_be(data: Bytes, offset: Int, value: Int, width: Int) -> Result[Bytes] {
  var index = width

  let parts: List[Int] = collect {
    while index > 0 {
      index -= 1
      var divisor = 1
      var shift = index

      while shift > 0 {
        divisor *= 256
        shift -= 1
      }

      yield value / divisor % 256
    }
  }

  system_image.image_put_bytes(data, offset, bytes.from_ints(parts)?)?
}

proc put_both_16(data: Bytes, offset: Int, value: Int) -> Result[Bytes] {
  var out = system_image.image_put_le(data, offset, value, 2)?
  out = put_be(out, offset + 2, value, 2)?
  out
}

proc put_both_32(data: Bytes, offset: Int, value: Int) -> Result[Bytes] {
  var out = system_image.image_put_le(data, offset, value, 4)?
  out = put_be(out, offset + 4, value, 4)?
  out
}

proc fixed_ascii(text: Str, width: Int) -> Result[Bytes] {
  let raw = bytes.from_text(text)

  return raw[..width] when raw.len() > width

  bytes.concat([raw, repeated_byte(32, width - raw.len())?])
}

proc repeated_byte(value: Int, count: Int) -> Result[Bytes] {
  var remaining = count

  let values: List[Int] = collect {
    while remaining > 0 {
      yield value
      remaining -= 1
    }
  }

  bytes.from_ints(values)?
}

proc iso_datetime_7() -> Result[Bytes] {
  bytes.from_ints([126, 1, 1, 0, 0, 0, 0])?
}

proc iso_datetime_17() -> Result[Bytes] {
  bytes.concat([bytes.from_text("2026010100000000"), bytes.from_ints([0])?])
}

proc iso_dir_record(extent: Int, size: Int, flags: Int, identifier: Bytes) -> Result[Bytes] {
  let pad_len = if identifier.len() % 2 == 0 { 1 } else { 0 }
  let length = 33 + identifier.len() + pad_len
  var out = bytes.zero(length)?
  out = system_image.image_put_bytes(out, 0, bytes.from_ints([length, 0])?)?
  out = put_both_32(out, 2, extent)?
  out = put_both_32(out, 10, size)?
  out = system_image.image_put_bytes(out, 18, iso_datetime_7()?)?
  out = system_image.image_put_bytes(out, 25, bytes.from_ints([flags, 0, 0])?)?
  out = put_both_16(out, 28, 1)?
  out = system_image.image_put_bytes(out, 32, bytes.from_ints([identifier.len()])?)?
  out = system_image.image_put_bytes(out, 33, identifier)?
  out
}

proc iso_file_record(file: IsoFile) -> Result[Bytes] {
  iso_dir_record(file.extent, file.size, 0, bytes.from_text(file.name))?
}

proc iso_root_record(root_extent: Int, root_size: Int, self_id: Int) -> Result[Bytes] {
  iso_dir_record(root_extent, root_size, 2, bytes.from_ints([self_id])?)?
}

proc iso_root_dir(root_extent: Int, root_size: Int, files: List[IsoFile]) -> Result[Bytes] {
  var records = [iso_root_record(root_extent, root_size, 0)?, iso_root_record(root_extent, root_size, 1)?]

  for file in files {
    records += [iso_file_record(file)?]
  }

  let body = bytes.concat(records)
  bytes.concat([body, bytes.zero(root_size - body.len())?])
}

proc iso_path_table(root_extent: Int, big_endian: Bool) -> Result[Bytes] {
  var out = bytes.zero(10)?
  out = system_image.image_put_bytes(out, 0, bytes.from_ints([1, 0])?)?

  if big_endian {
    out = put_be(out, 2, root_extent, 4)?
    out = put_be(out, 6, 1, 2)?
  } else {
    out = system_image.image_put_le(out, 2, root_extent, 4)?
    out = system_image.image_put_le(out, 6, 1, 2)?
  }

  out = system_image.image_put_bytes(out, 8, bytes.from_ints([0, 0])?)?
  out
}

proc iso_primary_descriptor(
  volume_id: Str,
  volume_sectors: Int,
  root_extent: Int,
  root_size: Int,
  path_table_size: Int,
  path_l: Int,
  path_m: Int,
) -> Result[Bytes] {
  var out = bytes.zero(2048)?
  out = system_image.image_put_bytes(out, 0, bytes.from_ints([1])?)?
  out = system_image.image_put_bytes(out, 1, bytes.from_text("CD001"))?
  out = system_image.image_put_bytes(out, 6, bytes.from_ints([1, 0])?)?
  out = system_image.image_put_bytes(out, 8, fixed_ascii("LAPUTA", 32)?)?
  out = system_image.image_put_bytes(out, 40, fixed_ascii(volume_id, 32)?)?
  out = put_both_32(out, 80, volume_sectors)?
  out = put_both_16(out, 120, 1)?
  out = put_both_16(out, 124, 1)?
  out = put_both_16(out, 128, 2048)?
  out = put_both_32(out, 132, path_table_size)?
  out = system_image.image_put_le(out, 140, path_l, 4)?
  out = system_image.image_put_le(out, 144, 0, 4)?
  out = put_be(out, 148, path_m, 4)?
  out = put_be(out, 152, 0, 4)?
  out = system_image.image_put_bytes(out, 156, iso_root_record(root_extent, root_size, 0)?)?
  out = system_image.image_put_bytes(out, 190, fixed_ascii(volume_id, 128)?)?
  out = system_image.image_put_bytes(out, 318, fixed_ascii("LAPUTA SYSTEMS", 128)?)?
  out = system_image.image_put_bytes(out, 446, fixed_ascii("LAPUTA SYSTEMS", 128)?)?
  out = system_image.image_put_bytes(out, 574, fixed_ascii("XSH ISO9660 WRITER", 128)?)?
  out = system_image.image_put_bytes(out, 702, fixed_ascii("", 37)?)?
  out = system_image.image_put_bytes(out, 739, fixed_ascii("", 37)?)?
  out = system_image.image_put_bytes(out, 776, fixed_ascii("", 37)?)?
  out = system_image.image_put_bytes(out, 813, iso_datetime_17()?)?
  out = system_image.image_put_bytes(out, 830, iso_datetime_17()?)?
  out = system_image.image_put_bytes(out, 847, repeated_byte(48, 16)?)?
  out = system_image.image_put_bytes(out, 863, bytes.from_ints([0])?)?
  out = system_image.image_put_bytes(out, 864, repeated_byte(48, 16)?)?
  out = system_image.image_put_bytes(out, 880, bytes.from_ints([0, 1])?)?
  out
}

proc iso_terminator() -> Result[Bytes] {
  var out = bytes.zero(2048)?
  out = system_image.image_put_bytes(out, 0, bytes.from_ints([255])?)?
  out = system_image.image_put_bytes(out, 1, bytes.from_text("CD001"))?
  out = system_image.image_put_bytes(out, 6, bytes.from_ints([1])?)?
  out
}

proc iso_files(inputs: List[IsoInput], first_extent: Int) -> Result[List[IsoFile]] {
  var extent = first_extent
  let files: List[IsoFile] = collect {
    for input in inputs {
      let size = input.source.metadata()?.size
      yield {source: input.source, name: input.name, extent: extent, size: size}
      extent += sector_count(size, 2048)
    }
  }

  files
}

proc write_iso9660(image: Path, volume_id: Str, inputs: List[IsoInput]) {
  let path_l = 18
  let path_m = 19
  let root_extent = 20
  let root_size = 2048
  let first_file_extent = 21
  let path_table_l = iso_path_table(root_extent, false)?
  let path_table_m = iso_path_table(root_extent, true)?
  let path_table_size = path_table_l.len()
  let files = iso_files(inputs, first_file_extent)?
  var volume_sectors = first_file_extent

  for file in files {
    volume_sectors = file.extent + sector_count(file.size, 2048)
  }

  image.parent().mkdir()
  image.remove()
  image.write("")
  image.truncate(volume_sectors * 2048)
  let lead_in = bytes.zero_at(image, 0, 16 * 2048)?

  let pvd = bytes.write_at(
    image,
    16 * 2048,
    iso_primary_descriptor(volume_id, volume_sectors, root_extent, root_size, path_table_size, path_l, path_m)?,
  )?

  let terminator = bytes.write_at(image, 17 * 2048, iso_terminator()?)?

  let path_l_write = bytes.write_at(
    image,
    path_l * 2048,
    bytes.concat([path_table_l, bytes.zero(2048 - path_table_l.len())?]),
  )?

  let path_m_write = bytes.write_at(
    image,
    path_m * 2048,
    bytes.concat([path_table_m, bytes.zero(2048 - path_table_m.len())?]),
  )?

  let root_write = bytes.write_at(image, root_extent * 2048, iso_root_dir(root_extent, root_size, files)?)?

  let _ = {
    lead_in,
    pvd,
    terminator,
    path_l_write,
    path_m_write,
    root_write,
  }

  for file in files {
    let copied = bytes.copy_file(
      file.source,
      image,
      source_offset: 0,
      dest_offset: file.extent * 2048,
      length: file.size,
      create: false,
      truncate: false,
    )?

    let _ = copied
  }
}

## A partition of the media's hybrid GPT, filled from SOURCE: its GPT type, partition GUID byte, and name.
export type IsoPayload = {source: Path, type_guid: Bytes, guid_byte: Int, name: Str}

## Describe the two generation partitions on combined media.
export pure combined_image_payloads(server: Path, desktop: Path, linux_type: Bytes) -> List[IsoPayload] {
  [
    {source: server, type_guid: linux_type, guid_byte: image_guid_byte, name: "LAPUTA_SERVER"},
    {source: desktop, type_guid: linux_type, guid_byte: desktop_image_guid_byte, name: "LAPUTA_DESKTOP"},
  ]
}

## Lay payloads out after the ISO9660 view on 1 MiB boundaries and describe them in the hybrid GPT.
export proc build_installer_iso(iso: Path, kernel: Path, arch: Str, payloads: List[IsoPayload]) [fs, error] {
  let iso_arch = if arch == "aarch64" { "AARCH64" } else { "X86_64" }
  write_iso9660(iso, f"LAPUTA_{iso_arch}", [{source: kernel, name: "KERNEL;1"}])
  var next_lba = ceil_div(iso.metadata()?.size, 1MiB) * 2048

  let partitions: List[IsoPartition] = collect {
    for payload in payloads {
      let end_lba = next_lba + ceil_div(payload.source.metadata()?.size, 512) - 1
      yield {type_guid: payload.type_guid, guid: repeated_byte(payload.guid_byte, 16)?, start_lba: next_lba, end_lba, name: payload.name}
      next_lba = ceil_div(end_lba + 1, 2048) * 2048
    }
  }

  let total_sectors = partitions[-1].end_lba + 4
  iso.truncate(total_sectors * 512)

  for index in range(payloads.len()) {
    system_image.copy_sparse_range(
      payloads[index].source,
      iso,
      0,
      partitions[index].start_lba * 512,
      payloads[index].source.metadata()?.size,
    )
  }

  write_iso_hybrid_gpt(iso, total_sectors, partitions)
}

## A profile's disk, generation receipt, kernel and optional EFI stub.
export type ProfileBundle = {profile: Str, disk: Path, receipt: Path, kernel: Path, efi_stub: Path?}

proc profile_bundle(root: Path, profile: Str, lease: build_store.BuildLease?) -> Result[ProfileBundle, Error] {
  let outputs = system_build.outputs(fp"{root}/target/laputa/{profile}")
  let dir = lease?.dir ?? outputs.current
  let disk = fp"{dir}/disk.img"
  let receipt = fp"{dir}/generation.json"
  let kernel = fp"{dir}/vmlinuz"
  let stub = fp"{dir}/stubx64.efi"

  for artifact in [disk, receipt, kernel] {
    guard artifact.exists() and artifact.is_file() else {
      fail f"{artifact} is missing; run `laputa build {profile}` (make installer-profile) first"
    }
  }

  let efi_stub = if stub.exists() and stub.is_file() { stub } else { null }
  ProfileBundle(profile:, disk:, receipt:, kernel:, efi_stub:)
}

## Reject a candidate whose generation receipt or loader is incompatible with the media.
export proc validate_combined_bundle(bundle: ProfileBundle, arch: Str) [fs, error] {
  let receipt = generation.read_generation_receipt_file(bundle.receipt)?
  if receipt.profile.name != bundle.profile or pm_types.pm_target_arch(receipt.target) != arch {
    fail f"profile bundle {bundle.profile} has an incompatible generation receipt"
  }
  guard bundle.efi_stub != null else {
    fail f"profile bundle {bundle.profile} has no stubx64.efi"
  }
}

# What the installer ships for the installed target's ESP, and the media's own ESP partition. On x86_64 the payload carries the stub and kernel separately, so the target's loader is bundled at install time with the target root's PARTUUID; the media bundles the stub with the line that selects the installer root. x86_64 media boot only through firmware, so a profile without the stub cannot make them. aarch64 has no stub yet: its installed loader is the bare kernel and its media have no ESP.
## Loader inputs for the installed system.
export enum InstalledLoader { BareKernel(Path), StubKernel(Path, Path) }

type InstallerLoaders = {installed: InstalledLoader, media: List[IsoPayload]}

proc build_loaders(work: Path, arch: Str, kernel: Path, stub: Path?, fat_tools: efi.EfiFatTools) -> Result[InstallerLoaders, Error] {
  if arch == "aarch64" {
    return InstallerLoaders(.BareKernel(kernel), [])
  }

  guard stub != null else {
    fail f"the profile bundle has no stubx64.efi: {arch} installer media boot through UEFI firmware, so the profile must carry laputa-efi-stub"
  }

  let stub_bytes = stub.read_bytes()?
  let kernel_bytes = kernel.read_bytes()?
  let media_loader = fp"{work}/media-loader.efi"
  let media_esp = fp"{work}/media-esp.img"
  media_loader.write(efi.efi_bundle(stub_bytes, kernel_bytes, payload.payload_installer_kernel_cmdline(arch))?)
  efi.efi_write_esp(fat_tools, media_loader, media_esp)
  let esp = {source: media_esp, type_guid: system_image.image_esp_partition_type_guid()?, guid_byte: esp_guid_byte, name: "LAPUTA_INSTALLER_ESP"}
  InstallerLoaders(.StubKernel(stub, kernel), [esp])
}

## Stage the manifest and installed loader inputs for one raw generation image.
export proc stage_installer_payload(share: Path, arch: Str, loader: InstalledLoader, bundle: ProfileBundle, rootfs: Path) [fs, error] {
  fp"{share}/esp".mkdir()
  match loader {
    BareKernel(kernel) => {
      fp"{share}/esp/EFI/BOOT".mkdir()
      kernel.copy(to: fp"{share}/esp/EFI/BOOT/{efi_boot_filename(arch)?}", overwrite: true)
    }
    StubKernel(stub, kernel) => {
      stub.copy(to: fp"{share}/{payload.payload_efi_stub_path}", overwrite: true)
      kernel.copy(to: fp"{share}/{payload.payload_efi_kernel_path}", overwrite: true)
    }
  }

  payload.payload_write(
    fp"{share}/payload.json",
    {
      format: payload.payload_format,
      profile: bundle.profile,
      image_bytes: rootfs.metadata()?.size,
      image_sha256: hash.sha256(rootfs)?.hex(),
      receipt_sha256: hash.sha256(bundle.receipt)?.hex(),
    },
  )
}

proc build_filesystems(
  root: Path,
  work: Path,
  xsh: Path,
  target_esp_mb: Str,
  installer_root_mb_override: Str,
  installer_ci: Str,
) {
  fp"{work}/rootfs-installer/etc/laputa-installer".mkdir()
  fp"{work}/rootfs-installer/etc/laputa-installer/target-esp-mb".write(target_esp_mb)
  let first_boot = host.installer_env_value("LAPUTA_INSTALLER_FIRST_BOOT", "")
  let installed_document = fp"{work}/rootfs-installer/etc/laputa-installer/first-boot"
  if first_boot == "" {
    installed_document.remove(missing_ok: true)
  } else {
    fs.install(fp"{first_boot}", installed_document, 0o600, overwrite: true)
  }

  let boot_hooks = fp"{work}/rootfs-installer/etc/laputa-installer/boot-hooks"
  boot_hooks.remove()
  if installer_ci == "1" {
    fp"{work}/rootfs-installer/etc/laputa-installer/ci".write("")
    for hook in [{source: "installed-state-proof.xsh", name: "01-installed-state-proof.boot"}, {source: "installed-generation-proof.xsh", name: "02-installed-generation-proof.boot"}, {source: "qemu-developer-proof.xsh", name: "03-developer-proof.boot"}, {source: "workstation-proof-hook.xsh", name: "04-workstation-proof.boot"}] {
      fs.install(fp"{root}/guest/{hook.source}", fp"{boot_hooks}/{hook.name}", 0o755)
    }
  } else {
    fp"{work}/rootfs-installer/etc/laputa-installer/ci".remove()
  }

  let installer_root = fp"{work}/installer-root.ext4"
  let installer_root_mb = installer_root_size_mb(fp"{work}/rootfs-installer", installer_root_mb_override)?
  installer_root.write("")
  installer_root.truncate(installer_root_mb * 1024 * 1024)

  run_xsh_tool(
    root,
    xsh,
    fp"{work}/rootfs-tools/usr/bin/mkfs.ext4",
    [
      "-q",
      "-O",
      "^64bit,^metadata_csum",
      "-E",
      "no_copy_xattrs",
      "-L",
      "LAPUTA_ROOT",
      "-d",
      fp"{work}/rootfs-installer".display(),
      installer_root.display(),
    ],
  )
}

proc build_host() {
  let root = host.installer_env_path("LAPUTA_ROOT", fs.cwd()?)?
  let arch = host.installer_arch(host.installer_env_value("LAPUTA_INSTALLER_ARCH", "aarch64"))?
  let work = host.installer_env_path("LAPUTA_INSTALLER_WORK", fp"{root}/target/laputa-installer-{arch}")?
  let iso = host.installer_env_path("LAPUTA_INSTALLER_ISO", fp"{work}/laputa-installer-{arch}.iso")?
  let kernel = host.installer_env_path("LAPUTA_INSTALLER_KERNEL", fp"{work}/laputa-installer-{arch}.vmlinuz")?
  let kernel_source_raw = host.installer_env_value("LAPUTA_INSTALLER_KERNEL_SOURCE", "")
  let repo_url = host.installer_env_value("LAPUTA_REPO_URL", "http://127.0.0.1:3000")
  let profile = host.installer_profile()?
  let xsh = host.installer_env_path("XSH_HOST", process.which("xsh")?)?
  let target_esp_mb = f"{host.installer_target_esp_mib()?}"
  let installer_root_mb = host.installer_env_value("LAPUTA_INSTALLER_ROOT_MB", "")
  let installer_ci = host.installer_env_value("LAPUTA_INSTALLER_CI", "1")
  let combined = profile == "combined"
  if combined and arch != "x86_64" {
    fail "combined installer currently supports x86_64 only"
  }
  if combined and kernel_source_raw != "" {
    fail "combined installer requires the server profile kernel"
  }
  let server = installation.installation_profile_candidate(installation.installation_profile_parse("server")?)
  let desktop = installation.installation_profile_candidate(installation.installation_profile_parse("desktop")?)
  let primary_profile = if combined { server } else { profile }
  let outputs = system_build.outputs(fp"{root}/target/laputa/{primary_profile}")
  let bundle_lease = build_store.lease_path(outputs.disk)?
  defer {
    if let held = bundle_lease {
      let _ = build_store.release_build(held)
    }
  }
  let desktop_outputs = system_build.outputs(fp"{root}/target/laputa/{desktop}")
  let desktop_lease = if combined { build_store.lease_path(desktop_outputs.disk)? } else { null }
  defer {
    if let held = desktop_lease {
      let _ = build_store.release_build(held)
    }
  }
  let bundle = profile_bundle(root, primary_profile, bundle_lease)?
  let desktop_bundle = if combined { profile_bundle(root, desktop, desktop_lease)? } else { null }
  if combined {
    validate_combined_bundle(bundle, arch)
    if let candidate = desktop_bundle {
      validate_combined_bundle(candidate, arch)
    }
  }

  let roots = package_roots_host.InstallerRoots(
    installer: fp"{work}/rootfs-installer",
    tools: fp"{work}/rootfs-tools",
  )
  work.mkdir()

  for path_value in [
    fp"{work}/packages",
    roots.installer,
    roots.tools,
    fp"{work}/esp",
    fp"{work}/payload-rootfs.ext4",
    fp"{work}/payload-desktop.ext4",
    fp"{work}/laputa-installer-{arch}.img",
    fp"{work}/laputa-installer-manual-{arch}.img",
  ] {
    path_value.remove()
  }

  package_roots_host.prepare(
    root,
    arch,
    repo_url,
    host.installer_env_value("LAPUTA_INSTALLER_JOBS", "4") as Int,
    fp"{work}/packages",
    roots,
  )
  ensure_dev_dirs(roots.installer)
  install_installer_tools(root, roots.installer, arch)
  prune_runtime_root(roots.installer, arch)
  let boot_kernel = if kernel_source_raw == "" { bundle.kernel } else { fp"{kernel_source_raw}" }

  if ! boot_kernel.exists() {
    fail f"missing installer kernel source {boot_kernel}"
  }

  boot_kernel.copy(to: kernel, overwrite: true)
  let rootfs = fp"{work}/payload-rootfs.ext4"
  let _ = system_image.extract_root_partition(bundle.disk, rootfs)?
  defer rootfs.remove()
  let loaders = build_loaders(work, arch, boot_kernel, bundle.efi_stub, {xsh, mkfs_vfat: fp"{roots.tools}/usr/bin/mkfs.vfat", fat_put: fp"{roots.tools}/usr/lib/laputa-fs/fat-put"})?
  let linux_type = system_image.image_linux_partition_type_guid()?
  let share = fp"{roots.installer}/usr/share/laputa-installer"
  let server_share = if combined { fp"{share}/server" } else { share }
  stage_installer_payload(server_share, arch, loaders.installed, bundle, rootfs)
  var image_payloads: List[IsoPayload] = [
    {source: rootfs, type_guid: linux_type, guid_byte: image_guid_byte, name: if combined { "LAPUTA_SERVER" } else { "LAPUTA_PAYLOAD" }},
  ]
  let desktop_rootfs = fp"{work}/payload-desktop.ext4"
  defer desktop_rootfs.remove()
  if let candidate = desktop_bundle {
    let _ = system_image.extract_root_partition(candidate.disk, desktop_rootfs)?
    guard let stub = candidate.efi_stub else { fail "desktop profile has no stubx64.efi" }
    stage_installer_payload(fp"{share}/desktop", arch, .StubKernel(stub, candidate.kernel), candidate, desktop_rootfs)
    image_payloads = combined_image_payloads(rootfs, desktop_rootfs, linux_type)
  }
  build_filesystems(root, work, xsh, target_esp_mb, installer_root_mb, if combined { "0" } else { installer_ci })
  build_installer_iso(
    iso,
    kernel,
    arch,
    [
      {source: fp"{work}/installer-root.ext4", type_guid: linux_type, guid_byte: installer_root_guid_byte, name: "LAPUTA_INSTALLER_ROOT"},
      @image_payloads,
      @loaders.media,
    ],
  )

  io.write_stdout(f"""{iso}
""")
}

proc main(...argv: List[Str]) [fs, net, process, env, time, error, io] {
  guard argv.is_empty() else {
    fail "build-installer-image.xsh does not accept subcommands"
  }

  build_host()
}
