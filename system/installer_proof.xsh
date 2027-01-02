##! Shared installer proof: build the CI media, install a blank disk, validate the media report, and check the built filesystem.
use installer.disk_layout
use installer.host
use installer.installation_profile
use installer.media_host
use installer.payload
use installer.phase
use seed.images
use seed.xsh_seed
use system.boot_next
use system.build as system_build
use system.build_store
use system.image
use system.installed_boot
use system.profile as system_profile
use system.qemu
use system.types
use vmlib.vm

error InstallerProofError = Failed(kind: Str, message: Str) | MediumReadError | TargetWriteError | TargetDisconnected | TargetPowerCut

const rejected_extra_word = "init=/laputa-rejected-extra"

const stub_dropped_word_line = "laputa stub: dropped an SMBIOS word that is not LAPUTA_NAME=value"

const LARGE_GROW_BYTES = 25769803776

const installer_shutdown_timeout_seconds = 20

pure ceil_div(value: Int, divisor: Int) -> Int {
  (value + divisor - 1) / divisor
}

proc env_int(name: Str, fallback: Int) -> Result[Int] {
  host.installer_env_value(name, f"{fallback}") as Int
}

proc ensure_dir(path_value: Path) {
  return when path_value.exists()

  path_value.mkdir(parents: true)
}

proc ensure_file(path_value: Path, kind: Str) {
  return when path_value.exists()

  return Err(InstallerProofError.Failed(kind: kind, message: f"missing {path_value}"))
}

proc print_log_tail(log: Path, lines: Int) {
  guard log.exists() else {
    return
  }

  match log.read_text() {
    Ok(text) => {
      let all = text.replace("\r", with: "").lines()
      let kept = if all.len() <= lines { all } else { all[all.len() - lines..] }
      print f"--- {log} tail ---"
      print kept.join("\n")
    }
    Err(_) => {
      print f"--- {log} (unreadable) ---"
    }
  }
}

proc print_failure_logs(console_log: Path, qemu_log: Path) {
  print_log_tail(console_log, 120)
  print_log_tail(qemu_log, 120)
}

pure qemu_memory(arch: Str) -> Str {
  return "512M" when arch == "x86_64"

  "256M"
}

## The first-boot document the proof media carry: one for a profile whose services or drills need an operator, and none for Tinyland, whose overlay has its own user.
export pure proof_first_boot(root: Path, profile: types.SystemProfile) -> Path? {
  if profile.development and profile.name != "qemu-developer" { null } else { fp"{root}/tests/integration/fixtures/first-boot.document" }
}

proc clean_build_state(work: Path) {
  for name in ["rootfs-installer", "rootfs-tools", "packages"] {
    fp"{work}/{name}".remove()
  }
}

## Build the CI installer ISO and kernel for MEDIA_PROFILE (a profile name or combined) from the current profile bundle.
export proc installer_proof_build(
  root: Path,
  arch: Str,
  work: Path,
  installer_iso: Path,
  installer_kernel: Path,
  media_profile: Str,
  xsh: Path,
  first_boot: Path?,
) [fs, process, env, error] {
  let kernel_source = host.installer_env_value("LAPUTA_INSTALLER_KERNEL_SOURCE", "")
  let outputs = system_build.outputs(fp"{root}/target/laputa/{media_profile}")
  let lease = build_store.lease_path(outputs.disk)?
  defer {
    if let held = lease {
      let _ = build_store.release_build(held)
    }
  }
  ensure_dir(work)
  clean_build_state(work)

  let build_env = host.installer_build_environment(
    purpose: host.installer_qemu_proof_build_purpose(),
    xsh:,
    root:,
    work:,
    installer_iso:,
    installer_kernel:,
    profile: media_profile,
    kernel_source: if kernel_source == "" { null } else { kernel_source },
    first_boot:,
  )

  host.installer_run_argv(xsh, ["xsh", fp"{root}/build-installer-common.xsh".display(), "--", arch], root, build_env)
}

## Inputs for one shared installer proof run.
export type InstallerProofRequest = {
  root: Path,
  arch: Str,
  media_profile: Str,
  profile_choice: installation_profile.InstallerProfile?,
  profile: types.SystemProfile,
  outputs: system_build.ProfileOutputs,
  work: Path,
  installer_iso: Path,
  installer_kernel: Path,
  target_image: Path,
  installer_log: Path,
  installer_qemu_log: Path,
  xsh: Path,
  timeout_seconds: Int,
  growth_mib: Int,
}

## Installer topology for the normal control or offline USB-to-AHCI proof.
export enum InstallerTopology { VirtioControl, UsbSata }

## The target partition whose first sector refuses writes.
export enum InstallerTargetFault { Esp, Root, State }

## The write in which a disposable NBD target is disconnected.
export enum InstallerDisconnectPoint { Copy, EspWrite, GrowWrite, StateWrite }

## Power can be cut during reconstruction or the later root copy.
export enum InstallerPowerCutPoint { RootCopy, Reconstruction }

## What the target holds as an install starts: nothing, or what an earlier one left, which this one may erase only when told to.
export enum InstallerTargetStart { Blank, Kept, Erased }

## Select the target sector from the installer's computed layout.
export pure installer_target_fault_sector(layout: disk_layout.Layout, fault: InstallerTargetFault) -> Int {
  match fault {
    Esp => layout.esp.start
    Root => layout.root_a.start
    State => layout.state.start
  }
}

## Whether QMP observed a failed write on the target backend.
export pure installer_target_write_failed(rows: List[qemu.QmpBlockStats]) -> Bool {
  guard let stats = qemu.qmp_blockstats_device(rows, "target") else { return false }
  guard let failed = stats.failed_wr_operations else { return false }
  failed > 0
}

## Whether QMP observed a failed read on the installer backend.
export pure installer_medium_read_failed(rows: List[qemu.QmpBlockStats]) -> Bool {
  guard let stats = qemu.qmp_blockstats_device(rows, "installer") else { return false }
  guard let failed = stats.failed_rd_operations else { return false }
  failed > 0
}

## Whether target writes have advanced beyond the ESP while the image phase is still running.
export pure installer_copy_in_progress(reports: List[phase.PhaseReport], baseline: Int, written: Int, esp_bytes: Int, root_written: Bool) -> Bool {
  let partitions = [report for report in reports if report.phase == .Partition and report.ok]
  let finished = [report for report in reports if report.phase == .Image or report.phase == .Complete]
  partitions.len() == 1 and finished.is_empty() and root_written and baseline >= 0 and esp_bytes > 0 and written - baseline > esp_bytes + 16MiB
}

## Whether completed phases place the installer in the selected serial write window.
export pure installer_disconnect_phase_window(reports: List[phase.PhaseReport], point: InstallerDisconnectPoint) -> Bool {
  if [report for report in reports if !report.ok].len() > 0 { return false }
  let completed = [report.phase for report in reports if report.phase != .Medium]
  let esp_window: List[phase.InstallPhase] = [.Partition, .Image]
  let grow_window: List[phase.InstallPhase] = [.Partition, .Image, .Esp]
  let state_window: List[phase.InstallPhase] = [.Partition, .Image, .Esp, .Grow, .Receipt]
  match point {
    Copy => false
    EspWrite => completed == esp_window
    GrowWrite => completed == grow_window
    StateWrite => completed == state_window
  }
}

## Require new target write bytes and operations while the same write window remains open.
export pure installer_disconnect_phase_progress(before: List[phase.PhaseReport], after: List[phase.PhaseReport], point: InstallerDisconnectPoint, baseline: qemu.QmpBlockStats, current: qemu.QmpBlockStats) -> Bool {
  installer_disconnect_phase_window(before, point) and installer_disconnect_phase_window(after, point) and
    baseline.device == "target" and current.device == "target" and baseline.wr_bytes >= 0 and baseline.wr_operations >= 0 and
    baseline.failed_wr_operations == 0 and current.failed_wr_operations == 0 and
    current.wr_bytes > baseline.wr_bytes and current.wr_operations > baseline.wr_operations
}

