##! Host drill that keeps a profile's work on an installed disk across a reboot, an upgrade, a confirmation and a rollback.
use system.installed_boot
use system.installed_generation_proof
use system.qemu
use vmlib.vm

const installed_failures = ["LAPUTA_STATE_RESCUE", "LAPUTA_GENERATION_PROOF_FAILED", "LAPUTA_GENERATION_ERROR"]

## What the guest does in the drill. The first boot gets `first_words` and does the work; every later boot gets `later_words` and must print `kept_marker` once it has found that work.
## Each boot prints `done_marker` and powers itself off. Console lines that start with `report_prefix` are repeated on the host.
export type UpgradeDrill = {
  plan: installed_boot.InstalledBootPlan,
  disk: Path,
  bundle_disk: Path,
  first_words: List[Str],
  later_words: List[Str],
  kept_marker: Str,
  done_marker: Str,
  report_prefix: Str,
  failures: List[Str],
}

## Installed generation operations used by the upgrade drill.
export enum UpgradeAction { Report, Activate, Confirm, Rollback }

## File operations performed by the Workstation proof.
export enum UpgradeFileStep { Create, Initial, Edit, Edited, Delete, Absent }

## The first and second generation's root slots.
export enum UpgradeSlot { A, B }

## A boot action and the file state the desktop verifies after it.
export type UpgradeStage = {label: Str, action: UpgradeAction, kept: Bool, file_step: UpgradeFileStep}

pure action_word(action: UpgradeAction) -> Str {
  match action { Report => "report", Activate => "activate-copying", Confirm => "confirm", Rollback => "rollback" }
}

pure file_word(step: UpgradeFileStep) -> Str {
  match step { Create => "create", Initial => "initial", Edit => "edit", Edited => "edited", Delete => "delete", Absent => "absent" }
}

## The ordered boots for one cycle or two cycles.
export pure upgrade_stages(two_cycles: Bool) -> List[UpgradeStage] {
  let first: List[UpgradeStage] = [
    {label: "work", action: .Report, kept: false, file_step: .Create},
    {label: "reboot", action: .Report, kept: true, file_step: .Initial},
    {label: "activate", action: .Activate, kept: true, file_step: .Edit},
    {label: "confirm", action: .Confirm, kept: true, file_step: .Edited},
    {label: "rollback", action: .Rollback, kept: true, file_step: .Delete},
    {label: "confirm-rollback", action: .Confirm, kept: true, file_step: .Absent},
    {label: "after-rollback", action: .Report, kept: true, file_step: .Absent},
  ]
  if two_cycles { [@first,
    {label: "activate-2", action: .Activate, kept: true, file_step: .Absent},
    {label: "confirm-2", action: .Confirm, kept: true, file_step: .Absent},
    {label: "rollback-2", action: .Rollback, kept: true, file_step: .Absent},
    {label: "confirm-rollback-2", action: .Confirm, kept: true, file_step: .Absent},
    {label: "after-rollback-2", action: .Report, kept: true, file_step: .Absent},
  ] } else { first }
}

## The expected running slots at each boot of the selected sequence.
export pure upgrade_expected_slots(two_cycles: Bool) -> List[UpgradeSlot] {
  let first: List[UpgradeSlot] = [.A, .A, .A, .B, .B, .A, .A]
  if two_cycles { [@first, .A, .B, .B, .A, .A] } else { first }
}

## Verify that every boot used the intended generation, slot and kernel.
export pure upgrade_check_generations(ran: List[installed_generation_proof.RunningGeneration], two_cycles: Bool) -> Result[Unit, Error] {
  guard ran.len() == upgrade_expected_slots(two_cycles).len() else { fail "the upgrade did not report every boot" }
  let first = ran[0]
  let second = ran[3]
  guard first.release != second.release and first.root != second.root and first.generation != second.generation else {
    fail "the upgrade did not change the kernel, the root slot and the generation"
  }
  let expected = [match slot { A => first, B => second } for slot in upgrade_expected_slots(two_cycles)]
  guard ran == expected else { fail "the installed disk booted an unexpected generation" }
  Ok()
}

# Boot the installed disk once, run the generation action and then the profile's work, and wait for the guest to power itself off.
proc run_stage(drill: UpgradeDrill, stage: UpgradeStage, file_token: Str?) -> Result[installed_generation_proof.RunningGeneration, Error] {
  let files = if let token = file_token { [f"LAPUTA_WORKSTATION_FILES={file_word(stage.file_step)}-{token}"] } else { [] }
  let words = [@if stage.kept { drill.later_words } else { drill.first_words }, @files, f"LAPUTA_GENERATION_PROOF={action_word(stage.action)}"]
  let boot = installed_boot.start_boot(drill.plan, stage.label, drill.disk, qemu.Qcow2Overlay, words, .ExtraDisk("bundle", drill.bundle_disk))?
  defer vm.stop(boot.guest)
  let failures = [@drill.failures, @installed_failures]
  let _ = installed_boot.await_marker(boot, f"LAPUTA_GENERATION_PROOF_OK {action_word(stage.action)}", failures)?
  let elapsed = installed_boot.await_marker(boot, drill.done_marker, failures)?
  if vm.wait_exit(boot.guest, boot.deadline) is Err(_) {
    return Err(installed_boot.fail_boot(boot, "the guest did not shut down"))
  }

  let console = installed_boot.boot_console(boot)?
  if stage.kept {
    guard drill.kept_marker in console else { fail f"installed stage {stage.label} did not check that the earlier work was kept" }
  }
  if let token = file_token {
    guard f"LAPUTA_WORKSTATION_FILES_OK {file_word(stage.file_step)} {token}" in console else { fail f"installed stage {stage.label} did not verify its files" }
  }

  let running = installed_generation_proof.running_generation(console)?
  print f"installed stage {stage.label}: {running.release} from {running.root}, {elapsed} ms"
  for line in console.lines() {
    print $line when line.starts_with(drill.report_prefix)
  }
  running
}

## Run every stage in order on one disk. A file token selects two cycles and requires the Workstation file proof at every boot. The upgrade must change the kernel, the root slot and the generation, and the rollback must restore all three.
## An unconfirmed generation starts once, so the boot after each confirmation shows that it is the default.
export proc run_upgrade_drill(drill: UpgradeDrill, file_token: Str? = null) [fs, process, time, io, error] -> Result[Unit, Error] {
  if let token = file_token { guard token != "" else { fail "the cycle file token must not be empty" } }
  let two_cycles = file_token != null
  let ran = [run_stage(drill, stage, file_token)? for stage in upgrade_stages(two_cycles)]
  upgrade_check_generations(ran, two_cycles)?
}
