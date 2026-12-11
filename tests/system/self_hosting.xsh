use pm.generation
use seed.self_hosting_successor as successor
use system.activation
use system.self_hosting as boot

pure receipt() -> activation.GenerationReceipt {
  {id: "successor", kernel: "boot/vmlinuz", root_digest: bytes.from_text("successor").sha256().hex()}
}

pure marker(id: Str, serial: Int, digest: Str) -> Result[Str, Error] {
  "LAPUTA_SELF_HOSTING_ACTIVATION " + json.encode({generation_id: id, boot_serial: serial, root_digest: digest})? + "\n"
}

test test_self_hosting_observation_requires_the_actual_receipt_and_boot [fs, error] { |ctx|
  let directory = test.temp_dir(ctx, name: "self-hosting-serial")?
  let console = fp"{directory}/console.log"
  let expected = receipt()
  let valid = marker(expected.id, 7, expected.root_digest)?
  console.write(valid)
  assert boot.self_hosting_boot_report_complete(console, expected, 7)?
  console.write(valid.replace("\n", with: "\r\n"))
  assert boot.self_hosting_boot_report_complete(console, expected, 7)?
  console.write("LAPUTA_SELF_HOSTING_SUCCESSOR_BOOTED\n")
  assert ! boot.self_hosting_boot_report_complete(console, expected, 7)?
  console.write("LAPUTA_SELF_HOSTING_ACTIVATION {\"boot_serial\":")
  assert ! boot.self_hosting_boot_report_complete(console, expected, 7)?
  for invalid in [
    valid + valid,
    marker("previous", 7, expected.root_digest)?,
    marker("LAPUTA_SELF_HOSTING_ACTIVATION " + expected.id, 7, expected.root_digest)?,
    marker(expected.id, 6, expected.root_digest)?,
    marker(expected.id, 7, bytes.from_text("other").sha256().hex())?,
    "LAPUTA_SELF_HOSTING_ACTIVATION {}\n",
  ] {
    console.write(invalid)
    assert boot.self_hosting_boot_report_complete(console, expected, 7) is Err(_)
  }
}

test test_self_hosting_rejects_a_different_root_receipt_before_activation [fs, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "self-hosting-expected-receipt")?
  let bundle = fp"{root}/candidate"
  bundle.mkdir()
  # Reuse the frozen qemu-self-hosting A receipt used in the network proof.
  let expected = p"tests/system/fixtures/network-policy-live-generation.json"
  let original = generation.read_generation_receipt_file(expected)?
  let root_digest = bytes.from_text("different generation root").sha256().hex()
  let candidate = fp"{bundle}/generation.json"
  candidate.write(expected.read_text()?.replace(original.root_sha256, with: root_digest))
  assert generation.read_generation_receipt_file(candidate)? == {...original, root_sha256: root_digest}
  let before = candidate.read_bytes()?

  let output = fp"{root}/output"
  output.mkdir()
  let state = fp"{output}/generations"
  let kernel = fp"{root}/frozen-kernel"
  kernel.write("fixture kernel\n")
  let disk = fp"{root}/frozen-disk"
  disk.write("fixture disk\n")
  let entry = p"seed/self_hosting_activation.xsh"
  for operation in ["install", "stage", "restage", "confirm"] {
    if operation == "stage" {
      state.mkdir()
      let previous = activation.GenerationReceipt(id: "previous", kernel: "boot/vmlinuz", root_digest: bytes.from_text("previous").sha256().hex())
      let image = activation.activation_publish_image(state, previous, kernel, disk, activation.ACTIVATION_STATE_FORMAT)?
      activation.activation_install(state, previous, {revision: 1, images: [image]})
    }

    let record = fp"{state}/{activation.ACTIVATION_RECORD_NAME}"
    let previous_record = if record.exists() { record.read_bytes()? } else { b"" }
    let child = run.capture --text --timeout=10s PATH=$root $ctx.xsh_bin $entry -- $operation $output $bundle $expected $kernel fixture
    assert ! child.status.ok
    assert "self-hosting bundle receipt differs from the expected receipt" in child.stderr
    assert child.stdout == ""
    if operation == "install" {
      assert ! state.exists()?
    } else {
      assert record.read_bytes()? == previous_record
      assert ! fp"{state}/images/{original.generation_sha256}".exists()?
    }
    assert candidate.read_bytes()? == before
  }
}

proc expect_refused(state: Path, expected: successor.SelfHostingExpectation, detail: Str) {
  match successor.self_hosting_expect_progress(state, expected) {
    Ok(_) => test.fail("unexpectedly accepted self-hosting phase state")
    Err(problem) => assert detail in problem.message
  }
}

test test_self_hosting_phase_gate_refuses_invalid_progress_without_writes [fs, time, error] { |ctx|
  let state = test.temp_dir(ctx, name: "self-hosting-progress")?
  let record = fp"{state}/{activation.ACTIVATION_RECORD_NAME}"
  let ready = successor.SelfHostingExpectation(current: "a", pending: null, attempts: 0, fallback: "a", operation: "installed")
  expect_refused(state, ready, "activation record is missing")
  assert ! record.exists()?
  record.write("{not json")
  expect_refused(state, ready, "activation record is unreadable")
  assert record.read_text()? == "{not json"
  record.remove()

  let kernel = fp"{state}/frozen-kernel"
  kernel.write("packaged kernel\n")
  let disk = fp"{state}/frozen-disk"
  disk.write("generation disk\n")
  let previous = activation.GenerationReceipt(id: "a", kernel: "boot/vmlinuz", root_digest: bytes.from_text("previous").sha256().hex())
  let candidate = activation.GenerationReceipt(id: "b", kernel: "boot/vmlinuz", root_digest: bytes.from_text("candidate").sha256().hex())
  let previous_image = activation.activation_publish_image(state, previous, kernel, disk, activation.ACTIVATION_STATE_FORMAT)?
  let candidate_image = activation.activation_publish_image(state, candidate, kernel, disk, activation.ACTIVATION_STATE_FORMAT)?
  activation.activation_install(state, previous, {revision: 1, images: [previous_image, candidate_image]})
  successor.self_hosting_expect_progress(state, ready)
  let before = record.read_bytes()?
  expect_refused(state, {...ready, current: "b"}, "current generation differs")
  expect_refused(state, {...ready, pending: "b"}, "pending generation differs")
  expect_refused(state, {...ready, attempts: 1}, "boot attempts differ")
  expect_refused(state, {...ready, fallback: "b"}, "fallback generation differs")
  expect_refused(state, {...ready, operation: "confirmed"}, "last operation differs")
  assert record.read_bytes()? == before

  activation.activation_stage(state, candidate)
  let staged = successor.SelfHostingExpectation(current: "a", pending: "b", attempts: 0, fallback: "a", operation: "staged")
  successor.self_hosting_expect_progress(state, staged)
  let staged_record = record.read_bytes()?
  expect_refused(state, ready, "pending generation differs")
  assert record.read_bytes()? == staged_record
  let _ = activation.activation_begin_boot(state)?
  activation.activation_boot_failed(state)
  successor.self_hosting_expect_progress(state, {...staged, attempts: 1, operation: "boot-failed"})
  let _ = activation.activation_begin_boot(state)?
  activation.activation_boot_failed(state)
  successor.self_hosting_expect_progress(state, {...staged, pending: null, attempts: 2, operation: "fell-back"})
}
