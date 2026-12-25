##! A failed install zeroes both GPT headers of the target disk and reports a disk that did not take them.

const sector = 512

type Invalidated = {ok: Bool, stderr: Str, disk: Bytes}

# Invalidate an eight-sector file through the stand-in disk, whose flush fails when FLUSH_FAILS.
proc invalidated(ctx: TestContext, flush_fails: Bool) -> Result[Invalidated, Error] {
  let work = test.temp_dir(ctx, name: f"installer-invalidate-{flush_fails}")?
  let checkout = fs.cwd()?
  let modules = fp"{work}/modules"
  fs.install(p"tests/system/fixtures/installed_disk.xsh", fp"{modules}/system/installed_disk.xsh", 0o644)
  let devices = fp"{work}/devices"
  devices.mkdir()
  let disk = fp"{devices}/disk"
  disk.write(bytes.from_text("x".repeat(8 * sector)?))
  if flush_fails { fp"{devices}/disk.unflushed".write("") }
  let script = checkout / "tests/system/fixtures/invalidate_partition_table.xsh"
  let module_path = f"{modules}:{checkout}"
  let xsh = ctx.xsh_bin
  let result = cd (devices) { run.capture --text XSH_MODULE_PATH=$module_path $xsh $script }?
  {ok: result.status.ok, stderr: result.stderr, disk: disk.read_bytes()?}
}

test test_invalidating_a_partition_table_zeroes_only_its_headers [fs, process, env, error] { |ctx|
  let result = invalidated(ctx, false)?
  assert result.ok, result.stderr
  let kept = bytes.from_text("x".repeat(sector)?)
  let zeroed = bytes.zero(sector)?
  assert result.disk == bytes.concat([kept, zeroed, bytes.from_text("x".repeat(5 * sector)?), zeroed])
}

test test_a_failed_flush_of_an_invalidated_partition_table_is_an_error [fs, process, env, error] { |ctx|
  let result = invalidated(ctx, true)?
  assert ! result.ok, "a lost invalidation was reported as done"
  assert "the fake device lost its writes" in result.stderr, result.stderr
}
