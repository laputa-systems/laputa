##! Asterinas guest proofs: trust recovery across power cuts, snapshot restore
##! isolation, and persistent barrier reuse. Each test boots the pinned
##! Asterinas PVH kernel and a staged initramfs through system/firecracker.xsh
##! over a writable ext2 store disk. Missing KVM, kernel, initramfs or mke2fs skips the
##! test instead of faking the proof. Set LAPUTA_VM_BACKEND=firecracker for a
##! cold boot or firecracker-restore for a barrier snapshot restore.

use system.firecracker
use system.firecracker_barrier as barrier_store
use tests.system.fixtures.asterinas_guest as ast

type GuestBoot = {pid: Int, log: Path}

type Barrier = {create_ms: Float, hit: Bool, key: Str, lease: barrier_store.BarrierLease}

error BarrierConfigError = InvalidKeep(value: Int)

type GuestDigests = {b_bundle: Str, b_policy: Str, c_bundle: Str, c_policy: Str}

const BARRIER_KEEP_DEFAULT = 2

proc fixture(name: Str) -> Path {
  fp"tests/pm/fixtures/trust-update/{name}"
}

proc guest_tool_or_skip(name: Str) [fs, process, error] -> Result[Path, Error] {
  if let Ok(found) = process.which(name) {
    found
  } else {
    test.skip(f"Asterinas consumer proof needs {name}")
    p"/nonexistent"
  }
}

proc restore_backend_or_skip() [env, error] {
  guard ast.guest_backend()? == .FirecrackerRestore else {
    test.skip("Asterinas snapshot proofs run with LAPUTA_VM_BACKEND=firecracker-restore")
    return
  }
}

proc expected_digests() -> Result[GuestDigests, Error] {
  {
    b_bundle: fixture("release-b/ca-certificates.crt").read_bytes()?.sha256().hex(),
    b_policy: fixture("release-b/trust-policy").read_bytes()?.sha256().hex(),
    c_bundle: fixture("release-c/ca-certificates.crt").read_bytes()?.sha256().hex(),
    c_policy: fixture("release-c/trust-policy").read_bytes()?.sha256().hex(),
  }
}

proc release_issued(name: Str) -> Result[Int, Error] {
  let metadata = fixture(f"{name}/metadata").read_text()?
  metadata.split("\n")[2].split(" ")[1].parse_int_decimal()
}

proc barrier_dir(initramfs: Path) -> Path {
  fp"{initramfs}.barrier"
}

proc barrier_root(initramfs: Path) [fs, env, error] -> Result[Path, Error] {
  let configured = (e"LAPUTA_FC_BARRIER_STORE" ?? "").trim()
  guard configured != "" else {
    return fp"{initramfs}.barrier-store"
  }

  path.absolute(fp"{configured}")?
}

proc barrier_durable() [env, error] -> Result[Bool, Error] {
  (e"LAPUTA_FC_BARRIER_STORE" ?? "").trim() != ""
}

proc barrier_keep() [env, error] -> Result[Int, Error] {
  let keep = (e"LAPUTA_FC_BARRIER_KEEP" ?? f"{BARRIER_KEEP_DEFAULT}").trim().parse_int_decimal()?
  guard keep >= 1 else {
    return Err(BarrierConfigError.InvalidKeep(value: keep))
  }

  keep
}

proc barrier_inputs(kernel: Path, initramfs: Path, memory_mib: Int) [fs, process, env, error] -> Result[barrier_store.BarrierInputs, Error] {
  {
    firecracker: firecracker.firecracker_binary_sha256()?,
    kernel: hash.digest_file(kernel, "sha256")?.hex(),
    initramfs: hash.digest_file(initramfs, "sha256")?.hex(),
    harness: barrier_store.barrier_files_digest([
      p"system/firecracker.xsh",
      p"tests/system/asterinas_trust_guest.xsh",
      p"tests/system/fixtures/asterinas_guest.xsh",
    ])?,
    memory_mib: memory_mib,
    host_cpu: barrier_store.barrier_host_cpu()?,
    host_kernel: barrier_store.barrier_host_kernel()?,
    kvm_params: barrier_store.barrier_kvm_params()?,
  }
}

