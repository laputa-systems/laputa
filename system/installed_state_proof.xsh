##! Host proof that an installed disk keeps its state across a restart and stops in rescue when that state is damaged.
use system.installed_boot
use system.installer_disk
use system.installer_proof
use system.qemu
use vmlib.vm

const state_partition_index = 5
const damaged_bytes = 1MiB
const rescue_shell_seconds = 60
const failure_marker = "LAPUTA_STATE_PROOF_FAILED"
const rescue_marker = "LAPUTA_STATE_RESCUE"
const shutdown_marker = "LAPUTA_SHUTDOWN_NOTICE"
const recovery_line = "recovering journal"
const clean_line = "LAPUTA_STATE: clean,"

## The raw installed disk under test and how to boot it.
export type InstalledStateRequest = {plan: installed_boot.InstalledBootPlan, disk: Path}

## Milliseconds from power-on to each proved point.
export type InstalledStateTiming = {ready_ms: Int, restarted_ms: Int, rescue_ms: Int}

proc prove_restart(request: InstalledStateRequest, overlay: Path) -> Result[List[Int], Error] {
  let token = random.bytes(8)?.hex()
  let proof = request.plan.profile.proof
  let failures = [@qemu.profile_failure_markers(request.plan.profile), failure_marker, rescue_marker]

  let first = installed_boot.start_boot(request.plan, "first", overlay, qemu.Qcow2Overlay, [f"LAPUTA_STATE_PROOF_WRITE={token}"])?
  defer vm.stop(first.guest)
  let _ = installed_boot.await_marker(first, f"LAPUTA_STATE_PROOF_WRITTEN {token}", failures)?
  let ready_ms = installed_boot.await_marker(first, proof.ready_marker, failures)?
  if request.plan.profile.development {
    vm.stop(first.guest)
  } else {
    let status = vm.wait_exit(first.guest, first.deadline)?
    guard status.ok else { return Err(installed_boot.fail_boot(first, "QEMU failed as the guest rebooted")) }
    guard shutdown_marker not in installed_boot.boot_console(first)? else {
      return Err(installed_boot.fail_boot(first, "the shutdown left something behind"))
    }
  }

  let second = installed_boot.start_boot(request.plan, "second", overlay, qemu.Qcow2Overlay, [f"LAPUTA_STATE_PROOF_CHECK={token}"])?
  defer vm.stop(second.guest)
  let _ = installed_boot.await_marker(second, f"LAPUTA_STATE_PROOF_FOUND {token}", failures)?
  if ! request.plan.profile.development {
    let console = installed_boot.boot_console(second)?
    guard clean_line in console and recovery_line not in console else {
      return Err(installed_boot.fail_boot(second, "the state filesystem was not unmounted by the reboot"))
    }
  }
  let restarted_ms = installed_boot.await_marker(second, if request.plan.profile.development { proof.ready_marker } else { proof.success_marker }, failures)?
  [ready_ms, restarted_ms]
}

# Zero the start of the state partition, boot, and use the rescue shell. The disk gets its bytes back afterwards.
proc prove_rescue(request: InstalledStateRequest) -> Result[Int, Error] {
  let offset = installer_proof.partition_start(request.disk, state_partition_index)?
  let saved = bytes.read_at(request.disk, offset, damaged_bytes)?
  defer {
    let _ = bytes.write_at(request.disk, offset, saved, create: false)
  }
  let _ = bytes.zero_at(request.disk, offset, damaged_bytes)?

  let boot = installed_boot.start_boot(request.plan, "rescue", request.disk, qemu.SnapshotRaw, [])?
  defer vm.stop(boot.guest)
  let failures = [@qemu.profile_failure_markers(request.plan.profile), request.plan.profile.proof.ready_marker, "LAPUTA_STATE_MOUNTED"]
  let rescue_ms = installed_boot.await_marker(boot, rescue_marker, failures)?
  time.sleep(2s)
  let shell = {...boot, deadline: time.monotonic()? + rescue_shell_seconds * 1000000000}
  vm.console_send(boot.socket, "print f\"rescue-shell-{40 + 2}\"\r")
  let _ = installed_boot.await_marker(shell, "rescue-shell-42", failures)?
  vm.console_send(boot.socket, "exit\r")
  if vm.wait_exit(boot.guest, shell.deadline) is Err(_) {
    return Err(installed_boot.fail_boot(boot, "leaving the rescue shell did not reboot the machine"))
  }
  rescue_ms
}

## Write a token into every state tree on one boot of the installed disk and find it on the next, then boot with the start of the state partition zeroed and use the rescue shell. A maintained guest reboots itself between the two boots, and must leave a clean state filesystem although a user's process holds a file on it; a development guest loses power.
export proc prove_installed_state(request: InstalledStateRequest) [fs, process, net, env, time, error] -> Result[InstalledStateTiming, Error] {
  request.plan.work.remove()
  request.plan.work.mkdir(parents: true)
  let base = fp"{request.plan.work}/base.qcow2"
  let overlay = fp"{request.plan.work}/disk.qcow2"
  installer_disk.installer_disk_qcow2_from_raw(request.disk, base)
  vm.overlay(base, overlay)
  let boots = prove_restart(request, overlay)?
  let rescue_ms = prove_rescue(request)?
  overlay.remove()
  base.remove()
  InstalledStateTiming(ready_ms: boots[0], restarted_ms: boots[1], rescue_ms:)
}
