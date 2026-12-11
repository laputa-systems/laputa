##! Qualified self-hosting journey; the outer host adapter owns all inherited locks.
use pm.generation
use pm.types as pm_types
use seed.self_hosting_activation as admit
use system.activation

type Journey = {
  repository: Path,
  runtime_input: Path,
  output: Path,
  successor: Path,
  work: Path,
  image: Str,
  xsh: Path,
}

## The activation record observations required at a journey boundary.
export type SelfHostingExpectation = {
  current: Str,
  pending: Str?,
  attempts: Int?,
  fallback: Str?,
  operation: Str?,
}

## Refuse stale or malformed activation progress before the next journey phase.
export proc self_hosting_expect_progress(state: Path, expected: SelfHostingExpectation) [fs, error] {
  let record = activation.activation_status(state)?
  fail "self-hosting current generation differs" unless record.current.id == expected.current
  fail "self-hosting pending generation differs" unless record.pending?.id == expected.pending
  fail "self-hosting boot attempts differ" when expected.attempts != null and record.boot_attempts != expected.attempts
  fail "self-hosting fallback generation differs" when expected.fallback != null and record.fallback.id != expected.fallback
  fail "self-hosting last operation differs" when expected.operation != null and record.last_operation != expected.operation
}

proc run_phase(journey: Journey, phase: Str) [process, error] -> Result[Bool, Error] {
  let driver = fp"{journey.repository}/tests/integration/self_hosting.sh"
  let status = run.status $driver $phase $journey.repository $journey.runtime_input $journey.output $journey.image $journey.xsh ?
  status.ok
}

proc activate(journey: Journey, operation: Str, bundle: Path, expected: pm_types.GenerationReceipt) {
  let record = admit.self_hosting_activate(
    operation, journey.output, bundle, expected, fp"{journey.successor}/selected-kernel", journey.image,
  )?
  print json.encode(record)?
}

proc save_log(journey: Journey, name: Str) {
  fp"{journey.output}/console.log".copy(to: fp"{journey.work}/{name}-console.log", overwrite: true)
}

proc save_activation(journey: Journey, name: Str) {
  fp"{journey.output}/generations/{activation.ACTIVATION_RECORD_NAME}".copy(
    to: fp"{journey.work}/{name}-activation.json", overwrite: true,
  )
}

proc preserved_hashes(paths: List[Path]) [fs, error] -> Result[List[Str], Error] {
  [f"{hash.sha256(filename)?.hex()}  {filename}" for filename in paths]
}

proc main(mode: Str, repository: Path, runtime_input: Path, output: Path, successor: Path, work: Path, image: Str, xsh: Path) [fs, process, env, time, error] {
  guard mode in ["replacement", "installed-tools"] else { fail "unknown self-hosting journey mode" }
  let journey = Journey(repository:, runtime_input:, output:, successor:, work:, image:, xsh:)
  let expected_a = generation.read_generation_receipt_file(fp"{runtime_input}/inputs/generation-A.json")?
  let expected_b = generation.read_generation_receipt_file(fp"{runtime_input}/inputs/generation-B.json")?
  let a = expected_a.generation_sha256
  let b = expected_b.generation_sha256
  fail "self-hosting successor must differ from the previous generation" when a == b
  let previous = fp"{output}/current"
  let candidate = fp"{successor}/current"
  let state = fp"{output}/generations"
  let negative = fp"{repository}/tests/system/fixtures/self-hosting-negative.xsh"
  let kernel = fp"{successor}/selected-kernel"
  run $xsh $negative -- $previous $candidate $a $b $kernel $image
  if ! fp"{state}/{activation.ACTIVATION_RECORD_NAME}".exists() { activate(journey, "install", previous, expected_a) }
  let initial = SelfHostingExpectation(current: a, pending: null, attempts: null, fallback: null, operation: null)
  self_hosting_expect_progress(state, initial)
  activate(journey, "stage", candidate, expected_b)
  let staged = SelfHostingExpectation(current: a, pending: b, attempts: 0, fallback: a, operation: "staged")
  self_hosting_expect_progress(state, staged)
  let artifacts = [fp"{output}/output.ext4", @[fp"{previous}/{name}" for name in ["vmlinuz", "rootfs.ext4", "disk.img", "generation.json"]]]
  let frozen = preserved_hashes(artifacts)?
  fp"{work}/preserved.sha256".write(frozen.join("\n") + "\n")
  for attempt in [1, 2] {
    let status = run_phase(journey, "fail-successor")?
    fail "failed candidate unexpectedly passed" when status
    let name = f"failure-{attempt}"
    save_log(journey, name)
    save_activation(journey, name)
    fail "candidate failed for an unexpected reason" unless "deliberate self-hosting candidate health failure" in fp"{output}/console.log".read_text()?
    if attempt == 1 {
      self_hosting_expect_progress(state, {...staged, attempts: 1, operation: "boot-failed"})
    } else {
      self_hosting_expect_progress(state, {...staged, pending: null, attempts: 2, operation: "fell-back"})
    }
  }
  fail "self-hosting fallback changed the frozen input or previous bundle" unless preserved_hashes(artifacts)? == frozen
  let previous_phase = if mode == "installed-tools" { "preserve-package-previous" } else { "preserve-previous" }
  let successor_phase = if mode == "installed-tools" { "boot-package-successor" } else { "boot-successor" }
  fail "self-hosting fallback boot failed" unless run_phase(journey, previous_phase)
  save_log(journey, "fallback")
  activate(journey, "restage", candidate, expected_b)
  self_hosting_expect_progress(state, staged)
  fail "self-hosting successor boot failed" unless run_phase(journey, successor_phase)
  save_log(journey, "successor")
  activate(journey, "confirm", candidate, expected_b)
  save_activation(journey, "confirmed")
  let confirmed = SelfHostingExpectation(current: b, pending: null, attempts: 0, fallback: a, operation: "confirmed")
  self_hosting_expect_progress(state, confirmed)
  activate(journey, "restage", previous, expected_a)
  self_hosting_expect_progress(state, {...staged, current: b, pending: a, fallback: b})
  fail "self-hosting rollback boot failed" unless run_phase(journey, previous_phase)
  save_log(journey, "rollback")
  activate(journey, "confirm", previous, expected_a)
  self_hosting_expect_progress(state, {...confirmed, current: a, fallback: b})
  fail "self-hosting rollback changed the frozen input or previous bundle" unless preserved_hashes(artifacts)? == frozen
  print f"successor output: {successor}"
}
