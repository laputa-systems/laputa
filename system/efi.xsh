##! UEFI boot media: a Linux kernel bundled with its command line behind the Laputa EFI stub, and the FAT ESP that holds it as the firmware fallback loader.
use system.image

## EFI boot failures retained at the boot-media boundary.
export error EfiError = Failed

## A UEFI architecture that has a Laputa stub.
export enum EfiMachine { X64, Aa64 }

## A Laputa stub file and the architecture its name says it is for.
export type EfiStub = {machine: EfiMachine, file: Path}

## Where the EFI stub package installs its stub, relative to a generation root.
export const efi_stub_directory = "usr/lib/laputa-efi-stub"

## The directory of an ESP that holds its loaders.
export const efi_boot_directory = "EFI/BOOT"

## The loader that firmware of MACHINE starts when no boot entry names one.
export pure efi_fallback_name(machine: EfiMachine) -> Str {
  match machine {
    X64 => "BOOTX64.EFI"
    Aa64 => "BOOTAA64.EFI"
  }
}

## The file name of MACHINE's stub in a generation, a profile bundle, and an installer payload.
export pure efi_stub_name(machine: EfiMachine) -> Str {
  match machine {
    X64 => "stubx64.efi"
    Aa64 => "stubaa64.efi"
  }
}

## The stub in DIRECTORY, or null when there is none.
export proc efi_find_stub(directory: Path) [fs, error] -> Result[EfiStub?, Error] {
  let found = [EfiStub(machine:, file: directory / efi_stub_name(machine)) for machine in [X64, Aa64] if (directory / efi_stub_name(machine)).exists()?]
  guard found.len() < 2 else { return Err(EfiError.Failed(f"{directory} holds the EFI stubs of two architectures")) }
  if found.is_empty() { null } else { found[0] }
}

# An x86 kernel joins its built-in command line and the loader's. The arm64 kernel drops its built-in line when the loader passes one, so there the loader has to pass these words too.
pure kernel_base_words(machine: EfiMachine) -> Str {
  match machine {
    X64 => ""
    Aa64 => "rootwait rw console=tty0 console=ttyAMA0 loglevel=4 init=/init XSH_LINUX_REAL=1 XSH_UNIX_REAL=1 "
  }
}

## The SMBIOS type 11 OEM-string prefix whose words the stub appends to the bundled command line.
export const efi_cmdline_extra_prefix = "laputa.cmdline-extra="

# A section of the stub image as the PE header describes it.
type PeSection = {virtual_address: Int, virtual_size: Int, raw_offset: Int, raw_size: Int}

# Initialized, readable data, as objcopy marks an added section.
const section_flags = 1073741888

pure larger(a: Int, b: Int) -> Int {
  return a when a > b

  b
}

pure align_up(value: Int, alignment: Int) -> Int {
  (value + alignment - 1) / alignment * alignment
}

proc pe_section(stub: Bytes, entry: Int) -> Result[PeSection, Error] {
  PeSection(
    virtual_size: bytes.unpack_le(stub, 4, offset: entry + 8)?,
    virtual_address: bytes.unpack_le(stub, 4, offset: entry + 12)?,
    raw_size: bytes.unpack_le(stub, 4, offset: entry + 16)?,
    raw_offset: bytes.unpack_le(stub, 4, offset: entry + 20)?,
  )
}

proc section_header(name: Str, virtual_address: Int, size: Int, raw_offset: Int, raw_size: Int) -> Result[Bytes, Error] {
  let raw_name = bytes.from_text(name)
  bytes.concat(
    [
      raw_name,
      bytes.zero(8 - raw_name.len())?,
      bytes.pack_le(size, 4)?,
      bytes.pack_le(virtual_address, 4)?,
      bytes.pack_le(raw_size, 4)?,
      bytes.pack_le(raw_offset, 4)?,
      bytes.zero(12)?,
      bytes.pack_le(section_flags, 4)?,
    ],
  )
}

## The architecture the PE header of IMAGE names.
export proc efi_image_machine(image: Bytes) [error] -> Result[EfiMachine, Error] {
  guard image.len() > 64 and image[..2] == b"MZ" else {
    return Err(EfiError.Failed("EFI image is not a PE image"))
  }

  let machine = bytes.unpack_le(image, 2, offset: bytes.unpack_le(image, 4, offset: 60)? + 4)?
  match machine {
    34404 => Ok(X64)
    43620 => Ok(Aa64)
    else => Err(EfiError.Failed(f"no Laputa stub has the PE machine {machine}"))
  }
}

