##! Reference-aware pruning and shared build leases for published profile bundles.
use system.build
use system.build_store
use system.container_output
use system.image
use system.installer_disk

proc write_build(root: Path, key: Str, mtime_ns: Int, image = "disk image\n") [fs, error] {
  let dir = fp"{root}/builds/{key}"
  dir.mkdir(parents: true)?
  for name in ["disk.img", "vmlinuz", "generation.json"] {
    fp"{dir}/{name}".write(f"{image}{key} {name}\n")?
  }
  fs.set_times(dir, mtime_ns: mtime_ns)?
}

proc select_current(root: Path, key: Str) [fs, error] {
  let current = fp"{root}/current"
  current.remove()
  current.symlink(to: fp"builds/{key}")?
}

proc wait_file(path: Path) [fs, time, error] {
  var tries = 0
  while ! path.exists()? and tries < 500 {
    time.sleep(20ms)
    tries += 1
  }
  assert path.exists()?, f"timed out waiting for {path}"
}

test test_build_prune_keeps_current_rollback_and_removes_unreferenced [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "build-prune")?
  for item in [{key: "a", mtime: 1000}, {key: "b", mtime: 2000}, {key: "c", mtime: 3000}, {key: "d", mtime: 4000}, {key: "e", mtime: 5000}] {
    write_build(root, item.key, item.mtime)?
  }
  select_current(root, "c")?
  fp"{root}/rollback".symlink(to: p"builds/a")?
  fp"{root}/previous".symlink(to: p"builds/d")?

  assert build_store.prune_builds(root, 1)? == 2
  assert fp"{root}/builds/c/disk.img".exists()?
  assert fp"{root}/builds/a/disk.img".exists()?
  assert fp"{root}/builds/d/disk.img".exists()?
  assert ! fp"{root}/builds/b".exists()?
  assert ! fp"{root}/builds/e".exists()?
  assert fp"{root}/current".readlink()?.display() == "builds/c"
  assert ! fp"{root}/builds/.locks/b".exists()?
  assert ! fp"{root}/builds/.locks/e".exists()?
}

test test_build_prune_keep_keeps_explicit_newest_generations [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "build-prune-keep")?
  for item in [{key: "a", mtime: 1000}, {key: "b", mtime: 2000}, {key: "c", mtime: 3000}] {
    write_build(root, item.key, item.mtime)?
  }
  select_current(root, "c")?

  assert build_store.prune_builds(root, 2)? == 1
  assert fp"{root}/builds/c".exists()?
  assert fp"{root}/builds/b".exists()?
  assert ! fp"{root}/builds/a".exists()?
  assert build_store.prune_builds(root, 1)? == 1
  assert ! fp"{root}/builds/b".exists()?
  assert fp"{root}/builds/c".exists()?
}

test test_build_prune_skips_a_generation_held_by_a_shared_lease [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "build-prune-held")?
  for item in [{key: "busy", mtime: 1000}, {key: "drop", mtime: 2000}, {key: "current", mtime: 3000}] {
    write_build(root, item.key, item.mtime)?
  }
  select_current(root, "current")?
  let ready = fp"{root}/holder-ready"
  let release = fp"{root}/holder-release"
  let fixture = p"tests/system/fixtures/build_lease_holder.xsh".resolve()?
  let child = spawn process.command_argv(
    ctx.xsh_bin,
    [ctx.xsh_bin.display(), fixture.display(), root.display(), "busy", ready.display(), release.display()],
  )?
  defer child.cancel(signal: "KILL", kill_after: 1s)
  wait_file(ready)
  assert build_store.prune_builds(root, 1)? == 1
  assert fp"{root}/builds/busy/disk.img".exists()?, "a shared lease did not protect its build"
  assert ! fp"{root}/builds/drop".exists()?
  release.write("release\n")
  let done = process.wait_timeout([child], 10s)?
  assert done != null and done.status.ok, "lease holder did not exit cleanly"
  assert build_store.prune_builds(root, 1)? == 1
  assert ! fp"{root}/builds/busy".exists()?
}

test test_active_vm_run_holds_its_build_until_the_guest_stops [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "build-prune-vm")?
  write_build(root, "busy", 1000)?
  write_build(root, "current", 2000)?
  select_current(root, "current")?
  let release = fp"{root}/vm-release"
  let pidfile = fp"{root}/vm-pid"
  let fake_qemu = fp"{root}/fake-qemu"
  fake_qemu.write(
    f"""#!/bin/sh
case "$*" in *'-run-with help') printf '  exit-with-parent=<bool (on/off)>\\n'; exit 0;; esac
printf '%s\\n' "$$" > '{pidfile}'
while [ ! -e '{release}' ]; do sleep 0.05; done
printf 'LAPUTA_QEMU_FIXTURE_PROOF_READY\\n'
exec sleep 30
""",
    mode: 0o755,
  )?
  let fixture = p"tests/system/fixtures/build_lease_vm.xsh".resolve()?
  let child = spawn process.command_argv(
    ctx.xsh_bin,
    [ctx.xsh_bin.display(), fixture.display(), root.display(), fp"{root}/builds/busy".display(), fake_qemu.display()],
  )?
  defer child.cancel(signal: "KILL", kill_after: 1s)
  wait_file(pidfile)
  assert build_store.prune_builds(root, 1)? == 0
  assert fp"{root}/builds/busy/disk.img".exists()?, "an active VM did not protect its build"
  release.write("release\n")
  let done = process.wait_timeout([child], 15s)?
  assert done != null and done.status.ok, "VM fixture did not complete"
  assert build_store.prune_builds(root, 1)? == 1
  assert ! fp"{root}/builds/busy".exists()?
}

