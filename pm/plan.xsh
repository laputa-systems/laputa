##! Deterministic typed package build-plan resolution and canonical fingerprints.
use catalog
use fingerprint as pm_fingerprint
use graph
use pm.digest as pm_digest
use policy as build_policy
use types
use util

## The durable on-disk and in-memory build-plan format.
## Proof edges order execution and enter proof identity, independently of payload keys.
export const format = "laputa-build-plan-4"

type RenderedPlan = {plan: types.BuildPlan, summary: Str}

pure dependency_key(value: types.PlanDependency) -> Str {
  f"{types.dependency_kind_text(value.kind)}\t{value.name}"
}

pure node_is_before(left: types.PlanNode, right: types.PlanNode) -> Bool {
  left.level < right.level or (left.level == right.level and left.name < right.name)
}

pure plan_sorted_unique_names(names: List[Str]) -> List[Str] {
  var seen: Map[Bool] = {}

  let result: List[Str] = collect {
    for name in names |> sort {
      if ! (seen.get(name) ?? false) {
        yield name
        seen[name] = true
      }
    }
  }

  result
}

## Derives an artifact key from its recorded build inputs and dependency keys.
export proc artifact_key_for(
  target: types.Target,
  build_epoch: Int,
  package_id: Str,
  recipe_sha256: Str,
  dependencies: List[types.PlanDependency],
) [error] -> Result[Str, Error] {
  var lines = [
    "format\tlaputa-package-artifact-key-2",
    f"build-epoch\t{build_epoch}",
    f"target\t{types.target_text(target)}",
    f"package\t{pm_digest.digest_canonical_field(package_id)}",
    f"recipe\t{pm_digest.digest_canonical_field(recipe_sha256)}",
  ]

  for dependency in dependencies {
    continue unless graph.edge_orders_builds(dependency.kind)
    lines += [
      f"dependency\t{types.dependency_kind_text(dependency.kind)}\t{pm_digest.digest_canonical_field(dependency.name)}\t{pm_digest.digest_canonical_field(dependency.artifact_key)}",
    ]
  }

  pm_digest.digest_sorted_lines(lines)?
}

proc proof_key_for(package_id: Str, artifact_key: Str, proof_sha256: Str, dependencies: List[types.PlanDependency]) -> Result[Str] {
  let proof_dependencies = [
    f"dependency\t{pm_digest.digest_canonical_field(dependency.name)}\t{pm_digest.digest_canonical_field(dependency.artifact_key)}"
    for dependency in dependencies
    if dependency.kind == .Proof
  ]
  pm_digest.digest_sorted_lines(
    [
      @proof_dependencies,
      "format\tlaputa-package-proof-key-1",
      f"package\t{pm_digest.digest_canonical_field(package_id)}",
      f"artifact\t{pm_digest.digest_canonical_field(artifact_key)}",
      f"proof\t{pm_digest.digest_canonical_field(proof_sha256)}",
    ],
  )?
}

proc absolute_recipe_package(repo_root: Path, pkg: types.Package) [fs, error] -> Result[types.Package] {
  let dir = if pkg.dir.starts_with(p"/") { pkg.dir } else { fp"{repo_root}/{pkg.dir}" }
  {...pkg, dir}
}

proc durable_recipe_dir(repo_root: Path, pkg: types.Package) -> Result[Path] {
  let durable = if pkg.dir.starts_with(p"/") { pkg.dir.relative_to(repo_root) } else { pkg.dir }
  util.ensure_relative_path(durable, "plan recipe directory")?
}

proc recipe_build_inputs(value: types.PackageCatalog, target: types.Target) -> Result[Map[Str]] {
  {
    pkg.name: pm_fingerprint.package_build_input(value.root, absolute_recipe_package(value.root, pkg)?, target)?
    for pkg in value.packages
  }
}

proc repository_fingerprint(target: types.Target, recipe_inputs: Map[Str]) -> Result[Str] {
  var lines = ["format\tlaputa-package-repository-1", f"target\t{types.target_text(target)}"]

  for name in recipe_inputs.keys() |> sort {
    lines += [f"package\t{pm_digest.digest_canonical_field(name)}\t{recipe_inputs.get(name)?}"]
  }

  pm_digest.digest_sorted_lines(lines)?
}

