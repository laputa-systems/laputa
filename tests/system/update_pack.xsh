##! Packs rebuild a release exactly, and refuse damage and recipes beyond the limits.
use installer.payload
use system.ext4_files
use system.update_pack

type Made = {base: update_pack.Release, target: update_pack.Release, delta: Path, full: Path}

proc write_tree(root: Path, words: Str, extra: Path) [fs, error] {
  fp"{root}/usr/bin".mkdir()
  fp"{root}/usr/lib".mkdir()
  fp"{root}/usr/bin/small".write(f"{words}\n")
  # Larger than 1 MiB, so its changed blocks get frames of their own, and past the direct blocks.
  let numbers = bytes.from_text([f"{n}" for n in range(400000)].join(" "))
  fp"{root}/usr/lib/large".write(bytes.concat([numbers[..1000000], bytes.from_text(words), numbers[1000000..]]))
  fp"{root}/usr/lib/same".write("same\n".repeat(5000)?)
  fp"{root}/{extra}".write("only here\n")
}

proc write_release(ctx: TestContext, at: Path, words: Str, extra: Path) [fs, process, error] -> Result[update_pack.Release, Error] {
  let tree = fp"{at}/tree"
  write_tree(tree, words, extra)
  let release = update_pack.Release(root: fp"{at}/root", kernel: fp"{at}/kernel", receipt: fp"{at}/receipt")
  release.root.write(b"")
  release.root.truncate(68MiB)
  let xsh = ctx.xsh_bin
  let root = release.root
  run $xsh packages/laputa-fs/files/mkfs.ext4.xsh -- -d $tree $root
  release.kernel.write(bytes.concat([bytes.from_text(words), b"kernel ".repeat(100000)?]))
  release.receipt.write("{}\n")
  release
}

pure as_base(release: update_pack.Release) -> update_pack.Base {
  update_pack.Base(root: release.root, kernel: release.kernel)
}

proc made(ctx: TestContext) [fs, process, error] -> Result[Made, Error] {
  let root = test.temp_dir(ctx, name: "pack")?
  let base = write_release(ctx, fp"{root}/base", "old words", p"usr/lib/removed")?
  let target = write_release(ctx, fp"{root}/target", "new words of another length", p"usr/lib/added")?
  let delta = fp"{root}/delta.pack"
  let full = fp"{root}/full.pack"
  let _ = update_pack.make(as_base(base), target, delta)?
  let _ = update_pack.make(null, target, full)?
  Made(base:, target:, delta:, full:)
}

proc fresh(ctx: TestContext, name: Str) [fs, error] -> Result[update_pack.Release, Error] {
  let root = test.temp_dir(ctx, name:)?
  update_pack.Release(root: fp"{root}/root", kernel: fp"{root}/kernel", receipt: fp"{root}/receipt")
}

proc same(left: update_pack.Release, right: update_pack.Release) [fs, error] -> Result[Bool, Error] {
  left.root.read_bytes()? == right.root.read_bytes()? and left.kernel.read_bytes()? == right.kernel.read_bytes()? and left.receipt.read_bytes()? == right.receipt.read_bytes()?
}

# Why PACK was refused, or "applied".
proc said(ctx: TestContext, name: Str, pack: Path, base: update_pack.Base?) [fs, error] -> Result[Str, Error] {
  match update_pack.apply(pack, base, fresh(ctx, name)?) {
    Ok(_) => "applied"
    Err(problem) => problem.message
  }
}

proc refused(ctx: TestContext, name: Str, pack: Path, base: update_pack.Base?) [fs, error] -> Result[Bool, Error] {
  said(ctx, name, pack, base)? != "applied"
}

test test_file_blocks_name_the_blocks_of_each_file { |ctx|
  let packs = made(ctx)?
  let files = ext4_files.file_blocks(packs.target.root)?
  assert (files |> map .path) == ["/usr/bin/small", "/usr/lib/added", "/usr/lib/large", "/usr/lib/same"]
  for file in files {
    let whole = bytes.concat([bytes.read_at(packs.target.root, (block * ext4_files.block_bytes) as UInt, ext4_files.block_bytes)? for block in file.blocks])
    assert whole[..file.size] == fp"{packs.target.root.parent()}/tree{file.path}".read_bytes()?, file.path
  }
}

test test_packs_rebuild_the_release { |ctx|
  let packs = made(ctx)?
  let from_delta = fresh(ctx, "from-delta")?
  let digests = update_pack.apply(packs.delta, as_base(packs.base), from_delta)?
  assert digests[1].sha256 == hash.sha256(packs.target.kernel)?.hex()
  assert same(from_delta, packs.target)?
  let from_full = fresh(ctx, "from-full")?
  let _ = update_pack.apply(packs.full, null, from_full)?
  assert same(from_full, packs.target)?
  assert packs.delta.metadata()?.size * 50 < packs.full.metadata()?.size
}

