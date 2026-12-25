##! Behavior coverage for the host generation activation record.
use system.activation

proc sha256_text(text: Str) -> Str {
  bytes.from_text(text).sha256().hex()
}

proc generation(id: Str) -> activation.GenerationReceipt {
  {id: id, kernel: f"boot/vmlinuz-{id}", root_digest: sha256_text(id)}
}

proc image_admission(id: Str) -> activation.ImageAdmission {
  {generation: generation(id), state_format: activation.ACTIVATION_STATE_FORMAT, kernel_sha256: sha256_text(f"kernel-{id}"), disk_sha256: sha256_text(f"disk-{id}")}
}

proc admission_policy() -> activation.AdmissionPolicy {
  {revision: 1, images: [image_admission(id) for id in ["a", "b", "c", "orphan"]]}
}

proc state_dir(ctx: TestContext, name: Str) -> Result[Path, Error] {
  test.temp_dir(ctx, name:)
}

proc record_text(state: Path) -> Result[Str, Error] {
  fp"{state}/{activation.ACTIVATION_RECORD_NAME}".read_text()
}

proc prepare_image(state: Path, receipt: activation.GenerationReceipt) {
  let kernel = fp"{state}/inputs/{receipt.id}/kernel"
  let disk = fp"{state}/inputs/{receipt.id}/disk"
  kernel.parent.mkdir()
  kernel.write(f"kernel-{receipt.id}")
  disk.write(f"disk-{receipt.id}")
  let _ = activation.activation_publish_image(state, receipt, kernel, disk, activation.ACTIVATION_STATE_FORMAT)?
}

proc install(state: Path, receipt: activation.GenerationReceipt) {
  prepare_image(state, receipt)
  activation.activation_install(state, receipt, admission_policy())
}

proc stage(state: Path, receipt: activation.GenerationReceipt) {
  prepare_image(state, receipt)
  activation.activation_stage(state, receipt)
}

proc assert_pending(record: activation.ActivationRecord, id: Str) {
  if record.pending == null {
    assert false, "missing pending generation"
  } else {
    assert record.pending.id == id
  }
}

proc health_services(names: List[Str], state: Str) -> List[activation.ServiceHealth] {
  [activation.ServiceHealth(name:, state:) for name in names]
}

test test_guest_health_requires_current_boot_identity_and_critical_services [fs, time, error] { |ctx|
  let state = state_dir(ctx, "activation-guest-health")?
  install(state, generation("a"))
  stage(state, generation("b"))
  let _ = activation.activation_begin_boot(state)?
  let report = activation.GuestHealthReport(format: "laputa-guest-health-1", generation_id: "b", boot_serial: 1, root_digest: sha256_text("b"), profile: "qemu-maintained", services: health_services(["oxish", "firewall"], "running"))
  let policy = activation.HealthPolicy("qemu-maintained", ["firewall", "oxish"])
  let before = record_text(state)?
  let invalid: List[activation.GuestHealthReport] = [
    {...report, root_digest: sha256_text("tampered")},
    {...report, generation_id: "a"},
    {...report, boot_serial: 0},
    {...report, services: health_services(["oxish"], "running")},
    {...report, services: health_services(["oxish", "firewall"], "dead")},
    {...report, services: health_services(["oxish", "firewall", "oxish"], "running")},
  ]
  for candidate in invalid {
    assert activation.activation_confirm_guest_health(state, candidate, policy) is Err(_)
    assert record_text(state)? == before
  }
  activation.activation_confirm_guest_health(state, report, policy)
  let confirmed = activation.activation_status(state)?
  assert confirmed.current.id == "b"
  assert confirmed.fallback.id == "a"
  assert confirmed.pending == null
  assert confirmed.boot_serial == 1
}

test test_a_later_boot_rejects_a_delayed_health_report [fs, time, error] { |ctx|
  let state = state_dir(ctx, "activation-delayed-health")?
  install(state, generation("a"))
  stage(state, generation("b"))
  let _ = activation.activation_begin_boot(state)?
  let _ = activation.activation_begin_boot(state)?
  let report = activation.GuestHealthReport(format: "laputa-guest-health-1", generation_id: "b", boot_serial: 1, root_digest: sha256_text("b"), profile: "qemu-maintained", services: health_services(["oxish"], "running"))
  let before = record_text(state)?
  assert activation.activation_confirm_guest_health(state, report, {profile: "qemu-maintained", critical_services: ["oxish"]}) is Err(_)
  assert record_text(state)? == before
}

