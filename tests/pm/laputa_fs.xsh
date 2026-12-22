##! Boundary regression for the deterministic ext4 formatter shipped by laputa-fs.
use system.image as system_image

const block_size = 4096
const inode_size = 256
const inode_table_block = 4

proc runner() -> Result[Path] {
  let configured = e"XSH_HOST" ?? ""
  return fp"{configured}" when configured != ""

  process.which("xsh")?
}

proc inode_offset(inode: Int) -> Int {
  inode_table_block * block_size + (inode - 1) * inode_size
}

test test_ext4_uses_inline_storage_only_below_sixty_byte_symlink_boundary [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "laputa-fs-symlink-boundary")?
  let source = fp"{root}/source"
  let image = fp"{root}/rootfs.ext4"
  let fast_target = "fffffffffffffffffffffffffffffffffffffffffffffffffffffffffff"
  let block_target = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
  assert fast_target.byte_len() == 59
  assert block_target.byte_len() == 60
  source.mkdir()
  fp"{source}/fast".symlink(to: fp"{fast_target}")
  fp"{source}/block".symlink(to: fp"{block_target}")
  image.write(b"")
  image.truncate(8MiB)

  let xsh = runner()?
  let status = process.run(
    process.command_argv(
      xsh,
      [
        xsh,
        "packages/laputa-fs/files/mkfs.ext4.xsh",
        "--",
        "-d",
        source,
        image,
      ],
    ),
  )?
  assert status.ok

  let block_inode = inode_offset(11)
  let fast_inode = inode_offset(12)
  assert bytes.unpack_le(bytes.read_at(image, block_inode + 28, 4)?, 4)? == 8
  assert bytes.unpack_le(bytes.read_at(image, fast_inode + 28, 4)?, 4)? == 0
  assert bytes.read_at(image, fast_inode + 40, 59)? == bytes.from_text(fast_target)

  let block = bytes.unpack_le(bytes.read_at(image, block_inode + 40, 4)?, 4)?
  assert block > 0
  assert bytes.read_at(image, block * block_size, 60)? == bytes.from_text(block_target)
}

test test_ext4_rejects_a_final_group_too_small_for_metadata [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "laputa-fs-short-final-group")?
  let source = fp"{root}/source"
  let image = fp"{root}/rootfs.ext4"
  let stderr = fp"{root}/mkfs.stderr"
  source.mkdir()
  image.write(b"")
  image.truncate(129MiB)

  let xsh = runner()?
  let status = process.run(
    process.command_argv(
      xsh,
      [
        xsh,
        "packages/laputa-fs/files/mkfs.ext4.xsh",
        "--",
        "-d",
        source,
        image,
      ],
      stderr:,
    ),
  )?
  assert ! status.ok
  assert "last ext4 block group is too small for its metadata" in stderr.read_text()?
}

test test_ext4_formats_the_size_the_rootfs_calculator_grows [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "laputa-fs-grown-final-group")?
  let source = fp"{root}/source"
  let image = fp"{root}/rootfs.ext4"
  source.mkdir()
  let payload = fp"{source}/payload"
  payload.write("fixture")
  payload.truncate(155MiB)
  let size = system_image.rootfs_size_bytes(system_image.image_generation_used_bytes(source)?)
  assert size == 259MiB
  image.write(b"")
  image.truncate(size)

  let xsh = runner()?
  let status = process.run(process.command_argv(xsh, [xsh, "packages/laputa-fs/files/mkfs.ext4.xsh", "--", "-d", source, image]))?
  assert status.ok
  assert image.metadata()?.size == size

  if let Ok(checker) = process.which("e2fsck") {
    let checked = run.capture --text $checker -fn $image
    assert checked.status.ok, checked.stdout
  }
}

test test_ext4_applies_explicit_inode_owners_and_rejects_invalid_paths [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "laputa-fs-owners")?
  let source = fp"{root}/source"
  let image = fp"{root}/state.ext4"
  let owners = fp"{root}/owners.json"
  source.mkdir()
  fp"{source}/a".write("private", mode: 0o600)
  fp"{source}/b".write("root")
  image.write(b"")
  image.truncate(8MiB)
  json.write(owners, [{path: "a", uid: 1001, gid: 1002}])
  let xsh = runner()?
  let args = [xsh.display(), "packages/laputa-fs/files/mkfs.ext4.xsh", "--", "-d", source.display(), "--inode-owners", owners.display(), image.display()]
  assert process.run(process.command_argv(xsh, args))?.ok
  let a = inode_offset(11)
  let b = inode_offset(12)
  assert bytes.unpack_le(bytes.read_at(image, a, 2)?, 2)?.bit_and(0o777) == 0o600
  assert bytes.unpack_le(bytes.read_at(image, a + 2, 2)?, 2)? == 1001
  assert bytes.unpack_le(bytes.read_at(image, a + 24, 2)?, 2)? == 1002
  assert bytes.unpack_le(bytes.read_at(image, b + 2, 2)?, 2)? == 0
  assert bytes.unpack_le(bytes.read_at(image, b + 24, 2)?, 2)? == 0
  let before = hash.sha256(image)?.hex()
  for bad in [
    [{path: "a", uid: 1001, gid: 1002}, {path: "a", uid: 1001, gid: 1002}],
    [{path: "missing", uid: 1001, gid: 1002}],
    [{path: "../escape", uid: 1001, gid: 1002}],
    [{path: "/a", uid: 1001, gid: 1002}],
    [{path: "a", uid: 65536, gid: 1002}],
  ] {
    json.write(owners, bad)
    assert !process.run(process.command_argv(xsh, args))?.ok
    assert hash.sha256(image)?.hex() == before
  }
  fp"{source}/link".symlink(to: p"a")
  json.write(owners, [{path: "link", uid: 1001, gid: 1002}])
  assert !process.run(process.command_argv(xsh, args))?.ok
  assert hash.sha256(image)?.hex() == before
}

