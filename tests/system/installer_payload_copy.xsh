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
