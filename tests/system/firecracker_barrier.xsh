##! The persistent barrier store: a key names every input a snapshot depends
##! on, an entry is published atomically and read-only, pruning keeps the
##! newest keys by last use and never removes an entry a live process leases.
##! These tests use stand-in snapshot files and need no KVM.

use system.firecracker_barrier as barrier

const DEAD_OWNER = "999999-1"

pure inputs(
  firecracker = "fc0",
  kernel = "kernel0",
  initramfs = "initramfs0",
  harness = "harness0",
  boot_args = "console=ttyS0",
  memory_mib = 1,
  vcpu_count = 2,
  drive_mib = 64,
  cpu_template = "none",
  host_cpu = "cpu0",
  host_kernel = "7.3.9-0-stable",
) -> barrier.BarrierInputs {
  {firecracker, kernel, initramfs, harness, boot_args, memory_mib, vcpu_count, drive_mib, cpu_template, host_cpu, host_kernel}
}

proc publish_entry(root: Path, wanted: barrier.BarrierInputs, keep = 8) [fs, process, time, error] -> Result[barrier.BarrierLease, Error] {
  let stage = barrier.barrier_stage(root)?
  fp"{stage.dir}/state".write(bytes.from_text("device state"))
  fp"{stage.dir}/memory".write(bytes.zero(wanted.memory_mib * 1048576)?)
  barrier.barrier_publish(root, wanted, stage, keep)?
}

proc assert_hit(root: Path, wanted: barrier.BarrierInputs) [fs, process, time, error] {
  let found = barrier.barrier_lookup(root, wanted)?
  assert found != null, "the entry for these inputs is missing"
  barrier.barrier_release(found?)?
}

proc assert_change_misses(ctx: TestContext, changed: barrier.BarrierInputs) [fs, process, time, error] {
  let root = test.temp_dir(ctx, name: "barrier-store")?
  let base = inputs()
  assert barrier.barrier_key(changed) != barrier.barrier_key(base), "a changed input kept the key"
  let held = publish_entry(root, base)?
  barrier.barrier_release(held)?
  let before = hash.digest_file(fp"{held.dir}/memory", "sha256")?.hex()
  assert_hit(root, base)?
  let found = barrier.barrier_lookup(root, changed)?
  assert found == null, "an entry made for other inputs was offered"
  assert !fp"{root}/{barrier.barrier_key(changed)}".exists()?, "a lookup created an entry"
  assert hash.digest_file(fp"{held.dir}/memory", "sha256")?.hex() == before, "a lookup changed the stored snapshot"
}

test barrier_key_changes_with_the_firecracker_binary [fs, process, time, error] { |ctx|
  assert_change_misses(ctx, inputs(firecracker: "fc1"))?
}

test barrier_key_changes_with_the_kernel [fs, process, time, error] { |ctx|
  assert_change_misses(ctx, inputs(kernel: "kernel1"))?
}

test barrier_key_changes_with_the_initramfs [fs, process, time, error] { |ctx|
  assert_change_misses(ctx, inputs(initramfs: "initramfs1"))?
}

test barrier_key_changes_with_the_guest_memory [fs, process, time, error] { |ctx|
  assert_change_misses(ctx, inputs(memory_mib: 2))?
}

test barrier_key_changes_with_the_vcpu_count [fs, process, time, error] { |ctx|
  assert_change_misses(ctx, inputs(vcpu_count: 1))?
}

test barrier_key_changes_with_the_drive_size [fs, process, time, error] { |ctx|
  assert_change_misses(ctx, inputs(drive_mib: 32))?
}

test barrier_key_changes_with_the_harness_revision [fs, process, time, error] { |ctx|
  assert_change_misses(ctx, inputs(harness: "harness1"))?
}

test barrier_key_changes_with_the_boot_arguments [fs, process, time, error] { |ctx|
  assert_change_misses(ctx, inputs(boot_args: "console=ttyS0 quiet"))?
}

test barrier_key_changes_with_the_cpu_template [fs, process, time, error] { |ctx|
  assert_change_misses(ctx, inputs(cpu_template: "T2"))?
}

