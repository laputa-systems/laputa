##! Host proof that an installed disk starts a candidate generation once, confirms it, rolls it back, returns to the confirmed generation without a hand on the machine when a candidate is not confirmed, panics or hangs before userspace, or stops running its processes, refuses to activate on firmware that keeps no variables, leaves no saved file behind, survives a power cut at every step, and boots with a full state filesystem.
use system.container_output
use system.installed_activation
use system.installed_boot
use system.installed_loader
use system.installer_disk
use system.qemu
use vmlib.vm

const running_marker = "LAPUTA_GENERATION_RUNNING "
const done_marker = "LAPUTA_GENERATION_PROOF_OK"
const health_marker = "LAPUTA_ACTIVATION_HEALTH"
const bundle_slack_mib = 64
const block_bytes = 4096
const init_opening = b"#!/bin/xsh --\nerror XinitError"
const init_panic = "Requested init /init failed"
const watchdog_reset = "softdog: Initiating system reboot"
const watchdog_margin_ms = 60000

## What a guest reports about the generation it booted.
export type RunningGeneration = {release: Str, root: Str, generation: Str}

## The raw installed disk, qcow2 disks holding the second generation's bundle and one whose kernel panics before userspace, and how to boot them.
export type InstalledGenerationRequest = {plan: installed_boot.InstalledBootPlan, disk: Path, bundle_disk: Path, panicking_disk: Path}

## Which generation was running once a power cut at one step of an activation or a confirmation was settled, and whether early boot had to finish a confirmation first.
export type LoaderCut = {step: Str, release: Str, root: Str, finished: Bool}

## The two generations the proof moved between, and the outcome of every cut.
export type InstalledGenerationResult = {first: RunningGeneration, second: RunningGeneration, cuts: List[LoaderCut]}

## The byte offset in DISK of the only block that starts with OPENING.
export proc only_block(disk: Path, name: Str, opening: Bytes) [fs, error] -> Result[Int, Error] {
  let size = disk.metadata()?.size
  var found: List[Int] = []
  var offset = 0
  while offset < size {
    found += [offset] when bytes.read_at(disk, offset, block_bytes)?.starts_with(opening)
    offset += block_bytes
  }
  guard found.len() == 1 else { fail f"{disk} holds {found.len()} copies of {name}" }
  found[0]
}

## Copy the published profile bundle in BUNDLE to OUTPUT and break its /init, so its kernel panics as it starts userspace. One byte of white space in the receipt makes it another generation.
export proc write_panicking_bundle(bundle: Path, output: Path) [fs, error] -> Result[Unit, Error] {
  output.remove()
  output.mkdir()
  for name in installed_activation.bundle_file_names {
    let _ = fs.copy_file(fp"{bundle}/{name}", fp"{output}/{name}", sparse: "auto")?
  }

  let disk = fp"{output}/disk.img"
  let receipt_file = fp"{output}/generation.json"
  let receipt = receipt_file.read_bytes()?
  let last = receipt.len() - 1
  guard receipt[last..] == b"\n" else { fail f"{bundle} has a receipt this cannot change in place" }
  let init_at = only_block(disk, "/init", init_opening)?
  let tail = last / block_bytes * block_bytes
  let tail_at = only_block(disk, "the receipt's last block", receipt[tail..])?
  let _ = bytes.write_at(disk, init_at, b"??", create: false)?
  for target in [{file: disk, at: tail_at + last - tail}, {file: receipt_file, at: last}] {
    let _ = bytes.write_at(target.file, target.at, b" ", create: false)?
  }
  container_output.write_bundle_sums(
    fp"{output}/{installed_activation.bundle_sums_name}",
    [{name, source: fp"{output}/{name}"} for name in installed_activation.bundle_file_names],
  )
}

