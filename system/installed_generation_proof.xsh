##! Host proof that an installed disk activates a generation with another kernel, rolls it back, boots one of the two after a power cut in the slot write, in a fallback, and at every step of the loader replacement, and boots with a full state filesystem.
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

## What a guest reports about the generation it booted.
export type RunningGeneration = {release: Str, root: Str, generation: Str}

## The raw installed disk, a qcow2 disk holding the second generation's bundle, and how to boot them.
export type InstalledGenerationRequest = {plan: installed_boot.InstalledBootPlan, disk: Path, bundle_disk: Path}

## Which generation booted after a power cut at one step of the loader replacement.
export type LoaderCut = {step: Str, release: Str, root: Str}

## The two generations the proof moved between, and the outcome of every cut.
export type InstalledGenerationResult = {first: RunningGeneration, second: RunningGeneration, cuts: List[LoaderCut]}

## Write a qcow2 disk below WORK whose ext4 filesystem holds the published profile bundle in BUNDLE.
export proc write_bundle_disk(bundle: Path, work: Path) [fs, process, error] -> Result[Path, Error] {
  let staging = fp"{work}/second-bundle"
  let raw = fp"{work}/second-bundle.ext4"
  let output = fp"{work}/second-bundle.qcow2"
  staging.remove()
  staging.mkdir(parents: true)
  defer staging.remove()
  var size = 0
  for name in [@installed_activation.bundle_file_names, installed_activation.bundle_sums_name] {
    let source = fp"{bundle}/{name}"
    guard source.is_file()? else { fail f"{bundle} is not a published profile bundle: it has no {name}" }
    let _ = fs.copy_file(source, fp"{staging}/{name}", sparse: "auto")?
    size += source.metadata()?.size
  }

  raw.remove()
  let formatter = process.which("mkfs.ext4") ?? p"/sbin/mkfs.ext4"
  let mib = size / 1MiB + size / 20MiB + bundle_slack_mib
  run $formatter "-q" "-F" "-d" $staging $raw f"{mib}M"
  installer_disk.installer_disk_qcow2_from_raw(raw, output)
  raw.remove()
  output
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

# Boot DISK, run ACTION in the guest, wait for every marker in ALSO, and cut the power.
proc run_action(request: InstalledGenerationRequest, label: Str, disk: Path, action: Str, words: List[Str] = [], also: List[Str] = []) -> Result[RunningGeneration, Error] {
  let boot = installed_boot.start_boot(
    request.plan,
    label,
    disk,
    qemu.Qcow2Overlay,
    [f"LAPUTA_GENERATION_PROOF={action}", @words],
    qemu.ExtraDisk("bundle", request.bundle_disk),
  )?
  defer vm.stop(boot.guest)
  for marker in [@also, f"{done_marker} {action}"] {
    let _ = installed_boot.await_marker(boot, marker, failures(request))?
  }
  let running = running_generation(installed_boot.boot_console(boot)?)?
  print f"{label}: {action} on {running.release} from {running.root}"
  running
}

proc require_running(label: Str, actual: RunningGeneration, expected: RunningGeneration) {
  guard actual == expected else {
    fail f"{label} booted {json.encode(actual)?}, not {json.encode(expected)?}"
  }
}

proc prove_round_trip(request: InstalledGenerationRequest, disk: Path, activated: Path) -> Result[List[RunningGeneration], Error] {
  let token = random.bytes(8)?.hex()
  let keep = [f"LAPUTA_STATE_PROOF_CHECK={token}"]
  let kept = f"LAPUTA_STATE_PROOF_FOUND {token}"
  let first = run_action(request, "activate", disk, "activate", [f"LAPUTA_STATE_PROOF_WRITE={token}"], [f"LAPUTA_STATE_PROOF_WRITTEN {token}"])?
  disk.copy(to: activated, overwrite: true)

  let second = run_action(request, "confirm", disk, "confirm", keep, [kept, health_marker])?
  guard second.release != first.release and second.root != first.root and second.generation != first.generation else {
    fail f"activation changed too little: {json.encode(first)?} to {json.encode(second)?}"
  }

  require_running("the confirmed generation", run_action(request, "rollback", disk, "rollback", keep, [kept])?, second)
  require_running("the rolled back generation", run_action(request, "confirm-rollback", disk, "confirm", keep, [kept, health_marker])?, first)
  [first, second]
}

# Boot DISK, wait for early boot to say MARKER, and for the reboot into the generation it returned to.
proc expect_return(request: InstalledGenerationRequest, label: Str, disk: Path, marker: Str) {
  let boot = installed_boot.start_boot(request.plan, label, disk, qemu.Qcow2Overlay, [])?
  defer vm.stop(boot.guest)
  let _ = installed_boot.await_marker(boot, marker, failures(request))?
  if vm.wait_exit(boot.guest, boot.deadline) is Err(_) {
    return Err(installed_boot.fail_boot(boot, "the machine did not reboot into the fallback"))
  }
}

# Without a confirmation the candidate boots twice, and the third boot puts the first generation back and reboots.
proc prove_fallback(request: InstalledGenerationRequest, disk: Path, first: RunningGeneration, second: RunningGeneration) {
  for attempt in [1, 2] {
    require_running(f"attempt {attempt}", run_action(request, f"attempt-{attempt}", disk, "report")?, second)
  }

  expect_return(request, "attempt-3", disk, f"LAPUTA_GENERATION_FELL_BACK {first.generation}")
  require_running("the fallback", run_action(request, "fallback", disk, "report")?, first)
}

# The record already names the first generation when the power goes, and the loader still names the second.
proc prove_fallback_cut(request: InstalledGenerationRequest, activated: Path, first: RunningGeneration, second: RunningGeneration) {
  let disk = fp"{request.plan.work}/fallback-cut.qcow2"
  vm.overlay(activated, disk)
  require_running("the first attempt", run_action(request, "fallback-cut-attempt", disk, "report")?, second)
  cut_at(request, disk, "settle", "fallback-recorded")
  expect_return(request, "fallback-cut-return", disk, f"LAPUTA_GENERATION_RESTORED {first.generation}")
  require_running("a cut fallback", run_action(request, "fallback-cut-after", disk, "report")?, first)
  disk.remove()
}

# A full state filesystem takes no record, so the candidate's next boot cannot be counted and falls back. The first generation then boots on the full filesystem.
proc prove_full_state(request: InstalledGenerationRequest, activated: Path, first: RunningGeneration, second: RunningGeneration) {
  let disk = fp"{request.plan.work}/full-state.qcow2"
  vm.overlay(activated, disk)
  require_running("the filled candidate", run_action(request, "fill-state", disk, "fill-state")?, second)
  expect_return(request, "full-state-return", disk, "LAPUTA_GENERATION_UNCOUNTED")
  require_running("the first generation on full state", run_action(request, "full-state", disk, "report", also: ["LAPUTA_STATE_MOUNTED"])?, first)
  disk.remove()
}

# Nothing names a slot that was only half written, and activating again writes all of it.
proc prove_slot_cut(request: InstalledGenerationRequest, base: Path, first: RunningGeneration, second: RunningGeneration) {
  let disk = fp"{request.plan.work}/slot-cut.qcow2"
  vm.overlay(base, disk)
  cut_at(request, disk, "activate", "slot-partial")
  require_running("a cut slot", run_action(request, "slot-cut-again", disk, "activate")?, first)
  require_running("the rewritten slot", run_action(request, "slot-cut-after", disk, "report")?, second)
  disk.remove()
}

proc cut_at(request: InstalledGenerationRequest, disk: Path, action: Str, name: Str) {
  let boot = installed_boot.start_boot(
    request.plan,
    f"cut-{name}",
    disk,
    qemu.Qcow2Overlay,
    [f"LAPUTA_GENERATION_PROOF={action}", f"LAPUTA_GENERATION_PROOF_STOP_AT={name}"],
    qemu.ExtraDisk("bundle", request.bundle_disk),
  )?
  defer vm.stop(boot.guest)
  let _ = installed_boot.await_marker(boot, f"LAPUTA_LOADER_STOPPED {name}", failures(request))?
  boot.guest.handle.cancel(signal: "KILL")
}

# Cut the power at the first step, once the candidate is staged, then at every later step of the interrupted activation's second run.
proc prove_cuts(request: InstalledGenerationRequest, base: Path, first: RunningGeneration, second: RunningGeneration) -> Result[List[LoaderCut], Error] {
  let steps = installed_loader.loader_steps()
  let staged = fp"{request.plan.work}/staged.qcow2"
  vm.overlay(base, staged)
  cut_at(request, staged, "activate", installed_loader.loader_step_name(steps[0]))
  var renamed = false
  var cuts: List[LoaderCut] = []
  for step in steps {
    let name = installed_loader.loader_step_name(step)
    let disk = fp"{request.plan.work}/cut-{name}.qcow2"
    vm.overlay(staged, disk)
    cut_at(request, disk, "activate", name) when step != steps[0]
    let after = run_action(request, f"after-{name}", disk, "report")?
    guard after == first or after == second else { fail f"a cut at {name} booted {json.encode(after)?}" }
    guard renamed or step == .LoaderRenamed or after == first else { fail f"a cut at {name}, before the rename, left the new loader live" }
    guard ! renamed or after == second else { fail f"a cut at {name}, after the rename, left the old loader live" }
    renamed = renamed or step == .LoaderRenamed
    cuts += [LoaderCut(step: name, release: after.release, root: after.root)]
    disk.remove()
  }
  staged.remove()
  cuts
}

## Prove activation, confirmation, rollback, fallback, a full state filesystem, and every cut on copies of an installed disk.
export proc prove_installed_generation(request: InstalledGenerationRequest) [fs, process, net, env, time, error] -> Result[InstalledGenerationResult, Error] {
  request.plan.work.remove()
  request.plan.work.mkdir(parents: true)
  let base = fp"{request.plan.work}/base.qcow2"
  let disk = fp"{request.plan.work}/disk.qcow2"
  let activated = fp"{request.plan.work}/activated.qcow2"
  installer_disk.installer_disk_qcow2_from_raw(request.disk, base)
  vm.overlay(base, disk)
  let pair = prove_round_trip(request, disk, activated)?
  prove_fallback_cut(request, activated, pair[0], pair[1])
  prove_full_state(request, activated, pair[0], pair[1])
  prove_fallback(request, activated, pair[0], pair[1])
  disk.remove()
  activated.remove()
  prove_slot_cut(request, base, pair[0], pair[1])
  let cuts = prove_cuts(request, base, pair[0], pair[1])?
  base.remove()
  InstalledGenerationResult(first: pair[0], second: pair[1], cuts:)
}