test test_a_failed_attempt_cannot_confirm_a_delayed_health_report [fs, time, error] { |ctx|
  let state = state_dir(ctx, "activation-failed-health")?
  install(state, generation("a"))
  stage(state, generation("b"))
  let _ = activation.activation_begin_boot(state)?
  let report = activation.GuestHealthReport(format: "laputa-guest-health-1", generation_id: "b", boot_serial: 1, root_digest: sha256_text("b"), profile: "qemu-maintained", services: health_services(["oxish"], "running"))
  activation.activation_boot_failed(state)
  let before = record_text(state)?
  assert activation.activation_confirm_guest_health(state, report, {profile: "qemu-maintained", critical_services: ["oxish"]}) is Err(_)
  assert record_text(state)? == before
}

test test_gc_preserves_current_fallback_and_pending_images [fs, time, error] { |ctx|
  let state = state_dir(ctx, "activation-gc")?
  install(state, generation("a"))
  stage(state, generation("b"))
  let _ = activation.activation_begin_boot(state)?
  activation.activation_confirm_health(state, "b")
  stage(state, generation("c"))
  prepare_image(state, generation("orphan"))
  let before = record_text(state)?
  let removed = activation.activation_collect_images(state)?
  assert removed == ["orphan"]
  assert record_text(state)? == before
  for id in ["a", "b", "c"] {
    let _ = activation.activation_verify_image(state, generation(id))?
  }
  assert activation.activation_collect_images(state)?.is_empty()
  assert ! fp"{state}/images/orphan".exists()?
}

test test_gc_before_staging_cannot_leave_a_missing_pending_image [fs, time, error] { |ctx|
  let state = state_dir(ctx, "activation-gc-stage")?
  install(state, generation("a"))
  prepare_image(state, generation("b"))
  let before = record_text(state)?
  assert activation.activation_collect_images(state)? == ["b"]
  assert activation.activation_stage(state, generation("b")) is Err(_)
  assert record_text(state)? == before
}

test test_old_writer_record_format_is_rejected_without_mutation [fs, time, error] { |ctx|
  let state = state_dir(ctx, "activation-old-format")?
  install(state, generation("a"))
  let target = fp"{state}/{activation.ACTIVATION_RECORD_NAME}"
  let record = activation.activation_status(state)?
  let legacy = json.encode({...record, format: "laputa-activation-2"})?
  target.write(legacy)
  let before = target.read_text()?
  assert activation.activation_status(state) is Err(_)
  assert activation.activation_stage(state, generation("b")) is Err(_)
  assert target.read_text()? == before
}

test test_stage_boot_and_confirm_moves_fallback_forward [fs, time, error] { |ctx|
  let state = state_dir(ctx, "activation-confirm")?
  let installed = generation("a")
  install(state, installed)
  let before_boot = record_text(state)?
  match activation.activation_begin_boot(state) {
    Ok(_) => assert false
    Err(_) => {}
  }
  assert record_text(state)? == before_boot

  stage(state, generation("b"))
  let staged = activation.activation_status(state)?
  assert staged.current.id == "a"
  assert staged.fallback.id == "a"
  assert staged.current.kernel == installed.kernel
  assert staged.current.root_digest == installed.root_digest
  assert_pending(staged, "b")
  assert staged.boot_attempts == 0
  assert staged.max_boot_attempts == 2
  assert staged.last_operation == "staged"

  match activation.activation_begin_boot(state)? {
    activation.PendingBoot(id) => assert id.id == "b"
    activation.FellBack(id) => assert false, id.id
  }
  let booting = activation.activation_status(state)?
  assert booting.current.id == "a"
  assert booting.fallback.id == "a"
  assert_pending(booting, "b")
  assert booting.boot_attempts == 1
  assert booting.last_operation == "pending-boot"

  activation.activation_confirm_health(state, "b")
  let confirmed = activation.activation_status(state)?
  assert confirmed.current.id == "b"
  assert confirmed.current.kernel == "boot/vmlinuz-b"
  assert confirmed.current.root_digest == sha256_text("b")
  assert confirmed.fallback.id == "a"
  assert confirmed.fallback.root_digest == installed.root_digest
  assert confirmed.pending == null
  assert confirmed.boot_attempts == 0
  assert confirmed.last_operation == "confirmed"
}

