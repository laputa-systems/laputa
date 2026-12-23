##! Host proof that an installed disk keeps its state across a restart and stops in a rescue shell that can repair it when that state is damaged.
use system.installed_boot
use system.installer_disk
use system.installer_proof
use system.qemu
use vmlib.vm

const state_partition_index = 5
const superblock_magic_bytes = 4
const damaged_bytes = 508
const rescue_shell_seconds = 60
const failure_marker = "LAPUTA_STATE_PROOF_FAILED"
const clone_marker = "LAPUTA_STATE_PROOF_CLONED uid=1000 "
const rescue_marker = "LAPUTA_STATE_RESCUE"
const shutdown_marker = "LAPUTA_SHUTDOWN_NOTICE"
const recovery_line = "Starting recovery"
const clean_line = "Ending clean mount"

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
  guard clone_marker in installed_boot.boot_console(first)? else { return Err(installed_boot.fail_boot(first, "no reflink copy by the unprivileged user")) }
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

proc await_rescue_shell(boot: installed_boot.InstalledBoot, failures: List[Str]) {
  time.sleep(2s)
  vm.console_send(boot.socket, "print f\"rescue-shell-{40 + 2}\"\r")
  let _ = installed_boot.await_marker(boot, "rescue-shell-42", failures)?
}

# Damage the primary superblock of the state partition behind its magic, repair it from the rescue shell, and boot the repaired disk. The guest writes to an overlay, and the disk gets its bytes back afterwards.
proc prove_rescue(request: InstalledStateRequest) -> Result[Int, Error] {
  let offset = installer_proof.partition_start(request.disk, state_partition_index)? + superblock_magic_bytes
  let saved = bytes.read_at(request.disk, offset, damaged_bytes)?
  defer {
    let _ = bytes.write_at(request.disk, offset, saved, create: false)
  }
  let _ = bytes.zero_at(request.disk, offset, damaged_bytes)?
  let overlay = fp"{request.plan.work}/rescue.qcow2"
  let created = run.capture --text qemu-img create -f qcow2 -b request.disk.resolve()? -F raw $overlay
  guard created.status.ok else { fail f"qemu-img create failed: {created.stderr.trim()}" }
  defer overlay.remove()

  let boot = installed_boot.start_boot(request.plan, "rescue", overlay, qemu.Qcow2Overlay, [])?
  defer vm.stop(boot.guest)
  let markers = qemu.profile_failure_markers(request.plan.profile)
  let failures = [@markers, request.plan.profile.proof.ready_marker, "LAPUTA_STATE_MOUNTED"]
  let rescue_ms = installed_boot.await_marker(boot, rescue_marker, failures)?
  let shell = {...boot, deadline: time.monotonic()? + rescue_shell_seconds * 1000000000}
  await_rescue_shell(shell, failures)
  vm.console_send(boot.socket, f"run /usr/bin/xfs_repair /dev/vda{state_partition_index}\r")
  let _ = installed_boot.await_marker(shell, "\ndone", failures)?
  time.sleep(1s)
  vm.console_send(boot.socket, "exit\r")
  if vm.wait_exit(boot.guest, shell.deadline) is Err(_) {
    return Err(installed_boot.fail_boot(boot, "leaving the rescue shell did not reboot the machine"))
  }

  let repaired = installed_boot.start_boot(request.plan, "repaired", overlay, qemu.Qcow2Overlay, [])?
  defer vm.stop(repaired.guest)
  let _ = installed_boot.await_marker(repaired, request.plan.profile.proof.ready_marker, [@markers, rescue_marker])?
  rescue_ms
}

## Write a token into every state tree and clone a file as the unprivileged user on one boot of the installed disk and find it on the next, then damage its superblock, repair it from the rescue shell, and boot again. A maintained guest reboots itself between the two boots, and must leave a clean state filesystem although a user's process holds a file on it; a development guest loses power.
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
