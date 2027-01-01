##! Copying the payload names the side that failed, because a bad medium and a bad disk need different repairs.
use installer.payload

proc files(ctx: TestContext) -> Result[Path, Error] {
  let work = test.temp_dir(ctx, name: "payload-copy")?
  fp"{work}/medium".write(random.bytes(9MiB)?)
  fp"{work}/target".write("")
  work
}

proc require_refusal(copied: Result[Unit, Error], said: Str) {
  match copied {
    Ok(_) => fail "a failed copy was reported as done"
    Err(problem) => assert problem.message.starts_with(said), problem.message
  }
}

test test_the_payload_is_copied_whole [fs, env, error] { |ctx|
  let work = files(ctx)?
  payload.payload_copy_image(fp"{work}/medium", fp"{work}/target", 9MiB - 512)
  assert fp"{work}/target".read_bytes()? == bytes.read_at(fp"{work}/medium", 0, 9MiB - 512)?
}

test test_a_medium_that_cannot_be_read_is_named [fs, env, error] { |ctx|
  let work = files(ctx)?
  let medium = fp"{work}/medium"
  require_refusal(payload.payload_copy_image(work, fp"{work}/target", 9MiB), f"the install medium {work} could not be read: ")
  require_refusal(payload.payload_copy_image(medium, fp"{work}/target", 10MiB), f"the install medium {medium} could not be read: ")
}

test test_a_target_that_cannot_be_written_is_named [fs, env, error] { |ctx|
  let work = files(ctx)?
  require_refusal(payload.payload_copy_image(fp"{work}/medium", p"/dev/full", 9MiB), "/dev/full could not be written: ")
}

test test_readback_checks_every_image_byte_and_ignores_partition_tail [fs, env, error] { |ctx|
  let work = files(ctx)?
  let medium = fp"{work}/medium"
  let target = fp"{work}/target"
  medium.write(bytes.zero(9MiB)?)
  let length = 9MiB - 512
  let expected = bytes.read_at(medium, 0, length)?.sha256().hex()
  payload.payload_copy_image(medium, target, length)
  let _ = bytes.write_at(target, length, b"partition tail", create: false)?
  assert payload.payload_verify_image(target, length, expected)? == expected
  let _ = bytes.write_at(target, 5MiB, b"corrupt", create: false)?
  assert payload.payload_verify_image(target, length, expected) is Err(_)
  assert payload.payload_verify_image(target, 10MiB, expected) is Err(_)
}

test test_medium_verifier_hashes_only_the_manifest_image [fs, process, env, error] { |ctx|
  let work = files(ctx)?
  let medium = fp"{work}/medium"
  medium.write(bytes.zero(9MiB)?)
  let length = 9MiB - 512
  let expected = bytes.read_at(medium, 0, length)?.sha256().hex()
  let script = fp"{work}/verify-medium.xsh"
  fs.install(p"installer/verify-medium.xsh", script, 0o644)
  fs.install(p"installer/payload.xsh", fp"{work}/payload.xsh", 0o644)
  fp"{work}/phase.xsh".write(r"""
##! Isolated phase sink for the verifier.
## Verifier phase.
export enum InstallPhase { Medium }
## Verifier outcome.
export enum PhaseStatus { Passed, Failed }
## Verifier measurements.
export type PhaseDetail = {bytes: Int, sha256: Str, expected: Str}
## Discard the report.
export proc phase_emit(phase: InstallPhase, status: PhaseStatus, ms: Int, detail: PhaseDetail) {}
""")
  let good = run.capture --text ${ctx.xsh_bin} $script -- $medium $length $expected
  assert good.status.ok, good.stderr
  let _ = bytes.write_at(medium, 5MiB, b"corrupt", create: false)?
  let bad = run.capture --text ${ctx.xsh_bin} $script -- $medium $length $expected
  assert !bad.status.ok
}