proc find_remote(snapshot: types.RemoteSnapshot, name: Str) [error] -> Result[types.RemotePlanArtifact?] {
  var selected: types.RemotePlanArtifact? = null

  for candidate in snapshot.packages {
    if candidate.name == name {
      guard selected == null else {
        return Err(types.PmError.PackageContract(f"remote snapshot has duplicate package {name}"))
      }

      selected = candidate
    }
  }

  selected
}

pure plan_compare_lex(left: Str, right: Str) -> Int {
  return 0 when left == right

  return -1 when [left, right] |> sort[0] == left

  1
}

type VersionRun = {text: Str, numeric: Bool, separated: Bool}

pure plan_version_runs(value: Str) -> List[VersionRun] {
  var runs: List[VersionRun] = []
  var separated = false

  for found in rx"[0-9]+|[A-Za-z]+|[^0-9A-Za-z]+".find(value) {
    let text = found.text

    if rx"^[^0-9A-Za-z]+$".matches(text) {
      separated = true
      continue
    }

    runs += [{text, numeric: rx"^[0-9]+$".matches(text), separated: separated or runs.is_empty()}]
    separated = false
  }

  runs
}

pure plan_compare_version_run(left: VersionRun, right: VersionRun) -> Int {
  if left.numeric and right.numeric {
    let left_num = left.text.parse_int() ?? 0
    let right_num = right.text.parse_int() ?? 0
    return -1 when left_num < right_num
    return 1 when left_num > right_num
    return 0
  }

  return 1 when left.numeric
  return -1 when right.numeric

  plan_compare_lex(left.text, right.text)
}

pure plan_compare_version(left: Str, right: Str) -> Int {
  let left_runs = plan_version_runs(left)
  let right_runs = plan_version_runs(right)
  var index = 0

  while index < left_runs.len() and index < right_runs.len() {
    let result = plan_compare_version_run(left_runs[index], right_runs[index])
    return result when result != 0
    index += 1
  }

  return 0 when left_runs.len() == right_runs.len()

  if index < left_runs.len() {
    let next = left_runs[index]
    return -1 when ! next.numeric and next.separated
    return 1
  }

  let next = right_runs[index]
  return 1 when ! next.numeric and next.separated
  -1
}

## Orders two ver-rel tuples: negative when the left is older, zero when equal.
export pure plan_compare_version_release(left_ver: Str, left_rel: Str, right_ver: Str, right_rel: Str) -> Int {
  let by_version = plan_compare_version(left_ver, right_ver)
  return by_version when by_version != 0

  plan_compare_version(left_rel, right_rel)
}

proc require_supported_target(target: types.Target, label: Str) [error] {
  if types.pm_target_arch(target) == "" {
    return Err(types.PmError.PackageContract(f"{label} has an unsupported target"))
  }
}

pure remote_is_exact(
  remote: types.RemotePlanArtifact,
  recipe_sha256: Str,
  proof_sha256: Str,
  artifact_key: Str,
  proof_key: Str,
) -> Bool {
  return false when remote.artifact_key == ""

  remote.artifact_key == artifact_key
    and remote.recipe_sha256 == recipe_sha256
    and remote.proof_key == proof_key
    and remote.proof_sha256 == proof_sha256
}

proc dependency_nodes(
  name: Str,
  edges: List[types.DependencyEdge],
  selected: Map[Bool],
  keys: Map[Str],
) -> Result[List[types.PlanDependency]] {
  let dependencies: List[types.PlanDependency] = collect {
    for edge in edges {
      continue unless edge.from == name and graph.edge_orders_execution(edge.kind) and (selected.get(edge.to) ?? false)

      if ! (edge.to in keys) {
        return Err(
          types.PmError.PackageContract(f"{name} dependency {edge.to} was not resolved before its build-plan node"),
        )
      }

      yield {name: edge.to, kind: edge.kind, artifact_key: keys.get(edge.to)?}
    }
  }

  dependencies |> sort-by(dependency_key)
}

proc with_runtime_only_dependencies(
  nodes: List[types.PlanNode],
  outgoing: Map[List[types.DependencyEdge]],
  selected: Map[Bool],
  keys: Map[Str],
) -> Result[List[types.PlanNode]] {
  var result: List[types.PlanNode] = []

  for node in nodes {
    var dependencies = node.dependencies

    for edge in outgoing.get(node.name) ?? [] {
      continue unless edge.kind == .RuntimeOnly and (selected.get(edge.to) ?? false)
      dependencies += [{name: edge.to, kind: edge.kind, artifact_key: keys.get(edge.to)?}]
    }

    result += [{...node, dependencies: dependencies |> sort-by(dependency_key)}]
  }

  result
}