## Whether the guest reports a write error in the selected target partition.
export pure installer_disconnect_partition_error(text: Str, extent: disk_layout.Extent) -> Bool {
  let marker = "I/O error, dev vdb, sector "
  for line in text.replace("\r", with: "").lines() {
    continue unless marker in line
    let tail = line.split(marker, maxsplit: 1)[1]
    let fields = tail.split(" ", maxsplit: 1)
    continue unless fields.len() == 2 and fields[0] != "" and fields[0].delete("0123456789") == ""
    continue unless fields[1] == "op 0x1:(WRITE)" or fields[1].starts_with("op 0x1:(WRITE) ")
    if let Ok(sector) = fields[0].parse_int() {
      return true when sector >= extent.start and sector <= extent.end
    }
  }
  false
}

## Leave at least 64 MiB unwritten at the QMP observation used for a power cut.
export pure installer_power_cut_has_headroom(image_bytes: Int, written: Int) -> Bool {
  written >= 0 and image_bytes > 64MiB and written < image_bytes - 64MiB
}

## Require the power-cut signal within one second of the QMP observation.
export pure installer_power_cut_timely(elapsed_ns: Int) -> Bool {
  elapsed_ns >= 0 and elapsed_ns <= 1000000000
}

## Require a failed installer whose image-copy phase never completed.
export proc installer_check_disconnect_log(log: Path) [fs, error] {
  let text = log.read_text()?.replace("\r", with: "")
  let failures = [line for line in text.lines() if line == "LAPUTA_INSTALLER_CI_FAILED"]
  guard failures.len() == 1 and !("LAPUTA_INSTALLER_CI_OK" in text) else { fail "installer did not report failure after disconnect" }
  let reports = [phase.phase_parse(line)? for line in text.lines() if phase.phase_is_report(line)]
  guard [report for report in reports if report.phase == .Partition and report.ok].len() == 1 else { fail "installer did not partition the target" }
  guard [report for report in reports if report.phase == .Image or report.phase == .Complete].is_empty() else { fail "installer completed image copy before disconnect" }
}

## Require failure within POINT and a target write error in its selected partition.
export proc installer_check_disconnect_phase_log(log: Path, point: InstallerDisconnectPoint, extent: disk_layout.Extent) [fs, error] {
  let text = log.read_text()?.replace("\r", with: "")
  guard [line for line in text.lines() if line == "LAPUTA_INSTALLER_CI_FAILED"].len() == 1 and !("LAPUTA_INSTALLER_CI_OK" in text) else { fail "installer did not report failure after disconnect" }
  guard !("Kernel panic" in text) and !("not syncing" in text) and !("Attempted to kill init" in text) else { fail "installer panicked after disconnect" }
  let reports = [phase.phase_parse(line)? for line in text.lines() if phase.phase_is_report(line)]
  guard installer_disconnect_phase_window(reports, point) else { fail "installer did not fail in the selected write phase" }
  guard installer_disconnect_partition_error(text, extent) else { fail "the guest did not report a write failure in the selected target partition" }
}

## Install over a disposable NBD target and disconnect it during image copy.
export proc installer_proof_target_disconnect(request: InstallerProofRequest, point: InstallerDisconnectPoint = Copy) [fs, process, env, net, time, error] {
  let work = fs.temp_sibling(fp"{request.work}/target-disconnect")?
  work.mkdir(parents: false)
  let sockets = fp"{e"HOME"?}/.s"
  ensure_dir(sockets)
  let socket_dir = fs.tempdir_in(sockets)?
  defer {
    if let Err(problem) = socket_dir.close() { eprint f"NBD socket directory cleanup failed: {problem.message}" }
  }
  let socket = fp"{socket_dir.host_path()?}/nbd"
  let log = fp"{work}/installer.log"
  let result = installer_proof_install({...request, work, target_image: fp"{work}/target.img", installer_log: log, installer_qemu_log: fp"{work}/qemu.log"}, target_backend: .InstallerTargetNbd(socket), disconnect_point: point)
  match result {
    Err(InstallerProofError.TargetDisconnected {..}) => {}
    Err(problem) => return Err(problem)
    Ok(_) => fail "installer accepted a disconnected target"
  }
  match point {
    Copy => print "LAPUTA_INSTALLER_TARGET_DISCONNECT_OK" $log
    EspWrite => print "LAPUTA_INSTALLER_TARGET_DISCONNECT_ESP_OK" $log
    GrowWrite => print "LAPUTA_INSTALLER_TARGET_DISCONNECT_GROW_OK" $log
    StateWrite => print "LAPUTA_INSTALLER_TARGET_DISCONNECT_STATE_OK" $log
  }
}

## Require the incomplete root in both partition tables after the copy is interrupted.
export proc installer_check_power_cut(log: Path, target: Path) [fs, error] {
  let text = log.read_text()?.replace("\r", with: "")
  guard !("LAPUTA_INSTALLER_CI_OK" in text) and !("LAPUTA_INSTALLER_CI_FAILED" in text) else { fail "installer reported completion before the power cut" }
  guard !("Kernel panic" in text) and !("not syncing" in text) and !("Attempted to kill init" in text) else { fail "installer panicked before the power cut" }
  let reports = [phase.phase_parse(line)? for line in text.lines() if phase.phase_is_report(line)]
  guard [report for report in reports if report.phase == .Partition and report.ok].len() == 1 else { fail "installer did not partition the target" }
  guard [report for report in reports if report.phase == .Image or report.phase == .Complete].is_empty() else { fail "installer completed image copy before power cut" }
  let size = target.metadata()?.size
  guard size >= 4096 and size % 512 == 0 else { fail "target has invalid size" }
  let unfinished = boot_next.guid_bytes(disk_layout.incomplete_root_partuuid())?
  let incomplete_entry = image.image_gpt_entry(bytes.zero(16)?, unfinished, 1, 1, "LAPUTA_ROOT_INCOMPLETE")?
  for offset in [512, size - 512] {
    let header = bytes.read_at(target, offset, 512)?
    guard header[..8] == b"EFI PART" else { fail "target GPT header is missing" }
    let table = bytes.unpack_le(header, 8, offset: 72)?
    let count = bytes.unpack_le(header, 4, offset: 80)?
    let stride = bytes.unpack_le(header, 4, offset: 84)?
    guard count >= 3 and stride >= 128 and table > 0 and table < size / 512 and stride <= 4096 else { fail "invalid target GPT entry table" }
    let entry_offset = table * 512 + 2 * stride
    guard entry_offset <= size - 128 else { fail "target GPT entry is out of bounds" }
    let entry = bytes.read_at(target, entry_offset, 128)?
    guard entry[16..32] == unfinished and entry[56..128] == incomplete_entry[56..128] else { fail "target GPT names a completed root" }
  }
}