## Write a qcow2 disk NAME below WORK whose ext4 filesystem holds the published profile bundle in BUNDLE.
export proc write_bundle_disk(bundle: Path, work: Path, name: Str = "second-bundle") [fs, process, error] -> Result[Path, Error] {
  let staging = fp"{work}/{name}.files"
  let output = fp"{work}/{name}.qcow2"
  staging.remove()
  staging.mkdir(parents: true)
  defer staging.remove()
  var size = 0
  for file_name in [@installed_activation.bundle_file_names, installed_activation.bundle_sums_name] {
    let source = fp"{bundle}/{file_name}"
    guard source.is_file()? else { fail f"{bundle} is not a published profile bundle: it has no {file_name}" }
    let _ = fs.copy_file(source, fp"{staging}/{file_name}", sparse: "auto")?
    size += source.metadata()?.size
  }

  write_directory_disk(staging, output, size / 1MiB + size / 20MiB + bundle_slack_mib)
  output
}

## Write a qcow2 disk OUTPUT of MIB MiB whose ext4 filesystem holds what is in DIRECTORY.
export proc write_directory_disk(directory: Path, output: Path, mib: Int) [fs, process, error] -> Result[Unit, Error] {
  let raw = fp"{output}.raw"
  raw.remove()
  defer raw.remove()
  let formatter = process.which("mkfs.ext4") ?? p"/sbin/mkfs.ext4"
  run $formatter "-q" "-F" "-d" $directory $raw f"{mib}M"
  installer_disk.installer_disk_qcow2_from_raw(raw, output)
}

pure failures(request: InstalledGenerationRequest) -> List[Str] {
  [
    @qemu.profile_failure_markers(request.plan.profile),
    "LAPUTA_STATE_RESCUE",
    "LAPUTA_STATE_PROOF_FAILED",
    "LAPUTA_GENERATION_PROOF_FAILED",
    "LAPUTA_GENERATION_ERROR",
  ]
}

## The generation a guest console reports, from its last report line.
export pure running_generation(console: Str) -> Result[RunningGeneration, Error] {
  let reports = [line for line in console.lines() if running_marker in line]
  guard ! reports.is_empty() else { fail "the guest did not report its generation" }
  json.decode(reports[-1].split(running_marker, maxsplit: 1)[1].trim())?.require(RunningGeneration)
}

proc start_action(request: InstalledGenerationRequest, label: Str, disk: Path, action: Str, words: List[Str], bundle_disk: Path) -> Result[installed_boot.InstalledBoot, Error] {
  installed_boot.start_boot(request.plan, label, disk, qemu.Qcow2Overlay, [f"LAPUTA_GENERATION_PROOF={action}", @words], qemu.ExtraDisk("bundle", bundle_disk))
}

proc await_action(request: InstalledGenerationRequest, boot: installed_boot.InstalledBoot, label: Str, action: Str, also: List[Str]) -> Result[RunningGeneration, Error] {
  for marker in [@also, f"{done_marker} {action}"] {
    let _ = installed_boot.await_marker(boot, marker, failures(request))?
  }
  let running = running_generation(installed_boot.boot_console(boot)?)?
  print f"{label}: {action} on {running.release} from {running.root}"
  running
}

## Boot DISK, run ACTION in the guest, wait for every marker in ALSO, and cut the power.
export proc run_action(request: InstalledGenerationRequest, label: Str, disk: Path, action: Str, words: List[Str] = [], also: List[Str] = [], bundle_disk: Path? = null) [fs, process, time, error] -> Result[RunningGeneration, Error] {
  let boot = start_action(request, label, disk, action, words, bundle_disk ?? request.bundle_disk)?
  defer vm.stop(boot.guest)
  await_action(request, boot, label, action, also)
}

## Fail unless LABEL booted EXPECTED.
export proc require_running(label: Str, actual: RunningGeneration, expected: RunningGeneration) [error] -> Result[Unit, Error] {
  guard actual == expected else {
    fail f"{label} booted {json.encode(actual)?}, not {json.encode(expected)?}"
  }
}