proc built_dependency_names(
  name: Str,
  edges: List[types.DependencyEdge],
  selected: Map[Bool],
  actions: Map[types.PlanAction],
) -> Result[List[Str]] {
  var changed = [
    edge.to
    for edge in edges
    if edge.from == name and graph.edge_orders_builds(edge.kind) and (selected.get(edge.to) ?? false)
    if types.plan_action_is_build(actions.get(edge.to)?)
  ]
  changed |> sort
}

## Resolves a canonical build plan from a typed local catalog and immutable remote snapshot.
export proc resolve(
  value: types.PackageCatalog,
  snapshot: types.RemoteSnapshot,
  policy: types.BuildPolicy,
  roots: List[Str],
  all: Bool,
) [fs, error] -> Result[types.BuildPlan, Error] {
  require_supported_target(policy.target, "build policy")
  require_supported_target(policy.build_target, "build policy")
  require_supported_target(snapshot.target, "remote snapshot")

  if snapshot.target != policy.target {
    return Err(types.PmError.PackageContract("remote snapshot target does not match build policy"))
  }

  require_build_epoch(policy.build_epoch, "build policy")
  let canonical_roots = plan_sorted_unique_names(roots)
  let selected_roots = if all { catalog.package_names(value) } else { canonical_roots }

  if selected_roots.is_empty() {
    return Err(types.PmError.Usage("build plan requires --all or one or more roots"))
  }

  let selected_names = graph.build_closure(value, selected_roots, policy)?
  let selected = {name: true for name in selected_names}
  let packages = catalog.package_map(value)

  for name in selected_names {
    guard name in packages else {
      return Err(types.PmError.MissingDependency(f"build plan needs a local recipe for {name}"))
    }
  }

  let edges = graph.edges(value, policy)?
  let levels = graph.topological_levels(selected_names, edges)?
  var outgoing: Map[List[types.DependencyEdge]] = {}

  for edge in edges {
    outgoing[edge.from] = (outgoing.get(edge.from) ?? []) + [edge]
  }

  let recipe_inputs = recipe_build_inputs(value, policy.target)?
  let repository_digest = repository_fingerprint(policy.target, recipe_inputs)?
  var keys: Map[Str] = {}
  var actions: Map[types.PlanAction] = {}
  var level = 0

  let nodes: List[types.PlanNode] = collect {
    for names in levels {
      for name in names {
        let pkg = packages.get(name)?
        let source_pkg = absolute_recipe_package(value.root, pkg)?
        let recipe_dir = durable_recipe_dir(value.root, pkg)?
        let package_id = util.package_id(pkg.name, pkg.ver, pkg.rel)
        let dependencies = dependency_nodes(name, outgoing.get(name) ?? [], selected, keys)?
        let recipe_sha256 = recipe_inputs.get(name)?
        let proof_sha256 = pm_fingerprint.package_proof_input(value.root, source_pkg)?
        let local_artifact_key = artifact_key_for(
          policy.target,
          policy.build_epoch,
          package_id,
          recipe_sha256,
          dependencies,
        )?
        let proof_key = proof_key_for(package_id, local_artifact_key, proof_sha256, dependencies)?
        let changed_dependencies = built_dependency_names(name, outgoing.get(name) ?? [], selected, actions)?
        let artifact_key = local_artifact_key
        var action: types.PlanAction = types.plan_action_build("new package")
        var remote: types.RemoteRetrieval? = null

        let candidate = find_remote(snapshot, name)?

        if candidate != null {
          let tuple_order = plan_compare_version_release(pkg.ver, pkg.rel, candidate.ver, candidate.rel)

          if tuple_order < 0 {
            return Err(
              types.PmError.PackageContract(
                f"{name} declares {util.version_id(pkg.ver, pkg.rel)} behind remote {util.version_id(candidate.ver, candidate.rel)}; bump PKGBUILD.xsh rel explicitly",
              ),
            )
          }

          if tuple_order > 0 {
            let reason = if pkg.ver != candidate.ver {
              f"local version differs from remote {util.version_id(candidate.ver, candidate.rel)}"
            } else {
              f"local release is above remote {util.version_id(candidate.ver, candidate.rel)}"
            }
            action = types.plan_action_build(reason)
          } else if remote_is_exact(candidate, recipe_sha256, proof_sha256, local_artifact_key, proof_key) {
            action = types.plan_action_reuse_remote("exact remote artifact")
            remote = candidate.retrieval
          } else if ! changed_dependencies.is_empty() {
            action = types.plan_action_build(f"dependencies rebuilt ({changed_dependencies.join(", ")})")
          } else if candidate.artifact_key != "" {
            action = types.plan_action_build("remote artifact identity differs")
          } else {
            action = types.plan_action_build("remote artifact lacks semantic build identity")
          }
        }

        let node = {
          name: pkg.name,
          ver: pkg.ver,
          rel: pkg.rel,
          package_id,
          recipe_dir,
          recipe_sha256,
          proof_sha256,
          artifact_key,
          proof_key,
          action,
          level,
          dependencies,
          remote,
        }
        keys[name] = artifact_key
        actions[name] = action
        yield node
      }

      level += 1
    }
  }

  let bare = {
    format: format,
    target: policy.target,
    roots: selected_roots,
    repository_digest,
    remote_index_sha256: snapshot.index_sha256,
    build_epoch: policy.build_epoch,
    nodes: with_runtime_only_dependencies(nodes, outgoing, selected, keys)?,
    plan_sha256: "",
  }
  let plan_sha256 = fingerprint(bare)?
  {...bare, plan_sha256}
}