## Cut power during copy and return the retained target for recovery proofs.
export proc installer_proof_target_power_cut(request: InstallerProofRequest, point: InstallerPowerCutPoint = RootCopy) [fs, process, env, net, time, error] -> Result[Path, Error] {
  let work = fs.temp_sibling(fp"{request.work}/target-power-cut")?
  work.mkdir(parents: false)
  let target = fp"{work}/target.img"
  let log = fp"{work}/installer.log"
  let result = installer_proof_install({...request, work, target_image: target, installer_log: log, installer_qemu_log: fp"{work}/qemu.log"}, target_backend: .InstallerTargetPowerCut, power_cut_point: point)
  match result {
    Err(InstallerProofError.TargetPowerCut {..}) => {}
    Err(problem) => return Err(problem)
    Ok(_) => fail "installer completed before power cut"
  }
  installer_check_power_cut(log, target)
  let text = log.read_text()?
  match point {
    RootCopy => guard phase.phase_root_copy_start in text else { fail "root copy did not start" }
    Reconstruction => {
      guard phase.phase_reconstruction_start in text and !(phase.phase_root_copy_start in text) else { fail "power cut was not during reconstruction" }
      let reports = installer_phase_reports(log)?
      guard [report for report in reports if report.phase == .Medium].is_empty() else { fail "reconstruction finished before power cut" }
    }
  }
  print "LAPUTA_INSTALLER_POWER_CUT_OK" $target $log
  target
}

## Require that the disk a power cut left starts nothing, that an unattended install refuses it and leaves it alone, and that one allowed to erase it completes.
export proc installer_proof_power_cut_recovery(request: InstallerProofRequest, target: Path) [fs, process, env, net, time, error] {
  let work = target.parent()
  if request.arch == "x86_64" { require_unbootable(request, work, target) }

  let interrupted = hash.sha256(target)?
  let refused = fp"{work}/refused.log"
  let again = {...request, target_image: target}
  match installer_proof_install({...again, installer_log: refused, installer_qemu_log: fp"{work}/refused-qemu.log"}, target_start: .Kept) {
    Err(InstallerProofError.Failed {kind: "qemu", ..}) => {}
    Err(problem) => return Err(problem)
    Ok(_) => fail "an unattended install erased a disk with contents"
  }
  installer_check_refused_target(refused)
  guard hash.sha256(target)? == interrupted else { fail "the refused install changed the disk" }

  let _ = installer_proof_install({...again, installer_log: fp"{work}/erased.log", installer_qemu_log: fp"{work}/erased-qemu.log"}, target_start: .Erased)?
  print "LAPUTA_INSTALLER_POWER_CUT_RECOVERY_OK" $target
}

## Require that the installer stopped at the disk's contents, before it partitioned anything.
export proc installer_check_refused_target(log: Path) [fs, error] {
  let text = log.read_text()?.replace("\r", with: "")
  guard "pass --erase to destroy the contents" in text else { fail "installer did not say why it refused the disk" }
  guard installer_phase_reports(log)?.is_empty() else { fail "installer started on a disk it must refuse" }
}

proc require_unbootable(request: InstallerProofRequest, work: Path, target: Path) {
  let config = vm.qemu_config(vm.host_target()?)?
  let plan = {
    config,
    profile: request.profile,
    kernel_boot: qemu.Firmware(vm.firmware(config)?),
    kernel: request.outputs.kernel,
    work,
    root_words: [],
    timeout_seconds: 120,
    proof_disk: null,
  }
  let boot = installed_boot.start_boot(plan, "interrupted", target, .SnapshotRaw, [])?
  defer vm.stop(boot.guest)
  # Firmware with a built-in shell falls back to it, so match the disk's own failure rather than the end of the boot order.
  let _ = installed_boot.await_marker(boot, "BdsDxe: failed to load Boot0001", ["laputa stub:", "Linux version", "LAPUTA_"])?
}

proc check_usb_sata_target(request: InstallerProofRequest) {
  guard request.arch == "x86_64" else { fail "USB SATA proof requires x86_64" }
  guard request.target_image == fp"{request.work}/laputa-target.img" else { fail "USB SATA target must be the proof work directory's laputa-target.img" }
  guard request.target_image != request.installer_iso and request.target_image != request.installer_kernel and request.target_image != request.outputs.disk and request.target_image != request.installer_log and request.target_image != request.installer_qemu_log else { fail "USB SATA target conflicts with an input or log" }
  for log in [request.installer_log, request.installer_qemu_log] {
    guard log != request.installer_iso and log != request.installer_kernel and log != request.outputs.disk and log != request.outputs.generation else { fail "USB SATA log conflicts with an input" }
  }
  guard request.installer_log != request.installer_qemu_log else { fail "USB SATA logs must differ" }
  guard !request.target_image.exists()? else { fail "USB SATA target already exists" }
}

## What one shared installer proof run measured and verified.
export type InstallerProofResult = {
  qemu_config: vm.QemuConfig,
  kernel_boot: qemu.QemuKernelBoot,
  build_ms: Int,
  install_ms: Int,
  receipt_sha256: Str,
  reports: List[phase.PhaseReport],
  target_esp_mib: Int,
  image_mib: Int,
  growth_mib: Int,
  clean_shutdown: Bool,
}

type InstallerPayloadExtent = {offset: Int, length: Int}

proc installer_medium_payload_extent(medium: Path) [fs, error] -> Result[InstallerPayloadExtent, Error] {
  guard bytes.read_at(medium, 512, 8)? == b"EFI PART" else { fail "installer medium has no GPT header" }
  let size = medium.metadata()?.size
  let payload_guid = boot_next.guid_bytes(payload.payload_image_partuuid())?
  var found: InstallerPayloadExtent? = null
  for index in range(128) {
    let entry = bytes.read_at(medium, 1024 + index * 128, 128)?
    if entry[16..32] == payload_guid {
      guard found == null else { fail "installer medium has duplicate payload partitions" }
      let start = bytes.unpack_le(entry, 8, offset: 32)?
      let end = bytes.unpack_le(entry, 8, offset: 40)?
      guard start > 1 and end >= start and end < size / 512 else { fail "installer payload partition is outside the medium" }
      found = {offset: start * 512, length: (end - start + 1) * 512}
    }
  }
  guard let extent = found else { fail "installer medium has no payload partition" }
  extent
}

## Locate the raw generation partition in the installer medium.
export proc installer_medium_payload_offset(medium: Path) [fs, error] -> Result[Int, Error] {
  installer_medium_payload_extent(medium)?.offset
}

## Copy the installer medium and flip one bit in its payload partition.
export proc installer_corrupt_medium(source: Path, copy: Path) [fs, error] {
  let offset = installer_medium_payload_offset(source)?
  source.copy(to: copy, overwrite: false)?
  let original = bytes.unpack_le(bytes.read_at(copy, offset, 1)?, 1)?
  let flipped = if original % 2 == 0 { original + 1 } else { original - 1 }
  let _ = bytes.write_at(copy, offset, bytes.pack_le(flipped, 1)?, create: false)?
}

stream target_image_chunks(target: Path, offset: Int, length: Int) -> Stream[Bytes] {
  var copied = 0
  while copied < length {
    let remaining = length - copied
    let size = if remaining < 4MiB { remaining } else { 4MiB }
    yield bytes.read_at(target, offset + copied, size)?
    copied += size
  }
}

## Require a failed medium digest after partitioning and invalidation of both target GPT headers.
export proc installer_check_medium_fault(log: Path, target: Path) [fs, error] {
  let text = log.read_text()?.replace("\r", with: "")
  guard "LAPUTA_INSTALLER_CI_FAILED" in text and !("LAPUTA_INSTALLER_CI_OK" in text) else { fail "installer did not report failure" }
  let reports = [phase.phase_parse(line)? for line in text.lines() if phase.phase_is_report(line)]
  let medium = [report for report in reports if report.phase == .Medium]
  let partition = [report for report in reports if report.phase == .Partition]
  guard partition.len() == 1 and partition[0].ok else { fail "installer did not partition the target" }
  guard medium.len() == 1 and !medium[0].ok and medium[0].detail.bytes > 0 and medium[0].detail.sha256 != "" and medium[0].detail.expected != "" and medium[0].detail.sha256 != medium[0].detail.expected else { fail "installer did not report the payload hash mismatch" }
  let size = target.metadata()?.size
  guard size >= 1024 and size % 512 == 0 else { fail "target has invalid size" }
  guard bytes.read_at(target, 512, 8)? != b"EFI PART" and bytes.read_at(target, size - 512, 8)? != b"EFI PART" else { fail "target retains a GPT header" }
  let entry = bytes.read_at(target, 1024 + 2 * 128, 128)?
  let start = bytes.unpack_le(entry, 8, offset: 32)? * 512
  let end = (bytes.unpack_le(entry, 8, offset: 40)? + 1) * 512
  guard start > 0 and end > start and end <= size and medium[0].detail.bytes <= end - start else { fail "target root partition is invalid" }
  let written = hash.digest_stream(target_image_chunks(target, start, medium[0].detail.bytes), "sha256")?.hex()
  guard written == medium[0].detail.sha256 else { fail "target did not receive the corrupt payload" }
}

