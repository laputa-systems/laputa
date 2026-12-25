##! Behavior coverage for publishing final container artifacts without exposing partial host outputs.
use system.container_output

test test_publish_final_file_replaces_only_after_the_verified_copy [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "container-output")?
  let source = fp"{root}/workspace/disk.img"
  let output = fp"{root}/host-output/disk.img"
  source.parent.mkdir()
  output.parent.mkdir()
  source.write("verified disk image")
  output.write("previous disk image")

  container_output.publish_final_file(source, output)
  assert output.read_text()? == "verified disk image"

  source.remove(missing_ok: false)

  match container_output.publish_final_file(source, output) {
    Ok(_) => test.fail("missing local source unexpectedly replaced host output")
    Err(problem) => assert "source is missing or empty" in problem.message
  }

  assert output.read_text()? == "verified disk image"
}

test test_publish_bundle_switches_current_only_after_a_complete_verified_directory [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "container-bundle")?
  let workspace = fp"{root}/workspace"
  workspace.mkdir()
  let plan = fp"{workspace}/build-plan.json"
  let generation = fp"{workspace}/generation.json"
  let kernel = fp"{workspace}/vmlinuz"
  let disk = fp"{workspace}/disk.img"
  for item in [plan, generation, kernel, disk] {
    item.write(
      f"""{item.name}
""",
    )
  }

  let key = bytes.from_text("system bundle").sha256().hex()
  let files = [
    {
      name: "build-plan.json",
      source: plan,
    },
    {
      name: "generation.json",
      source: generation,
    },
    {
      name: "vmlinuz",
      source: kernel,
    },
    {
      name: "disk.img",
      source: disk,
    },
  ]
  container_output.publish_bundle(root, key, files)
  assert fp"{root}/current".readlink()?.display() == f"builds/{key}"
  assert fp"{root}/current/disk.img".read_text()? == """disk.img
"""
  assert fp"{root}/builds/.{key}.tmp".exists()? == false

  disk.write(
    """changed disk
""",
  )
  match container_output.publish_bundle(root, key, files) {
    Ok(_) => test.fail("completed system bundle unexpectedly changed")
    Err(problem) => assert "bundle output does not match" in problem.message
  }

  assert fp"{root}/current/disk.img".read_text()? == """disk.img
"""
}

test test_publish_bundle_preserves_sparse_holes [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "container-bundle-sparse")?
  let workspace = fp"{root}/workspace"
  workspace.mkdir()
  let disk = fp"{workspace}/disk.img"
  disk.write("head\n")
  disk.truncate(8MiB)
  let _ = bytes.write_at(disk, 8MiB - 4, b"tail")?
  let key = bytes.from_text("sparse system bundle").sha256().hex()
  container_output.publish_bundle(root, key, [{name: "disk.img", source: disk}])
  let published = fp"{root}/current/disk.img"
  assert published.metadata()?.size == disk.metadata()?.size
  assert hash.sha256(published)?.hex() == hash.sha256(disk)?.hex()
  assert fs.stat(published)?.blocks_512 < 8MiB / 512
}

test test_two_publishers_of_one_bundle_key_both_succeed [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "container-bundle-race")?
  let workspace = fp"{root}/workspace"
  workspace.mkdir()
  let disk = fp"{workspace}/disk.img"
  disk.write(bytes.zero(64MiB)?)
  let key = bytes.from_text("raced system bundle").sha256().hex()
  let fixture = p"tests/system/fixtures/publish_bundle_runner.xsh".resolve()?
  let argv = [ctx.xsh_bin.display(), fixture.display(), root.display(), key, disk.display(), "disk.img"]
  let first = spawn process.command_argv(ctx.xsh_bin, argv)?
  defer first.cancel(signal: "KILL", kill_after: 1s)
  let second = spawn process.command_argv(ctx.xsh_bin, argv)?
  defer second.cancel(signal: "KILL", kill_after: 1s)
  for publisher in [first, second] {
    let done = process.wait_timeout([publisher], 60s)?
    assert done != null and done.status.ok, "a publisher of the shared key failed"
  }
  assert hash.sha256(fp"{root}/current/disk.img")?.hex() == hash.sha256(disk)?.hex()
  assert [child.name for child in fs.children(fp"{root}/builds")? if child.name != ".locks"] == [key]
}