## Bundle KERNEL with CMDLINE behind STUB: append a `.cmdline` and a `.linux` section to the stub's PE32+ image, which the stub reads from its own loaded image.
export proc efi_bundle(stub: Bytes, kernel: Bytes, cmdline: Str) [error] -> Result[Bytes, Error] {
  guard stub.len() > 64 and stub[..2] == b"MZ" else {
    return Err(EfiError.Failed("EFI stub is not a PE image"))
  }

  let pe = bytes.unpack_le(stub, 4, offset: 60)?
  guard stub[pe..pe + 4] == bytes.from_ints([80, 69, 0, 0])? else {
    return Err(EfiError.Failed("EFI stub has no PE signature"))
  }

  let coff = pe + 4
  let count = bytes.unpack_le(stub, 2, offset: coff + 2)?
  let optional_size = bytes.unpack_le(stub, 2, offset: coff + 16)?
  let optional = coff + 20
  guard bytes.unpack_le(stub, 2, offset: optional)? == 523 else {
    return Err(EfiError.Failed("EFI stub is not PE32+"))
  }

  let section_alignment = bytes.unpack_le(stub, 4, offset: optional + 32)?
  let file_alignment = bytes.unpack_le(stub, 4, offset: optional + 36)?
  let headers_size = bytes.unpack_le(stub, 4, offset: optional + 60)?
  let table = optional + optional_size
  let sections = [pe_section(stub, table + index * 40)? for index in range(count)]
  var image_end = 0
  var file_end = headers_size

  for section in sections {
    image_end = larger(image_end, section.virtual_address + section.virtual_size)
    file_end = larger(file_end, section.raw_offset + section.raw_size)
  }

  guard table + (count + 2) * 40 <= headers_size and file_end == stub.len() else {
    return Err(EfiError.Failed("EFI stub has no room for two more section headers"))
  }

  let line = f"{kernel_base_words(efi_image_machine(stub)?)}{cmdline}"
  let command = bytes.concat([bytes.from_text(line), bytes.zero(1)?])
  var headers = []
  var payloads = []
  var next_address = align_up(image_end, section_alignment)
  var next_offset = align_up(file_end, file_alignment)

  for added in [{name: ".cmdline", data: command}, {name: ".linux", data: kernel}] {
    let raw_size = align_up(added.data.len(), file_alignment)
    headers += [section_header(added.name, next_address, added.data.len(), next_offset, raw_size)?]
    payloads += [added.data, bytes.zero(raw_size - added.data.len())?]
    next_address = align_up(next_address + added.data.len(), section_alignment)
    next_offset += raw_size
  }

  var out = image.image_put_bytes(stub, table + count * 40, bytes.concat(headers))?
  out = image.image_put_le(out, coff + 2, count + 2, 2)?
  out = image.image_put_le(out, optional + 56, next_address, 4)?
  out = image.image_put_le(out, optional + 64, 0, 4)?
  bytes.concat([out, bytes.zero(align_up(file_end, file_alignment) - file_end)?, @payloads])
}

# The contents of section NAME, written to eight bytes with trailing zeros, of the PE image BUNDLE.
proc bundle_section(bundle: Bytes, name: Bytes) -> Result[Bytes, Error] {
  guard bundle.len() > 64 and bundle[..2] == b"MZ" else {
    return Err(EfiError.Failed("EFI bundle is not a PE image"))
  }

  let coff = bytes.unpack_le(bundle, 4, offset: 60)? + 4
  let count = bytes.unpack_le(bundle, 2, offset: coff + 2)?
  let table = coff + 20 + bytes.unpack_le(bundle, 2, offset: coff + 16)?
  for index in range(count) {
    let entry = table + index * 40
    if bundle[entry..entry + 8] == name {
      let section = pe_section(bundle, entry)?
      guard section.raw_offset + section.virtual_size <= bundle.len() else {
        return Err(EfiError.Failed("EFI bundle is truncated"))
      }
      return bundle[section.raw_offset..section.raw_offset + section.virtual_size]
    }
  }

  Err(EfiError.Failed("EFI bundle has no command line or no kernel"))
}

## The command line `efi_bundle` put in BUNDLE, with the words it added for an arm64 kernel.
export proc efi_bundle_cmdline(bundle: Bytes) [error] -> Result[Str, Error] {
  let section = bundle_section(bundle, b".cmdline")?
  section[..section.len() - 1].utf8()
}

## The kernel `efi_bundle` put in BUNDLE.
export proc efi_bundle_kernel(bundle: Bytes) [error] -> Result[Bytes, Error] {
  bundle_section(bundle, b".linux\0\0")
}

## The laputa-fs FAT tools an ESP is written with, and the XSH that runs them.
export type EfiFatTools = {xsh: Path, mkfs_vfat: Path, fat_put: Path}

## The size of an ESP that holds a fallback loader of LOADER_BYTES: 2 MiB of FAT16 room past the loader, in whole MiB, at least 8 MiB.
export pure efi_esp_bytes(loader_bytes: Int) -> Int {
  align_up(loader_bytes + 2MiB, 1MiB) |> larger(_, 8MiB)
}

proc run_fat_tool(tools: EfiFatTools, tool: Path, argv: List[Str]) {
  let status = process.run(process.command_argv(tools.xsh, ["xsh", tool, "--", @argv]))?

  guard status.ok else {
    return Err(EfiError.Failed(f"{tool.name} failed while writing an ESP"))
  }
}

## Write ESP as a FAT16 image holding LOADER as the firmware fallback loader.
export proc efi_write_esp(tools: EfiFatTools, loader: Path, esp: Path) [fs, process, error] -> Result[Unit, Error] {
  esp.remove()
  esp.write(b"")
  esp.truncate(efi_esp_bytes(loader.metadata()?.size))
  run_fat_tool(tools, tools.mkfs_vfat, ["-n", "LAPUTA_ESP", esp.display()])
  let name = efi_fallback_name(efi_image_machine(loader.read_bytes()?)?)
  run_fat_tool(tools, tools.fat_put, [esp.display(), loader.display(), f"{efi_boot_directory}/{name}"])
}