pure cluster_byte(data_offset: Int, cluster_size: Int, cluster: Int) -> Int {
  data_offset + (cluster - 2) * cluster_size
}

proc fat_tool(tool: Str, argv: List[Str]) {
  let xsh = runner()?
  let status = process.run(process.command_argv(xsh, [xsh, f"packages/laputa-fs/files/{tool}", "--", @argv]))?
  assert status.ok, f"{tool} failed"
}

test test_ext4_writes_zero_blocks_as_holes_byte_identical_to_dense [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "laputa-fs-sparse")?
  let source = fp"{root}/source"
  let image = fp"{root}/rootfs.ext4"
  source.mkdir()
  fp"{source}/payload".write("laputa sparse payload\n")
  image.write(b"")
  image.truncate(8MiB)?

  let xsh = runner()?
  let status = process.run(
    process.command_argv(
      xsh,
      [
        xsh,
        "packages/laputa-fs/files/mkfs.ext4.xsh",
        "--",
        "-d",
        source,
        image,
      ],
    ),
  )?
  assert status.ok

  let dense = fp"{root}/dense.ext4"
  let _ = fs.copy_file(image, dense, sparse: "never", reflink: "never", overwrite: true)?
  assert image.metadata()?.size == dense.metadata()?.size
  assert hash.sha256(image)?.hex() == hash.sha256(dense)?.hex()
  let cmp = process.which("cmp")?
  assert process.run(process.command_argv(cmp, [cmp.display(), "-s", image.display(), dense.display()]))?.ok
  assert fs.stat(image)?.blocks_512 < fs.stat(dense)?.blocks_512
  assert fs.stat(image)?.blocks_512 < image.metadata()?.size / 512
}

test test_fat_put_writes_32_byte_entries_that_reach_the_fallback_loader [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "laputa-fs-fat-put")?
  let image = fp"{root}/esp.img"
  let loader = fp"{root}/loader.efi"
  let data = bytes.concat([b"MZ loader", bytes.zero(1500)?, b"tail"])
  loader.write(data)
  image.write(b"")
  image.truncate(4MiB)
  fat_tool("mkfs.vfat.xsh", ["-n", "LAPUTA_ESP", image.display()])
  fat_tool("fat-put.xsh", [image.display(), loader.display(), "EFI/BOOT/BOOTX64.EFI"])

  let boot = bytes.read_at(image, 0, 512)?
  let cluster_size = bytes.unpack_le(boot, 1, offset: 13)? * 512
  let fat_sectors = bytes.unpack_le(boot, 2, offset: 22)?
  let root_offset = (bytes.unpack_le(boot, 2, offset: 14)? + 2 * fat_sectors) * 512
  let data_offset = root_offset + bytes.unpack_le(boot, 2, offset: 17)? * 32

  let efi = bytes.read_at(image, root_offset, 32)?
  assert efi[..11] == b"EFI        " and bytes.unpack_le(efi, 1, offset: 11)? == 16
  let efi_cluster = bytes.unpack_le(efi, 2, offset: 26)?

  let efi_dir = bytes.read_at(image, cluster_byte(data_offset, cluster_size, efi_cluster), 96)?
  assert efi_dir[32..43] == b"..         " and bytes.unpack_le(efi_dir, 2, offset: 58)? == 0
  assert efi_dir[64..75] == b"BOOT       "
  let boot_cluster = bytes.unpack_le(efi_dir, 2, offset: 90)?

  let entry = bytes.read_at(image, cluster_byte(data_offset, cluster_size, boot_cluster) + 64, 32)?
  assert entry[..11] == b"BOOTX64 EFI" and bytes.unpack_le(entry, 1, offset: 11)? == 32
  assert bytes.unpack_le(entry, 4, offset: 28)? == data.len()
  assert bytes.read_at(image, cluster_byte(data_offset, cluster_size, bytes.unpack_le(entry, 2, offset: 26)?), data.len())? == data
}
