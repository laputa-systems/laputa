##! Store fault drill, the package store: publish one artifact beside an earlier one.
##! `seed ROOT STAGE` makes the state before, `write ROOT STAGE` is the writer under test,
##! `check ROOT` prints `old` or `new` and fails on anything else, and `settled ROOT` is the
##! check after a writer that finished. The caller picks the `pm` tree with XSH_MODULE_PATH.
use pm.store
use pm.types

pure digest(value: Str) -> Str {
  bytes.from_text(value).sha256().hex()
}

proc publish(root: Path, stage: Path, name: Str) {
  let key = digest(name)
  let node: types.PlanNode = {
    name: name,
    ver: "1.0.0",
    rel: "1",
    package_id: f"{name}-1.0.0-1",
    recipe_dir: fp"packages/{name}",
    recipe_sha256: digest("recipe"),
    proof_sha256: digest("proof-input"),
    artifact_key: key,
    proof_key: digest("proof-key"),
    action: .Build("store fault drill"),
    level: 0,
    dependencies: [],
    remote: null,
  }
  let staged: types.StagedArtifact = {
    payload: fp"{stage}/{name}/large",
    payload_sha256: hash.sha256(fp"{stage}/{name}/large")?.hex(),
    metadata: fp"{stage}/{name}/small",
    proof: fp"{stage}/{name}/small",
    executor_sha256: digest("executor"),
  }
  let _ = store.commit(types.X86_64LinuxMusl, root, node, staged)?
}

proc check(root: Path) -> Result[Str] {
  let old = store.verify_artifact(root, digest("old"))?
  let objects = old.artifact_dir.parent
  return "old" unless fp"{objects}/{digest("new")}".exists(follow_symlinks: false)
  let _ = store.verify_artifact(root, digest("new"))?
  "new"
}

proc main(verb: Str, root: Path, stage: Path = p"/stage") [fs, error, io] {
  match verb {
    "seed" => publish(root, stage, "old")
    "write" => publish(root, stage, "new")
    "check" => print f"{check(root)?}"
    "settled" => {
      let objects = store.lookup(root, digest("old"))?.artifact_dir.parent
      for left in fs.children(objects.parent / "tmp")? { fail f"staging was not reclaimed: {left.name}" }
      print f"{check(root)?}"
    }
    else => fail f"unknown verb {verb}"
  }
}

main(@args)?