## Require a packed medium rejected before partitioning and the target left untouched.
export proc installer_check_packed_medium_rejected(log: Path, target: Path, expected: Str?) [fs, error] {
  let text = log.read_text()?.replace("\r", with: "")
  guard "LAPUTA_INSTALLER_CI_FAILED" in text and !("LAPUTA_INSTALLER_CI_OK" in text) else { fail "installer did not report failure" }
  if let detail = expected { guard detail in text else { fail f"installer did not report {detail}" } }
  let reports = [phase.phase_parse(line)? for line in text.lines() if phase.phase_is_report(line)]
  guard [report for report in reports if report.ok or report.phase == .Partition].is_empty() else { fail "installer changed the target after rejecting the packed payload" }
  let size = target.metadata()?.size
  guard size >= 4096 and size % 512 == 0 else { fail "target has invalid size" }
  guard bytes.read_at(target, 0, 4096)? == bytes.zero(4096)? and bytes.read_at(target, size - 512, 8)? != b"EFI PART" else { fail "target was modified after rejecting the packed payload" }
}

## Install a corrupt copy in a fresh disposable directory and require the medium hash failure to invalidate the target.
export proc installer_proof_medium_fault(request: InstallerProofRequest) [fs, process, env, net, time, error] {
  let work = fs.temp_sibling(fp"{request.work}/medium-fault")?
  work.mkdir(parents: false)?
  let medium = fp"{work}/installer.iso"
  installer_corrupt_medium(request.installer_iso, medium)
  let target = fp"{work}/target.img"
  let log = fp"{work}/installer.log"
  let result = installer_proof_install({...request, work, installer_iso: medium, target_image: target, installer_log: log, installer_qemu_log: fp"{work}/qemu.log"})
  guard result is Err(_) else { fail "installer accepted a corrupt medium" }
  match media_host.media_selection(request.media_profile) {
    media_host.CombinedMedia => installer_check_packed_medium_rejected(log, target, "does not match its manifest")
    media_host.NamedProfile(_) => installer_check_medium_fault(log, target)
  }
  print "LAPUTA_INSTALLER_MEDIUM_FAULT_OK" $log $target
}

proc check_failed_install(log: Path, target: Path) [fs, error] {
  let text = log.read_text()?.replace("\r", with: "")
  guard "LAPUTA_INSTALLER_CI_FAILED" in text and !("LAPUTA_INSTALLER_CI_OK" in text) else { fail "installer did not report failure" }
  let reports = [phase.phase_parse(line)? for line in text.lines() if phase.phase_is_report(line)]
  guard [report for report in reports if report.phase == .Partition and report.ok].len() == 1 else { fail "installer did not partition the target" }
  let size = target.metadata()?.size
  guard size >= 1024 and size % 512 == 0 else { fail "target has invalid size" }
  guard bytes.read_at(target, 512, 8)? != b"EFI PART" and bytes.read_at(target, size - 512, 8)? != b"EFI PART" else { fail "target retains a GPT header" }
}

## Require installer failure after partitioning and invalidation of both target GPT headers.
export proc installer_check_medium_read_error(log: Path, target: Path) [fs, error] {
  check_failed_install(log, target)
}

## Require a failed target write at SECTOR to stop after partitioning and invalidate both GPT headers.
export proc installer_check_target_write_error(log: Path, target: Path, sector: Int) [fs, error] {
  check_failed_install(log, target)
  let lines = log.read_text()?.replace("\r", with: "").lines()
  let expected = f"dev vdb, sector {sector} "
  guard [line for line in lines if "I/O error, " in line and expected in line and "(WRITE)" in line].len() > 0 else { fail "the guest did not report the selected target sector write failure" }
}

## Install to a disposable target that refuses one partition's first sector.
export proc installer_proof_target_write_error(request: InstallerProofRequest, fault: InstallerTargetFault) [fs, process, env, net, time, error] {
  let work = fs.temp_sibling(fp"{request.work}/target-write-error")?
  work.mkdir(parents: false)?
  let partition = image.root_partition(request.outputs.disk)?
  let esp_mib = host.installer_target_esp_mib()?
  let image_mib = ceil_div(partition.length, 1MiB)
  let total_mib = disk_layout.ci_target_mib(esp_mib, image_mib, request.growth_mib)
  let layout = disk_layout.disk_layout(total_mib * 1MiB / disk_layout.layout_sector_bytes, esp_mib * 1MiB, disk_layout.ci_swap_bytes, partition.length)?
  let sector = installer_target_fault_sector(layout, fault)
  let config = fp"{work}/blkdebug.conf"
  config.write(f"[inject-error]\nevent = \"write_aio\"\nerrno = \"5\"\nsector = \"{sector}\"\nonce = \"off\"\nimmediately = \"on\"\n")
  let target = fp"{work}/target.img"
  let log = fp"{work}/installer.log"
  let result = installer_proof_install({...request, work, target_image: target, installer_log: log, installer_qemu_log: fp"{work}/qemu.log"}, target_backend: qemu.InstallerTargetWriteError(config))
  match result {
    Err(InstallerProofError.TargetWriteError {..}) => {}
    Err(problem) => return Err(problem)
    Ok(_) => fail "installer did not encounter the injected target write error"
  }
  installer_check_target_write_error(log, target, sector)
  print "LAPUTA_INSTALLER_TARGET_WRITE_ERROR_OK" $log $target
}

## Install with a persistent read error in the payload and require target invalidation.
export proc installer_proof_medium_read_error(request: InstallerProofRequest) [fs, process, env, net, time, error] {
  let work = fs.temp_sibling(fp"{request.work}/medium-read-error")?
  work.mkdir(parents: false)?
  let extent = installer_medium_payload_extent(request.installer_iso)?
  guard extent.length > 8MiB else { fail "installer payload is too small for the read-error sector" }
  let sector = extent.offset / 512 + 16384
  let config = fp"{work}/blkdebug.conf"
  config.write(f"[inject-error]\nevent = \"read_aio\"\nerrno = \"5\"\nsector = \"{sector}\"\nonce = \"off\"\nimmediately = \"on\"\n")
  let target = fp"{work}/target.img"
  let log = fp"{work}/installer.log"
  let result = installer_proof_install({...request, work, target_image: target, installer_log: log, installer_qemu_log: fp"{work}/qemu.log"}, medium: qemu.InstallerReadError(config))
  match result {
    Err(InstallerProofError.MediumReadError {..}) => {}
    Err(problem) => return Err(problem)
    Ok(_) => fail "installer did not encounter the injected read error"
  }
  match media_host.media_selection(request.media_profile) {
    media_host.CombinedMedia => installer_check_packed_medium_rejected(log, target, null)
    media_host.NamedProfile(_) => installer_check_medium_read_error(log, target)
  }
  print "LAPUTA_INSTALLER_MEDIUM_READ_ERROR_OK" $log $target
}

