##! Behavior coverage for the artifacts an installed system starts from.
use seed.bootstrap_inputs

const kept = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const rebuilt = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

type Exported = {root: Path, inputs: Path, sha256: Str}

proc exported(ctx: TestContext) -> Result[Exported, Error] {
  let root = test.temp_dir(ctx, name: "inputs")?
  let store = fp"{root}/store"
  for key in [kept, rebuilt] {
    fp"{store}/v2/sha256/{key}".mkdir(parents: true)
    fp"{store}/v2/sha256/{key}/payload.tar.gz".write(f"payload of {key}")
  }
  fp"{store}/v2/proofs/{kept}".mkdir(parents: true)
  fp"{store}/v2/proofs/{kept}/{rebuilt}.json".write("proof")
  fp"{store}/v2/proofs/{kept}/{rebuilt}.lock".write("")
  let plan = fp"{root}/plan.json"
  json.write(plan, {nodes: [{name: "musl", artifact_key: kept}, {name: "xsh", artifact_key: rebuilt}]})
  let inputs = fp"{root}/inputs"
  {root, inputs, sha256: bootstrap_inputs.export_bootstrap_inputs(plan, store, inputs, ["xsh"])?}
}

test test_admitted_inputs_are_the_planned_artifacts_without_the_rebuilt_ones [fs, error] { |ctx|
  let value = exported(ctx)?
  let store = fp"{value.root}/new"
  assert bootstrap_inputs.admit_bootstrap_inputs(value.inputs, value.sha256, store)? == ["musl"]
  assert fp"{store}/v2/sha256/{kept}/payload.tar.gz".read_text()? == f"payload of {kept}"
  assert fp"{store}/v2/proofs/{kept}/{rebuilt}.json".read_text()? == "proof"
  assert ! fp"{store}/v2/proofs/{kept}/{rebuilt}.lock".exists()?
  assert ! fp"{store}/v2/sha256/{rebuilt}".exists()?
  assert bootstrap_inputs.admit_bootstrap_inputs(value.inputs, value.sha256, store)? == ["musl"]
}

test test_a_damaged_or_undeclared_input_never_reaches_the_store [fs, error] { |ctx|
  let value = exported(ctx)?
  let store = fp"{value.root}/new"
  let payload = fp"{value.inputs}/v2/sha256/{kept}/payload.tar.gz"
  assert bootstrap_inputs.admit_bootstrap_inputs(value.inputs, kept, store) is Err(_)
  assert ! store.exists()?

  payload.write(f"PAYLOAD of {kept}")
  assert bootstrap_inputs.admit_bootstrap_inputs(value.inputs, value.sha256, store) is Err(_)
  assert ! fp"{store}/v2/sha256/{kept}".exists()?

  payload.remove()
  assert bootstrap_inputs.admit_bootstrap_inputs(value.inputs, value.sha256, store) is Err(_)
  assert ! fp"{store}/v2/sha256/{kept}".exists()?
}

test test_a_manifest_cannot_name_a_path_outside_the_store [fs, error] { |ctx|
  let value = exported(ctx)?
  let store = fp"{value.root}/new"
  let file = {name: "payload.tar.gz", sha256: kept, bytes: 1}
  for entry in [{package: "musl", path: "../escape", files: [file]}, {package: "musl", path: f"v2/sha256/{kept}", files: [{...file, name: "../escape"}]}] {
    let manifest = bootstrap_inputs.bootstrap_manifest_path(value.inputs)
    json.write(manifest, {format: "laputa-bootstrap-inputs-1", entries: [entry]})
    match bootstrap_inputs.admit_bootstrap_inputs(value.inputs, hash.sha256(manifest)?.hex(), store) {
      Ok(_) => test.fail("an unsafe path was admitted")
      Err(problem) => assert "store path" in problem.message or "unsafe name" in problem.message
    }
  }
}

test test_export_refuses_a_package_the_plan_does_not_have [fs, error] { |ctx|
  let value = exported(ctx)?
  let again = bootstrap_inputs.export_bootstrap_inputs(fp"{value.root}/plan.json", fp"{value.root}/store", fp"{value.root}/other", ["zlib"])
  assert again is Err(_)
}