proc build_barrier(kernel: Path, initramfs: Path, memory_mib: Int, stage: Path) [fs, process, env, net, io, time, error] {
  let source = firecracker.firecracker_launch_barrier({
    kernel: kernel,
    initramfs: initramfs,
    boot_args: ast.barrier_boot_args(),
    run_dir: fp"{initramfs}.barrier-source-{time.monotonic()?}",
    vcpu_count: 2,
    memory_mib: memory_mib,
    drive_mib: 64,
  })?
  defer firecracker.firecracker_stop(source)
  let _ = ast.wait_marker(source.process.serial_log, ast.BARRIER_READY_MARKER, 30000)?
  firecracker.firecracker_snapshot(source, fp"{stage}/state", fp"{stage}/memory")?
}

proc point_at_barrier(initramfs: Path, held: barrier_store.BarrierLease, hit: Bool, started: Int) [fs, time, error] -> Result[Barrier, Error] {
  barrier_dir(initramfs).remove()?
  barrier_dir(initramfs).symlink(to: held.dir)?
  {create_ms: (time.monotonic()? - started).float() / 1000000.0, hit: hit, key: held.key, lease: held}
}

proc ensure_barrier_in(root: Path, kernel: Path, initramfs: Path, memory_mib: Int, durable: Bool) [fs, process, env, net, io, time, error] -> Result[Barrier, Error] {
  let started = time.monotonic()?
  let wanted = barrier_inputs(kernel, initramfs, memory_mib)?
  if let held = barrier_store.barrier_lookup(root, wanted)? {
    return point_at_barrier(initramfs, held, true, started)
  }

  let stage = barrier_store.barrier_stage(root)?
  match build_barrier(kernel, initramfs, memory_mib, stage) {
    Ok(_) => {},
    Err(problem) => {
      stage.remove()?
      return Err(problem)
    },
  }
  let published = barrier_store.barrier_publish(root, stage, wanted, barrier_keep()?, durable: durable)?
  point_at_barrier(initramfs, published, false, started)
}

proc ensure_barrier(kernel: Path, initramfs: Path, memory_mib = 1024) [fs, process, env, net, io, time, error] -> Result[Barrier, Error] {
  ensure_barrier_in(barrier_root(initramfs)?, kernel, initramfs, memory_mib, barrier_durable()?)
}

proc release_barrier(barrier: Barrier?) [fs, error] {
  if let held = barrier {
    barrier_store.barrier_release(held.lease)?
  }
}

proc restore_barrier(initramfs: Path, run_dir: Path, disk: Path) [fs, process, env, net, io, time, error] -> Result[firecracker.FirecrackerRestored, Error] {
  let barrier = barrier_dir(initramfs)
  match firecracker.firecracker_restore(run_dir, fp"{barrier}/state", fp"{barrier}/memory", disk) {
    Ok(restored) => restored,
    Err(problem) => {
      let entry = barrier.readlink()?
      barrier_store.barrier_evict(entry.parent(), entry.name())?
      return Err(problem)
    },
  }
}

proc launch_guest(ctx: TestContext, name: Str, kernel: Path, initramfs: Path, store: Path, mode: Str) [fs, process, env, net, io, time, error] -> Result[GuestBoot, Error] {
  let dir = test.temp_dir(ctx, name)?
  let log = fp"{dir}/serial.log"
  let backend = ast.guest_backend()?
  if backend == .FirecrackerRestore {
    let seed = ast.host_entropy(32)?
    let restored = restore_barrier(initramfs, dir, store)?
    let sent = firecracker.firecracker_send(restored.session, f"RUN {mode} {seed.base64()}")
    match sent {
      Ok(_) => {},
      Err(problem) => {
        firecracker.firecracker_stop(restored.session)
        return Err(problem)
      },
    }
    unix.close_fd(restored.session.input_fd)?
    return {pid: restored.session.process.pid, log: restored.session.process.serial_log}
  }

  if backend == .Firecracker {
    let boot = firecracker.firecracker_launch({
      kernel: kernel,
      initramfs: initramfs,
      disk: store,
      boot_args: ast.mode_boot_args(mode),
      run_dir: dir,
      vcpu_count: 2,
      memory_mib: 1024,
    })?
    return {pid: boot.pid, log: boot.serial_log}
  }

  test.skip("Asterinas consumer proofs run with LAPUTA_VM_BACKEND=firecracker or firecracker-restore")
  {pid: 0, log: log}
}