proc installer_phase_reports(log: Path) -> Result[List[phase.PhaseReport]] {
  let lines = log.read_text()?.replace("\r", with: "").lines()
  [phase.phase_parse(line)? for line in lines if phase.phase_is_report(line)]
}

pure installer_live_phase_reports(text: Str) -> Result[List[phase.PhaseReport]?, Error] {
  let lines = text.replace("\r", with: "").split("\n")
  let reports = [phase.phase_parse(line)? for line in lines[..lines.len() - 1] if phase.phase_is_report(line)]
  let tail = lines[lines.len() - 1]
  let marker = "LAPUTA_INSTALL_PHASE "
  return Ok(null) when phase.phase_is_report(tail)
  for length in range(1, marker.byte_len()) {
    return Ok(null) when tail.ends_with(marker.byte_slice(0, length))
  }
  reports
}

## Compare complete live serial samples around target block statistics; null means a report may be in flight.
export pure installer_disconnect_live_progress(before: Str, after: Str, point: InstallerDisconnectPoint, baseline: qemu.QmpBlockStats, current: qemu.QmpBlockStats) -> Result[Bool?, Error] {
  let earlier = installer_live_phase_reports(before)?
  let later = installer_live_phase_reports(after)?
  return Ok(null) when earlier == null or later == null
  installer_disconnect_phase_progress(earlier, later, point, baseline, current)
}

# The serial phases bound periods in which only the selected partition is written.
# Observe a counter increase within the same window, then cut the backend promptly.
proc wait_for_disconnect_phase(request: InstallerProofRequest, guest: vm.Guest, point: InstallerDisconnectPoint, qmp_socket: Path, started: Int, deadline: Int) [fs, process, net, time, error] -> Result[Int, Error] {
  let marker = match point {
    Copy => { fail "copy uses its own interruption evidence" }
    EspWrite => "\"phase\":\"image\""
    GrowWrite => "\"phase\":\"image\""
    StateWrite => "\"phase\":\"receipt\""
  }
  let failures = ["LAPUTA_INSTALLER_CI_FAILED", "LAPUTA_INSTALLER_CI_OK", "Kernel panic", "not syncing", "Attempted to kill init"]
  let _ = vm.watch(guest, marker, failures, started, deadline)?
  var baseline: qemu.QmpBlockStats? = null
  loop {
    guard time.monotonic()? < deadline else { fail "timed out waiting for selected target writes" }
    let text = request.installer_log.read_text()?
    guard [failure for failure in failures if failure in text].is_empty() else { fail "installer stopped before disconnect" }
    let before = installer_live_phase_reports(text)?
    if before == null {
      baseline = null
      if process.wait_timeout([guest.handle], 0ms)? != null { fail "installer exited before disconnect" }
      time.sleep(1ms)
      continue
    }
    if point == .GrowWrite and installer_disconnect_phase_window(before, .EspWrite) {
      if process.wait_timeout([guest.handle], 0ms)? != null { fail "installer exited before disconnect" }
      time.sleep(1ms)
      continue
    }
    guard installer_disconnect_phase_window(before, point) else { fail "installer left the selected write phase before disconnect" }
    let observed = time.monotonic()?
    let rows = qemu.qmp_query_blockstats(qmp_socket, 5000)?
    guard let current = qemu.qmp_blockstats_device(rows, "target") else { fail "QMP omitted the target backend" }
    guard current.failed_wr_operations == 0 else { fail "target writes failed, or their failure counter is missing, before disconnect" }
    let after_text = request.installer_log.read_text()?
    guard [failure for failure in failures if failure in after_text].is_empty() else { fail "installer stopped during disconnect observation" }
    let after = installer_live_phase_reports(after_text)?
    if after == null {
      baseline = null
      if process.wait_timeout([guest.handle], 0ms)? != null { fail "installer exited before disconnect" }
      time.sleep(1ms)
      continue
    }
    guard installer_disconnect_phase_window(after, point) else { fail "installer left the selected write phase during observation" }
    if let previous = baseline {
      return observed when installer_disconnect_live_progress(text, after_text, point, previous, current)? == true
    } else {
      baseline = current
    }
    if process.wait_timeout([guest.handle], 0ms)? != null { fail "installer exited before disconnect" }
    time.sleep(if point == .GrowWrite { 1ms } else { 20ms })
  }
}

proc wait_for_installer_copy(request: InstallerProofRequest, guest: vm.Guest, partition: image.RootPartition, target_esp_mib: Int, image_mib: Int, qmp_socket: Path, started: Int, deadline: Int, power_cut: Bool) [fs, process, net, time, error] -> Result[Int, Error] {
  while !qmp_socket.exists()? {
    guard time.monotonic()? < deadline else { fail "timed out waiting for QMP" }
    if process.wait_timeout([guest.handle], 0ms)? != null { fail "installer exited before QMP was ready" }
    time.sleep(10ms)
  }
  let initial_rows = qemu.qmp_query_blockstats(qmp_socket, 5000)?
  guard let initial = qemu.qmp_blockstats_device(initial_rows, "target") else { fail "QMP omitted the target backend" }
  guard !(phase.phase_root_copy_start in request.installer_log.read_text()?) else { fail "root copy started before the write baseline" }
  var baseline = initial.wr_bytes
  let _ = vm.watch(guest, "\"phase\":\"partition\"", ["LAPUTA_INSTALLER_CI_FAILED", "LAPUTA_INSTALLER_CI_OK", "Kernel panic"], started, deadline)?
  let total_mib = disk_layout.ci_target_mib(target_esp_mib, image_mib, request.growth_mib)
  let layout = disk_layout.disk_layout(total_mib * 1MiB / disk_layout.layout_sector_bytes, target_esp_mib * 1MiB, disk_layout.ci_swap_bytes, partition.length)?
  let marker = bytes.read_at(request.outputs.disk, partition.offset + 1024, 1024)?
  guard marker != bytes.zero(1024)? else { fail "profile root marker is empty" }
  let marker_offset = layout.root_a.start * disk_layout.layout_sector_bytes + 1024
  loop {
    guard time.monotonic()? < deadline else { fail "timed out waiting for target image copy" }
    let text = request.installer_log.read_text()?
    guard !("LAPUTA_INSTALLER_CI_FAILED" in text) and !("LAPUTA_INSTALLER_CI_OK" in text) and !("Kernel panic" in text) else { fail "installer stopped before interruption" }
    let reports = installer_phase_reports(request.installer_log)?
    guard [report for report in reports if report.phase == .Image or report.phase == .Complete].is_empty() else { fail "installer finished copying before interruption" }
    let observed = time.monotonic()?
    let rows = qemu.qmp_query_blockstats(qmp_socket, 5000)?
    guard let stats = qemu.qmp_blockstats_device(rows, "target") else { fail "QMP omitted the target backend" }
    # A sample taken before the marker is a conservative upper bound on root-copy writes.
    # Read the console after QMP so a sample straddling the boundary is never the baseline.
    let after = request.installer_log.read_text()?
    if !(phase.phase_root_copy_start in after) {
      baseline = stats.wr_bytes
    } else {
      let root_written = bytes.read_at(request.target_image, marker_offset, 1024)? == marker
      if installer_copy_in_progress(reports, baseline, stats.wr_bytes, target_esp_mib * 1MiB, root_written) {
        guard !power_cut or installer_power_cut_has_headroom(partition.length, stats.wr_bytes - baseline) else { fail "target copy may have finished before power cut" }
        return observed
      }
    }
    if process.wait_timeout([guest.handle], 0ms)? != null { fail "installer exited before interruption" }
    time.sleep(50ms)
  }
}