proc require_build_epoch(value: Int, label: Str) [error] {
  guard value >= 1 else {
    return Err(types.PmError.PackageContract(f"{label} build epoch must be positive"))
  }
}

## Rejects a plan resolved under a different `BUILD_EPOCH` than this PM's.
## Its artifact keys belong to another epoch, so executing it would mix epochs in one Store.
export proc require_current_build_epoch(value: types.BuildPlan) [error] -> Result[Unit, Error] {
  guard value.build_epoch == build_policy.BUILD_EPOCH else {
    return Err(
      types.PmError.PackageContract(
        f"build plan was resolved at BUILD_EPOCH {value.build_epoch}, but this PM is at BUILD_EPOCH {build_policy.BUILD_EPOCH}; re-run repo plan",
      ),
    )
  }
}

proc validate_retrieval(value: types.RemoteRetrieval, target: types.Target) {
  guard value.arch == types.pm_target_arch(target) else {
    return Err(
      types.PmError.PackageContract(f"remote artifact architecture {value.arch} does not match {types.target_text(target)}"),
    )
  }

  let _ = util.ensure_relative_path(fp"{value.metadata}", "plan remote metadata")?

  if value.metadata_sha256 == "" {
    return Err(types.PmError.PackageContract("remote retrieval hashes are required"))
  }

  if ! types.remote_payload_is_metadata_only(value.payload) {
    let tarball = types.remote_payload_tarball(value.payload)
    let sha256 = types.remote_payload_sha256(value.payload)
    let _ = util.ensure_relative_path(fp"{tarball}", "plan remote tarball")?

    if sha256 == "" {
      return Err(types.PmError.PackageContract("remote retrieval hashes are required"))
    }
  }
}