test test_two_failed_boots_restore_the_fallback [fs, time, error] { |ctx|
  let state = state_dir(ctx, "activation-unbootable")?
  install(state, generation("a"))
  stage(state, generation("b"))
  let staged = record_text(state)?
  match activation.activation_boot_failed(state) {
    Ok(_) => assert false
    Err(_) => {}
  }
  assert record_text(state)? == staged

  match activation.activation_begin_boot(state)? {
    activation.PendingBoot(id) => assert id.id == "b"
    activation.FellBack(id) => assert false, id.id
  }
  activation.activation_boot_failed(state)
  let once = activation.activation_status(state)?
  assert once.current.id == "a"
  assert once.fallback.id == "a"
  assert_pending(once, "b")
  assert once.boot_attempts == 1
  assert once.last_operation == "boot-failed"

  match activation.activation_begin_boot(state)? {
    activation.PendingBoot(id) => assert id.id == "b"
    activation.FellBack(id) => assert false, id.id
  }
  activation.activation_boot_failed(state)
  let restored = activation.activation_status(state)?
  assert restored.current.id == "a"
  assert restored.fallback.id == "a"
  assert restored.pending == null
  assert restored.boot_attempts == 2
  assert restored.last_operation == "fell-back"

  stage(state, generation("c"))
  let restaged = activation.activation_status(state)?
  assert restaged.current.id == "a"
  assert restaged.fallback.id == "a"
  assert_pending(restaged, "c")
  assert restaged.boot_attempts == 0
}

test test_fallback_record_names_the_failed_generation_until_the_next_stage [fs, time, error] { |ctx|
  let state = state_dir(ctx, "activation-failure-record")?
  install(state, generation("a"))
  stage(state, generation("b"))
  let _ = activation.activation_begin_boot(state)?
  activation.activation_boot_failed(state)
  let _ = activation.activation_begin_boot(state)?
  activation.activation_boot_failed(state)
  let fallen = activation.activation_status(state)?
  assert fallen.current.id == "a"
  assert fallen.pending == null
  assert fallen.last_operation == "fell-back"
  assert fallen.failure == activation.ActivationFailure(generation("b"), 2)
  assert "\"failure\"" in record_text(state)?
  assert activation.activation_status(state)?.failure == fallen.failure
  stage(state, generation("c"))
  let restaged = activation.activation_status(state)?
  assert restaged.failure == null
  assert_pending(restaged, "c")
}

test test_failure_record_is_validated_and_old_format_is_named [fs, time, error] { |ctx|
  let state = state_dir(ctx, "activation-failure-format")?
  install(state, generation("a"))
  let target = fp"{state}/{activation.ACTIVATION_RECORD_NAME}"
  let record = activation.activation_status(state)?
  let legacy = {
    format: "laputa-activation-4",
    admission_policy: record.admission_policy,
    boot_serial: record.boot_serial,
    current: record.current,
    fallback: record.fallback,
    pending: record.pending,
    boot_attempts: record.boot_attempts,
    max_boot_attempts: record.max_boot_attempts,
    last_operation: record.last_operation,
  }
  target.write(json.encode(legacy)?)
  match activation.activation_status(state) {
    Ok(_) => assert false, "old format accepted"
    Err(error) => {
      assert "laputa-activation-4" in error.message
      assert activation.ACTIVATION_FORMAT in error.message
    }
  }
  target.write(json.encode({...record, failure: {generation: generation("b"), attempts: 0}})?)
  assert activation.activation_status(state) is Err(_)
  target.write(json.encode({...record, failure: {generation: generation("b"), attempts: 3}})?)
  assert activation.activation_status(state) is Err(_)
  target.write(json.encode({...record, failure: {generation: record.current, attempts: 2}})?)
  assert activation.activation_status(state) is Err(_)
}