## A second machine NAME whose disk and firmware variables start as those of BASE.
export proc fork_machine(request: InstalledGenerationRequest, base: Path, name: Str) [fs, process, error] -> Result[Path, Error] {
  let disk = fp"{request.plan.work}/{name}.qcow2"
  let store = installed_boot.variable_store(disk)
  let variables = installed_boot.variable_store(base)
  vm.overlay(base, disk)
  store.remove()
  installer_disk.installer_disk_copy_vars(variables, store) when variables.exists()
  disk
}

## Remove the machine DISK and what its firmware remembers.
export proc remove_machine(disk: Path) [fs, error] -> Result[Unit, Error] {
  disk.remove()
  installed_boot.variable_store(disk).remove()
}

proc prove_round_trip(request: InstalledGenerationRequest, disk: Path, activated: Path) -> Result[List[RunningGeneration], Error] {
  let token = random.bytes(8)?.hex()
  let keep = [f"LAPUTA_STATE_PROOF_CHECK={token}"]
  let kept = [f"LAPUTA_STATE_PROOF_FOUND {token}"]
  let healthy = if request.plan.profile.development { kept } else { [@kept, health_marker] }
  let first = run_action(request, "activate", disk, "activate", [f"LAPUTA_STATE_PROOF_WRITE={token}"], [f"LAPUTA_STATE_PROOF_WRITTEN {token}"])?
  disk.copy(to: activated, overwrite: true)
  installer_disk.installer_disk_copy_vars(installed_boot.variable_store(disk), installed_boot.variable_store(activated))

  let second = run_action(request, "confirm", disk, "confirm", keep, healthy)?
  guard second.release != first.release and second.root != first.root and second.generation != first.generation else {
    fail f"activation changed too little: {json.encode(first)?} to {json.encode(second)?}"
  }

  require_running("the confirmed generation", run_action(request, "rollback", disk, "rollback", keep, kept)?, second)
  require_running("the rolled back generation", run_action(request, "confirm-rollback", disk, "confirm", keep, healthy)?, first)
  require_running("the confirmed rollback", run_action(request, "after-rollback", disk, "report", keep, kept)?, first)
  [first, second]
}

pure fell_back(first: RunningGeneration, reason: Str) -> List[Str] {
  [f"LAPUTA_GENERATION_FELL_BACK {first.generation}", reason]
}

# Wait for the machine to reset itself, which ends QEMU.
proc await_reset(boot: installed_boot.InstalledBoot, occasion: Str) {
  if vm.wait_exit(boot.guest, boot.deadline) is Err(_) {
    return Err(installed_boot.fail_boot(boot, f"the machine did not reboot {occasion}"))
  }
}

# Wait for the watchdog to reset the machine, and return the milliseconds since power-on. On aarch64 the PL011 driver prints from a kernel thread, so the reset loses the watchdog's own message: there a reset counts that comes no sooner than its margin and without a panic.
proc await_watchdog(request: InstalledGenerationRequest, boot: installed_boot.InstalledBoot, occasion: Str, failed: List[Str]) -> Result[Int, Error] {
  if request.plan.config.target.arch != "aarch64" {
    let fired = installed_boot.await_marker(boot, watchdog_reset, failed)?
    await_reset(boot, occasion)
    return Ok(fired)
  }

  await_reset(boot, occasion)
  let elapsed = (time.monotonic()? - boot.started) / 1000000
  let console = installed_boot.boot_console(boot)?
  guard elapsed >= watchdog_margin_ms else { return Err(installed_boot.fail_boot(boot, f"the machine reset {elapsed} ms after power-on, before the watchdog could")) }
  for marker in ["Kernel panic", @failed] {
    guard marker not in console else { return Err(installed_boot.fail_boot(boot, f"the console has {marker}")) }
  }
  Ok(elapsed)
}

