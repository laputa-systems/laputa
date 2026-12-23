##! The UEFI variables that start a loader once, over a directory in place of efivarfs.
use system.boot_next

const guid = "8be4df61-93ca-11d2-aa0d-00e098032b8c"
const loader = "\\EFI\\BOOT\\NEXT.EFI"

# The entry OVMF started from the installed layout's ESP, as it read back from the firmware.
const started_option = "0100000058004c00610070007500740061002000630061006e00640069006400610074006500000004012a00010000000008000000000000008001000000000011111111111111111111111111111111020204042a005c004500460049005c0042004f004f0054005c004e004500580054002e0045004600490000007fff0400"

pure installed_esp() -> boot_next.LoaderPartition {
  boot_next.LoaderPartition(number: 1, first_sector: 2048, sectors: 98304, partuuid: "11111111-1111-1111-1111-111111111111")
}

test test_the_load_option_is_the_one_firmware_started [error] {
  assert boot_next.load_option(installed_esp(), loader)?.hex() == started_option
  let mixed = boot_next.load_option({...installed_esp(), partuuid: "00112233-4455-6677-8899-aabbccddeeff"}, loader)?.hex()
  assert "33221100554477668899aabbccddeeff" in mixed, "a GUID's first three fields are little-endian"
  assert boot_next.load_option({...installed_esp(), partuuid: "1111"}, loader) is Err(_)
}

test test_an_entry_is_reused_and_leaves_other_entries_alone [fs, process, error] { |ctx|
  let variables = test.temp_dir(ctx, name: "variables")?
  fp"{variables}/Boot0000-{guid}".write("other firmware entry, long enough to hold a title")
  fp"{variables}/BootOrder-{guid}".write("order")
  assert ! boot_next.has_entry(variables)?
  boot_next.set_entry(variables, installed_esp(), loader)
  boot_next.set_entry(variables, {...installed_esp(), first_sector: 4096}, loader)
  assert boot_next.has_entry(variables)?
  assert [entry.name for entry in fs.children(variables)?].to_set() == [f"Boot0000-{guid}", f"Boot0080-{guid}", f"BootOrder-{guid}"].to_set()
  assert fp"{variables}/BootOrder-{guid}".read_text()? == "order"
}

test test_a_request_is_made_once_and_can_be_withdrawn [fs, process, error] { |ctx|
  let variables = test.temp_dir(ctx, name: "variables")?
  let request = fp"{variables}/BootNext-{guid}"
  assert boot_next.start_next(variables) is Err(_)
  assert boot_next.withdraw(variables)? == boot_next.Forgotten
  boot_next.set_entry(variables, installed_esp(), loader)
  assert boot_next.withdraw(variables)? == boot_next.Taken
  boot_next.start_next(variables)
  assert request.read_bytes()?.hex() == "070000008000"
  assert boot_next.withdraw(variables)? == boot_next.Ignored
  assert ! request.exists()?

  request.write(b"\x07\x00\x00\x00\x05\x00")
  assert boot_next.withdraw(variables)? == boot_next.Taken
  assert request.exists()?, "a request for another entry was withdrawn"
}