proc marker_boot(ctx: TestContext, name: Str, kernel: Path, initramfs: Path, store: Path, mode: Str, marker: Str) [fs, process, env, net, io, time, error] -> Result[GuestBoot, Error] {
  let boot = launch_guest(ctx, name, kernel, initramfs, store, mode)?
  let _ = ast.wait_marker(boot.log, marker, 30000)?
  boot
}

test asterinas_persistent_barrier_is_reused_until_an_input_changes [fs, process, env, net, io, time, error] { |ctx|
  restore_backend_or_skip()?
  guard p"/dev/kvm".exists() else {
    test.skip("Asterinas consumer proof needs KVM")
    return
  }
  let files = ast.guest_files()?
  guard files != null else {
    test.skip("Asterinas consumer proof needs the Asterinas kernel and initramfs (LAPUTA_ASTERINAS_KERNEL, LAPUTA_ASTERINAS_INITRAMFS)")
    return
  }
  let guest = files?
  for tool in ["mke2fs", "cpio", "gzip"] {
    let _ = guest_tool_or_skip(tool)?
  }
  let initramfs = ast.build_initramfs(ctx, "asterinas-persistent-a")?
  let work_b = test.temp_dir(ctx, name: "asterinas-persistent-b")?
  let same = fp"{work_b}/initramfs.cpio.gz"
  initramfs.copy(to: same, overwrite: true)?
  let work_c = test.temp_dir(ctx, name: "asterinas-persistent-c")?
  let other = fp"{work_c}/initramfs.cpio.gz"
  ast.variant_initramfs(initramfs, other)?
  let work = test.temp_dir(ctx, name: "asterinas-persistent-disks")?
  let base = fp"{work}/base.ext2"
  ast.make_store_disk(base)?
  let root = test.temp_dir(ctx, name: "asterinas-persistent-store")?

  let built = ensure_barrier_in(root, guest.kernel, initramfs, 1024, true)?
  assert !built.hit, "an empty store offered a snapshot"
  barrier_store.barrier_release(built.lease)?
  let reused = ensure_barrier_in(root, guest.kernel, initramfs, 1024, true)?
  defer barrier_store.barrier_release(reused.lease)
  assert reused.hit and reused.key == built.key, "the same inputs did not reuse the stored snapshot"
  assert reused.create_ms < built.create_ms, "a hit took as long as a build"

  let disk = fp"{work}/run.ext2"
  base.copy(to: disk, overwrite: true)?
  let boot = launch_guest(ctx, "asterinas-persistent-run", guest.kernel, initramfs, disk, "witness")?
  defer ast.stop_guest(boot.pid)
  let log = ast.wait_marker(boot.log, ast.CUT_WITNESS_MARKER, 30000)?
  assert ast.line_field(log, "WITNESS", "store").byte_len() == 64, "a guest restored from the stored snapshot did not run its phase"

  let shaped = ensure_barrier_in(root, guest.kernel, initramfs, 512, true)?
  assert !shaped.hit and shaped.key != built.key, "a different guest memory reused the stored snapshot"
  barrier_store.barrier_release(shaped.lease)?
  let again = ensure_barrier_in(root, guest.kernel, same, 1024, true)?
  assert again.hit and again.key == built.key, "an initramfs with the same bytes did not reuse the stored snapshot"
  barrier_store.barrier_release(again.lease)?
  let changed = ensure_barrier_in(root, guest.kernel, other, 1024, true)?
  assert !changed.hit and changed.key != built.key, "a different initramfs reused the stored snapshot"
  barrier_store.barrier_release(changed.lease)?
  assert fp"{root}/{built.key}/memory".exists()?, "building other snapshots removed the first"

  let spoiled = ensure_barrier_in(root, guest.kernel, initramfs, 1024, true)?
  assert spoiled.hit, "the stored snapshot was not offered again"
  fp"{spoiled.lease.dir}/state".chmod(0o644)?
  fp"{spoiled.lease.dir}/state".write(bytes.from_text("not a snapshot"))?
  base.copy(to: disk, overwrite: true)?
  match restore_barrier(initramfs, fp"{work}/spoiled-run", disk) {
    Ok(restored) => {
      firecracker.firecracker_stop(restored.session)
      assert false, "a snapshot that is not one was restored"
    },
    Err(_) => {},
  }
  assert !spoiled.lease.dir.exists()?, "a snapshot that failed to restore stayed in the store"
  barrier_store.barrier_release(spoiled.lease)?
  let rebuilt = ensure_barrier_in(root, guest.kernel, initramfs, 1024, true)?
  defer barrier_store.barrier_release(rebuilt.lease)
  assert !rebuilt.hit and rebuilt.key == built.key, "the evicted snapshot was not built again"
}

