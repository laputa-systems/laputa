##! Host-side assembly and staging of installer media.
use installer.installation_profile
use installer.payload
use pm.generation
use pm.types as pm_types
use system.boot_next
use system.ext4_files
use system.image as system_image

pure efi_boot_filename(arch: Str) -> Result[Str] {
  return "BOOTAA64.EFI" when arch == "aarch64"

  return "BOOTX64.EFI" when arch == "x86_64"

  Err(error.failure(f"unsupported installer EFI arch {arch}"))
}

pure ceil_div(value: Int, divisor: Int) -> Int {
  (value + divisor - 1) / divisor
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

## A partition of the media's hybrid GPT, filled from SOURCE: its GPT type, partition UUID, and name.
export type IsoPayload = {source: Path, type_guid: Bytes, partuuid: Str, name: Str}

## Describe the two generation partitions on combined media.
export pure combined_image_payloads(server: Path, desktop: Path, linux_type: Bytes) -> List[IsoPayload] {
  [
    {source: server, type_guid: linux_type, partuuid: payload.payload_image_partuuid(), name: "LAPUTA_SERVER"},
    {source: desktop, type_guid: linux_type, partuuid: payload.payload_desktop_partuuid(), name: "LAPUTA_DESKTOP"},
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
      yield {type_guid: payload.type_guid, guid: boot_next.guid_bytes(payload.partuuid)?, start_lba: next_lba, end_lba, name: payload.name}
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

## A named profile or the Server and Desktop installer.
export enum MediaSelection { NamedProfile(Str), CombinedMedia }

## Decode the installer profile argument shared by the builder and image assembler.
export pure media_selection(raw: Str) -> MediaSelection {
  if raw == "combined" { CombinedMedia } else { NamedProfile(raw) }
}

## A caller-selected single profile or a fixed choice on combined media.
export enum BundleProfile { Single(Str), Combined(installation_profile.InstallerProfile) }

## Resolve the build directory and receipt name at the profile boundary.
export pure bundle_name(profile: BundleProfile) -> Str {
  match profile {
    Single(name) => name
    Combined(selection) => installation_profile.installation_profile_candidate(selection)
  }
}

## A profile's disk, generation receipt, kernel and optional EFI stub.
export type ProfileBundle = {profile: BundleProfile, disk: Path, receipt: Path, kernel: Path, efi_stub: Path?}

## Reject a candidate whose generation receipt or loader is incompatible with the media.
export proc validate_combined_bundle(bundle: ProfileBundle, arch: Str) [fs, error] {
  if bundle.profile is Single(_) { fail "combined media require a server or desktop candidate" }
  let name = bundle_name(bundle.profile)
  let receipt = generation.read_generation_receipt_file(bundle.receipt)?
  if receipt.profile.name != name or pm_types.pm_target_arch(receipt.target) != arch {
    fail f"profile bundle {name} has an incompatible generation receipt"
  }
  guard bundle.efi_stub != null else {
    fail f"profile bundle {name} has no stubx64.efi"
  }
}

## Loader inputs for the installed system.
export enum InstalledLoader { BareKernel(Path), StubKernel(Path, Path) }

# Setup asks for a password and zone before writing the target. Keep those inputs readable on the live root.
proc stage_setup_inputs(share: Path, image: Path, receipt: Path) {
  let files = ext4_files.file_blocks(image)?
  let expected = receipt.read_bytes()?
  var found = false
  for file in files {
    if file.path == "/var/lib/laputa/generation.json" {
      guard file.size == expected.len() and ext4_files.read_file(image, file, 0, file.size)? == expected else {
        fail "the image and its published generation receipt differ"
      }
      (share / "generation.json").write(expected)
      found = true
    } else if file.path == "/etc/tinyland/desktop.conf" or file.path.starts_with("/usr/share/zoneinfo/") {
      let path = file.path[1..]
      guard [name for name in path.split("/") if name in ["", ".", ".."]].is_empty() and file.size <= 1MiB else {
        fail f"invalid installer setup input {file.path}"
      }
      let output = share / path
      output.parent().mkdir()
      output.write(ext4_files.read_file(image, file, 0, file.size)?)
    }
  }
  fail "the image lacks a generation receipt" unless found
}

## Stage the manifest and loader inputs. A combined medium keeps the kernel inside its release pack.
export proc stage_installer_payload(share: Path, arch: Str, loader: InstalledLoader, bundle: ProfileBundle, rootfs: Path, pack: Path? = null) [fs, error] {
  fp"{share}/esp".mkdir()
  match loader {
    BareKernel(kernel) => {
      fp"{share}/esp/EFI/BOOT".mkdir()
      kernel.copy(to: fp"{share}/esp/EFI/BOOT/{efi_boot_filename(arch)?}", overwrite: true)
    }
    StubKernel(stub, kernel) => {
      stub.copy(to: fp"{share}/{payload.payload_efi_stub_path}", overwrite: true)
      if pack == null {
        kernel.copy(to: fp"{share}/{payload.payload_efi_kernel_path}", overwrite: true)
      }
    }
  }

  var packed: payload.Packed? = null
  if pack != null {
    guard arch == "x86_64" and loader is StubKernel(_, _) else { fail "packed installation needs an EFI stub" }
    stage_setup_inputs(share, rootfs, bundle.receipt)
    packed = payload.Packed(
      object: {size: pack.metadata()?.size, sha256: hash.sha256(pack)?.hex()},
      kernel: {size: bundle.kernel.metadata()?.size, sha256: hash.sha256(bundle.kernel)?.hex()},
    )
  }
  payload.payload_write(
    fp"{share}/payload.json",
    {
      format: payload.payload_format,
      profile: bundle_name(bundle.profile),
      image_bytes: rootfs.metadata()?.size,
      image_sha256: hash.sha256(rootfs)?.hex(),
      receipt_sha256: hash.sha256(bundle.receipt)?.hex(),
      pack: packed,
    },
  )
}