test test_damage_is_refused { |ctx|
  let packs = made(ctx)?
  let whole = packs.delta.read_bytes()?
  let recipe = bytes.unpack_le(whole, 8, offset: 8)?
  let bad = fp"{packs.delta}.bad"
  for {index, value: offset} in [0, 8, 16 + recipe / 2, 16 + recipe + 2, whole.len() - 1] |> enumerate {
    let changed = bytes.from_ints([((whole.byte_at(offset) ?? 0) + 1) % 256])?
    bad.write(bytes.concat([whole[..offset], changed, whole[offset + 1..]]))
    assert refused(ctx, f"damaged-{index}", bad, as_base(packs.base))?, f"byte {offset}"
  }
  bad.write(whole[..whole.len() - 1])
  assert refused(ctx, "short", bad, as_base(packs.base))?
  bad.write(bytes.concat([whole, b"x"]))
  assert refused(ctx, "long", bad, as_base(packs.base))?
  assert refused(ctx, "no-base", packs.delta, null)?
  assert refused(ctx, "other-base", packs.delta, as_base(packs.target))?
  let _ = bytes.write_at(packs.base.root, 8MiB, b"changed")?
  assert refused(ctx, "changed-base", packs.delta, as_base(packs.base))?
}

type Digest3 = {size: Int, sha256: Str}
type CraftedFrame = {size: Int, base: List[List[Int]], output: List[List[Int]]}
type Crafted = {format: Str, base: List[Digest3], output: List[Digest3], copies: List[List[Int]], frames: List[CraftedFrame]}

proc craft(pack: Path, base: List[Digest3], output: List[Digest3], copies: List[List[Int]], frames: List[CraftedFrame], body: Bytes) [fs, error] {
  let text = json.encode(Crafted(format: "laputa-pack-1", base:, output:, copies:, frames:))?
  let recipe = compression.compress(bytes.from_text(text), .Zstd)?
  pack.write(bytes.concat([b"LAPUPACK", bytes.pack_le(recipe.len(), 8)?, recipe, body]))
}

test test_a_recipe_beyond_the_limits_is_refused { |ctx|
  let root = test.temp_dir(ctx, name: "crafted")?
  let base = update_pack.Base(root: fp"{root}/root", kernel: fp"{root}/kernel")
  let receipt = fp"{root}/receipt"
  base.root.write(b"")
  base.root.truncate(80MiB)
  base.kernel.write(b"k")
  receipt.write(b"k")
  let sizes = [Digest3(size: file.metadata()?.size, sha256: hash.sha256(file)?.hex()) for file in [base.root, base.kernel, receipt]]
  let pack = fp"{root}/crafted.pack"
  let rest = [[1, 0, 1, 0, 1], [1, 0, 2, 0, 1]]
  let zeros = compression.compress(bytes.zero(4096)?, .Zstd)?
  let frame = CraftedFrame(size: zeros.len(), base: [], output: [[0, 0, 4096]])

  craft(pack, sizes[..2], sizes, rest, [frame], zeros)
  assert ! refused(ctx, "crafted-good", pack, base)?

  let many = [
    {name: "copy-outside-base", why: "copies a range outside", copies: [[0, 80MiB - 1, 0, 0, 2]], frames: [frame]},
    {name: "copy-outside-output", why: "copies a range outside", copies: [[0, 0, 0, 80MiB - 1, 2]], frames: [frame]},
    {name: "copy-negative", why: "copies a range outside", copies: [[0, -1, 0, 0, 1]], frames: [frame]},
    {name: "copy-overflow", why: "copies a range outside", copies: [[0, 9223372036854775807, 0, 0, 2]], frames: [frame]},
    {name: "copy-other-file", why: "copies a range outside", copies: [[2, 0, 0, 0, 1]], frames: [frame]},
    {name: "copy-empty", why: "copies a range outside", copies: [[0, 0, 0, 0, 0]], frames: [frame]},
    {name: "copy-short", why: "copies a range outside", copies: [[0, 0, 0, 0]], frames: [frame]},
    {name: "written-twice", why: "writes a range twice", copies: [[0, 0, 0, 4095, 1]], frames: [frame]},
    {name: "base-limit", why: "beyond the limits", copies: rest, frames: [{size: zeros.len(), base: [[0, 0, 32MiB + 1]], output: [[0, 0, 4096]]}]},
    {name: "output-limit", why: "beyond the limits", copies: rest, frames: [{size: zeros.len(), base: [], output: [[0, 0, 16MiB + 1]]}]},
    {name: "output-short", why: "frame of another size", copies: rest, frames: [{size: zeros.len(), base: [], output: [[0, 0, 4097]]}]},
    {name: "output-long", why: "", copies: rest, frames: [{size: zeros.len(), base: [], output: [[0, 0, 4095]]}]},
    {name: "frame-size", why: "shorter or longer than its recipe", copies: rest, frames: [{size: zeros.len() + 1, base: [], output: [[0, 0, 4096]]}]},
  ]
  for row in many {
    craft(pack, sizes[..2], sizes, row.copies, row.frames, zeros)
    let problem = said(ctx, row.name, pack, base)?
    assert problem != "applied" and row.why in problem, f"{row.name}: {problem}"
  }
}

