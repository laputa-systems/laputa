##! Unit coverage for deterministic rootfs sizing and GPT disk output.
use system.image
use system.qemu
use system.types
use vmlib.vm

test test_rootfs_size_has_expected_margin_rounding_and_floor [error] {
  assert image.rootfs_size_bytes(0) == 256MiB
  assert image.rootfs_size_bytes(256MiB) == 384MiB
  assert image.rootfs_size_bytes(257MiB) == 387MiB
}

test test_rootfs_size_grows_only_a_final_group_too_small_for_metadata [error] {
  for row in [
    {used: 153MiB, size: 256MiB},
    {used: 154MiB, size: 259MiB},
    {used: 155MiB, size: 259MiB},
    {used: 156MiB, size: 259MiB},
    {used: 157MiB, size: 261MiB},
    {used: 358MiB, size: 512MiB},
    {used: 359MiB, size: 515MiB},
    {used: 360MiB, size: 515MiB},
    {used: 361MiB, size: 516MiB},
  ] {
    assert image.rootfs_size_bytes(row.used) == row.size, f"{row.used}"
  }
}

test test_protective_mbr_has_signature_and_protective_partition [error] {
  let mbr = image.protective_mbr(1024)?
  assert bytes.unpack_le(mbr, 1, offset: 450)? == 238
  assert bytes.unpack_le(mbr, 2, offset: 510)? == 43605
}

test test_gpt_disk_is_written_atomically_with_expected_root_partition [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "image")?
  let rootfs = fp"{root}/rootfs.ext4"
  let disk = fp"{root}/disk.img"
  rootfs.write(bytes.zero(4096)?)
  disk.write("old")
  image.write_disk(rootfs, disk)
  image.verify_disk(disk, 4096)
  assert disk.metadata()?.size > 4096
  assert image.image_root_partuuid() == "33333333-3333-3333-3333-333333333333"
}

test test_gpt_disk_places_an_esp_after_the_root [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "image-esp")?
  let rootfs = fp"{root}/rootfs.ext4"
  let esp = fp"{root}/esp.img"
  let disk = fp"{root}/disk.img"
  rootfs.write(bytes.zero(4096)?)
  esp.write(bytes.concat([b"ESP-PAYLOAD", bytes.zero(1013)?]))
  image.write_disk(rootfs, disk, esp:)
  image.verify_disk(disk, 4096)

  let entry = bytes.read_at(disk, 2 * 512 + 128, 128)?
  let esp_start = bytes.unpack_le(entry, 8, offset: 32)?
  assert entry[..16] == image.image_esp_partition_type_guid()?
  assert esp_start == 4096
  assert bytes.unpack_le(entry, 8, offset: 40)? == esp_start + 1
  assert bytes.read_at(disk, esp_start * 512, 11)? == b"ESP-PAYLOAD"

  let corrupt = bytes.write_at(disk, 2 * 512 + 128, image.image_linux_partition_type_guid()?)?
  let _ = corrupt
  match image.verify_disk(disk, 4096) {
    Ok(_) => test.fail("an ESP entry with the Linux type passed verification")
    Err(_) => {}
  }
}

test test_gpt_disk_places_a_named_state_partition_after_the_esp_and_rounds_its_size [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "image-state")?
  let rootfs = fp"{root}/rootfs.ext4"
  let esp = fp"{root}/esp.img"
  let state = fp"{root}/state.ext4"
  let disk = fp"{root}/disk.img"
  rootfs.write(bytes.zero(4096)?)
  esp.write(bytes.zero(1024)?)
  state.write(bytes.concat([b"STATE-PAYLOAD", bytes.zero(1011)?]))
  image.write_disk(rootfs, disk, esp:, state:, size_unit: 1GiB)
  image.verify_disk(disk, 4096)
  assert disk.metadata()?.size == 1GiB

  let entry = bytes.read_at(disk, 2 * 512 + 256, 128)?
  let start = bytes.unpack_le(entry, 8, offset: 32)?
  assert entry[..16] == image.image_linux_partition_type_guid()?
  assert start == 6144
  assert bytes.unpack_le(entry, 8, offset: 40)? == start + 1
  assert bytes.read_at(disk, start * 512, 13)? == b"STATE-PAYLOAD"
  let name = bytes.from_text(image.vm_state_label)
  assert [entry.byte_at(56 + 2 * index) for index in range(name.len())] == [name.byte_at(index) for index in range(name.len())]
  let hook = p"profiles/qemu-maintained/usr/lib/init/rc.early.d/00-maintained-state.boot".read_text()?
  assert f"\"PARTNAME={image.vm_state_label}\"" in hook

  match image.write_disk(rootfs, disk, state:) {
    Ok(_) => test.fail("a state partition without an ESP was accepted")
    Err(_) => {}
  }
}