## Require target writes strictly inside the reconstruction window.
export pure installer_reconstruction_progress(before: Str, after: Str, baseline: qemu.QmpBlockStats, current: qemu.QmpBlockStats) -> Bool {
  phase.phase_reconstruction_start in before and phase.phase_reconstruction_start in after and
    !(phase.phase_root_copy_start in before) and !(phase.phase_root_copy_start in after) and
    !("\"phase\":\"medium\"" in before) and !("\"phase\":\"medium\"" in after) and
    baseline.device == "target" and current.device == "target" and baseline.wr_bytes >= 0 and
    baseline.failed_wr_operations == 0 and current.failed_wr_operations == 0 and
    current.wr_bytes > baseline.wr_bytes and current.wr_operations > baseline.wr_operations
}

proc wait_for_installer_reconstruction(request: InstallerProofRequest, guest: vm.Guest, qmp_socket: Path, started: Int, deadline: Int) [fs, process, net, time, error] -> Result[Int, Error] {
  let failures = ["LAPUTA_INSTALLER_CI_FAILED", "LAPUTA_INSTALLER_CI_OK", "Kernel panic"]
  let _ = vm.watch(guest, phase.phase_reconstruction_start, failures, started, deadline)?
  var baseline: qemu.QmpBlockStats? = null
  var before = ""
  loop {
    guard time.monotonic()? < deadline else { fail "timed out waiting for reconstruction writes" }
    let text = request.installer_log.read_text()?
    guard [failure for failure in failures if failure in text].is_empty() else { fail "installer stopped during reconstruction" }
    guard !(phase.phase_root_copy_start in text) and !("\"phase\":\"medium\"" in text) else { fail "reconstruction finished before interruption" }
    let observed = time.monotonic()?
    let rows = qemu.qmp_query_blockstats(qmp_socket, 5000)?
    guard let current = qemu.qmp_blockstats_device(rows, "target") else { fail "QMP omitted the target backend" }
    let after = request.installer_log.read_text()?
    if let previous = baseline {
      return observed when installer_reconstruction_progress(before, after, previous, current)
    } else {
      baseline = current
      before = text
    }
    if process.wait_timeout([guest.handle], 0ms)? != null { fail "installer exited before reconstruction interruption" }
    time.sleep(20ms)
  }
}

proc check_phase_reports(reports: List[phase.PhaseReport], receipt_sha256: Str) {
  for expected in phase.phase_all() {
    let seen = [report for report in reports if report.phase == expected]

    guard seen.len() == 1 else {
      return Err(InstallerProofError.Failed(kind: "phase", message: f"expected one report for each install phase, saw {seen.len()} for {phase.phase_name(expected)}"))
    }

    guard seen[0].ok else {
      return Err(InstallerProofError.Failed(kind: "phase", message: f"install phase {phase.phase_name(expected)} failed"))
    }

    if expected == .Receipt and seen[0].detail.sha256 != receipt_sha256 {
      return Err(InstallerProofError.Failed(kind: "receipt", message: f"installed receipt {seen[0].detail.sha256} is not the profile's {receipt_sha256}"))
    }
  }
}

## The byte offset of partition INDEX, counted from one, on a raw GPT disk.
export proc partition_start(disk: Path, index: Int) [fs, error] -> Result[Int, Error] {
  let entry = bytes.read_at(disk, 2 * 512 + (index - 1) * 128, 128)?
  bytes.unpack_le(entry, 8, offset: 32)? * 512
}

proc check_installed_filesystem(root: Path, work: Path, arch: Str, target_image: Path) {
  check_clean(root, work, arch, f"{target_image}?offset={partition_start(target_image, 3)?}", "the grown root filesystem is not clean")
  check_state_clean(root, work, arch, target_image, target_image, "raw", "the seeded state filesystem is not clean")
}

## Fail unless the packaged xfs_repair finds nothing to replay or repair in the state partition of IMAGE, a FORMAT image with the partition table of the raw DISK. It checks a sparse copy, because it reads a filesystem only from the start of a file.
export proc check_state_clean(root: Path, work: Path, arch: Str, disk: Path, image: Path, format: Str, failure: Str) [fs, process, env, error] {
  let entry = bytes.read_at(disk, 2 * 512 + 4 * 128, 128)?
  let start = partition_start(disk, 5)?
  let length = (bytes.unpack_le(entry, 8, offset: 40)? + 1) * 512 - start
  let copy = fp"{work}/state.xfs"
  defer copy.remove()
  run qemu-img convert -O raw "--image-opts" f"driver=raw,offset={start},size={length},file.driver={format},file.file.filename={image}" $copy
  # xfs_repair -n ignores a log with changes to replay; without it, that log makes xfs_repair exit 2.
  for options in [["-n"], []] {
    let argv = packaged_argv(root, work, arch, "xfs_repair", [@options, "-f", copy.display()])?
    let checked = run.capture --text @argv
    guard checked.status.ok else {
      print f"{checked.stdout}{checked.stderr}"
      return Err(InstallerProofError.Failed(kind: "xfs_repair", message: failure))
    }
  }
}

# A packaged Linux program from the installer root: run directly on Linux, and on macOS in package-tools with the work directory at the same path.
proc packaged_argv(root: Path, work: Path, arch: Str, name: Str, arguments: List[Str]) -> Result[List[Str]] {
  let loader = fp"{work}/rootfs-installer/usr/lib/ld-musl-{arch}.so.1"
  let program = fp"{work}/rootfs-installer/usr/bin/{name}"
  ensure_file(loader, f"{name}-loader")
  ensure_file(program, name)
  let direct = [loader.display(), program.display(), @arguments]
  return Ok(direct) when system.uname()?.sysname != "Darwin"

  let docker = images.docker_program()?
  let seed_arch = xsh_seed.xsh_seed_arch(arch)?
  let image = images.ensure_package_tools(docker, root, seed_arch)?
  Ok([docker.display(), "run", "--rm", "--network", "none", "--platform", seed_arch.docker_platform,
      "--mount", f"type=bind,src={work},dst={work}", image, @direct])
}

proc check_clean(root: Path, work: Path, arch: Str, target: Str, failure: Str) {
  let argv = packaged_argv(root, work, arch, "e2fsck", ["-fn", target])?
  let checked = run.capture --text @argv
  print $checked.stdout

  guard checked.status.ok else {
    print $checked.stderr
    return Err(InstallerProofError.Failed(kind: "e2fsck", message: failure))
  }
}

## Grow an extraction of the profile disk's root partition far past the proof disk's 256 MiB with the packaged resize2fs. The image has no reserved GDT blocks and its groups are 128 MiB, so a large grow moves metadata in every group, which the install proof's small grow does not.
export proc installer_proof_check_large_grow(root: Path, work: Path, arch: Str, disk: Path) {
  let copy = fp"{work}/large-grow.ext4"
  image.extract_root_partition(disk, copy)
  defer copy.remove()
  copy.truncate(LARGE_GROW_BYTES)
  let argv = packaged_argv(root, work, arch, "resize2fs", [copy.display()])?
  let grown = run.capture --text @argv

  guard grown.status.ok else {
    print $grown.stderr
    return Err(InstallerProofError.Failed(kind: "resize2fs", message: f"resize2fs could not grow the profile image to {LARGE_GROW_BYTES} bytes"))
  }

  check_clean(root, work, arch, copy.display(), "the profile image grown to 24 GiB is not clean")
}