test asterinas_power_cut_at_every_journal_fsync_recovers_forward [fs, process, env, net, io, time, error] { |ctx|
  guard p"/dev/kvm".exists() else {
    test.skip("Asterinas consumer proof needs KVM")
    return
  }
  let files = ast.guest_files()?
  guard files != null else {
    test.skip("Asterinas consumer proof needs the Asterinas kernel and initramfs (LAPUTA_ASTERINAS_KERNEL, LAPUTA_ASTERINAS_INITRAMFS)")
    return
  }
  let guest = files?
  let _ = guest_tool_or_skip("mke2fs")?
  let digests = expected_digests()?
  let issued = release_issued("release-c")?
  let initramfs = ast.build_initramfs(ctx, "asterinas-trust-work")?
  let work = initramfs.parent()?
  let base = fp"{work}/base.ext2"
  ast.make_store_disk(base)?
  var barrier: Barrier? = null
  if ast.guest_backend()? == .FirecrackerRestore {
    barrier = ensure_barrier(guest.kernel, initramfs)?
  }
  defer release_barrier(barrier)

  let prepared = marker_boot(ctx, "asterinas-trust-prepare", guest.kernel, initramfs, base, "prepare", "PREPARE_OK generation=2")?
  ast.wait_for_exit(prepared.pid, 50)
  ast.stop_guest(prepared.pid)
  assert "LAPUTA_ASTERINAS_TRUST FAIL" not in prepared.log.read_text()?

  for phase in ["staged", "committed", "activated", "persisted"] {
    let store = fp"{work}/cut-{phase}.ext2"
    base.copy(to: store, overwrite: true)?
    let cut = marker_boot(ctx, f"asterinas-trust-cut-{phase}", guest.kernel, initramfs, store, phase, f"CUT {phase}")?
    assert f"CUT {phase}" in cut.log.read_text()?
    ast.stop_guest(cut.pid)
    ast.wait_for_exit(cut.pid, 30)
    assert "LAPUTA_ASTERINAS_TRUST FAIL" not in cut.log.read_text()?

    let recovered = marker_boot(ctx, f"asterinas-trust-recover-{phase}", guest.kernel, initramfs, store, "recover", "RECOVER_OK")?
    ast.wait_for_exit(recovered.pid, 50)
    ast.stop_guest(recovered.pid)
    let final = recovered.log.read_text()?
    assert "RECOVER_OK before=" in final
    assert f"generation=3 bundle={digests.c_bundle} policy={digests.c_policy} floor={issued}" in final
    assert "LAPUTA_ASTERINAS_TRUST FAIL" not in final
  }
}

