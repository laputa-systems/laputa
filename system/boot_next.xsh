##! Start one loader once through the UEFI `BootNext` variable, so that any reset after it returns to the firmware's default loader.

const global_guid = "8be4df61-93ca-11d2-aa0d-00e098032b8c"
const next_variable = "BootNext-8be4df61-93ca-11d2-aa0d-00e098032b8c"
const entry_description = "Laputa candidate"
# NON_VOLATILE | BOOTSERVICE_ACCESS | RUNTIME_ACCESS, the attributes of every boot variable.
const variable_attributes = 7
const load_option_active = 1
const immutable_flag = 16
# Firmware numbers the devices it finds with the lowest numbers missing from BootOrder, and overwrites an entry that is outside the order.
const first_entry = 128

## A firmware that cannot start a loader once.
export error BootNextError = Unavailable(message: Str)

## The GPT partition a boot entry names.
export type LoaderPartition = {number: Int, first_sector: Int, sectors: Int, partuuid: Str}

## What the variables show after a request to start a loader once: the firmware took it, still holds it, or lost the boot entry it names.
export enum BootNextOutcome { Taken, Ignored, Forgotten }

pure hex_bytes(text: Str) -> Result[Bytes, Error] {
  let digits = ["0123456789abcdef".find(digit) ?? -1 for digit in text]
  guard digits.len() % 2 == 0 and ! (-1 in digits) else { return Err(BootNextError.Unavailable(f"{text} is not lowercase hexadecimal")) }
  bytes.from_ints([digits[index * 2] * 16 + digits[index * 2 + 1] for index in range(digits.len() / 2)])
}

## Encode a GUID for a GPT entry or UEFI device path, with the first three fields little-endian.
export pure guid_bytes(guid: Str) -> Result[Bytes, Error] {
  let raw = hex_bytes(guid.replace("-", with: ""))?
  guard raw.len() == 16 else { return Err(BootNextError.Unavailable(f"{guid} is not a GUID")) }
  bytes.concat([
    bytes.pack_le(bytes.unpack_be(raw, 4, 0)?, 4)?,
    bytes.pack_le(bytes.unpack_be(raw, 2, 4)?, 2)?,
    bytes.pack_le(bytes.unpack_be(raw, 2, 6)?, 2)?,
    raw[8..],
  ])
}

pure wide_text(text: Str) -> Result[Bytes, Error] {
  let encoded = bytes.from_text(text)
  bytes.concat([bytes.concat([bytes.concat([encoded[index..index + 1], bytes.zero(1)?]) for index in range(encoded.len())]), bytes.zero(2)?])
}

## The UEFI load option that starts LOADER, a backslash-separated ASCII path on PARTITION.
export pure load_option(partition: LoaderPartition, loader: Str) -> Result[Bytes, Error] {
  let file = wide_text(loader)?
  let device_path = bytes.concat([
    bytes.from_ints([4, 1, 42, 0])?,
    bytes.pack_le(partition.number, 4)?,
    bytes.pack_le(partition.first_sector, 8)?,
    bytes.pack_le(partition.sectors, 8)?,
    guid_bytes(partition.partuuid)?,
    bytes.from_ints([2, 2])?,
    bytes.from_ints([4, 4])?,
    bytes.pack_le(4 + file.len(), 2)?,
    file,
    bytes.from_ints([127, 255, 4, 0])?,
  ])
  bytes.concat([
    bytes.pack_le(load_option_active, 4)?,
    bytes.pack_le(device_path.len(), 2)?,
    wide_text(entry_description)?,
    device_path,
  ])
}

pure entry_variable(number: Int) -> Str {
  let digits = [number / place % 16 for place in [4096, 256, 16, 1]]
  f"Boot{["0123456789ABCDEF".byte_slice(digit, length: 1) for digit in digits].join("")}-{global_guid}"
}

pure variable_value(data: Bytes) -> Result[Bytes, Error] {
  bytes.concat([bytes.pack_le(variable_attributes, 4)?, data])
}

# A firmware variable is written in one call, and the kernel marks the ones it does not know immutable.
proc write_variable(target: Path, data: Bytes) {
  let value = variable_value(data)?
  if target.exists() {
    if let Ok(attributes) = linux.file_attrs(target) {
      linux.set_file_attrs(target, attributes.flags.clear_bits(immutable_flag)) when attributes.immutable
    }
  }
  target.write(value)
  guard target.read_bytes()? == value else { return Err(BootNextError.Unavailable(f"the firmware did not store {target.name}")) }
}

# The number of the entry this module wrote, or null.
proc own_entry(variables: Path) -> Result[Int?, Error] {
  let title = wide_text(entry_description)?
  for entry in fs.children(variables)? {
    if entry.name.starts_with("Boot") and entry.name.ends_with(f"-{global_guid}") and entry.name.byte_len() == 45 {
      let number = hex_bytes(entry.name[4..8].lower())
      if let Ok(raw) = number {
        let value = entry.path.read_bytes()?
        return Ok(bytes.unpack_be(raw, 2, 0)?) when value.len() > 10 + title.len() and value[10..10 + title.len()] == title
      }
    }
  }
  Ok(null)
}

proc free_entry(variables: Path) -> Result[Int, Error] {
  for number in range(first_entry, 65536) {
    return Ok(number) when ! fp"{variables}/{entry_variable(number)}".exists()
  }
  Err(BootNextError.Unavailable("the firmware has no free boot entry"))
}

## Whether VARIABLES, a mounted efivarfs, holds the entry that `set_entry` writes.
export proc has_entry(variables: Path) [fs, error] -> Result[Bool, Error] {
  own_entry(variables)? != null
}

## Make the boot entry for LOADER on PARTITION, outside the firmware's boot order, so that only `start_next` starts it.
export proc set_entry(variables: Path, partition: LoaderPartition, loader: Str) [fs, process, error] -> Result[Unit, Error] {
  let option = load_option(partition, loader)?
  let number = own_entry(variables)? ?? free_entry(variables)?
  let target = fp"{variables}/{entry_variable(number)}"
  if target.exists() {
    return when target.read_bytes()? == variable_value(option)?
  }
  write_variable(target, option)
}

## Have the firmware start the entry of `set_entry` at the next boot and at no other.
export proc start_next(variables: Path) [fs, process, error] -> Result[Unit, Error] {
  let number = own_entry(variables)?
  guard number != null else { return Err(BootNextError.Unavailable("the firmware lost the boot entry")) }
  write_variable(fp"{variables}/{next_variable}", bytes.pack_le(number, 2)?)
}

## Withdraw a request that the firmware has not acted on, and say what became of it.
export proc withdraw(variables: Path) [fs, process, error] -> Result[BootNextOutcome, Error] {
  let number = own_entry(variables)?
  return Ok(Forgotten) when number == null

  let request = fp"{variables}/{next_variable}"
  if request.exists() {
    if request.read_bytes()? == variable_value(bytes.pack_le(number, 2)?)? {
      request.remove()
      return Ok(Ignored)
    }
  }
  Ok(Taken)
}
