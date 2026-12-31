##! Firecracker parent-death witness for the Asterinas guest.
##! Boots the pinned Asterinas PVH kernel and a staged initramfs through
##! system/firecracker.xsh, kills the harness that launched it, and proves no
##! Firecracker process from that run survives.

use tests.system.fixtures.asterinas_guest as ast

proc need_guest() [fs, env, error] -> Result[ast.GuestFiles?, Error] {
  return Ok(null) unless p"/dev/kvm".exists()
  ast.guest_files()
}

test asterinas_guest_dies_when_harness_is_killed [fs, process, env, time, error] { |ctx|
  let files = need_guest()?
  guard files != null else {
    test.skip("Firecracker witness needs KVM and the Asterinas kernel and initramfs (LAPUTA_ASTERINAS_KERNEL, LAPUTA_ASTERINAS_INITRAMFS)")
    return
  }
  let guest = files?
  let initramfs = ast.build_initramfs(ctx, "asterinas-parent-death-root")?
  let harness_dir = test.temp_dir(ctx, name: "asterinas-parent-death-harness")?
  let disk = fp"{harness_dir}/disk.raw"
  disk.write(bytes.zero(1048576)?)?
  let run_dir = fp"{harness_dir}/run"
  let pid_file = fp"{harness_dir}/firecracker.pid"
  let harness_log = fp"{harness_dir}/harness.log"
  let harness_err = fp"{harness_dir}/harness.err"
  let script = p"tests/system/fixtures/asterinas-parent-death-harness.xsh".resolve()?
  let argv = [
    ctx.xsh_bin.display(),
    script.display(),
    guest.kernel.display(),
    initramfs.display(),
    disk.display(),
    run_dir.display(),
    pid_file.display(),
  ]
  let harness = process.spawn(process.command_argv(
    ctx.xsh_bin,
    argv,
    harness_dir,
    stdout: harness_log,
    stderr: harness_err,
  ))?

  var fc_pid = 0
  var waited = 0
  while waited < 10000 {
    if pid_file.exists() {
      fc_pid = pid_file.read_text()?.trim() as Int
      break
    }
    time.sleep(20ms)
    waited += 20
  }
  assert fc_pid > 0, f"harness did not boot Firecracker: {harness_err.read_text()?}"
  var serial = ""
  while waited < 15000 {
    if fp"{run_dir}/serial.log".exists() {
      serial = fp"{run_dir}/serial.log".read_text()?
      guard "LAPUTA_ASTERINAS_TRUST BARRIER_READY" not in serial else { break }
    }
    time.sleep(10ms)
    waited += 10
  }
  assert "LAPUTA_ASTERINAS_TRUST BARRIER_READY" in serial, f"Firecracker guest did not reach its barrier: {serial}"
  var firecracker_alive = false
  for entry in process.list()? {
    if entry.pid == fc_pid and entry.status != "Z" {
      firecracker_alive = true
    }
  }
  assert firecracker_alive, f"expected Firecracker process {fc_pid} before harness kill"

  process.kill(harness.pid, "KILL")
  var gone = false
  var elapsed = 0
  while elapsed < 5000 {
    var survivor = false
    for entry in process.list()? {
      continue when entry.status == "Z"
      if entry.pid == fc_pid or (run_dir.display() in entry.argv and entry.pid != process.current_pid()?) {
        survivor = true
      }
    }
    if !survivor {
      gone = true
      break
    }
    time.sleep(20ms)
    elapsed += 20
  }
  assert gone, f"Firecracker process {fc_pid} survived the harness kill"
}