test barrier_key_changes_with_the_host_cpu_model [fs, process, time, error] { |ctx|
  assert_change_misses(ctx, inputs(host_cpu: "cpu1"))?
}

test barrier_key_changes_with_the_host_kernel [fs, process, time, error] { |ctx|
  assert_change_misses(ctx, inputs(host_kernel: "7.4.0"))?
}

test barrier_host_cpu_names_a_model_and_its_features [fs, error] {
  let cpu = barrier.barrier_host_cpu()?
  assert "model name=" in cpu and "flags_sha256=" in cpu, f"the host CPU record is incomplete: {cpu}"
  assert barrier.barrier_host_cpu()? == cpu
}

test barrier_entry_is_read_only_and_leaves_no_staging [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "barrier-store")?
  let wanted = inputs()
  let held = publish_entry(root, wanted)?
  for name in ["state", "memory", "inputs.txt"] {
    assert fp"{held.dir}/{name}".metadata()?.mode % 512 == 0o444, f"{name} is writable"
  }

  assert fp"{held.dir}/inputs.txt".read_text()? == barrier.barrier_text(wanted)
  for child in fs.children(root)? {
    assert !child.name.starts_with(".stage-"), "a staging directory is left behind"
  }
}

test barrier_publish_loser_adopts_the_winners_entry [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "barrier-store")?
  let wanted = inputs()
  let first = barrier.barrier_stage(root)?
  let second = barrier.barrier_stage(root)?
  fp"{first.dir}/state".write(bytes.from_text("first"))
  fp"{first.dir}/memory".write(bytes.zero(1048576)?)
  fp"{second.dir}/state".write(bytes.from_text("second"))
  fp"{second.dir}/memory".write(bytes.zero(1048576)?)
  let won = barrier.barrier_publish(root, wanted, first, 2)?
  let lost = barrier.barrier_publish(root, wanted, second, 2)?
  assert won.dir == lost.dir
  assert fp"{lost.dir}/state".read_text()? == "first", "the second publisher replaced the first entry"
  assert !second.dir.exists()?, "the loser kept its staging directory"
  barrier.barrier_release(won)?
  barrier.barrier_release(lost)?
}

test barrier_prune_keeps_the_newest_keys_by_last_use [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "barrier-store")?
  let a = inputs(kernel: "a")
  let b = inputs(kernel: "b")
  let c = inputs(kernel: "c")
  for wanted in [a, b, c] {
    barrier.barrier_release(publish_entry(root, wanted)?)?
    time.sleep(5ms)
  }

  assert_hit(root, a)?
  time.sleep(5ms)
  let removed = barrier.barrier_prune(root, 2, "")?
  assert removed == 1
  assert fp"{root}/{barrier.barrier_key(a)}".exists()?, "the most recently used entry was pruned"
  assert fp"{root}/{barrier.barrier_key(c)}".exists()?, "the newest published entry was pruned"
  assert !fp"{root}/{barrier.barrier_key(b)}".exists()?, "the least recently used entry survived"
}

test barrier_publish_prunes_to_the_retention_bound [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "barrier-store")?
  for kernel in ["a", "b", "c", "d"] {
    barrier.barrier_release(publish_entry(root, inputs(kernel: kernel), keep: 2)?)?
    time.sleep(5ms)
  }

  var entries = 0
  for child in fs.children(root)? {
    if !child.name.starts_with(".") {
      entries += 1
    }
  }

  assert entries == 2, f"expected 2 entries, found {entries}"
  assert fp"{root}/{barrier.barrier_key(inputs(kernel: "d"))}".exists()?
}