test test_overlay_backing_a_build_holds_its_lease [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "build-prune-overlay")?
  write_build(root, "backed", 1000)?
  write_build(root, "current", 2000)?
  select_current(root, "current")?
  let bin = fp"{root}/bin"
  bin.mkdir()?
  fp"{bin}/qemu-img".write(
    """#!/bin/sh
if [ "$1" = create ]; then
  for last do :; done
  printf 'overlay-of:%s\\n' "$5" > "$last"
  exit 0
fi
exit 1
""",
    mode: 0o755,
  )?
  let dest = fp"{root}/overlay.qcow2"
  let lease = env ({PATH: f"{bin.display()}:{e"PATH" ?? ""}"}) {
    installer_disk.installer_disk_overlay(fp"{root}/builds/backed/disk.img", dest)?
  }?
  assert lease != null, "overlay backing a build returned no lease"
  assert build_store.prune_builds(root, 1)? == 0
  assert fp"{root}/builds/backed/disk.img".exists()?, "overlay backing build was pruned"
  build_store.release_build(lease?)?
  assert build_store.prune_builds(root, 1)? == 1
  assert ! fp"{root}/builds/backed".exists()?
}

test test_interrupted_prune_leaves_current_bootable_and_reruns [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "build-prune-interrupted")?
  let current = fp"{root}/builds/current"
  current.mkdir(parents: true)?
  let rootfs = fp"{root}/rootfs.ext4"
  rootfs.write(bytes.zero(4096)?)
  image.write_disk(rootfs, fp"{current}/disk.img")?
  fp"{current}/vmlinuz".write("kernel\n")?
  fp"{current}/generation.json".write("receipt\n")?
  select_current(root, "current")?
  let before = hash.sha256(fp"{current}/disk.img")?.hex()

  write_build(root, "aaa", 3000)?
  write_build(root, "blocked", 1000)?
  fp"{root}/builds/blocked/locked".mkdir()?
  fp"{root}/builds/blocked/locked/entry".write("cannot remove while the directory is read-only\n")?
  fp"{root}/builds/blocked/locked".chmod(0o500)?
  fs.set_times(fp"{root}/builds/blocked", mtime_ns: 1000)?

  match build_store.prune_builds(root, 1) {
    Ok(_) => fail "a read-only directory let the prune finish",
    Err(_) => {}
  }

  assert ! fp"{root}/builds/aaa".exists()?
  assert ! fp"{root}/builds/blocked".exists()?
  assert fp"{root}/builds/.prune-blocked".exists()?
  assert fp"{root}/current".readlink()?.display() == "builds/current"
  assert fp"{root}/current/disk.img".exists()?
  assert fp"{root}/current/vmlinuz".exists()?
  assert fp"{root}/current/generation.json".exists()?
  image.verify_disk(fp"{root}/current/disk.img", 4096)
  assert hash.sha256(fp"{root}/current/disk.img")?.hex() == before

  fp"{root}/builds/.prune-blocked/locked".chmod(0o700)?
  assert build_store.prune_builds(root, 1)? == 1
  assert ! fp"{root}/builds/blocked".exists()?
  assert ! fp"{root}/builds/.prune-blocked".exists()?
  image.verify_disk(fp"{root}/current/disk.img", 4096)
}

