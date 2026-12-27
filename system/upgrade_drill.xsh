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

type Stage = {label: Str, action: Str, kept: Bool}

# Boot the installed disk once, run the generation action and then the profile's work, and wait for the guest to power itself off.
proc run_stage(drill: UpgradeDrill, stage: Stage) -> Result[installed_generation_proof.RunningGeneration, Error] {
  let words = [@if stage.kept { drill.later_words } else { drill.first_words }, f"LAPUTA_GENERATION_PROOF={stage.action}"]
  let boot = installed_boot.start_boot(drill.plan, stage.label, drill.disk, qemu.Qcow2Overlay, words, .ExtraDisk("bundle", drill.bundle_disk))?
  defer vm.stop(boot.guest)
  let failures = [@drill.failures, @installed_failures]
  let _ = installed_boot.await_marker(boot, f"LAPUTA_GENERATION_PROOF_OK {stage.action}", failures)?
  let elapsed = installed_boot.await_marker(boot, drill.done_marker, failures)?
  if vm.wait_exit(boot.guest, boot.deadline) is Err(_) {
    return Err(installed_boot.fail_boot(boot, "the guest did not shut down"))
  }

  let console = installed_boot.boot_console(boot)?
  if stage.kept {
    guard drill.kept_marker in console else { fail f"installed stage {stage.label} did not check that the earlier work was kept" }
  }

  let running = installed_generation_proof.running_generation(console)?
  print f"installed stage {stage.label}: {running.release} from {running.root}, {elapsed} ms"
  for line in console.lines() {
    print $line when line.starts_with(drill.report_prefix)
  }
  running
}

## Run every stage in order on one disk. The upgrade must change the kernel, the root slot and the generation, and the rollback must restore all three.
## An unconfirmed generation starts once, so the boot after each confirmation shows that it is the default.
export proc run_upgrade_drill(drill: UpgradeDrill) [fs, process, time, io, error] -> Result[Unit, Error] {
  let stages = [
    {label: "work", action: "report", kept: false},
    {label: "reboot", action: "report", kept: true},
    # The work leaves mount points in the root slot, such as /work, which an update does not keep.
    {label: "activate", action: "activate-copying", kept: true},
    {label: "confirm", action: "confirm", kept: true},
    {label: "rollback", action: "rollback", kept: true},
    {label: "confirm-rollback", action: "confirm", kept: true},
    {label: "after-rollback", action: "report", kept: true},
  ]
  let ran = [run_stage(drill, stage)? for stage in stages]
  let first = ran[0]
  let second = ran[3]
  guard first.release != second.release and first.root != second.root and first.generation != second.generation else {
    fail "the upgrade did not change the kernel, the root slot and the generation"
  }

  guard ran == [first, first, first, second, second, first, first] else { fail "the installed disk booted an unexpected generation" }
}
