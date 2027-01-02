##! Name a serial release by what its bundle holds.
use bytes
use pm.types

## Name the release for PLAN, its GENERATION plan and the other FILES that shape the bundle. Both plans also carry a repository digest, which changes with every commit, so it is left out.
export proc release_tag(plan: types.BuildPlan, generation_plan: types.GenerationPlan, files: List[Path]) [fs, error] -> Result[Str, Error] {
  let identity = json.encode({
    nodes: [node.artifact_key for node in plan.nodes],
    artifacts: [artifact.artifact_key for artifact in generation_plan.artifacts],
    profile: generation_plan.profile,
    runtime_roots: generation_plan.runtime_roots,
    files: [hash.sha256(path)?.hex() for path in files],
  })?
  f"gen-qemu-serial-{hash.sha256(bytes.from_text(identity)).hex()}"
}