# Boot DISK, wait for early boot to say MARKER, and for the reboot into the generation it returned to.
proc expect_return(request: InstalledGenerationRequest, label: Str, disk: Path, marker: Str) {
  let boot = installed_boot.start_boot(request.plan, label, disk, qemu.Qcow2Overlay, [])?
  defer vm.stop(boot.guest)
  let _ = installed_boot.await_marker(boot, marker, failures(request))?
  await_reset(boot, "into the fallback")
}

# A candidate that nobody confirms runs once.
proc prove_fallback(request: InstalledGenerationRequest, activated: Path, first: RunningGeneration, second: RunningGeneration) {
  let disk = fork_machine(request, activated, "fallback")?
  require_running("the candidate", run_action(request, "attempt", disk, "report")?, second)
  require_running("the fallback", run_action(request, "fallback", disk, "report", also: fell_back(first, "was not confirmed"))?, first)
  remove_machine(disk)
}

# Cut the power as soon as early boot has said that it fell back.
proc prove_fallback_cut(request: InstalledGenerationRequest, activated: Path, first: RunningGeneration, second: RunningGeneration) {
  let disk = fork_machine(request, activated, "fallback-cut")?
  require_running("the first attempt", run_action(request, "fallback-cut-attempt", disk, "report")?, second)
  let boot = installed_boot.start_boot(request.plan, "fallback-cut", disk, qemu.Qcow2Overlay, [])?
  defer vm.stop(boot.guest)
  let _ = installed_boot.await_marker(boot, f"LAPUTA_GENERATION_FELL_BACK {first.generation}", failures(request))?
  boot.guest.handle.cancel(signal: "KILL")
  require_running("a cut fallback", run_action(request, "fallback-cut-after", disk, "report")?, first)
  remove_machine(disk)
}

# The candidate's kernel panics before userspace and reboots by itself, so nothing on the disk learns of the boot. The next one is the confirmed generation, which can still activate a sound one.
proc prove_panic(request: InstalledGenerationRequest, base: Path, first: RunningGeneration, second: RunningGeneration) {
  let disk = fork_machine(request, base, "panic")?
  require_running("the panicking candidate's activation", run_action(request, "panic-activate", disk, "activate", bundle_disk: request.panicking_disk)?, first)
  let boot = installed_boot.start_boot(request.plan, "panic", disk, qemu.Qcow2Overlay, [])?
  defer vm.stop(boot.guest)
  let _ = installed_boot.await_marker(boot, init_panic, ["LAPUTA_STATE_MOUNTED", running_marker])?
  await_reset(boot, "after the panic")
  guard second.release in installed_boot.boot_console(boot)? else { fail f"the panic was not on {second.release}" }
  print f"panic: {init_panic}"

  let after = run_action(request, "panic-after", disk, "activate", also: fell_back(first, "did not reach its early userspace"))?
  require_running("the boot after a panic", after, first)
  require_running("the next candidate", run_action(request, "panic-second", disk, "report")?, second)
  remove_machine(disk)
}

# The candidate's kernel hangs in a driver's probe, before userspace: a disk never answers the read of its partition table. The watchdog resets the machine.
proc prove_hang(request: InstalledGenerationRequest, activated: Path, first: RunningGeneration) {
  let disk = fork_machine(request, activated, "hang")?
  let boot = installed_boot.start_boot(request.plan, "hang", disk, qemu.Qcow2Overlay, [], qemu.UnansweringDisk)?
  defer vm.stop(boot.guest)
  let fired = await_watchdog(request, boot, "after the hang", ["LAPUTA_STATE_MOUNTED", running_marker])?
  print f"hang: the watchdog reset the machine {fired} ms after power-on"

  let after = run_action(request, "hang-after", disk, "report", also: fell_back(first, "did not reach its early userspace"))?
  require_running("the boot after a hang", after, first)
  remove_machine(disk)
}

