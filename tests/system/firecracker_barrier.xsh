##! The persistent barrier store: a key names every input a snapshot depends
##! on, an entry is published atomically and read-only, and pruning keeps the
##! newest keys by last use and skips any entry a run holds. These tests use
##! stand-in snapshot files and need no KVM.

use system.firecracker_barrier as barrier

const PUBLISHERS = 8

pure inputs(
  firecracker = "fc0",
  kernel = "kernel0",
  initramfs = "initramfs0",
  harness = "harness0",
  memory_mib = 1,
  host_cpu = "cpu0",
  host_kernel = "7.3.9-0-stable",
  kvm_params = "kvm0",
) -> barrier.BarrierInputs {
  {firecracker, kernel, initramfs, harness, memory_mib, host_cpu, host_kernel, kvm_params}
}

proc fill(stage: Path, wanted: barrier.BarrierInputs, state = "device state") [fs, error] {
  fp"{stage}/state".write(bytes.from_text(state))
  fp"{stage}/memory".write(bytes.zero(wanted.memory_mib * 1048576)?)
}

proc publish_entry(root: Path, wanted: barrier.BarrierInputs, keep = 8) [fs, process, time, error] -> Result[barrier.BarrierLease, Error] {
  let stage = barrier.barrier_stage(root)?
  fill(stage, wanted)?
  barrier.barrier_publish(root, stage, wanted, keep)?
}

proc assert_hit(root: Path, wanted: barrier.BarrierInputs) [fs, time, error] {
  let found = barrier.barrier_lookup(root, wanted)?
  assert found != null, "the entry for these inputs is missing"
  barrier.barrier_release(found?)?
}

proc entry_names(root: Path) [fs, error] -> Result[List[Str], Error] {
  var names: List[Str] = []
  for child in fs.children(root)? {
    if !child.name.starts_with(".") {
      names += [child.name]
    }
  }

  names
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

test barrier_key_changes_with_the_harness_revision [fs, process, time, error] { |ctx|
  assert_change_misses(ctx, inputs(harness: "harness1"))?
}

test barrier_key_changes_with_the_host_cpu_model [fs, process, time, error] { |ctx|
  assert_change_misses(ctx, inputs(host_cpu: "cpu1"))?
}

test barrier_key_changes_with_the_host_kernel [fs, process, time, error] { |ctx|
  assert_change_misses(ctx, inputs(host_kernel: "7.4.0"))?
}

test barrier_key_changes_with_the_kvm_module_parameters [fs, process, time, error] { |ctx|
  assert_change_misses(ctx, inputs(kvm_params: "kvm1"))?
}

test barrier_host_records_name_the_cpu_and_the_kvm_parameters [fs, error] {
  let cpu = barrier.barrier_host_cpu()?
  assert "model name=" in cpu and "flags_sha256=" in cpu, f"the host CPU record is incomplete: {cpu}"
  assert barrier.barrier_host_cpu()? == cpu
  let kvm = barrier.barrier_kvm_params()?
  assert kvm.byte_len() == 64 and barrier.barrier_kvm_params()? == kvm, "the KVM parameter digest is not stable"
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
  fill(first, wanted, state: "first")?
  fill(second, wanted, state: "second")?
  let won = barrier.barrier_publish(root, first, wanted, 2, durable: true)?
  let lost = barrier.barrier_publish(root, second, wanted, 2, durable: true)?
  assert won.dir == lost.dir
  assert fp"{lost.dir}/state".read_text()? == "first", "the second publisher replaced the first entry"
  assert !second.exists()?, "the loser kept its staging directory"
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
  assert barrier.barrier_prune(root, 2)? == 1
  assert fp"{root}/{barrier.barrier_key(a)}".exists()?, "the most recently used entry was pruned"
  assert fp"{root}/{barrier.barrier_key(c)}".exists()?, "the newest published entry was pruned"
  assert !fp"{root}/{barrier.barrier_key(b)}".exists()?, "the least recently used entry survived"
  assert !fp"{root}/.locks/{barrier.barrier_key(b)}".exists()?, "a pruned entry left its lock file"
}

test barrier_publish_prunes_to_the_retention_bound [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "barrier-store")?
  for kernel in ["a", "b", "c", "d"] {
    barrier.barrier_release(publish_entry(root, inputs(kernel: kernel), keep: 2)?)?
    time.sleep(5ms)
  }

  assert entry_names(root)?.len() == 2
  assert fp"{root}/{barrier.barrier_key(inputs(kernel: "d"))}".exists()?
}