## Build the installer media, then install it and validate it with the shared installer proof.
export proc installer_proof_build_and_install(request: InstallerProofRequest, topology: InstallerTopology = VirtioControl) [fs, process, env, net, time, error] -> Result[InstallerProofResult, Error] {
  if topology == .UsbSata { check_usb_sata_target(request) }
  let lease = build_store.lease_path(request.outputs.disk)?
  defer {
    if let held = lease {
      let _ = build_store.release_build(held)
    }
  }
  let build_started = time.monotonic()?
  installer_proof_build(
    request.root,
    request.arch,
    request.work,
    request.installer_iso,
    request.installer_kernel,
    request.media_profile,
    request.xsh,
    proof_first_boot(request.root, request.profile),
  )
  let build_ms = (time.monotonic()? - build_started) / 1000000
  let result = installer_proof_install(request, topology)?
  Ok({...result, build_ms})
}

## Boot only the SATA disk that a USB install left, and return the milliseconds to the profile's ready marker. PROOF carries the readiness program for an image without one. The disk is left as installed.
export proc installer_proof_sata_reboot(request: InstallerProofRequest, proof: qemu.ProofDisk?) [fs, process, env, time, error] -> Result[Int, Error] {
  let config = vm.qemu_config(vm.host_target()?)?
  let console = fp"{request.work}/sata-reboot.log"
  let diagnostics = fp"{request.work}/sata-reboot-qemu.log"
  console.remove()
  let socket = system_build.qmp_socket_path(fp"{request.work}/sata-reboot")
  socket.remove()
  let words = f"{qemu.firmware_kernel_words(.Test, request.profile.proof)} LAPUTA_GENERATION_ID=current LAPUTA_BOOT_SERIAL=1"
  let base = qemu.qemu_sata_reboot_argv(config, vm.firmware(config)?, request.target_image, qemu.SerialFile(console), socket, words, qemu.qemu_test_display(request.profile))?
  let argv = qemu.with_proof_disk([@base, @qemu.qemu_screen_argv(request.profile)], config.target, proof)
  print "SATA reboot qemu argv:" argv.join(" ")
  let guest = vm.start(config.qemu, argv, console, diagnostics)?
  defer vm.stop(guest)
  let started = time.monotonic()?
  match vm.watch(guest, request.profile.proof.ready_marker, qemu.profile_failure_markers(request.profile), started, started + request.timeout_seconds * 1000000000) {
    Ok(seen) => Ok(seen.elapsed_ms)
    Err(problem) => {
      print_failure_logs(console, diagnostics)
      Err(problem)
    }
  }
}