# A candidate whose processes stop running is reset too.
proc prove_stall(request: InstalledGenerationRequest, activated: Path, first: RunningGeneration, second: RunningGeneration) {
  let disk = fork_machine(request, activated, "stall")?
  let boot = start_action(request, "stall", disk, "stall", [], request.bundle_disk)?
  defer vm.stop(boot.guest)
  let _ = installed_boot.await_marker(boot, "LAPUTA_GENERATION_STALLED", failures(request))?
  let _ = await_watchdog(request, boot, "after the stall", failures(request))?
  require_running("the stalled candidate", running_generation(installed_boot.boot_console(boot)?)?, second)
  require_running("the boot after a stall", run_action(request, "stall-after", disk, "report", also: fell_back(first, "was not confirmed"))?, first)
  remove_machine(disk)
}

# Neither a sound candidate nor the confirmed generation is reset when the watchdog's time is over.
proc prove_watchdog_kept(request: InstalledGenerationRequest, activated: Path, first: RunningGeneration, second: RunningGeneration) {
  let disk = fork_machine(request, activated, "outlast")?
  require_running("the candidate past the watchdog's time", run_action(request, "outlast-candidate", disk, "outlast")?, second)
  require_running("the confirmed generation past the watchdog's time", run_action(request, "outlast-confirmed", disk, "outlast")?, first)
  remove_machine(disk)
}

# Start the activation of the second bundle in DISK and wait for it to be refused with MESSAGE.
proc expect_refusal(request: InstalledGenerationRequest, label: Str, disk: Path, words: List[Str], message: Str, action = "activate") {
  let boot = start_action(request, label, disk, action, words, request.bundle_disk)?
  defer vm.stop(boot.guest)
  let _ = installed_boot.await_marker(boot, message, [@qemu.profile_failure_markers(request.plan.profile), done_marker])?
  let _ = installed_boot.await_marker(boot, "LAPUTA_GENERATION_PROOF_FAILED", [done_marker])?
  print f"{label}: refused: {message}"
}

# Firmware that loses its variables at power-off keeps the confirmed generation, and is not trusted again until a boot entry outlives a restart.
proc prove_lost_variables(request: InstalledGenerationRequest, activated: Path, first: RunningGeneration, second: RunningGeneration) {
  let disk = fork_machine(request, activated, "lost-variables")?
  let store = installed_boot.variable_store(disk)
  let refusal = "this firmware lost the boot entry of an earlier activation"
  store.remove()
  require_running("firmware without its variables", run_action(request, "lost-variables", disk, "report", also: fell_back(first, "it does not keep its variables"))?, first)
  store.remove()
  expect_refusal(request, "lost-variables-first", disk, [], refusal)
  store.remove()
  expect_refusal(request, "lost-variables-again", disk, [], refusal)
  require_running("firmware that keeps its variables again", run_action(request, "kept-variables", disk, "activate")?, first)
  require_running("the candidate it starts", run_action(request, "kept-variables-after", disk, "report")?, second)
  remove_machine(disk)
}

# A machine that UEFI firmware did not start has no variables, so no loader can be started once and nothing on the disk may change. QEMU starts the kernel here, in place of the loader that names the root slot and its generation.
proc prove_no_variables(request: InstalledGenerationRequest, base: Path, first: RunningGeneration) {
  let disk = fork_machine(request, base, "no-variables")?
  let without_firmware = {...request, plan: {...request.plan, kernel_boot: qemu.DirectKernel}}
  let words = [f"root=/dev/{first.root}", f"{installed_loader.generation_word}{first.generation}"]
  expect_refusal(without_firmware, "no-variables", disk, words, "this system was not started by UEFI firmware that offers its variables")
  require_running("the boot after a refusal", run_action(request, "no-variables-after", disk, "report")?, first)
  remove_machine(disk)
}

# A generation that expects another state format is refused, and the running one still boots.
proc prove_other_state_format(request: InstalledGenerationRequest, base: Path, first: RunningGeneration) {
  let disk = fork_machine(request, base, "other-state")?
  let refusal = "expects state format laputa-maintained-state-2 and this system has laputa-maintained-state-1; nothing was changed"
  expect_refusal(request, "other-state", disk, [], refusal, "activate-other-state")
  require_running("the boot after another state format", run_action(request, "other-state-after", disk, "report")?, first)
  remove_machine(disk)
}