test barrier_prune_never_removes_an_entry_a_live_lease_holds [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "barrier-store")?
  let held = publish_entry(root, inputs(kernel: "a"))?
  time.sleep(5ms)
  barrier.barrier_release(publish_entry(root, inputs(kernel: "b"))?)?
  time.sleep(5ms)
  barrier.barrier_release(publish_entry(root, inputs(kernel: "c"))?)?
  let removed = barrier.barrier_prune(root, 1, "")?
  assert removed == 1, "only the unleased entry may be pruned"
  assert fp"{held.dir}/memory".exists()?, "an entry a live process leases was removed"
  barrier.barrier_release(held)?
  assert barrier.barrier_prune(root, 1, "")? == 1
  assert !fp"{held.dir}".exists()?, "a released entry was kept past the bound"
}

test barrier_prune_ignores_the_lease_of_a_dead_process [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "barrier-store")?
  let wanted = inputs()
  let held = publish_entry(root, wanted)?
  barrier.barrier_release(held)?
  let leases = fp"{root}/.meta/{held.key}/leases"
  leases.mkdir()
  fp"{leases}/{DEAD_OWNER}-1".write_new("")?
  assert barrier.barrier_prune(root, 0, "")? == 1, "a dead process's lease kept the entry"
  assert !held.dir.exists()?
}

test barrier_prune_follows_the_liveness_of_a_lease_held_by_another_process [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "barrier-store")?
  let held = publish_entry(root, inputs())?
  barrier.barrier_release(held)?
  let sleeper = process.spawn(process.command_argv("sleep", ["sleep", "30"], root, {PATH: "/usr/bin:/bin"}))?
  let start = fp"/proc/{sleeper.pid}/stat".read_text()?.trim().split(") ")[1].split(" ")[19]
  let leases = fp"{root}/.meta/{held.key}/leases"
  leases.mkdir()
  fp"{leases}/{sleeper.pid}-{start}-1".write_new("")?
  assert barrier.barrier_prune(root, 0, "")? == 0, "an entry leased by a live process was pruned"
  assert held.dir.exists()?
  process.kill(sleeper.pid, signal: "KILL")?
  var removed = 0
  for _ in range(200) {
    removed = barrier.barrier_prune(root, 0, "")?
    break when removed == 1
    time.sleep(10ms)
  }

  assert removed == 1, "the entry outlived the process that leased it"
}

test barrier_lookup_misses_while_a_live_pruner_is_announced [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "barrier-store")?
  let wanted = inputs()
  let held = publish_entry(root, wanted)?
  barrier.barrier_release(held)?
  let live = fp"{root}/.meta/{held.key}/PRUNING.1-{fp"/proc/1/stat".read_text()?.trim().split(") ")[1].split(" ")[19]}"
  live.write_new("")?
  assert barrier.barrier_lookup(root, wanted)? == null, "an entry under a live pruner was leased"
  for child in fs.children(fp"{root}/.meta/{held.key}/leases")? {
    assert false, f"a missed lookup left lease {child.name}"
  }

  live.remove()?
  fp"{root}/.meta/{held.key}/PRUNING.{DEAD_OWNER}".write_new("")?
  assert_hit(root, wanted)?
}

test barrier_lookup_rejects_an_entry_that_does_not_match_its_record [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "barrier-store")?
  let wanted = inputs()
  let held = publish_entry(root, wanted)?
  barrier.barrier_release(held)?
  fp"{held.dir}/memory".chmod(0o644)?
  fp"{held.dir}/memory".write(bytes.zero(4096)?)
  assert barrier.barrier_lookup(root, wanted)? == null, "a truncated memory file was offered"
  assert !held.dir.exists()?, "the damaged entry was kept"
  barrier.barrier_release(publish_entry(root, wanted)?)?
  assert_hit(root, wanted)?
}

test barrier_prune_sweeps_staging_of_dead_builders_only [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "barrier-store")?
  let mine = barrier.barrier_stage(root)?
  let dead = fp"{root}/.stage-{DEAD_OWNER}-1"
  dead.mkdir()
  fp"{dead}/memory".write(bytes.zero(4096)?)
  let removed = barrier.barrier_prune(root, 2, "")?
  assert removed == 0
  assert !dead.exists()?, "a dead builder's staging directory survived"
  assert mine.dir.exists()?, "a live builder's staging directory was swept"
  barrier.barrier_discard(mine)?
}