test test_publish_between_reference_read_and_prune_lock_keeps_current [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "build-prune-race")?
  let key = bytes.from_text("race build key").sha256().hex()
  write_build(root, "current", 1000)?
  select_current(root, "current")?
  let gate_count = 2000
  for index in range(gate_count) {
    write_build(root, f"gate-{index}", 100000 - index)?
  }
  write_build(root, key, 2000)?

  let workspace = fp"{root}/workspace"
  workspace.mkdir()
  let source = fp"{workspace}/disk.img"
  source.write(f"disk image\n{key} disk.img\n")?
  let runner = p"tests/system/fixtures/build_prune_runner.xsh".resolve()?
  let child = spawn process.command_argv(
    ctx.xsh_bin,
    [ctx.xsh_bin.display(), runner.display(), root.display()],
  )?
  defer child.cancel(signal: "KILL", kill_after: 1s)

  let first_gate = fp"{root}/builds/gate-0"
  let last_gate = fp"{root}/builds/gate-{gate_count - 1}"
  var started = false
  var tries = 0
  while tries < 2000 and ! started {
    if ! first_gate.exists()? {
      started = true
    } else {
      time.sleep(1ms)
      tries += 1
    }
  }
  assert started, "the prune never started removing the gate builds"
  assert last_gate.exists()?, "the prune passed every gate build before the publish ran"
  assert fp"{root}/builds/{key}/disk.img".exists()?, "the prune removed the target build before the publish ran"
  container_output.publish_bundle(root, key, [{name: "disk.img", source: source}])?
  assert fp"{root}/current".readlink()?.display() == f"builds/{key}"

  let done = process.wait_timeout([child], 30s)?
  assert done != null and done.status.ok, "the prune runner did not finish cleanly"
  assert fp"{root}/builds/{key}/disk.img".exists()?, "the prune removed the build that current now names"
  assert ! last_gate.exists()?
}

test test_publish_waits_for_the_exclusive_build_lease_before_switching_current [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "build-publish-wait")?
  write_build(root, "current", 1000)?
  select_current(root, "current")?
  let key = bytes.from_text("waiting publish key").sha256().hex()
  let locks = fp"{root}/builds/.locks"
  locks.mkdir(parents: true)?
  let lock_path = fp"{locks}/{key}"
  let ready = fp"{root}/holder-ready"
  let release = fp"{root}/holder-release"
  let holder_fixture = p"tests/system/fixtures/build_exclusive_lock_holder.xsh".resolve()?
  let holder = spawn process.command_argv(
    ctx.xsh_bin,
    [ctx.xsh_bin.display(), holder_fixture.display(), lock_path.display(), ready.display(), release.display()],
  )?
  defer holder.cancel(signal: "KILL", kill_after: 1s)
  wait_file(ready)

  let workspace = fp"{root}/workspace"
  workspace.mkdir()
  let source = fp"{workspace}/disk.img"
  source.write("published disk\n")?
  let publish_fixture = p"tests/system/fixtures/publish_bundle_runner.xsh".resolve()?
  let publisher = spawn process.command_argv(
    ctx.xsh_bin,
    [ctx.xsh_bin.display(), publish_fixture.display(), root.display(), key, source.display(), "disk.img"],
  )?
  defer publisher.cancel(signal: "KILL", kill_after: 1s)

  let early = process.wait_timeout([publisher], 1s)?
  assert early == null, "publish switched current without waiting for the exclusive build lease"
  assert fp"{root}/current".readlink()?.display() == "builds/current"
  assert ! fp"{root}/builds/{key}".exists()?

  release.write("release\n")
  let done = process.wait_timeout([publisher], 10s)?
  assert done != null and done.status.ok, "the publisher did not finish after the lease was released"
  let holder_done = process.wait_timeout([holder], 10s)?
  assert holder_done != null and holder_done.status.ok, "the exclusive lease holder did not exit cleanly"
  assert fp"{root}/current".readlink()?.display() == f"builds/{key}"
  assert fp"{root}/builds/{key}/disk.img".read_text()? == "published disk\n"
}

test test_interrupted_prune_leftover_does_not_block_republishing_the_same_key [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "build-prune-leftover")?
  write_build(root, "current", 1000)?
  select_current(root, "current")?
  let key = bytes.from_text("republish build key").sha256().hex()
  write_build(root, key, 2000)?
  let locked = fp"{root}/builds/{key}/locked"
  locked.mkdir()?
  fp"{locked}/entry".write("read-only\n")?
  locked.chmod(0o500)?
  fs.set_times(fp"{root}/builds/{key}", mtime_ns: 2000)?

  match build_store.prune_builds(root, 1) {
    Ok(_) => fail "a read-only directory let the prune finish",
    Err(_) => {}
  }
  assert ! fp"{root}/builds/{key}".exists()?, "the interrupted prune left a half-empty build under its published name"
  let leftover = fp"{root}/builds/.prune-{key}"
  assert leftover.is_dir()?

  let workspace = fp"{root}/workspace"
  workspace.mkdir()
  let source = fp"{workspace}/disk.img"
  source.write("fresh disk\n")?
  container_output.publish_bundle(root, key, [{name: "disk.img", source: source}])?
  assert fp"{root}/current".readlink()?.display() == f"builds/{key}"
  assert fp"{root}/builds/{key}/disk.img".read_text()? == "fresh disk\n"

  fp"{leftover}/locked".chmod(0o700)?
  assert build_store.prune_builds(root, 1)? == 2
  assert ! leftover.exists()?
  assert ! fp"{root}/builds/current".exists()?
  assert fp"{root}/builds/{key}/disk.img".read_text()? == "fresh disk\n"
  assert fp"{root}/current".readlink()?.display() == f"builds/{key}"
}