test test_begin_boot_falls_back_when_another_attempt_would_exceed_max [fs, time, error] { |ctx|
  let state = state_dir(ctx, "activation-attempt-cap")?
  install(state, generation("a"))
  stage(state, generation("b"))
  let _ = activation.activation_begin_boot(state)?
  let _ = activation.activation_begin_boot(state)?
  let at_max = activation.activation_status(state)?
  assert at_max.boot_attempts == 2
  assert_pending(at_max, "b")

  match activation.activation_begin_boot(state)? {
    activation.PendingBoot(id) => assert false, id.id
    activation.FellBack(id) => assert id.id == "a"
  }
  let fallen = activation.activation_status(state)?
  assert fallen.current.id == "a"
  assert fallen.fallback.id == "a"
  assert fallen.pending == null
  assert fallen.boot_attempts == 2
  assert fallen.last_operation == "fell-back"
  match activation.activation_begin_boot(state) {
    Ok(_) => assert false
    Err(_) => {}
  }
  assert fallen == activation.activation_status(state)?
}

test test_stage_is_not_reapplied_after_disconnect_or_while_pending [fs, time, error] { |ctx|
  let state = state_dir(ctx, "activation-disconnect")?
  install(state, generation("a"))
  stage(state, generation("b"))
  let staged = activation.activation_status(state)?
  assert staged.current.id == "a"
  assert_pending(staged, "b")
  assert staged.last_operation == "staged"

  match activation.activation_stage(state, generation("c")) {
    Ok(_) => assert false
    Err(error) => assert "already pending" in error.message
  }
  let again = activation.activation_status(state)?
  assert again.current == staged.current
  assert again.fallback == staged.fallback
  assert again.pending == staged.pending
  assert again.boot_attempts == staged.boot_attempts
  assert again.last_operation == "staged"
}

test test_confirm_rejects_the_wrong_id_and_a_boot_that_has_not_started [fs, time, error] { |ctx|
  let state = state_dir(ctx, "activation-confirm-reject")?
  install(state, generation("a"))
  stage(state, generation("b"))
  let staged = record_text(state)?
  match activation.activation_confirm_health(state, "b") {
    Ok(_) => assert false
    Err(error) => assert "has not booted" in error.message
  }
  assert record_text(state)? == staged

  let _ = activation.activation_begin_boot(state)?
  let booting = record_text(state)?
  match activation.activation_confirm_health(state, "a") {
    Ok(_) => assert false
    Err(error) => assert "does not match" in error.message
  }
  match activation.activation_confirm_health(state, "c") {
    Ok(_) => assert false
    Err(_) => {}
  }
  assert record_text(state)? == booting
  let status = activation.activation_status(state)?
  assert status.current.id == "a"
  assert status.fallback.id == "a"
  assert_pending(status, "b")
  assert status.boot_attempts == 1
  assert status.last_operation == "pending-boot"
}

test test_tampered_pending_digest_does_not_confirm [fs, time, error] { |ctx|
  let state = state_dir(ctx, "activation-tamper")?
  install(state, generation("a"))
  stage(state, generation("b"))
  let _ = activation.activation_begin_boot(state)?
  let record_file = fp"{state}/{activation.ACTIVATION_RECORD_NAME}"
  let broken = record_file.read_text()?.replace(sha256_text("b"), with: "not-a-digest")
  record_file.write(broken)
  let tampered = record_file.read_text()?
  match activation.activation_status(state) {
    Ok(_) => assert false
    Err(error) => assert "unreadable" in error.message
  }
  match activation.activation_begin_boot(state) {
    Ok(_) => assert false
    Err(_) => {}
  }
  match activation.activation_confirm_health(state, "b") {
    Ok(_) => assert false
    Err(_) => {}
  }
  assert record_file.read_text()? == tampered
  assert "\"a\"" in tampered
  let released = fs.lock(fp"{state}/{activation.ACTIVATION_LOCK_NAME}", false, true)?
  fs.unlock(released)
}

test test_live_os_lock_is_not_stolen [fs, time, error] { |ctx|
  let state = state_dir(ctx, "activation-lock-held")?
  install(state, generation("a"))
  let lock_file = fp"{state}/{activation.ACTIVATION_LOCK_NAME}"
  let lock = fs.lock(lock_file, false, true)?
  let before = record_text(state)?
  match activation.activation_stage(state, generation("b")) {
    Ok(_) => assert false
    Err(problem) => assert "lock is held" in problem.message
  }
  assert record_text(state)? == before
  fs.unlock(lock)
  stage(state, generation("b"))
  assert_pending(activation.activation_status(state)?, "b")
  assert lock_file.exists()?
}