# Files saved outside the state trees stop an update until they are copied.
proc prove_saved_files(request: InstalledGenerationRequest, base: Path, first: RunningGeneration, second: RunningGeneration) {
  let disk = fork_machine(request, base, "saved-files")?
  require_running("the activation that copies saved files", run_action(request, "saved-files", disk, "activate-saving")?, first)
  require_running("the generation after saved files", run_action(request, "saved-files-after", disk, "report-saved")?, second)
  remove_machine(disk)
}

# A full state filesystem takes no record, so the candidate's boot cannot be counted and falls back. The first generation then boots on the full filesystem.
proc prove_full_state(request: InstalledGenerationRequest, base: Path, first: RunningGeneration) {
  let disk = fork_machine(request, base, "full-state")?
  require_running("the activation that fills the state", run_action(request, "fill-state", disk, "activate-and-fill")?, first)
  expect_return(request, "full-state-return", disk, "LAPUTA_GENERATION_UNCOUNTED")
  require_running("the first generation on full state", run_action(request, "full-state", disk, "report", also: ["LAPUTA_STATE_MOUNTED", "LAPUTA_GENERATION_UNRECORDED"])?, first)
  remove_machine(disk)
}

# Nothing names a slot that was only half written, and activating again writes all of it.
proc prove_slot_cut(request: InstalledGenerationRequest, base: Path, first: RunningGeneration, second: RunningGeneration) {
  let disk = fork_machine(request, base, "slot-cut")?
  cut_at(request, disk, "activate", "slot-partial")
  require_running("a cut slot", run_action(request, "slot-cut-again", disk, "activate")?, first)
  require_running("the rewritten slot", run_action(request, "slot-cut-after", disk, "report")?, second)
  remove_machine(disk)
}

proc cut_at(request: InstalledGenerationRequest, disk: Path, action: Str, name: Str) {
  cut_action(request, f"cut-{name}", disk, action, [f"LAPUTA_GENERATION_PROOF_STOP_AT={name}"], f"LAPUTA_LOADER_STOPPED {name}")
}

## Boot DISK, start ACTION in the guest, and cut the power when the console says MARKER.
export proc cut_action(request: InstalledGenerationRequest, label: Str, disk: Path, action: Str, words: List[Str], marker: Str) [fs, process, time, error] -> Result[Unit, Error] {
  let boot = start_action(request, label, disk, action, words, request.bundle_disk)?
  defer vm.stop(boot.guest)
  let _ = installed_boot.await_marker(boot, marker, failures(request))?
  boot.guest.handle.cancel(signal: "KILL")
}

# Cut an activation at every step of writing the next loader. The confirmed generation boots, and activating again finishes the work.
proc prove_activation_cuts(request: InstalledGenerationRequest, base: Path, first: RunningGeneration, second: RunningGeneration) -> Result[List[LoaderCut], Error] {
  var cuts: List[LoaderCut] = []
  for step in installed_loader.next_steps() {
    let name = installed_loader.loader_step_name(step)
    let disk = fork_machine(request, base, f"cut-{name}")?
    cut_at(request, disk, "activate", name)
    let after = run_action(request, f"after-{name}", disk, "activate")?
    require_running(f"a cut at {name}", after, first)
    require_running(f"the activation finished after {name}", run_action(request, f"finished-{name}", disk, "report")?, second)
    cuts += [LoaderCut(step: name, release: after.release, root: after.root, finished: false)]
    remove_machine(disk)
  }
  cuts
}

