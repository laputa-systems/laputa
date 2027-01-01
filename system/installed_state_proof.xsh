##! Host proof that an installed disk keeps its state across a restart and stops in a rescue shell that can repair it when that state is damaged.
use system.image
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
const clone_marker = "LAPUTA_STATE_PROOF_CLONED uid="
const rescue_marker = "LAPUTA_STATE_RESCUE"
const shutdown_marker = "LAPUTA_SHUTDOWN_NOTICE"

## The raw installed disk under test, how to boot it, and the repository, work directory and architecture whose installer root holds the packaged xfs_repair.
export type InstalledStateRequest = {plan: installed_boot.InstalledBootPlan, disk: Path, root: Path, work: Path, arch: Str}

## Milliseconds from power-on to each proved point.
export type InstalledStateTiming = {ready_ms: Int, restarted_ms: Int, rescue_ms: Int}

proc prove_restart(request: InstalledStateRequest, overlay: Path) -> Result[List[Int], Error] {
  let token = random.bytes(8)?.hex()
  let proof = request.plan.profile.proof
  let failures = [@qemu.profile_failure_markers(request.plan.profile), failure_marker, rescue_marker]

  let first = installed_boot.start_boot(request.plan, "first", overlay, qemu.Qcow2Overlay, [f"LAPUTA_STATE_PROOF_WRITE={token}"])?
  defer vm.stop(first.guest)
  let _ = installed_boot.await_marker(first, f"LAPUTA_STATE_PROOF_WRITTEN {token}", failures)?
  let console = installed_boot.boot_console(first)?
  guard clone_marker in console and f"{clone_marker}0 " not in console else { return Err(installed_boot.fail_boot(first, "no reflink copy by the unprivileged user")) }
  let ready_ms = installed_boot.await_marker(first, proof.ready_marker, failures)?
  if request.plan.profile.development {
    vm.stop(first.guest)
  } else {
    let status = vm.wait_exit(first.guest, first.deadline)?
    guard status.ok else { return Err(installed_boot.fail_boot(first, "QEMU failed as the guest rebooted")) }
    guard shutdown_marker not in installed_boot.boot_console(first)? else {
      return Err(installed_boot.fail_boot(first, "the shutdown left something behind"))
    }
    installer_proof.check_state_clean(request.root, request.work, request.arch, request.disk, overlay, "qcow2", "the reboot did not unmount the state filesystem")
  }

  let second = installed_boot.start_boot(request.plan, "second", overlay, qemu.Qcow2Overlay, [f"LAPUTA_STATE_PROOF_CHECK={token}"])?
  defer vm.stop(second.guest)
  let _ = installed_boot.await_marker(second, f"LAPUTA_STATE_PROOF_FOUND {token}", failures)?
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

## A state filesystem's validated on-disk geometry. Offsets are relative to the partition.
export type RecoveryGeometry = {sector: Int, log_offset: Int, log_length: Int}

## Independently damaged regions in a disposable copy of the state filesystem.
export enum RecoveryFault { PrimarySuperblock, AllocationGroupInode, InternalLog }

## Decode the XFS disk superblock. All integers in XFS metadata are big endian.
export proc recovery_geometry(header: Bytes, partition_bytes: Int) [error] -> Result[RecoveryGeometry, Error] {
  guard header.len() >= 512 and header[0..4] == bytes.from_text("XFSB") else { fail "invalid XFS superblock" }
  let block = bytes.unpack_be(header, 4, 4)?
  let blocks = bytes.unpack_be(header, 8, 8)?
  let logstart = bytes.unpack_be(header, 8, 48)?
  let agblocks = bytes.unpack_be(header, 4, 84)?
  let agcount = bytes.unpack_be(header, 4, 88)?
  let logblocks = bytes.unpack_be(header, 4, 96)?
  let sector = bytes.unpack_be(header, 2, 102)?
  let blocklog = bytes.unpack_be(header, 1, 120)?
  let sectorlog = bytes.unpack_be(header, 1, 121)?
  let agblklog = bytes.unpack_be(header, 1, 124)?
  guard sector >= 512 and sector <= 32768 and block >= sector and block <= 65536 else { fail "invalid XFS sector or block size" }
  var expected_sector = 1
  var expected_block = 1
  guard sectorlog <= 15 and blocklog <= 16 else { fail "invalid XFS block logarithm" }
  for _ in range(sectorlog) { expected_sector *= 2 }
  for _ in range(blocklog) { expected_block *= 2 }
  guard sector == expected_sector and block == expected_block else { fail "inconsistent XFS block logarithm" }
  guard blocks > 0 and blocks <= partition_bytes / block and agblocks > 0 and agcount >= 2 else { fail "invalid XFS allocation groups" }
  guard agcount == (blocks - 1) / agblocks + 1 and agblklog > 0 and agblklog <= 32 else { fail "inconsistent XFS allocation groups" }
  var agspan = 1
  for _ in range(agblklog) { agspan *= 2 }
  guard agblocks <= agspan and agblocks > agspan / 2 else { fail "invalid XFS allocation group logarithm" }
  let agno = logstart / agspan
  let agbno = logstart % agspan
  guard logstart > 0 and agno < agcount and agbno < agblocks and logblocks > 0 and logblocks <= agblocks - agbno else { fail "invalid internal XFS log" }
  let physical = agno * agblocks + agbno
  guard physical < blocks and logblocks <= blocks - physical and agbno * block >= 3 * sector else { fail "XFS log lies outside its allocation group" }
  RecoveryGeometry(sector:, log_offset: physical * block, log_length: logblocks * block)
}

## A byte range relative to the state partition.
export type RecoveryRange = {offset: Int, length: Int}

## Byte range to damage, relative to the start of the state partition.
export pure recovery_fault_range(geometry: RecoveryGeometry, fault: RecoveryFault) -> RecoveryRange {
  match fault {
    PrimarySuperblock => {offset: 0, length: geometry.sector}
    AllocationGroupInode => {offset: 2 * geometry.sector, length: geometry.sector}
    InternalLog => {offset: geometry.log_offset, length: geometry.log_length}
  }
}

## Run the opt-in Workstation recovery drill on overlays of a CI-installed raw disk.
export proc prove_installed_recovery(request: InstalledStateRequest) [fs, process, net, env, time, error] -> Result[Unit, Error] {
  let source = request.disk.resolve()?
  let metadata = source.metadata()?
  guard metadata.kind == "file" else { fail "the installed input must be a regular raw file" }
  guard request.plan.profile.name == "qemu-workstation" and request.plan.proof_disk != null else { fail "recovery requires the Workstation CI proof disk" }
  let gpt = bytes.read_at(source, 512, 512)?
  guard gpt[..8] == b"EFI PART" and bytes.unpack_le(gpt, 8, 72)? == 2 and bytes.unpack_le(gpt, 4, 80)? >= state_partition_index and bytes.unpack_le(gpt, 4, 84)? == 128 else { fail "expected the installer's GPT layout" }
  let entry = bytes.read_at(source, 2 * 512 + (state_partition_index - 1) * 128, 128)?
  let start = bytes.unpack_le(entry, 8, 32)?
  let end = bytes.unpack_le(entry, 8, 40)?
  guard start >= 34 and end >= start and end < metadata.size / 512 else { fail "invalid state extent" }
  let state = image.image_gpt_entry(image.image_linux_partition_type_guid()?, entry[16..32], start, end, "LAPUTA_STATE")?
  guard entry == state else { fail "expected the installed state partition" }
  let offset = start * 512
  let length = (end - start + 1) * 512
  let geometry = recovery_geometry(bytes.read_at(source, offset, 512)?, length)?
  guard bytes.read_at(source, offset + 2 * geometry.sector, 4)? == b"XAGI" else { fail "invalid XFS allocation group inode header" }
  let work = fs.temp_sibling(fp"{request.plan.work}/recovery")?
  work.mkdir(parents: false)
  let plan = {...request.plan, work}
  let baseline = fp"{work}/baseline.qcow2"
  let created = run.capture --text qemu-img create -f qcow2 -F raw -b $source $baseline
  guard created.status.ok else { fail f"cannot create recovery baseline: {created.stderr}" }
  let proof = request.plan.proof_disk?
  let setup_plan = {...plan, kernel_boot: qemu.DirectKernel, root_words: ["root=PARTLABEL=LAPUTA_ROOT"], proof_disk: {...proof, init: "/usr/bin/xsh /usr/lib/xsh/core/poweroff --force"}}
  let setup = installed_boot.start_boot(setup_plan, "setup", baseline, .Qcow2Overlay, [])?
  defer vm.stop(setup.guest)
  let _ = installed_boot.await_marker(setup, "reboot: Power down", ["Kernel panic", "err: "])?
  let setup_status = vm.wait_exit(setup.guest, setup.deadline)?
  guard setup_status.ok else { fail f"Workstation proof setup exited with {setup_status.shell_code()?}" }
  let token = random.bytes(8)?.hex()
  let failures = [@qemu.profile_failure_markers(plan.profile), failure_marker, rescue_marker]
  let seed = installed_boot.start_boot({...plan, proof_disk: null}, "seed", baseline, .Qcow2Overlay, [f"LAPUTA_STATE_PROOF_WRITE={token}", f"LAPUTA_WORKSTATION_STATE=write-{token}"])?
  defer vm.stop(seed.guest)
  let _ = installed_boot.await_marker(seed, f"LAPUTA_STATE_PROOF_WRITTEN {token}", failures)?
  let _ = installed_boot.await_marker(seed, plan.profile.proof.success_marker, failures)?
  let status = vm.wait_exit(seed.guest, seed.deadline)?
  let seed_console = installed_boot.boot_console(seed)?
  guard f"LAPUTA_WORKSTATION_STATE_OK terminal {token}" in seed_console else { fail "the seed guest did not write desktop state" }
  guard status.ok and "reboot: Restarting system" in seed_console and shutdown_marker not in seed_console else { fail "the seed guest did not reboot cleanly" }
  for fault in [PrimarySuperblock, AllocationGroupInode, InternalLog] {
    let name = match fault {
      PrimarySuperblock => "superblock"
      AllocationGroupInode => "agi"
      InternalLog => "log"
    }
    let disk = fp"{work}/{name}.qcow2"
    vm.overlay(baseline, disk)
    let variables = installed_boot.variable_store(baseline)
    installer_disk.installer_disk_copy_vars(variables, installed_boot.variable_store(disk)) when variables.exists()
    let range = recovery_fault_range(geometry, fault)
    let region = f"{offset + range.offset} {range.length}"
    let damage = f"write -z {region}"
    let verify = f"read -P 0 {region}"
    let damaged = run.capture --text qemu-io -f qcow2 -c $damage -c $verify $disk
    guard damaged.status.ok else { fail f"cannot damage {name}: {damaged.stderr}" }
    let rescue = installed_boot.start_boot({...plan, proof_disk: null}, f"{name}-rescue", disk, .Qcow2Overlay, [])?
    defer vm.stop(rescue.guest)
    let rescue_failures = [@qemu.profile_failure_markers(plan.profile), plan.profile.proof.ready_marker, "LAPUTA_STATE_MOUNTED"]
    let _ = installed_boot.await_marker(rescue, rescue_marker, rescue_failures)?
    let _ = installed_boot.await_marker(rescue, "The state partition is not mounted.", rescue_failures)?
    let shell = {...rescue, deadline: time.monotonic()? + plan.timeout_seconds * 1000000000}
    await_rescue_shell(shell, rescue_failures)
    vm.console_send(rescue.socket, "p\"/run/recovery.xsh\".write(\"let result = run.status /usr/bin/xfs_repair -L /dev/vda5\\nprint f\\\"LAPUTA_REPAIR_RESULT {result.ok}\\\"\\n\")\r")
    vm.console_send(rescue.socket, "run /usr/bin/xsh /run/recovery.xsh\r")
    let _ = installed_boot.await_marker(shell, "LAPUTA_REPAIR_RESULT true", [@rescue_failures, "LAPUTA_REPAIR_RESULT false"])?
    vm.console_send(rescue.socket, "exit\r")
    let rebooted = vm.wait_exit(rescue.guest, shell.deadline)?
    guard rebooted.ok else { fail f"{name} rescue did not reboot" }
    let check = installed_boot.start_boot({...plan, proof_disk: null}, f"{name}-check", disk, .Qcow2Overlay, [f"LAPUTA_STATE_PROOF_CHECK={token}", f"LAPUTA_WORKSTATION_STATE=check-{token}"])?
    defer vm.stop(check.guest)
    let _ = installed_boot.await_marker(check, f"LAPUTA_STATE_PROOF_FOUND {token}", failures)?
    let _ = installed_boot.await_marker(check, plan.profile.proof.success_marker, failures)?
    let console = installed_boot.boot_console(check)?
    guard f"LAPUTA_WORKSTATION_STATE_OK terminal-kept {token}" in console else { fail f"{name} lost the desktop state" }
    let files = [line for line in console.lines() if line.starts_with("LAPUTA_STATE_PROOF_FILE ")]
    guard "LAPUTA_STATE_PROOF_FILE /etc/laputa-state-proof" in files and "LAPUTA_STATE_PROOF_FILE /var/lib/laputa/state-proof" in files and [line for line in files if line.starts_with("LAPUTA_STATE_PROOF_FILE /home/") and line.ends_with("/laputa-state-proof")].len() == 1 else { fail f"{name} did not verify every state tree" }
    let stopped = vm.wait_exit(check.guest, check.deadline)?
    let checked = installed_boot.boot_console(check)?
    guard stopped.ok and "reboot: Restarting system" in checked and shutdown_marker not in checked else { fail f"{name} verification did not reboot cleanly" }
    print f"LAPUTA_RECOVERY_OK {name}"
  }
}
