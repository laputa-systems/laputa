##! Asterinas barrier keys: every input a barrier snapshot depends on, including
##! the pinned PVH kernel, initramfs, guest memory and harness, changes the key.
##! These tests use stand-in snapshot files and need no KVM.

use system.firecracker_barrier as barrier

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
  {
    firecracker: firecracker,
    kernel: kernel,
    initramfs: initramfs,
    harness: harness,
    memory_mib: memory_mib,
    host_cpu: host_cpu,
    host_kernel: host_kernel,
    kvm_params: kvm_params,
  }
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

proc assert_change_misses(ctx: TestContext, changed: barrier.BarrierInputs) [fs, process, time, error] {
  let root = test.temp_dir(ctx, name: "asterinas-barrier-store")?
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

test asterinas_barrier_key_changes_with_the_firecracker_binary [fs, process, time, error] { |ctx|
  assert_change_misses(ctx, inputs(firecracker: "fc1"))?
}

test asterinas_barrier_key_changes_with_the_kernel [fs, process, time, error] { |ctx|
  assert_change_misses(ctx, inputs(kernel: "kernel1"))?
}

test asterinas_barrier_key_changes_with_the_initramfs [fs, process, time, error] { |ctx|
  assert_change_misses(ctx, inputs(initramfs: "initramfs1"))?
}

test asterinas_barrier_key_changes_with_the_guest_memory [fs, process, time, error] { |ctx|
  assert_change_misses(ctx, inputs(memory_mib: 2))?
}

test asterinas_barrier_key_changes_with_the_harness_revision [fs, process, time, error] { |ctx|
  assert_change_misses(ctx, inputs(harness: "harness1"))?
}

test asterinas_barrier_key_changes_with_the_host_cpu_model [fs, process, time, error] { |ctx|
  assert_change_misses(ctx, inputs(host_cpu: "cpu1"))?
}

test asterinas_barrier_key_changes_with_the_host_kernel [fs, process, time, error] { |ctx|
  assert_change_misses(ctx, inputs(host_kernel: "7.4.0"))?
}

test asterinas_barrier_key_changes_with_the_kvm_module_parameters [fs, process, time, error] { |ctx|
  assert_change_misses(ctx, inputs(kvm_params: "kvm1"))?
}