# Model a GPT partition as a regular file padded beyond the authenticated pack prefix.
proc packed_fixture(directory: Path, pack: Path, release: update_pack.Release, profile: Str) [fs, error] -> Result[payload.Partition, Error] {
  let share = directory / "share"
  (share / "esp").mkdir()
  (share / payload.payload_efi_stub_path).write("stub")
  release.receipt.copy(to: share / "generation.json")
  let sizes = update_pack.digests(release)?
  let object = update_pack.FileDigest(size: pack.metadata()?.size, sha256: hash.sha256(pack)?.hex())
  let device = directory / "partition"
  pack.copy(to: device)
  device.truncate((object.size + 511) / 512 * 512)
  payload.Partition(device:, directory: share, manifest: {
    format: payload.payload_format, profile, image_bytes: sizes[0].size,
    image_sha256: sizes[0].sha256, receipt_sha256: sizes[2].sha256,
    pack: {object, kernel: sizes[1]},
  })
}

test test_padded_installer_packs_bind_both_releases_and_reject_damage { |ctx|
  let packs = made(ctx)?
  let work = test.temp_dir(ctx, name: "partitions")?
  # The full pack must describe Server and the delta must be based on that Server.
  let full = work / "server.pack"
  let _ = update_pack.make(null, packs.base, full)?
  let server = packed_fixture(work / "server", full, packs.base, "qemu-maintained")?
  let desktop = packed_fixture(work / "desktop", packs.delta, packs.target, "qemu-workstation")?
  assert server.device.metadata()?.size % 512 == 0
  assert desktop.device.metadata()?.size % 512 == 0
  payload.verify_partition(server)
  payload.verify_partition(desktop)
  let server_outputs = payload.partition_outputs(server)?
  payload.check_partition_recipe(server, [])
  payload.check_partition_recipe(desktop, server_outputs[..2])
  let restored_server = payload.restore_partition(server, work / "restored-server", null)?
  let restored_desktop = payload.restore_partition(desktop, work / "restored-desktop", restored_server)?
  assert same(restored_server, packs.base)?
  assert same(restored_desktop, packs.target)?

  assert payload.check_partition_recipe(desktop, []) is Err(_)
  assert payload.restore_partition(desktop, work / "wrong-base", packs.target) is Err(_)
  let swapped = {...desktop, manifest: {...server.manifest, pack: desktop.manifest.pack}}
  assert payload.check_partition_recipe(swapped, server_outputs[..2]) is Err(_)
  assert payload.restore_partition(swapped, work / "swapped", restored_server) is Err(_)
  let bad_receipt = {...desktop, manifest: {...desktop.manifest, receipt_sha256: server_outputs[0].sha256}}
  assert payload.check_partition_recipe(bad_receipt, server_outputs[..2]) is Err(_)
  assert payload.restore_partition(bad_receipt, work / "wrong-receipt-digest", restored_server) is Err(_)
  let receipt = desktop.directory / "generation.json"
  receipt.write("different receipt")
  assert payload.check_partition_recipe(desktop, server_outputs[..2]) is Err(_)
  assert payload.restore_partition(desktop, work / "wrong-receipt", restored_server) is Err(_)
  let first = bytes.read_at(desktop.device, 0, 1)?
  let _ = bytes.write_at(desktop.device, 0, bytes.from_ints([((first.byte_at(0) ?? 0) + 1) % 256])?)?
  assert payload.verify_partition(desktop) is Err(_)
  # Even if the object digest is adjusted, its damaged bytes must not reconstruct.
  guard let packed = desktop.manifest.pack else { fail "missing pack" }
  let damaged = {...desktop, manifest: {...desktop.manifest, pack: {...packed, object: {...packed.object, sha256: payload.payload_image_sha256(desktop.device, packed.object.size)?}}}}
  payload.verify_partition(damaged)
  assert payload.restore_partition(damaged, work / "damaged", restored_server) is Err(_)
}