## Install an already-built installer medium to a blank disk, validate every phase and the installed receipt, and run e2fsck on the grown root.
export proc installer_proof_install(request: InstallerProofRequest, topology: InstallerTopology = VirtioControl, medium: qemu.InstallerMedium = qemu.InstallerRaw, target_backend: qemu.InstallerTarget = qemu.InstallerTargetRaw, disconnect_point: InstallerDisconnectPoint = Copy, power_cut_point: InstallerPowerCutPoint = RootCopy, target_start: InstallerTargetStart = Blank) [fs, process, env, net, time, error] -> Result[InstallerProofResult, Error] {
  guard target_start == .Blank or (topology == .VirtioControl and target_backend == qemu.InstallerTargetRaw) else { fail "an install onto a used disk supports only the plain target" }
  guard topology != .UsbSata or medium == qemu.InstallerRaw else { fail "USB SATA installer proof does not support a faulted medium" }
  guard topology != .UsbSata or target_backend == qemu.InstallerTargetRaw else { fail "USB SATA installer proof does not support a faulted target" }
  guard medium == qemu.InstallerRaw or target_backend == qemu.InstallerTargetRaw else { fail "medium and target faults cannot be combined" }
  guard disconnect_point == .Copy or target_backend is .InstallerTargetNbd(_) else { fail "a disconnect phase requires an NBD target" }
  if target_backend is .InstallerTargetNbd(_) or target_backend == .InstallerTargetPowerCut {
    guard request.target_image == fp"{request.work}/target.img" and !request.target_image.exists() else { fail "fault target must be a new image in the proof work directory" }
  }
  if topology == .UsbSata { check_usb_sata_target(request) }
  let lease = build_store.lease_path(request.outputs.disk)?
  defer {
    if let held = lease {
      let _ = build_store.release_build(held)
    }
  }
  let host_target = vm.host_target()?
  guard request.arch == host_target.arch else {
    return Err(InstallerProofError.Failed(kind: "arch", message: f"installer guest {request.arch} does not match host {host_target.arch}"))
  }
  let qemu_config = vm.qemu_config(host_target)?
  let kernel_boot = if request.arch == "x86_64" { qemu.Firmware(vm.firmware(qemu_config)?) } else { qemu.DirectKernel }
  ensure_file(request.outputs.disk, "profile-disk")
  ensure_file(request.outputs.generation, "profile-receipt")
  ensure_file(request.installer_iso, "installer-iso")
  ensure_file(request.installer_kernel, "installer-kernel")
  ensure_dir(request.work)
  if target_start == .Blank and topology == .VirtioControl and !(target_backend is .InstallerTargetNbd(_)) and target_backend != .InstallerTargetPowerCut { request.target_image.remove() }
  request.installer_log.remove()
  let target_esp_mib = host.installer_target_esp_mib()?
  let partition = image.root_partition(request.outputs.disk)?
  let image_mib = ceil_div(partition.length, 1MiB)
  ensure_dir(request.target_image.parent())
  if target_start == .Blank {
    if topology == .UsbSata or target_backend is .InstallerTargetNbd(_) or target_backend == .InstallerTargetPowerCut { request.target_image.write_new("") } else { request.target_image.write("") }
    request.target_image.truncate(disk_layout.ci_target_mib(target_esp_mib, image_mib, request.growth_mib) * 1MiB)
  }

  let nbd: ProcessHandle? = if let .InstallerTargetNbd(socket) = target_backend {
    let program = process.which("qemu-nbd")?
    let child = spawn process.command_argv(program, [program, "--socket", socket, "--format", "raw", "--persistent", request.target_image], stdout: fp"{request.work}/nbd.log", stderr: fp"{request.work}/nbd.log")?
    var ready = false
    defer {
      if !ready {
        if let Err(problem) = child.cancel(signal: "KILL") { eprint f"qemu-nbd cleanup failed: {problem.message}" }
      }
    }
    let deadline = time.monotonic()? + 10000000000
    while !socket.exists() {
      guard process.wait_timeout([child], 0ms)? == null else { fail "qemu-nbd exited before its socket was ready" }
      guard time.monotonic()? < deadline else { fail "qemu-nbd socket timed out" }
      time.sleep(50ms)
    }
    ready = true
    child
  } else { null }
  defer {
    if let child = nbd {
      if let Err(problem) = child.cancel(signal: "KILL") { eprint f"qemu-nbd cleanup failed: {problem.message}" }
    }
  }

  let install_started = time.monotonic()?
  let installer_qmp_socket = system_build.qmp_socket_path(fp"{request.work}/installer")
  installer_qmp_socket.remove()
  defer {
    if target_backend == .InstallerTargetPowerCut {
      if let Err(problem) = installer_qmp_socket.remove() { eprint f"power-cut QMP socket cleanup failed: {problem.message}" }
    }
  }
  var choices: List[Str] = []
  if let selected = request.profile_choice {
    choices += [f"LAPUTA_INSTALLER_PROFILE={installation_profile.installation_profile_name(selected)}"]
  }
  if target_start == .Erased { choices += ["LAPUTA_INSTALLER_ERASE=1"] }
  let firmware_words = [rejected_extra_word, @choices].join(" ")
  let kernel_cmdline = [payload.payload_installer_kernel_cmdline(request.arch), @choices].join(" ")
  let installer_argv = if topology == .UsbSata {
    let firmware = vm.firmware(qemu_config)?
    qemu.qemu_usb_sata_installer_argv(qemu_config, firmware, firmware_words, request.installer_iso, request.target_image, qemu.SerialFile(request.installer_log), installer_qmp_socket)?
  } else {
    qemu.qemu_installer_argv(
      qemu_config,
      kernel_boot,
      kernel_cmdline,
      firmware_words,
      qemu_memory(request.arch),
      request.installer_kernel,
      request.installer_iso,
      request.target_image,
      qemu.SerialFile(request.installer_log),
      installer_qmp_socket,
      medium:,
      target_backend:,
    )
  }
  print "installer qemu argv:" installer_argv.join(" ")

  let guest = vm.start(qemu_config.qemu, installer_argv, request.installer_log, request.installer_qemu_log)?
  defer vm.stop(guest)
  let watch_started = time.monotonic()?
  if nbd != null or target_backend == .InstallerTargetPowerCut {
    let deadline = watch_started + request.timeout_seconds * 1000000000
    let observed = if target_backend == .InstallerTargetPowerCut and power_cut_point == .Reconstruction {
      wait_for_installer_reconstruction(request, guest, installer_qmp_socket, watch_started, deadline)?
    } else if disconnect_point == .Copy {
      wait_for_installer_copy(request, guest, partition, target_esp_mib, image_mib, installer_qmp_socket, watch_started, deadline, target_backend == .InstallerTargetPowerCut)?
    } else {
      wait_for_disconnect_phase(request, guest, disconnect_point, installer_qmp_socket, watch_started, deadline)?
    }
    if target_backend == .InstallerTargetPowerCut {
      process.kill(guest.handle.pid, signal: "KILL")
      guard installer_power_cut_timely(time.monotonic()? - observed) else { fail "power cut was too late after copy observation" }
      guard let stopped = process.wait_timeout([guest.handle], 5s)? else { fail "power-cut guest did not stop" }
      guard stopped.status.signaled() and stopped.status.shell_code()? == 137 else { fail "guest exited before power cut" }
      return Err(InstallerProofError.TargetPowerCut("installer power was cut during image copy"))
    }
    guard let child = nbd else { fail "missing NBD server" }
    child.cancel(signal: "KILL")
    guard disconnect_point == .Copy or installer_power_cut_timely(time.monotonic()? - observed) else { fail "disconnect was too late after observing target writes" }
    let _ = vm.watch(guest, "LAPUTA_INSTALLER_CI_FAILED", ["LAPUTA_INSTALLER_CI_OK", "Kernel panic", "not syncing", "Attempted to kill init"], watch_started, deadline)?
    if disconnect_point == .Copy {
      installer_check_disconnect_log(request.installer_log)
    } else {
      let total_mib = disk_layout.ci_target_mib(target_esp_mib, image_mib, request.growth_mib)
      let layout = disk_layout.disk_layout(total_mib * 1MiB / disk_layout.layout_sector_bytes, target_esp_mib * 1MiB, disk_layout.ci_swap_bytes, partition.length)?
      let extent = match disconnect_point {
        EspWrite => layout.esp
        GrowWrite => layout.root_a
        StateWrite => layout.state
        Copy => { fail "copy has no phase extent" }
      }
      installer_check_disconnect_phase_log(request.installer_log, disconnect_point, extent)
    }
    let rows = qemu.qmp_query_blockstats(installer_qmp_socket, 5000)?
    guard installer_target_write_failed(rows) else { fail "QMP did not report a failed target write after disconnect" }
    return Err(InstallerProofError.TargetDisconnected("installer stopped after target disconnect"))
  }
  let failures = ["LAPUTA_INSTALLER_CI_FAILED", "Kernel panic", "not syncing", "Attempted to kill init"]
  let seen = match vm.watch(guest, "LAPUTA_INSTALLER_CI_OK", failures, watch_started, watch_started + request.timeout_seconds * 1000000000) {
    Ok(seen) => seen
    Err(vm.VmError.GuestFailed {marker}) => {
      if marker == "LAPUTA_INSTALLER_CI_FAILED" {
        if target_backend is qemu.InstallerTargetWriteError(_) {
          let rows = qemu.qmp_query_blockstats(installer_qmp_socket, 5000)?
          if installer_target_write_failed(rows) { return Err(InstallerProofError.TargetWriteError("injected target write failed")) }
        } else if medium is qemu.InstallerReadError(_) {
          let rows = qemu.qmp_query_blockstats(installer_qmp_socket, 5000)?
          if installer_medium_read_failed(rows) { return Err(InstallerProofError.MediumReadError("injected medium read failed")) }
        }
      }
      print_failure_logs(request.installer_log, request.installer_qemu_log)
      print f"failure marker: {marker}"
      return Err(InstallerProofError.Failed(kind: "qemu", message: f"failed while waiting for LAPUTA_INSTALLER_CI_OK"))
    }
    Err(vm.VmError.Deadline {phase: _}) => {
      print_failure_logs(request.installer_log, request.installer_qemu_log)
      return Err(InstallerProofError.Failed(kind: "qemu-timeout", message: f"timed out waiting for LAPUTA_INSTALLER_CI_OK"))
    }
    Err(vm.VmError.Exited {phase: _, status: _}) => {
      print_failure_logs(request.installer_log, request.installer_qemu_log)
      return Err(InstallerProofError.Failed(kind: "qemu-exit", message: f"qemu exited before LAPUTA_INSTALLER_CI_OK"))
    }
    Err(problem) => {
      print_failure_logs(request.installer_log, request.installer_qemu_log)
      return Err(problem)
    }
  }

  var clean_shutdown = false
  if seen.exited != null {
    clean_shutdown = seen.exited.ok
  } else {
    match qemu.qmp_quit(installer_qmp_socket, 5000) {
      Ok(_) => {}
      Err(problem) => {
        print f"installer QMP quit failed: {problem.message}"
      }
    }
    match vm.wait_exit(guest, time.monotonic()? + installer_shutdown_timeout_seconds * 1000000000) {
      Ok(status) => {
        clean_shutdown = status.ok
      }
      Err(vm.VmError.Deadline {phase: _}) => {
        print_failure_logs(request.installer_log, request.installer_qemu_log)
        print "installer guest did not exit after the QMP quit"
        vm.stop(guest)?
      }
      Err(problem) => {
        print_failure_logs(request.installer_log, request.installer_qemu_log)
        vm.stop(guest)?
        return Err(problem)
      }
    }
  }
  if ! clean_shutdown {
    vm.stop(guest)?
  }
  installer_qmp_socket.remove()
  if qemu.qemu_reports_failure(vm.qemu_log_text(request.installer_log, request.installer_qemu_log)?, ["Kernel panic", "not syncing", "Attempted to kill init"]) {
    print_failure_logs(request.installer_log, request.installer_qemu_log)
    return Err(InstallerProofError.Failed(kind: "qemu", message: f"LAPUTA_INSTALLER_CI_OK was followed by a kernel panic"))
  }

  let install_ms = (time.monotonic()? - install_started) / 1000000
  let receipt_sha256 = hash.sha256(request.outputs.generation)?.hex()
  let reports = installer_phase_reports(request.installer_log)?
  check_phase_reports(reports, receipt_sha256)
  match kernel_boot {
    qemu.DirectKernel => {}
    qemu.Firmware(_) => {
      guard stub_dropped_word_line in request.installer_log.read_text()? else {
        return Err(InstallerProofError.Failed(kind: "stub", message: f"the EFI stub did not report dropping {rejected_extra_word}"))
      }
    }
  }
  check_installed_filesystem(request.root, request.work, request.arch, request.target_image)

  Ok({
    qemu_config,
    kernel_boot,
    build_ms: 0,
    install_ms,
    receipt_sha256,
    reports,
    target_esp_mib,
    image_mib,
    growth_mib: request.growth_mib,
    clean_shutdown,
  })
}
