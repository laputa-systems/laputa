##! Unit coverage for the EFI stub bundle and the ESP sizing it is written into.
use installer.disk_layout
use system.container_build
use system.efi
use system.image
use system.installed_loader
use tests.system.fixtures.efi_stub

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
  let bundle = efi.efi_bundle(efi_stub.fixture_stub()?, kernel, "root=PARTUUID=5555")?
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
  assert efi.efi_bundle_cmdline(bundle)? == "root=PARTUUID=5555"
  assert efi.efi_bundle_kernel(bundle)? == kernel
  assert efi.efi_bundle_kernel(bundle[..kernel_section.raw_offset + 4]) is Err(_)
}

# The arm64 kernel drops its built-in line when the loader passes one (CONFIG_CMDLINE_FROM_BOOTLOADER), so the bundle has to carry those words, root= aside.
test test_an_arm64_bundle_carries_the_words_the_kernel_drops [fs, error] {
  let target = installed_loader.LoaderTarget(root_partuuid: "5555", generation: "first")
  let bundle = efi.efi_bundle(efi_stub.fixture_stub(43620)?, b"kernel", installed_loader.loader_cmdline(target))?
  assert efi.efi_image_machine(bundle)? == efi.Aa64
  let line = efi.efi_bundle_cmdline(bundle)?
  assert installed_loader.loader_target(line) == target
  let words = line.split(" ")
  assert [word for word in words if word.starts_with("root=")] == ["root=PARTUUID=5555"]
  for word in ["init=/init", "XSH_LINUX_REAL=1", "XSH_UNIX_REAL=1"] { assert word in words, word }

  let fragment = p"packages/linux/files/config/aarch64/base-aarch64.fragment".read_text()?
  assert "CONFIG_CMDLINE_FROM_BOOTLOADER=y" in fragment
  let builtin = [line for line in fragment.lines() if line.starts_with("CONFIG_CMDLINE=\"")]
  for word in builtin[0].replace("CONFIG_CMDLINE=\"", with: "").replace("\"", with: "").split(" ") {
    assert word.starts_with("root=") or word in words, word
  }
}

test test_a_directory_holds_the_stub_of_one_architecture [fs, error] { |ctx|
  let dir = test.temp_dir(ctx, name: "stubs")?
  assert efi.efi_find_stub(dir)? == null
  (dir / "stubaa64.efi").write("stub")
  assert efi.efi_find_stub(dir)? == efi.EfiStub(machine: .Aa64, file: dir / "stubaa64.efi")
  (dir / "stubx64.efi").write("stub")
  assert efi.efi_find_stub(dir) is Err(_)
}

test test_bundle_rejects_images_it_cannot_extend [error] {
  let stub = efi_stub.fixture_stub()?
  let no_room = efi_stub.put(stub, 88 + 60, bytes.pack_le(400, 4)?)?
  let trailing = bytes.concat([stub, bytes.zero(512)?])

  for image in [bytes.from_text("not a PE image"), efi_stub.fixture_stub(332)?, efi_stub.put(stub, 64, b"NE")?, no_room, trailing] {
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

test test_disk_image_bundle_holds_its_root_partuuid [error] {
  let bundle = container_build.container_disk_loader(efi_stub.fixture_stub()?, bytes.from_text("MZ kernel image"))?
  let expected = f"root=PARTUUID={image.image_root_partuuid()}"
  let cmdline = section(bundle, 1)?

  assert cmdline.name == bytes.concat([b".cmdline"])
  assert cmdline.size == expected.byte_len() + 1
  assert bundle[cmdline.raw_offset..cmdline.raw_offset + cmdline.size] == bytes.concat([bytes.from_text(expected), bytes.zero(1)?])
}

test test_installed_loader_names_its_root_and_generation [error] {
  let partuuid = "77777777-7777-4777-8777-777777777777"
  let expected = f"root=PARTUUID={partuuid} LAPUTA_INSTALLED_GENERATION=first panic=30 softdog.soft_active_on_boot=1"
  let cmdline_words = installed_loader.loader_cmdline(installed_loader.LoaderTarget(root_partuuid: partuuid, generation: "first"))
  let bundle = efi.efi_bundle(efi_stub.fixture_stub()?, bytes.from_text("MZ kernel image"), cmdline_words)?
  let cmdline = section(bundle, 1)?

  assert cmdline.name == bytes.concat([b".cmdline"])
  assert cmdline.size == expected.byte_len() + 1
  assert bundle[cmdline.raw_offset..cmdline.raw_offset + cmdline.size] == bytes.concat([bytes.from_text(expected), bytes.zero(1)?])
}

test test_final_partition_table_uses_the_bundled_root_partuuid [error] {
  let partuuid = "88888888-8888-4888-8888-888888888888"
  let layout = disk_layout.disk_layout(64GiB / 512, 128MiB, 8GiB, 1GiB)?
  let table = disk_layout.final_partition_table(layout, disk_layout.LayoutIdentities(root_a: partuuid, root_b: "b", state: "s"))
  let root = table.partitions[2]
  assert root.name == "LAPUTA_ROOT"
  assert root.uuid == partuuid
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