test test_unowned_lock_file_does_not_block_activation [fs, time, error] { |ctx|
  let state = state_dir(ctx, "activation-lock-abandoned")?
  install(state, generation("a"))
  let lock_file = fp"{state}/{activation.ACTIVATION_LOCK_NAME}"
  assert lock_file.exists()?
  stage(state, generation("b"))
  assert_pending(activation.activation_status(state)?, "b")
}

test test_stage_rejects_invalid_receipts_without_mutation [fs, time, error] { |ctx|
  let state = state_dir(ctx, "activation-invalid")?
  match activation.activation_install(state, {id: "a", kernel: "boot/vmlinuz-a", root_digest: "abcd"}, admission_policy()) {
    Ok(_) => assert false
    Err(error) => assert "invalid" in error.message
  }
  assert ! fp"{state}/{activation.ACTIVATION_RECORD_NAME}".exists()?

  install(state, generation("a"))
  let installed = record_text(state)?
  match activation.activation_stage(state, {id: "b", kernel: "boot/vmlinuz-b", root_digest: "zz"}) {
    Ok(_) => assert false
    Err(_) => {}
  }
  match activation.activation_stage(state, {id: "b", kernel: "", root_digest: sha256_text("b")}) {
    Ok(_) => assert false
    Err(_) => {}
  }
  match activation.activation_stage(state, generation("a")) {
    Ok(_) => assert false
    Err(error) => assert "current generation" in error.message
  }
  match activation.activation_install(state, generation("c"), admission_policy()) {
    Ok(_) => assert false
    Err(_) => {}
  }
  assert record_text(state)? == installed
}

test test_unwritable_state_directory_leaves_the_record [fs, process, time, error] { |ctx|
  guard unix.id()?.euid != 0 else {
    test.skip("root writes through the read-only directory mode this test relies on")
    return
  }
  let state = state_dir(ctx, "activation-unwritable")?
  install(state, generation("a"))
  prepare_image(state, generation("b"))
  let before = record_text(state)?
  state.chmod(0o555)
  defer state.chmod(0o755)
  match activation.activation_stage(state, generation("b")) {
    Ok(_) => assert false
    Err(_) => {}
  }
  state.chmod(0o755)
  assert record_text(state)? == before
  let status = activation.activation_status(state)?
  assert status.current.id == "a"
  assert status.pending == null
  assert status.last_operation == "installed"
}

test test_revoked_images_cannot_boot_confirm_or_restore_the_policy [fs, time, error] { |ctx|
  let state = state_dir(ctx, "activation-revocation")?
  install(state, generation("a"))
  stage(state, generation("b"))
  let _ = activation.activation_begin_boot(state)?
  let original = activation.activation_status(state)?.admission_policy
  activation.activation_update_policy(state, {revision: 2, images: [image_admission("a")]})
  let before = record_text(state)?
  assert activation.activation_begin_boot(state) is Err(_)
  assert activation.activation_confirm_health(state, "b") is Err(_)
  assert activation.activation_update_policy(state, original) is Err(_)
  assert record_text(state)? == before
  activation.activation_update_policy(state, {revision: 3, images: []})
  assert activation.activation_select_image(state) is Err(_)
  assert activation.activation_status(state)?.admission_policy.revision == 3
}

test test_revoked_fallback_requires_rescue_and_rejects_delayed_health [fs, time, error] { |ctx|
  let state = state_dir(ctx, "activation-revoked-fallback")?
  install(state, generation("a"))
  stage(state, generation("b"))
  let _ = activation.activation_begin_boot(state)?
  let _ = activation.activation_begin_boot(state)?
  activation.activation_update_policy(state, {revision: 2, images: [image_admission("b")]})
  assert activation.activation_boot_failed(state) is Err(_)
  assert activation.activation_status(state)?.last_operation == "boot-failed"
  assert activation.activation_select_image(state) is Err(_)
  let report = activation.GuestHealthReport(format: "laputa-guest-health-1", generation_id: "b", boot_serial: 2, root_digest: sha256_text("b"), profile: "qemu-maintained", services: health_services(["oxish"], "running"))
  assert activation.activation_confirm_guest_health(state, report, {profile: "qemu-maintained", critical_services: ["oxish"]}) is Err(_)
}

