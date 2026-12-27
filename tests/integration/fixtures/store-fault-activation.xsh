##! Store fault drill, an update on an installed machine: publish a generation's image, admit
##! it and stage it for the next boot, in the order `activate_bundle` does it. The verbs are
##! those of store-fault-artifact.xsh; `new` means that the record names the new generation.
use system.activation
use system.installed_activation

proc receipt(stage: Path, name: Str) -> Result[activation.GenerationReceipt] {
  {id: name, kernel: hash.sha256(fp"{stage}/{name}/small")?.hex(), root_digest: hash.sha256(fp"{stage}/{name}/large")?.hex()}
}

proc publish(state: Path, stage: Path, name: Str) -> Result[activation.ImageAdmission] {
  installed_activation.publish_generation(
    state,
    receipt(stage, name)?,
    fp"{stage}/{name}/small",
    fp"{stage}/{name}/large",
    activation.ACTIVATION_STATE_FORMAT,
  )?
}

proc update(state: Path, stage: Path) {
  let record = activation.activation_settled_status(state)?
  let candidate = receipt(stage, "new")?
  return when record.pending == candidate
  for entry in fs.children(fp"{state}/images")? { entry.path.remove() when entry.name.starts_with(".") }
  let admission = publish(state, stage, "new")?
  let kept = [item for item in record.admission_policy.images if item.generation.id == "old"]
  activation.activation_update_policy(state, {revision: record.admission_policy.revision + 1, images: [@kept, admission]})
  activation.activation_stage(state, candidate)
}

proc check(state: Path) -> Result[Str] {
  let record = activation.activation_status(state)?
  fail f"current generation is {record.current.id}" unless record.current.id == "old" and record.fallback.id == "old"
  # Every image the record admits must be there, whichever of them it starts.
  for item in record.admission_policy.images {
    let _ = activation.activation_verify_image(state, item.generation)?
  }
  guard record.pending != null else { return "old" }
  fail f"generation {record.pending.id} is pending" unless record.pending.id == "new"
  let _ = activation.activation_verify_image(state, record.pending)?
  "new"
}

proc main(verb: Str, root: Path, stage: Path = p"/stage") [fs, process, time, error, io] {
  match verb {
    "seed" => {
      root.mkdir()
      let admission = publish(root, stage, "old")?
      activation.activation_install(root, receipt(stage, "old")?, {revision: 1, images: [admission]})
    }
    "write" => update(root, stage)
    "check" => print f"{check(root)?}"
    "settled" => {
      for entry in fs.children(fp"{root}/images")? { fail f"a temporary was left: {entry.name}" when entry.name.starts_with(".") }
      print f"{check(root)?}"
    }
    else => fail f"unknown verb {verb}"
  }
}

main(@args)?