proc validate_node(
  value: types.BuildPlan,
  node: types.PlanNode,
  seen: Map[Bool],
  levels: Map[Int],
  artifact_keys: Map[Str],
) {
  if seen.get(node.name) ?? false {
    return Err(types.PmError.PackageContract(f"build plan has duplicate node {node.name}"))
  }

  if node.package_id != util.package_id(node.name, node.ver, node.rel) {
    return Err(types.PmError.PackageContract(f"build plan node {node.name} has an invalid package id"))
  }

  let _ = util.ensure_relative_path(node.recipe_dir, "plan recipe directory")?
  var dependency_seen: Map[Bool] = {}
  var prior_dependency: types.PlanDependency? = null

  for dependency in node.dependencies {
    let key = dependency_key(dependency)

    if dependency_seen.get(key) ?? false {
      return Err(
        types.PmError.PackageContract(
          f"build plan node {node.name} repeats {types.dependency_kind_text(dependency.kind)} dependency {dependency.name}",
        ),
      )
    }

    if prior_dependency != null {
      guard dependency_key(dependency) >= dependency_key(prior_dependency) else {
        return Err(types.PmError.PackageContract(f"build plan node {node.name} dependencies are not ordered"))
      }
    }

    if ! (dependency.name in levels) {
      return Err(
        types.PmError.PackageContract(f"build plan node {node.name} has unresolved dependency {dependency.name}"),
      )
    }

    if graph.edge_orders_execution(dependency.kind) and levels.get(dependency.name)? >= node.level {
      return Err(types.PmError.PackageContract(f"build plan node {node.name} is not dependency-first"))
    }

    if artifact_keys.get(dependency.name)? != dependency.artifact_key {
      return Err(
        types.PmError.PackageContract(
          f"build plan node {node.name} dependency {dependency.name} artifact key does not match its referenced node",
        ),
      )
    }

    dependency_seen[key] = true
    prior_dependency = dependency
  }

  let expected_local = artifact_key_for(
    value.target,
    value.build_epoch,
    node.package_id,
    node.recipe_sha256,
    node.dependencies,
  )?

  if types.plan_action_is_build(node.action) {
    guard node.remote == null else {
      return Err(
        types.PmError.PackageContract(f"build plan node {node.name} builds locally but has remote retrieval data"),
      )
    }

    if node.artifact_key != expected_local {
      return Err(types.PmError.PackageContract(f"build plan node {node.name} artifact key does not match local inputs"))
    }
  } else {
    let retrieval = node.remote

    if retrieval == null {
      return Err(types.PmError.PackageContract(f"build plan node {node.name} reuses remote without retrieval data"))
    } else {
      validate_retrieval(retrieval, value.target)
      if node.action == .ReusePackage {
        let payload = types.remote_payload_sha256(retrieval.payload)
        guard pm_digest.digest_is_sha256(value.remote_index_sha256)
          and pm_digest.digest_is_sha256(payload)
          and pm_digest.digest_is_sha256(retrieval.metadata_sha256)
          and types.remote_payload_tarball(retrieval.payload) == f"v3/objects/{payload}"
          and retrieval.metadata == f"v3/objects/{retrieval.metadata_sha256}" else {
          return Err(types.PmError.PackageContract(f"invalid static package coordinates for {node.name}"))
        }
      }
      if node.artifact_key != expected_local {
        return Err(
          types.PmError.PackageContract(f"build plan node {node.name} artifact key does not match remote inputs"),
        )
      }
    }
  }

  if node.proof_key != proof_key_for(node.package_id, node.artifact_key, node.proof_sha256, node.dependencies)? {
    return Err(types.PmError.PackageContract(f"build plan node {node.name} proof key does not match its inputs"))
  }
}

proc validate_structure(value: types.BuildPlan) {
  guard value.format == format else {
    return Err(types.PmError.PackageContract(f"unsupported build plan format {value.format}"))
  }

  require_supported_target(value.target, "build plan")
  require_build_epoch(value.build_epoch, "build plan")

  let canonical_roots = plan_sorted_unique_names(value.roots)

  if value.roots.is_empty() or value.roots != canonical_roots {
    return Err(types.PmError.PackageContract("build plan roots must be non-empty, sorted, and unique"))
  }

  var names: Map[Bool] = {}
  var levels: Map[Int] = {}
  var artifact_keys: Map[Str] = {}

  for node in value.nodes {
    if names.get(node.name) ?? false {
      return Err(types.PmError.PackageContract(f"build plan has duplicate node {node.name}"))
    }

    names[node.name] = true
    levels[node.name] = node.level
    artifact_keys[node.name] = node.artifact_key
  }

  for root in value.roots {
    guard root in names else {
      return Err(types.PmError.PackageContract(f"build plan root {root} is not a node"))
    }
  }

  var previous: types.PlanNode? = null
  var seen: Map[Bool] = {}

  for node in value.nodes {
    if previous != null {
      if node_is_before(node, previous) {
        return Err(types.PmError.PackageContract("build plan nodes are not ordered by level and name"))
      }
    }

    validate_node(value, node, seen, levels, artifact_keys)
    seen[node.name] = true
    previous = node
  }
}