test test_policy_pins_bytes_and_rejects_incompatible_state [fs, time, error] { |ctx|
  let state = state_dir(ctx, "activation-policy-pins")?
  install(state, generation("a"))
  let before = record_text(state)?
  let incompatible = {...image_admission("b"), state_format: "laputa-maintained-state-2"}
  assert activation.activation_update_policy(state, {revision: 2, images: [incompatible]}) is Err(_)
  assert activation.activation_update_policy(state, {revision: 2, images: [image_admission("a"), image_admission("a")]}) is Err(_)
  assert record_text(state)? == before
  prepare_image(state, generation("b"))
  let file = fp"{state}/images/b/disk"
  file.write("malicious")
  let receipt = fp"{state}/images/b/receipt.json"
  let metadata = receipt.read_text()?
  receipt.write(metadata.replace(sha256_text("disk-b"), with: sha256_text("malicious")))
  assert activation.activation_stage(state, generation("b")) is Err(_)
  assert record_text(state)? == before
}

test test_host_and_guest_use_the_same_state_contract [fs, error] {
  let hook = p"profiles/qemu-maintained/usr/lib/init/rc.early.d/00-maintained-state.boot".read_text()?
  assert f"\"{activation.ACTIVATION_STATE_FORMAT}\\n\"" in hook
}

test test_confirmation_and_fallback_preserve_policy_and_current_revocation [fs, time, error] { |ctx|
  let state = state_dir(ctx, "activation-policy-survives-boot")?
  install(state, generation("a"))
  stage(state, generation("b"))
  let _ = activation.activation_begin_boot(state)?
  activation.activation_update_policy(state, {revision: 2, images: [image_admission("a"), image_admission("b")]})
  activation.activation_confirm_health(state, "b")
  assert activation.activation_status(state)?.admission_policy.revision == 2
  activation.activation_update_policy(state, {revision: 3, images: [image_admission("a")]})
  let before = record_text(state)?
  assert activation.activation_select_image(state) is Err(_)
  assert record_text(state)? == before
  activation.activation_update_policy(state, {revision: 4, images: [image_admission("b"), image_admission("c")]})
  stage(state, generation("c"))
  let _ = activation.activation_begin_boot(state)?
  let _ = activation.activation_begin_boot(state)?
  let _ = activation.activation_begin_boot(state)?
  let record = activation.activation_status(state)?
  assert record.current.id == "b"
  assert record.admission_policy.revision == 4
  assert record.admission_policy.images == [image_admission("b"), image_admission("c")]
}

test test_blocked_fallback_selection_closes_the_last_health_window [fs, time, error] { |ctx|
  for operation in ["select", "begin"] {
    let state = state_dir(ctx, f"activation-blocked-fallback-{operation}")?
    install(state, generation("a"))
    stage(state, generation("b"))
    let _ = activation.activation_begin_boot(state)?
    let _ = activation.activation_begin_boot(state)?
    activation.activation_update_policy(state, {revision: 2, images: [image_admission("b")]})
    if operation == "select" {
      assert activation.activation_select_image(state) is Err(_)
    } else {
      assert activation.activation_begin_boot(state) is Err(_)
    }
    assert activation.activation_status(state)?.last_operation == "boot-failed"
    assert activation.activation_confirm_health(state, "b") is Err(_)
    let report = activation.GuestHealthReport(format: "laputa-guest-health-1", generation_id: "b", boot_serial: 2, root_digest: sha256_text("b"), profile: "qemu-maintained", services: health_services(["oxish"], "running"))
    assert activation.activation_confirm_guest_health(state, report, {profile: "qemu-maintained", critical_services: ["oxish"]}) is Err(_)
  }
}

test test_operator_rollback_uses_retained_pins_without_lowering_policy [fs, time, error] { |ctx|
  let state = state_dir(ctx, "activation-operator-rollback")?
  install(state, generation("a"))
  stage(state, generation("b"))
  let _ = activation.activation_begin_boot(state)?
  activation.activation_confirm_health(state, "b")
  activation.activation_update_policy(state, {revision: 2, images: [image_admission("a"), image_admission("b")]})
  activation.activation_stage_fallback(state)
  let _ = activation.activation_begin_boot(state)?
  activation.activation_confirm_health(state, "a")
  let record = activation.activation_status(state)?
  assert record.current.id == "a" and record.fallback.id == "b"
  assert record.admission_policy.revision == 2
}