test test_kernel_manifest_path_is_relative_existing_and_nonempty [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "kernel-source")?
  fp"{root}/boot".mkdir()
  fp"{root}/boot/vmlinuz".write("kernel")
  assert image.image_kernel_source(root, p"boot/vmlinuz")? == fp"{root}/boot/vmlinuz"

  for path_value in [p"boot/missing", p"/boot/vmlinuz", p"../boot/vmlinuz"] {
    match image.image_kernel_source(root, path_value) {
      Ok(_) => assert false
      Err(_) => {}
    }
  }
}

test test_gpt_partuuid_matches_the_qemu_kernel_command_line [error] {
  assert f"root=PARTUUID={image.image_root_partuuid()}" in qemu.kernel_cmdline(
    vm.qemu_target("Linux", "x86_64")?,
    types.Test,
    {cmdline_flag: "IMAGE_PROOF", ready_marker: "", success_marker: "", failure_marker: "", input_mode: types.ProofPlain},
  )
}

test test_disk_exposes_and_extracts_the_root_partition_from_its_gpt [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "image-root-partition")?
  let rootfs = fp"{root}/rootfs.ext4"
  let disk = fp"{root}/disk.img"
  let extracted = fp"{root}/extracted.ext4"
  let body = bytes.concat([bytes.from_text("rootfs-payload"), bytes.zero(4096 - 14)?])?
  rootfs.write(body)
  image.write_disk(rootfs, disk)
  image.verify_disk(disk)

  let partition = image.root_partition(disk)?
  assert partition.offset == 1MiB
  assert partition.length == 4096
  image.extract_root_partition(disk, extracted)?
  assert extracted.metadata()?.size == partition.length
  assert extracted.read_bytes()? == body
}

test test_generation_size_counts_payload_and_incomplete_disk_preserves_final [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "generation-size")?
  fp"{root}/usr".mkdir()
  fp"{root}/usr/payload".write("payload")
  assert image.image_generation_used_bytes(root)? == 7

  let rootfs = fp"{root}/invalid.ext4"
  let disk = fp"{root}/disk.img"
  rootfs.write("not-sector-aligned")
  disk.write("previous-final")
  match image.write_disk(rootfs, disk) {
    Ok(_) => assert false
    Err(_) => {}
  }

  assert disk.read_text()? == "previous-final"
}

test test_sparse_disk_is_byte_identical_to_dense_and_allocates_fewer_blocks [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "image-sparse")?
  let generation = fp"{root}/generation"
  fp"{generation}/usr/share".mkdir(parents: true)?
  fp"{generation}/usr/share/payload".write("laputa sparse payload\n")?
  let rootfs = fp"{root}/rootfs.ext4"
  rootfs.write(b"")
  rootfs.truncate(8MiB)?
  let formatted = process.run(
    process.command_argv(
      ctx.xsh_bin,
      [ctx.xsh_bin.display(), "packages/laputa-fs/files/mkfs.ext4.xsh", "--", "-d", generation.display(), rootfs.display()],
    ),
  )?
  assert formatted.ok, "mkfs.ext4 failed"
  let disk = fp"{root}/disk.img"
  image.write_disk(rootfs, disk)
  image.verify_disk(disk)

  let dense = fp"{root}/dense.img"
  let _ = fs.copy_file(disk, dense, sparse: "never", reflink: "never", overwrite: true)?
  assert disk.metadata()?.size == dense.metadata()?.size
  assert hash.sha256(disk)?.hex() == hash.sha256(dense)?.hex()
  let cmp = process.which("cmp")?
  assert process.run(process.command_argv(cmp, [cmp.display(), "-s", disk.display(), dense.display()]))?.ok
  assert fs.stat(disk)?.blocks_512 < fs.stat(dense)?.blocks_512, "sparse disk allocated as many blocks as the dense copy"
  assert fs.stat(disk)?.blocks_512 < disk.metadata()?.size / 512

  let extracted = fp"{root}/extracted.ext4"
  image.extract_root_partition(disk, extracted)
  assert hash.sha256(extracted)?.hex() == hash.sha256(rootfs)?.hex()
  let dense_root = fp"{root}/dense-root.ext4"
  let _ = fs.copy_file(rootfs, dense_root, sparse: "never", reflink: "never", overwrite: true)?
  assert fs.stat(extracted)?.blocks_512 < fs.stat(dense_root)?.blocks_512, "extracted rootfs lost its holes"
}