test barrier_prune_skips_an_entry_that_is_held [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "barrier-store")?
  let held = publish_entry(root, inputs(kernel: "a"))?
  time.sleep(5ms)
  barrier.barrier_release(publish_entry(root, inputs(kernel: "b"))?)?
  time.sleep(5ms)
  barrier.barrier_release(publish_entry(root, inputs(kernel: "c"))?)?
  assert barrier.barrier_prune(root, 1)? == 1, "only the unheld entry may be pruned"
  assert fp"{held.dir}/memory".exists()?, "an entry a run holds was removed"
  barrier.barrier_release(held)?
  assert barrier.barrier_prune(root, 1)? == 1
  assert !held.dir.exists()?, "a released entry was kept past the bound"
}

test barrier_lookup_evicts_an_entry_that_does_not_match_its_record [fs, process, time, error] { |ctx|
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

test barrier_missing_files_and_entries_are_a_miss_not_an_error [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "barrier-store")?
  let wanted = inputs()
  barrier.barrier_release(publish_entry(root, wanted)?)?
  let key = barrier.barrier_key(wanted)
  fp"{root}/{key}/memory".chmod(0o644)?
  fp"{root}/{key}/memory".remove()?
  assert barrier.barrier_lookup(root, wanted)? == null, "an entry without its memory file was offered"
  assert !fp"{root}/{key}".exists()?
  barrier.barrier_evict(root, key)?
  assert barrier.barrier_prune(root, 0)? == 0
  assert barrier.barrier_lookup(root, wanted)? == null
}

test barrier_evict_lets_the_next_build_publish_afresh [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "barrier-store")?
  let wanted = inputs()
  let held = publish_entry(root, wanted)?
  barrier.barrier_evict(root, held.key)?
  assert barrier.barrier_lookup(root, wanted)? == null, "an evicted entry was offered"
  barrier.barrier_release(held)?
  let stage = barrier.barrier_stage(root)?
  fill(stage, wanted, state: "rebuilt")?
  let rebuilt = barrier.barrier_publish(root, stage, wanted, 2)?
  assert fp"{rebuilt.dir}/state".read_text()? == "rebuilt"
}

test barrier_prune_sweeps_only_stale_staging [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "barrier-store")?
  let fresh = barrier.barrier_stage(root)?
  let stale = barrier.barrier_stage(root)?
  fp"{stale}/memory".write(bytes.zero(4096)?)
  let long_ago = time.now() * 1000000 - 2 * 3600 * 1000000000
  fs.set_times(stale, mtime_ns: long_ago)?
  assert barrier.barrier_prune(root, 2)? == 0
  assert !stale.exists()?, "a crashed builder's staging directory survived"
  assert fresh.exists()?, "a live builder's staging directory was swept"
}

test barrier_concurrent_publishers_all_succeed_under_a_tight_bound [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "barrier-store")?
  let script = p"tests/system/fixtures/barrier_publisher.xsh".resolve()?
  let outcomes = range(PUBLISHERS) |> par-map(jobs: PUBLISHERS) { |writer|
    run.capture --text (ctx.xsh_bin) (script) (root) f"{writer}"
  }
  for outcome in outcomes {
    assert outcome.status.ok, f"a publisher failed: {outcome.stderr}"
  }

  assert entry_names(root)?.len() <= PUBLISHERS + 1, "the store kept more than the held entries and one more"
  for child in fs.children(root)? {
    assert !child.name.starts_with(".stage-"), "a staging directory is left behind"
  }
}