test test_failed_terminal_write_cannot_reopen_health_confirmation [fs, process, time, error] { |ctx|
  guard unix.id()?.euid != 0 else {
    test.skip("root writes through the read-only directory mode this test relies on")
    return
  }
  let state = state_dir(ctx, "activation-terminal-write-failed")?
  install(state, generation("a"))
  stage(state, generation("b"))
  let _ = activation.activation_begin_boot(state)?
  let _ = activation.activation_begin_boot(state)?
  activation.activation_update_policy(state, {revision: 2, images: [image_admission("b")]})
  state.chmod(0o555)
  defer state.chmod(0o755)
  assert activation.activation_select_image(state) is Err(_)
  state.chmod(0o755)
  assert activation.activation_status(state)?.last_operation == "pending-boot"
  let before = record_text(state)?
  let report = activation.GuestHealthReport(format: "laputa-guest-health-1", generation_id: "b", boot_serial: 2, root_digest: sha256_text("b"), profile: "qemu-maintained", services: health_services(["oxish"], "running"))
  assert activation.activation_confirm_guest_health(state, report, {profile: "qemu-maintained", critical_services: ["oxish"]}) is Err(_)
  assert activation.activation_confirm_health(state, "b") is Err(_)
  assert record_text(state)? == before
}

test test_a_failed_rollback_keeps_the_last_confirmed_generation [fs, time, error] { |ctx|
  let state = state_dir(ctx, "activation-failed-rollback")?
  install(state, generation("a"))
  stage(state, generation("b"))
  let _ = activation.activation_begin_boot(state)?
  activation.activation_confirm_health(state, "b")
  assert activation.activation_status(state)?.current == generation("b")
  assert activation.activation_status(state)?.fallback == generation("a")

  activation.activation_stage_fallback(state)
  let rolled_back = activation.activation_status(state)?
  assert rolled_back.current == generation("b")
  assert rolled_back.fallback == generation("a")
  assert_pending(rolled_back, "a")

  let _ = activation.activation_begin_boot(state)?
  activation.activation_boot_failed(state)
  let _ = activation.activation_begin_boot(state)?
  activation.activation_boot_failed(state)
  let restored = activation.activation_status(state)?
  assert restored.current == generation("b")
  assert restored.fallback == generation("a")
  assert restored.pending == null
  assert restored.last_operation == activation.ACTIVATION_FELL_BACK
  assert restored.failure == activation.ActivationFailure(generation("a"), 2)
  assert activation.activation_select_image(state)?.image.id == "b"
  assert ! ("a" in activation.activation_collect_images(state)?)
}

test test_confirmed_generation_survives_failed_activation_and_rollback [fs, time, error] { |ctx|
  let state = state_dir(ctx, "activation-known-good")?
  install(state, generation("a"))
  stage(state, generation("b"))
  let _ = activation.activation_begin_boot(state)?
  activation.activation_confirm_health(state, "b")
  assert activation.activation_select_image(state)?.image.id == "b"

  stage(state, generation("c"))
  let _ = activation.activation_begin_boot(state)?
  activation.activation_boot_failed(state)
  let _ = activation.activation_begin_boot(state)?
  activation.activation_boot_failed(state)
  let after_failure = activation.activation_status(state)?
  assert after_failure.current == generation("b")
  assert after_failure.fallback == generation("a")
  assert after_failure.pending == null
  assert activation.activation_select_image(state)?.image.id == "b"

  activation.activation_stage_fallback(state)
  assert_pending(activation.activation_status(state)?, "a")
  let _ = activation.activation_begin_boot(state)?
  activation.activation_boot_failed(state)
  let _ = activation.activation_begin_boot(state)?
  activation.activation_boot_failed(state)
  let after_rollback = activation.activation_status(state)?
  assert after_rollback.current == generation("b")
  assert after_rollback.fallback == generation("a")
  assert after_rollback.pending == null
  assert activation.activation_select_image(state)?.image.id == "b"
  activation.activation_stage_fallback(state)
  assert_pending(activation.activation_status(state)?, "a")
}

