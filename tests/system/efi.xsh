##! Unit coverage for the EFI stub bundle and the ESP sizing it is written into.
use installer.setup-laputa as setup
use system.container_build
use system.efi
use system.image

# A minimal PE32+ image like lld-link writes: headers in the first 1 KiB, one 512-byte .text section at 0x1000.
proc fixture_stub() -> Result[Bytes] {
  var stub = bytes.zero(1536)?
  stub = put(stub, 0, b"MZ")?
  stub = put(stub, 60, bytes.pack_le(64, 4)?)?
  stub = put(stub, 64, bytes.from_ints([80, 69, 0, 0])?)?
  stub = put(stub, 68, bytes.pack_le(34404, 2)?)?
  stub = put(stub, 70, bytes.pack_le(1, 2)?)?
  stub = put(stub, 84, bytes.pack_le(240, 2)?)?
  stub = put(stub, 88, bytes.pack_le(523, 2)?)?
  stub = put(stub, 88 + 32, bytes.pack_le(4096, 4)?)?
  stub = put(stub, 88 + 36, bytes.pack_le(512, 4)?)?
  stub = put(stub, 88 + 56, bytes.pack_le(8192, 4)?)?
  stub = put(stub, 88 + 60, bytes.pack_le(1024, 4)?)?
  let text = 88 + 240
  stub = put(stub, text, b".text")?
  stub = put(stub, text + 8, bytes.pack_le(300, 4)?)?
  stub = put(stub, text + 12, bytes.pack_le(4096, 4)?)?
  stub = put(stub, text + 16, bytes.pack_le(512, 4)?)?
  stub = put(stub, text + 20, bytes.pack_le(1024, 4)?)?
  stub
}

proc put(data: Bytes, offset: Int, value: Bytes) -> Result[Bytes] {
  bytes.concat([data[..offset], value, data[offset + value.len()..]])
}

type Section = {name: Bytes, size: Int, address: Int, raw_size: Int, raw_offset: Int}

proc section(image: Bytes, index: Int) -> Result[Section] {
  let entry = 88 + 240 + index * 40
  {
    name: image[entry..entry + 8],
    size: bytes.unpack_le(image, 4, offset: entry + 8)?,
    address: bytes.unpack_le(image, 4, offset: entry + 12)?,
    raw_size: bytes.unpack_le(image, 4, offset: entry + 16)?,
    raw_offset: bytes.unpack_le(image, 4, offset: entry + 20)?,
  }
}

test test_bundle_appends_the_command_line_and_kernel_sections [error] {
  let kernel = bytes.from_text("MZ kernel image")
  let bundle = efi.efi_bundle(fixture_stub()?, kernel, "root=PARTUUID=5555")?
  assert bytes.unpack_le(bundle, 2, offset: 70)? == 3

  let cmdline = section(bundle, 1)?
  assert cmdline.name == bytes.concat([b".cmdline"])
  assert cmdline.address == 8192
  assert cmdline.size == 19
  assert bundle[cmdline.raw_offset..cmdline.raw_offset + cmdline.size] == bytes.concat([b"root=PARTUUID=5555", bytes.zero(1)?])

  let kernel_section = section(bundle, 2)?
  assert kernel_section.name == bytes.concat([b".linux", bytes.zero(2)?])
  assert kernel_section.address == 12288
  assert kernel_section.raw_offset == cmdline.raw_offset + 512
  assert kernel_section.raw_offset % 512 == 0
  assert bundle[kernel_section.raw_offset..kernel_section.raw_offset + kernel_section.size] == kernel
  assert bytes.unpack_le(bundle, 4, offset: 88 + 56)? == 16384
  assert bundle.len() == kernel_section.raw_offset + kernel_section.raw_size
}

test test_bundle_rejects_images_it_cannot_extend [error] {
  let stub = fixture_stub()?
  let no_room = put(stub, 88 + 60, bytes.pack_le(400, 4)?)?
  let trailing = bytes.concat([stub, bytes.zero(512)?])

  for image in [bytes.from_text("not a PE image"), put(stub, 64, b"NE")?, no_room, trailing] {
    match efi.efi_bundle(image, bytes.from_text("kernel"), "") {
      Ok(_) => test.fail("an image the stub bundle cannot extend was accepted")
      Err(_) => {}
    }
  }
}