proc fingerprint_unchecked(value: types.BuildPlan) -> Result[Str] {
  var lines = [
    "format\tlaputa-build-plan-fingerprint-1",
    f"plan-format\t{pm_digest.digest_canonical_field(value.format)}",
    f"target\t{types.target_text(value.target)}",
    f"repository\t{pm_digest.digest_canonical_field(value.repository_digest)}",
    f"remote-index\t{pm_digest.digest_canonical_field(value.remote_index_sha256)}",
    f"build-epoch\t{value.build_epoch}",
  ]

  for root in value.roots {
    lines += [f"root\t{pm_digest.digest_canonical_field(root)}"]
  }

  for node in value.nodes {
    lines += [
      f"node\t{node.level}\t{pm_digest.digest_canonical_field(node.name)}\t{pm_digest.digest_canonical_field(node.ver)}\t{pm_digest.digest_canonical_field(node.rel)}\t{pm_digest.digest_canonical_field(node.package_id)}\t{pm_digest.digest_canonical_field(node.recipe_dir.display())}\t{pm_digest.digest_canonical_field(node.recipe_sha256)}\t{pm_digest.digest_canonical_field(node.proof_sha256)}\t{pm_digest.digest_canonical_field(node.artifact_key)}\t{pm_digest.digest_canonical_field(node.proof_key)}\t{types.plan_action_text(node.action)}\t{pm_digest.digest_canonical_field(types.plan_action_reason(node.action))}",
    ]

    for dependency in node.dependencies {
      lines += [
        f"dependency\t{pm_digest.digest_canonical_field(node.name)}\t{types.dependency_kind_text(dependency.kind)}\t{pm_digest.digest_canonical_field(dependency.name)}\t{pm_digest.digest_canonical_field(dependency.artifact_key)}",
      ]
    }

    let retrieval = node.remote

    if retrieval != null {
      lines += [
        f"remote\t{pm_digest.digest_canonical_field(node.name)}\t{pm_digest.digest_canonical_field(retrieval.arch)}\t{pm_digest.digest_canonical_field(types.remote_payload_tarball(retrieval.payload))}\t{pm_digest.digest_canonical_field(types.remote_payload_sha256(retrieval.payload))}\t{pm_digest.digest_canonical_field(retrieval.metadata)}\t{pm_digest.digest_canonical_field(retrieval.metadata_sha256)}",
      ]
    }
  }

  pm_digest.digest_sorted_lines(lines)?
}

## Computes the plan's canonical line-oriented fingerprint without its own digest field.
export proc fingerprint(value: types.BuildPlan) [error] -> Result[Str, Error] {
  validate_structure(value)
  fingerprint_unchecked(value)?
}

## Verifies every durable BuildPlan invariant, including the stored plan digest.
export proc validate(value: types.BuildPlan) [error] -> Result[Unit, Error] {
  validate_structure(value)
  let expected = fingerprint_unchecked(value)?

  if value.plan_sha256 != expected {
    return Err(types.PmError.PackageContract("build plan digest does not match its canonical inputs"))
  }
}

pure color(text: Str, code: Str, colors: Bool) -> Str {
  return f"[{code}m{text}[0m" when colors

  text
}

## Renders a concise deterministic human view of a verified plan.
export proc render(value: types.BuildPlan, colors: Bool) [error] -> Result[Str, Error] {
  validate(value)
  render_summary(value, colors)
}

## Resolves and renders a fresh plan, validating the plan once during resolution.
export proc resolve_and_render_plan(
  value: types.PackageCatalog,
  snapshot: types.RemoteSnapshot,
  policy: types.BuildPolicy,
  roots: List[Str],
  all: Bool,
  colors: Bool,
) [fs, error] -> Result[RenderedPlan, Error] {
  let plan = resolve(value, snapshot, policy, roots, all)?
  {plan, summary: render_summary(plan, colors)}
}

pure render_summary(value: types.BuildPlan, colors: Bool) -> Str {
  var lines = [
    f"plan {value.plan_sha256}",
    f"target {types.target_text(value.target)}",
    f"roots {value.roots.join(", ")}",
  ]

  for node in value.nodes {
    let action = types.plan_action_text(node.action)
    let line = f"level {node.level} {node.name} {action} {node.artifact_key} {types.plan_action_reason(node.action)}"
    lines += [color(line, if action == "build" { "1;33" } else { "1;32" }, colors)]
  }

  lines.join("\n") + "\n"
}