test test_a_v5_record_loads_with_its_confirmed_generations [fs, time, error] { |ctx|
  let state = state_dir(ctx, "activation-v5-record")?
  install(state, generation("a"))
  prepare_image(state, generation("b"))
  let a = json.encode(generation("a"))?
  let b = json.encode(generation("b"))?
  let pa = json.encode(image_admission("a"))?
  let pb = json.encode(image_admission("b"))?
  let literal = f"""{{"format":"laputa-activation-5","admission_policy":{{"revision":1,"images":[{pa},{pb}]}},"boot_serial":1,"current":{b},"fallback":{a},"pending":null,"boot_attempts":0,"max_boot_attempts":2,"last_operation":"confirmed","failure":null}}"""
  fp"{state}/{activation.ACTIVATION_RECORD_NAME}".write(literal + "\n")
  let loaded = activation.activation_status(state)?
  assert loaded.format == activation.ACTIVATION_FORMAT
  assert loaded.current == generation("b")
  assert loaded.fallback == generation("a")
  assert loaded.pending == null
  assert ! loaded.pending_rollback
  assert loaded.boot_serial == 1
  assert activation.activation_select_image(state)?.image.id == "b"
  activation.activation_stage_fallback(state)
  let rolled = activation.activation_status(state)?
  assert rolled.current == generation("b")
  assert rolled.fallback == generation("a")
  assert_pending(rolled, "a")
  assert rolled.pending_rollback
}

test test_a_v5_rollback_staged_record_restores_the_retained_fallback [fs, time, error] { |ctx|
  let state = state_dir(ctx, "activation-v5-rollback")?
  install(state, generation("a"))
  prepare_image(state, generation("b"))
  let a = json.encode(generation("a"))?
  let b = json.encode(generation("b"))?
  let pa = json.encode(image_admission("a"))?
  let pb = json.encode(image_admission("b"))?
  let literal = f"""{{"format":"laputa-activation-5","admission_policy":{{"revision":1,"images":[{pa},{pb}]}},"boot_serial":2,"current":{b},"fallback":{b},"pending":{a},"boot_attempts":0,"max_boot_attempts":2,"last_operation":"rollback-staged","failure":null}}"""
  fp"{state}/{activation.ACTIVATION_RECORD_NAME}".write(literal + "\n")
  let recovered = activation.activation_status(state)?
  assert recovered.current == generation("b")
  assert recovered.fallback == generation("a")
  assert recovered.pending_rollback
  assert_pending(recovered, "a")
}

test test_an_unknown_record_format_fails_closed [fs, time, error] { |ctx|
  let state = state_dir(ctx, "activation-unknown-format")?
  install(state, generation("a"))
  let record = activation.activation_status(state)?
  let target = fp"{state}/{activation.ACTIVATION_RECORD_NAME}"
  target.write(json.encode({...record, format: "laputa-activation-7"})?)
  let before = target.read_text()?
  match activation.activation_status(state) {
    Ok(_) => assert false, "unknown format accepted"
    Err(error) => {
      assert "laputa-activation-7" in error.message
      assert activation.ACTIVATION_FORMAT in error.message
    }
  }
  assert activation.activation_stage(state, generation("b")) is Err(_)
  assert target.read_text()? == before
}

test test_invalid_pending_rollback_states_are_rejected [fs, time, error] { |ctx|
  let state = state_dir(ctx, "activation-invalid-rollback")?
  install(state, generation("a"))
  stage(state, generation("b"))
  let target = fp"{state}/{activation.ACTIVATION_RECORD_NAME}"
  let staged = activation.activation_status(state)?
  target.write(json.encode({...staged, pending_rollback: true})?)
  assert activation.activation_status(state) is Err(_)
  target.write(json.encode(staged)? + "\n")

  let _ = activation.activation_begin_boot(state)?
  activation.activation_confirm_health(state, "b")
  activation.activation_stage_fallback(state)
  let rolled = activation.activation_status(state)?
  assert rolled.pending_rollback
  target.write(json.encode({...rolled, pending_rollback: false})?)
  assert activation.activation_status(state) is Err(_)
  target.write(json.encode({...rolled, pending: null})?)
  assert activation.activation_status(state) is Err(_)
  target.write(json.encode({...rolled, pending: {...generation("a"), id: "c"}})?)
  assert activation.activation_status(state) is Err(_)
}