test asterinas_restores_share_no_writable_state_or_identity [fs, process, env, net, io, time, error] { |ctx|
  restore_backend_or_skip()?
  guard p"/dev/kvm".exists() else {
    test.skip("Asterinas consumer proof needs KVM")
    return
  }
  let files = ast.guest_files()?
  guard files != null else {
    test.skip("Asterinas consumer proof needs the Asterinas kernel and initramfs (LAPUTA_ASTERINAS_KERNEL, LAPUTA_ASTERINAS_INITRAMFS)")
    return
  }
  let guest = files?
  let _ = guest_tool_or_skip("mke2fs")?
  let initramfs = ast.build_initramfs(ctx, "asterinas-isolation-work")?
  let disks = test.temp_dir(ctx, name: "asterinas-isolation-disks")?
  let base = fp"{disks}/base.ext2"
  ast.make_store_disk(base)?
  let disk_a = fp"{disks}/run-a.ext2"
  let disk_b = fp"{disks}/run-b.ext2"
  base.copy(to: disk_a, overwrite: true)?
  base.copy(to: disk_b, overwrite: true)?
  let leased = ensure_barrier(guest.kernel, initramfs)?
  defer release_barrier(leased)
  let barrier = barrier_dir(initramfs)
  let barrier_files = ["state", "memory", "inputs.txt"]
  var inputs = []
  for name in barrier_files {
    inputs += [ast.file_sha256(fp"{barrier}/{name}")?]
  }
  let base_digest = ast.file_sha256(base)?

  let a = launch_guest(ctx, "asterinas-isolation-a", guest.kernel, initramfs, disk_a, "witness")?
  defer ast.stop_guest(a.pid)
  let b = launch_guest(ctx, "asterinas-isolation-b", guest.kernel, initramfs, disk_b, "witness")?
  defer ast.stop_guest(b.pid)
  assert ast.guest_alive(a.pid)? and ast.guest_alive(b.pid)?, "both restored guests must be alive at once"
  let log_a = ast.wait_marker(a.log, ast.CUT_WITNESS_MARKER, 30000)?
  let log_b = ast.wait_marker(b.log, ast.CUT_WITNESS_MARKER, 30000)?
  assert "LAPUTA_ASTERINAS_TRUST FAIL" not in log_a and "LAPUTA_ASTERINAS_TRUST FAIL" not in log_b

  let machine_a = ast.line_field(log_a, "IDENT", "machine_id")
  let machine_b = ast.line_field(log_b, "IDENT", "machine_id")
  assert machine_a.byte_len() == 32 and machine_b.byte_len() == 32
  assert machine_a != machine_b, "restores from one snapshot got one machine-id"
  assert ast.line_field(log_a, "IDENT", "rng") != ast.line_field(log_b, "IDENT", "rng"), "restores from one snapshot drew one random stream"

  let store_a = ast.line_field(log_a, "WITNESS", "store")
  let store_b = ast.line_field(log_b, "WITNESS", "store")
  let memory_a = ast.line_field(log_a, "WITNESS", "memory")
  let memory_b = ast.line_field(log_b, "WITNESS", "memory")
  assert store_a.byte_len() == 64 and store_b.byte_len() == 64 and store_a != store_b, "each restore must see only its own token on its disk"
  assert memory_a == f"run-token-{store_a}" and memory_b == f"run-token-{store_b}", "each restore must see only its own token in guest memory"

  ast.stop_guest(a.pid)
  ast.stop_guest(b.pid)
  ast.wait_for_exit(a.pid, 30)
  ast.wait_for_exit(b.pid, 30)
  let raw_a = disk_a.read_bytes()?
  let raw_b = disk_b.read_bytes()?
  assert bytes.from_text(store_a) in raw_a and bytes.from_text(store_b) not in raw_a, "disk A does not hold exactly its own token"
  assert bytes.from_text(store_b) in raw_b and bytes.from_text(store_a) not in raw_b, "disk B does not hold exactly its own token"
  assert ast.file_sha256(disk_a)? != ast.file_sha256(disk_b)?
  assert ast.file_sha256(base)? == base_digest, "the base disk changed"
  for i in range(barrier_files.len()) {
    assert ast.file_sha256(fp"{barrier}/{barrier_files[i]}")? == inputs[i], f"the barrier {barrier_files[i]} changed"
  }
}
