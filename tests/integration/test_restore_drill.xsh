##! Restore drill console handling, without a guest.
use maintained_guest
use restore_drill

pure valid_output() -> Str {
  [
    restore_drill.restore_drill_proof_ok,
    restore_drill.restore_drill_verify_ok,
    f"{restore_drill.restore_drill_marker_count} 2",
    "RESTORE_CHECK_OK",
    "RESTORE_RESTIC_OK",
    "RESTORE_REBACKUP_OK",
    "RESTORE_KEYLOSS_OK",
    "RESTORE_SECOND_KEY_OK",
    "RESTORE_MASTERKEY_OK",
  ].join("\n")
}

pure without(text: Str, marker: Str) -> Bytes {
  bytes.from_text(text.replace(marker, with: ""))
}

proc expect_rejected(output: Bytes) {
  match restore_drill.restore_drill_validate_verify_output(output) {
    Ok(_) => test.fail("verification output was accepted")?
    Err(problem) => assert "after restore" in problem.message or "guest proof failed" in problem.message, problem.message
  }
}

test test_replay_waits_for_current_guest_output [fs, process, env, time, error] { |ctx|
  let directory = test.temp_dir(ctx, name: "console-replay")?
  let console = fp"{directory}/console"
  console.write(restore_drill.restore_drill_verify_ok)
  let guest = restore_drill.restore_drill_launch(
    ["true", "-serial", "old", "-append", ""],
    console,
    fp"{directory}/qemu.log",
    cwd: directory,
  )?
  let _ = process.wait_timeout([guest], 10s)?
  assert maintained_guest.maintained_guest_wait_for(console, restore_drill.restore_drill_verify_ok, 1) is Err(_), "a stale console satisfied the wait"
  console.write(restore_drill.restore_drill_verify_ok)
  maintained_guest.maintained_guest_wait_for(console, restore_drill.restore_drill_verify_ok, 1)
}

test test_kernel_message_can_split_intermediate_dhcp_diagnostic [error] {
  let text = valid_output() + "\nLAPUTAclocksource: Watchdog remote CPU 1 read timed out\n_MAINTAINED_DHCP_OK lease is bound with a managed resolver\n"
  restore_drill.restore_drill_validate_verify_output(bytes.from_text(text))
}

test test_missing_authoritative_proof_fails [error] {
  expect_rejected(without(valid_output(), restore_drill.restore_drill_proof_ok))
}

test test_failure_marker_fails [error] {
  for failure in [restore_drill.restore_drill_proof_failed, "RESTORE_FAILED", "Kernel panic", "not syncing"] {
    expect_rejected(bytes.from_text(valid_output() + "\n" + failure))
  }
}

test test_missing_restore_marker_fails [error] {
  expect_rejected(without(valid_output(), "RESTORE_MASTERKEY_OK"))
}