test test_esp_holds_the_loader_with_fat_room [error] {
  assert efi.efi_esp_bytes(1MiB) == 8MiB
  assert efi.efi_esp_bytes(10MiB + 1) == 13MiB
}

test test_disk_image_bundle_holds_its_root_partuuid [fs, error] {
  let bundle = container_build.container_disk_loader(fixture_stub()?, bytes.from_text("MZ kernel image"))?
  let expected = f"root=PARTUUID={image.image_root_partuuid()}"
  let cmdline = section(bundle, 1)?

  assert cmdline.name == bytes.concat([b".cmdline"])
  assert cmdline.size == expected.byte_len() + 1
  assert bundle[cmdline.raw_offset..cmdline.raw_offset + cmdline.size] == bytes.concat([bytes.from_text(expected), bytes.zero(1)?])

  let source = p"system/container_build.xsh".read_text()?
  let build = source.split("proc container_build_images")[1].split("\n}\n")[0]
  assert "container_disk_loader(" in build, "container_build_images no longer uses the disk loader"
  assert ! ("efi_bundle(" in build), "container_build_images bundles its disk without the PARTUUID loader"
}

test test_installed_loader_bundle_names_the_given_partuuid [error] {
  let partuuid = "77777777-7777-4777-8777-777777777777"
  let bundle = setup.installed_loader_bundle(fixture_stub()?, bytes.from_text("MZ kernel image"), partuuid)?
  let expected = f"root=PARTUUID={partuuid}"
  let cmdline = section(bundle, 1)?

  assert cmdline.name == bytes.concat([b".cmdline"])
  assert cmdline.size == expected.byte_len() + 1
  assert bundle[cmdline.raw_offset..cmdline.raw_offset + cmdline.size] == bytes.concat([bytes.from_text(expected), bytes.zero(1)?])
}

test test_final_partition_table_uses_the_bundled_root_partuuid [fs, error] {
  let partuuid = "88888888-8888-4888-8888-888888888888"
  let bundle = setup.installed_loader_bundle(fixture_stub()?, bytes.from_text("MZ kernel image"), partuuid)?
  let cmdline = section(bundle, 1)?
  let expected = bytes.concat([bytes.from_text(f"root=PARTUUID={partuuid}"), bytes.zero(1)?])
  assert bundle[cmdline.raw_offset..cmdline.raw_offset + cmdline.size] == expected

  let layout = setup.Layout(esp_start: 2048, esp_end: 4095, swap_start: 4096, swap_end: 6143, root_start: 6144, root_end: 10239)
  let table = setup.final_partition_table(layout, partuuid)
  let root = table.partitions[2]
  assert root.name == "LAPUTA_ROOT"
  assert root.uuid == partuuid
  assert bytes.from_text(f"root=PARTUUID={root.uuid}") in expected

  let source = p"installer/setup-laputa.xsh".read_text()?
  let install = source.split("proc install_generation")[1].split("\n}\n")[0]
  assert "TARGET_ROOT_PARTUUID" not in source
  assert [line for line in install.lines() if "new_root_partuuid(" in line].len() == 1
  assert "write_generation(disk, parts, manifest, medium, root_partuuid)" in install
  assert "final_partition_table(parts.layout, root_partuuid)" in install
}

# The stub keeps its line within COMMAND_LINE_SIZE minus a reserve for the kernel's built-in line, so that line must fit the reserve with its joining space.
test test_builtin_command_line_fits_the_stub_reserve [fs, error] {
  let stub = p"packages/laputa-efi-stub/files/stub.c".read_text()?
  let reserve_line = [line for line in stub.lines() if line.starts_with("#define BUILTIN_LINE_RESERVE ")]
  assert reserve_line.len() == 1, "stub.c defines BUILTIN_LINE_RESERVE once"
  let reserve = reserve_line[0].split(" ")[-1] as Int
  let fragment = p"packages/linux/files/config/x86_64/base-x86_64.fragment".read_text()?
  let builtin = [line for line in fragment.lines() if line.starts_with("CONFIG_CMDLINE=\"")]
  assert builtin.len() == 1, "the x86_64 fragment sets CONFIG_CMDLINE once"
  let value_length = builtin[0].count_chars() - "CONFIG_CMDLINE=\"\"".count_chars()
  assert value_length + 1 < reserve, f"CONFIG_CMDLINE is {value_length} characters; the stub reserves {reserve}"
}