# Boot DISK until a boot stays up, through at most one in which early boot finishes the confirmation of GENERATION and reboots. Return what then runs and whether there was such a boot.
proc finish_confirmation(request: InstalledGenerationRequest, disk: Path, name: Str, generation: Str) -> Result[LoaderCut, Error] {
  let label = f"after-{name}"
  let boot = start_action(request, label, disk, "report", [], request.bundle_disk)?
  defer vm.stop(boot.guest)
  let seen = vm.watch(boot.guest, f"{done_marker} report", failures(request), boot.started, boot.deadline)
  let finished = seen is Err(vm.VmError.Exited {phase: _, status: _})
  let running = if finished {
    guard f"LAPUTA_GENERATION_RESTORED {generation}" in installed_boot.boot_console(boot)? else {
      return Err(installed_boot.fail_boot(boot, f"the boot after a cut at {name} ended without finishing the confirmation"))
    }
    run_action(request, f"finished-{name}", disk, "report")?
  } else {
    await_action(request, boot, label, "report", [])?
  }
  LoaderCut(step: name, release: running.release, root: running.root, finished:)
}

# Cut a confirmation at every step of replacing the live loader. Before the rename the old loader is live, and its early boot finishes the confirmation; after it the confirmed one is. Right after the rename, which is not written out yet, either may be.
proc prove_confirmation_cuts(request: InstalledGenerationRequest, activated: Path, second: RunningGeneration) -> Result[List[LoaderCut], Error] {
  var renamed = false
  var cuts: List[LoaderCut] = []
  for step in installed_loader.replace_steps() {
    let name = installed_loader.loader_step_name(step)
    let disk = fork_machine(request, activated, f"cut-{name}")?
    cut_at(request, disk, "confirm", name)
    let cut = finish_confirmation(request, disk, name, second.generation)?
    guard cut.release == second.release and cut.root == second.root else { fail f"a cut at {name} ended on {json.encode(cut)?}" }
    guard renamed or step == .LoaderRenamed or cut.finished else { fail f"a cut at {name}, before the rename, left the new loader live" }
    guard ! renamed or ! cut.finished else { fail f"a cut at {name}, after the rename, left the old loader live" }
    require_running(f"the boot after a finished cut at {name}", run_action(request, f"settled-{name}", disk, "report")?, second) when cut.finished
    renamed = renamed or step == .LoaderRenamed
    cuts += [cut]
    remove_machine(disk)
  }
  cuts
}

## Prove activation, confirmation, rollback, every way back to the confirmed generation, the refusals, a full state filesystem, and every cut on copies of an installed disk.
export proc prove_installed_generation(request: InstalledGenerationRequest) [fs, process, net, env, time, error] -> Result[InstalledGenerationResult, Error] {
  request.plan.work.remove()
  request.plan.work.mkdir()
  let base = fp"{request.plan.work}/base.qcow2"
  let activated = fp"{request.plan.work}/activated.qcow2"
  installer_disk.installer_disk_qcow2_from_raw(request.disk, base)
  let disk = fork_machine(request, base, "disk")?
  let pair = prove_round_trip(request, disk, activated)?
  remove_machine(disk)
  prove_fallback(request, activated, pair[0], pair[1])
  prove_fallback_cut(request, activated, pair[0], pair[1])
  prove_panic(request, base, pair[0], pair[1])
  prove_hang(request, activated, pair[0])
  prove_stall(request, activated, pair[0], pair[1])
  prove_watchdog_kept(request, activated, pair[0], pair[1])
  prove_lost_variables(request, activated, pair[0], pair[1])
  prove_no_variables(request, base, pair[0])
  prove_other_state_format(request, base, pair[0])
  prove_saved_files(request, base, pair[0], pair[1])
  prove_full_state(request, base, pair[0])
  prove_slot_cut(request, base, pair[0], pair[1])
  let cuts = [@prove_activation_cuts(request, base, pair[0], pair[1])?, @prove_confirmation_cuts(request, activated, pair[1])?]
  remove_machine(activated)
  remove_machine(base)
  InstalledGenerationResult(first: pair[0], second: pair[1], cuts:)
}
