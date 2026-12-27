##! Publish one artifact into a package store. Which `pm` tree this runs is the caller's
##! choice, through XSH_MODULE_PATH: the drill runs the real one and broken copies of it.
use pm.store
use pm.types

pure digest(value: Str) -> Str {
  bytes.from_text(value).sha256().hex()
}

proc main(root: Path, stage: Path, name: Str) [fs, error, io] {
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
    payload: fp"{stage}/payload.tar.gz",
    payload_sha256: hash.sha256(fp"{stage}/payload.tar.gz")?.hex(),
    metadata: fp"{stage}/metadata.json",
    proof: fp"{stage}/proof.json",
    executor_sha256: digest("executor"),
  }
  let _ = store.commit(types.X86_64LinuxMusl, root, node, staged)?
  let _ = store.verify_artifact(root, key)?
}

main(@args)?
