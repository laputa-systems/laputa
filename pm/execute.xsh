##! Executes one immutable BuildPlan through Store receipts and isolated mutable work roots.
use build as pm_build
use fingerprint
use local
use plan as build_plan
use plan_json
use policy as pm_policy
use proof as pm_proof
use recipe
use root as pm_root
use sources
use store
use types
use util

type ExecuteContext = {
  plan: types.BuildPlan,
  repo_root: Path,
  store_root: Path,
  remote_repo: Str,
  executor: types.ExecutorProvenance?,
  published: Map[types.ArtifactReceipt],
  confinement: types.BuildConfinement?,
  native_build: Bool,
}

type ExecuteMount = {source: Str, target: Str}

proc execute_native_build() [env] -> Bool {
  (e"LAPUTA_NATIVE_BUILD" ?? "") == "1"
}

pure confined_build_runner() -> Str {
  r"""use pm.build

proc main(pkg_dir: Path, src: Path, dest: Path, tarball: Path) [fs, process, env, error] {
  build.build_prepared_package(pkg_dir, src, dest, tarball)
}

main(@args)?
"""
}

proc execute_xsh_runner() -> Result[Path] {
  let current = applet.current_exe()?
  guard current.name() == "xsh" else {
    return Err(types.PmError.PackageContract(f"a confined build must run under xsh, not {current}"))
  }
  current
}

proc execute_load_package(plan_value: types.BuildPlan, node: types.PlanNode, repo_root: Path) -> Result[types.Package] {
  let relative = util.ensure_relative_path(node.recipe_dir, f"plan recipe directory for {node.name}")?
  let pkg = recipe.load_package_for_target(fp"{repo_root}/{relative}", plan_value.target)?

  if pkg.name != node.name or pkg.ver != node.ver or pkg.rel != node.rel or util.package_id(pkg.name, pkg.ver, pkg.rel) != node.package_id {
    return Err(types.PmError.PackageContract(f"recipe {node.recipe_dir} does not match plan node {node.package_id}"))
  }

  if fingerprint.package_build_input(repo_root, pkg, plan_value.target)? != node.recipe_sha256 {
    return Err(types.PmError.PackageContract(f"recipe build input changed after plan creation for {node.package_id}"))
  }

  if fingerprint.package_proof_input(repo_root, pkg)? != node.proof_sha256 {
    return Err(types.PmError.PackageContract(f"recipe proof input changed after plan creation for {node.package_id}"))
  }

  pkg
}

proc execute_require_receipt(
  plan_value: types.BuildPlan,
  node: types.PlanNode,
  receipt: types.ArtifactReceipt,
) [error] {
  let expected_dependencies = store.receipt_dependency_keys(node)
  let expected_runtime_dependencies = store.receipt_runtime_dependency_keys(node)

  if receipt.target != plan_value.target or receipt.key != node.artifact_key or receipt.package_name != node.name or receipt.package_id != node.package_id or receipt.recipe_sha256 != node.recipe_sha256 or receipt.dependency_keys != expected_dependencies or receipt.runtime_dependency_keys != expected_runtime_dependencies {
    return Err(
      types.PmError.PackageContract(f"stored artifact {node.artifact_key} does not match plan node {node.package_id}"),
    )
  }
}

proc execute_receipt(context: ExecuteContext, key: Str) -> Result[types.ArtifactReceipt] {
  return context.published.get(key)? when key in context.published

  store.lookup(context.store_root, key)
}

proc execute_receipt_closure(context: ExecuteContext, keys: List[Str]) -> Result[List[types.ArtifactReceipt]] {
  var pending = keys |> sort
  var index = 0
  var seen: Map[Bool] = {}
  var receipts: List[types.ArtifactReceipt] = []

  while index < pending.len() {
    let key = pending[index]
    index += 1

    continue when seen.get(key) ?? false

    let receipt = execute_receipt(context, key)?
    seen[key] = true
    receipts += [receipt]

    for runtime_key in receipt.runtime_dependency_keys |> sort {
      if ! (seen.get(runtime_key) ?? false) {
        pending += [runtime_key]
      }
    }
  }

  receipts |> sort-by .package_name
}

proc execute_compose_root(target: types.Target, root: Path, artifacts: List[types.ArtifactReceipt]) {
  let root_plan = pm_root.trusted_preflight(target, artifacts)?
  let payload_keys = {artifact.artifact_key: true for artifact in root_plan.artifacts if artifact.payload}
  root.mkdir()

  for receipt in artifacts {
    if receipt.key in payload_keys {
      archive.extract(fp"{receipt.artifact_dir}/payload.tar.gz", root, .Tar, collision: .Replace, modes: .Exact)
    }
  }
}

pure execute_declares_bootstrap_tool(pkg: types.Package, tool: Str) -> Bool {
  for name in pkg.deps {
    if name == tool {
      return true
    }
  }
  for name in pkg.mkdeps_host {
    if name == tool {
      return true
    }
  }
  for name in pkg.mkdeps_target {
    if name == tool {
      return true
    }
  }

  false
}

# True when a package's llvm-toolchain edge was resolved as a bootstrap seed rather than a locally composed build input.
pure execute_uses_bootstrap_llvm(node: types.PlanNode, pkg: types.Package) -> Bool {
  return false unless execute_declares_bootstrap_tool(pkg, "llvm-toolchain")

  for dependency in node.dependencies {
    if dependency.name == "llvm-toolchain" {
      return false
    }
  }

  true
}

proc execute_prepare_bootstrap_bin(work: Path) [fs, error] -> Result[Path, Error] {
  let bin = fp"{work}/bootstrap-tools/bin"
  bin.mkdir(parents: true)?

  for name in pm_policy.bootstrap_llvm_wrappers {
    let source = fp"/usr/bin/{name}"

    if source.exists()? {
      fs.install(source, fp"{bin}/{name}", 0o755, parents: true, overwrite: true)?
    }
  }

  bin
}

proc execute_native_bootstrap_mounts(build_root: Path, arch: Str, needed: Bool) [fs, error] -> Result[List[ExecuteMount], Error] {
  var mounts: List[ExecuteMount] = []
  let llvm_target = fp"{pm_policy.bootstrap_llvm_root}".relative_to(p"/").display()

  if needed {
    if ! fp"{build_root}/{llvm_target}".exists()? {
      let root = fp"{pm_policy.bootstrap_llvm_root}"

      if root.exists()? {
        mounts += [{source: root.display(), target: llvm_target}]
      }
    }

    let ldso = f"ld-musl-{arch}.so.1"

    if ! fp"{build_root}/usr/lib/{ldso}".exists()? {
      let loader = fp"/usr/lib/{ldso}"

      if loader.exists()? {
        mounts += [{source: loader.display(), target: f"usr/lib/{ldso}"}]
      }
    }
  }

  mounts
}

proc execute_run_native_view(
  context: ExecuteContext,
  build_root: Path,
  work: Path,
  argv: List[Str],
  environment: Map[Str],
  extra_mounts: List[ExecuteMount] = [],
) [fs, process, env, error] {
  let pm_root = pm_build.pm_source_root()?
  let entry = fp"{pm_root}/system/native_entry.xsh"
  guard entry.exists()? else { return Err(types.PmError.PackageContract(f"missing native view entry: {entry}")) }
  let run_dir = p"/run"
  run_dir.mkdir(parents: true)?
  let root = fs.temp_sibling(fp"{run_dir}/laputa-view")?
  let request = fs.temp_sibling(fp"{work}/native-view-request.json")?
  let kbuild_cache = p"/var/cache/laputa/linux-kbuild"
  var mounts: List[ExecuteMount] = [
    {source: fp"{build_root}/usr".display(), target: "usr"},
    {source: "/tmp", target: "tmp"},
    {source: "/proc", target: "proc"},
    {source: "/dev", target: "dev"},
  ]
  if kbuild_cache.exists()? {
    mounts += [{source: kbuild_cache.display(), target: "var/cache/laputa/linux-kbuild"}]
  }
  if context.repo_root.display() != pm_root.display() {
    mounts += [{source: context.repo_root.display(), target: f"{context.repo_root.relative_to(p"/")}"}]
  }
  for mount in extra_mounts {
    mounts += [mount]
  }
  json.write(
    request,
    {
      root: root.display(),
      checkout: pm_root.display(),
      mounts: mounts,
      cwd: pm_root.display(),
      argv: argv,
      environment: environment,
    },
  )
  let log = fp"{work}/native-view.log"
  let xsh = execute_xsh_runner()?
  let wrapper = fp"{work}/native-view-wrapper.xsh"
  wrapper.write(
    r"""proc main(xsh: Path, entry: Path, request: Path, root: Path) [process, error] {
  let command = process.command_argv(
    xsh,
    [xsh.display(), entry.display(), "--", request.display()],
    root,
    {XSH_MODULE_PATH: root.display()},
  )
  let status = linux.run_in_namespaces(
    command,
    unshare: ["user", "mnt", "net", "pid", "ipc"],
    map_root_user: true,
    propagation: "private",
    mount_proc: p"/proc",
    fork: true,
  )?
  exit status.shell_code()?
}

main(@args)?
""",
  )
  let command = process.command_argv(
    xsh,
    [xsh.display(), wrapper.display(), "--", xsh.display(), entry.display(), request.display(), pm_root.display()],
    pm_root,
    {XSH_MODULE_PATH: pm_root.display()},
    stderr: log,
    stderr_append: true,
  )
  let status = pm_build.run_streaming_stderr(command, log)?
  let stderr_text = log.read_bytes()?.decode_lossy()
  return when status.ok
  let detail = pm_build.build_error_cause(stderr_text)
  let rendered = argv.join(" ")
  let message = if detail == "" { f"native view command failed: {rendered}" } else { f"native view command failed: {rendered}: {detail}" }
  Err(types.PmError.ExtensionFailed(message))
}

proc execute_run_confined_build(
  context: ExecuteContext,
  node: types.PlanNode,
  work: Path,
  build_root: Path,
  recipe_dir: Path,
  source: Path,
  dest: Path,
  payload: Path,
) {
  let confinement = context.confinement

  if confinement == null {
    return Err(types.PmError.PackageContract(f"build of {node.package_id} has no confinement profile"))
  }

  let runner = fp"{work}/confined-build.xsh"
  runner.write(confined_build_runner())
  let scratch = fp"{work}/tmp"
  scratch.mkdir()
  let xsh = execute_xsh_runner()?
  let command = process.command_argv(
    xsh,
    [xsh, runner, recipe_dir, source, dest, payload],
    cwd: work,
    env: {TMPDIR: scratch.display()},
  )
  let status = linux.run_confined(
    command,
    read: [@confinement.read, work, build_root, xsh.parent],
    write: [@confinement.write, work],
    tcp: confinement.tcp,
  )?
  return when status.ok

  if status.exited() {
    return Err(types.PmError.ExtensionFailed(f"confined package build for {node.name} exited with status {status.exit_code()?}"))
  }

  Err(types.PmError.ExtensionFailed(f"confined package build for {node.name} was signaled"))
}

proc execute_stage_local(
  context: ExecuteContext,
  node: types.PlanNode,
  pkg: types.Package,
  build_root: Path,
  work: Path,
) -> Result[types.StagedArtifact] {
  let executor = context.executor

  if executor == null {
    return Err(types.PmError.PackageContract(f"build of {node.package_id} has no executor provenance"))
  }

  let target_arch = types.pm_target_arch(context.plan.target)
  let recipe_dir = fp"{work}/recipe"
  let source = fp"{work}/source"
  let dest = fp"{work}/dest"
  let payload = fp"{work}/payload.tar.gz"
  let metadata = fp"{work}/metadata.json"
  let proof = fp"{work}/proof.json"
  let _ = fs.copy_tree(pkg.dir, recipe_dir, parents: true, overwrite: true)?
  util.normalize_checkout_tree(recipe_dir)
  let isolated_pkg = {...pkg, dir: recipe_dir}
  source.mkdir()
  env ({
    XSH_PM_REPOSITORY_ROOT: context.repo_root.display(),
    XSH_PM_TARGET_ARCH: target_arch,
  }) {
    sources.prepare_package_source_tree(isolated_pkg, source)
  }

  let bootstrap_llvm = execute_uses_bootstrap_llvm(node, pkg)
  let bootstrap_bin: Path? = if bootstrap_llvm { execute_prepare_bootstrap_bin(work)? } else { null }
  var needs_strip = false
  if ! pkg.nostrip {
    for entry in pkg.filetree {
      if entry.kind == types.Binary {
        needs_strip = true
      }
    }
  }
  var recipe_path = f"{build_root}/bin:{build_root}/usr/bin:{build_root}/usr/lib/xsh/core"
  var native_path = f"{build_root}/usr/bin:{build_root}/usr/lib/xsh/core"
  if let bin = bootstrap_bin {
    recipe_path = f"{recipe_path}:{bin.display()}"
    native_path = f"{native_path}:{bin.display()}"
  }

  # CC and CXX name the compiler PATH resolves first, the build root's. Build
  # tools that score every compiler they find instead of taking the first on
  # PATH would otherwise prefer a host GCC behind it, such as the
  # package-tools image's, over the build root's clang.
  env ({
    LAPUTA_ROOT: build_root.display(),
    XSH_PM_BUILD_ROOT: build_root.display(),
    PATH: recipe_path,
    CC: "cc",
    CXX: "c++",
    XSH_PM_BOOTSTRAP_LLVM_ROOT: pm_policy.bootstrap_llvm_root,
    XSH_PM_TARGET_ARCH: target_arch,
  }) {
    ctx f"building package {node.package_id}" {
      if context.confinement == null {
        if context.native_build {
          let runner = fp"{work}/native-view-build.xsh"
          runner.write(confined_build_runner())
          let bootstrap_mounts = execute_native_bootstrap_mounts(
            build_root,
            target_arch,
            bootstrap_llvm or needs_strip,
          )?
          execute_run_native_view(
            context,
            build_root,
            work,
            ["/bin/xsh", runner.display(), recipe_dir.display(), source.display(), dest.display(), payload.display()],
            {
              XSH_MODULE_PATH: e"XSH_MODULE_PATH" ?? "",
              LAPUTA_ROOT: build_root.display(),
              XSH_PM_BUILD_ROOT: build_root.display(),
              PATH: native_path,
              CC: "cc",
              CXX: "c++",
              XSH_PM_BOOTSTRAP_LLVM_ROOT: pm_policy.bootstrap_llvm_root,
              XSH_PM_TARGET_ARCH: target_arch,
            },
            bootstrap_mounts,
          )?
        } else {
          pm_build.build_prepared_package(recipe_dir, source, dest, payload)
        }
      } else {
        execute_run_confined_build(context, node, work, build_root, recipe_dir, source, dest, payload)
      }
    }
  }

  let built = local.load_built_package_from_dest(isolated_pkg, node.package_id, payload, dest)?
  local.write_package_metadata(metadata, target_arch, built, executor)
  {
    payload,
    payload_sha256: hash.sha256(payload)?.hex(),
    metadata,
    proof,
    executor_sha256: fingerprint.executor_provenance_sha256(executor)?,
  }
}

proc execute_publish_proof_cache(store_root: Path, node: types.PlanNode, payload_sha256: Str, proof: Path) {
  pm_proof.verify_artifact_receipt(proof, node, payload_sha256)
  let cached = store.reproof_receipt_path(store_root, node.artifact_key, node.proof_key)
  cached.parent.mkdir()
  let lock = fs.lock(fp"{cached.parent}/{node.proof_key}.lock")?
  defer fs.unlock(lock)

  if cached.exists() and pm_proof.verify_artifact_receipt(cached, node, payload_sha256) is Ok(_) {
    return
  }

  atomically replace cached as temporary {
    proof.copy(to: temporary, overwrite: true)
    fs.fsync(temporary)
  }
  fs.fsync(cached.parent)
}

proc execute_run_native_proof_view(
  context: ExecuteContext,
  build_root: Path,
  work: Path,
  proof_root: Path,
  pkg: types.Package,
  target_arch: Str,
  bootstrap_bin: Path? = null,
  bootstrap_mounts: List[ExecuteMount] = [],
) [fs, process, env, error] {
  let runner = fp"{work}/native-view-proof.xsh"
  runner.write(
    r"""use pm.local as local
use pm.proof as pm_proof

proc main(pkg_dir: Path, root: Path) [fs, process, env, error] {
  let packages = local.load_package_dirs([pkg_dir])?
  pm_proof.run_artifact_proof(root, packages[0])
}

main(@args)?
""",
  )
  var proof_path = "/bin:/usr/lib/xsh/core:/usr/bin"
  if let bin = bootstrap_bin {
    proof_path = f"{proof_path}:{bin.display()}"
  }
  execute_run_native_view(
    context,
    build_root,
    work,
    ["/bin/xsh", runner.display(), pkg.dir.display(), proof_root.display()],
    {
      XSH_MODULE_PATH: e"XSH_MODULE_PATH" ?? "",
      PATH: proof_path,
      XSH_PM_BOOTSTRAP_LLVM_ROOT: pm_policy.bootstrap_llvm_root,
      XSH_PM_TARGET_ARCH: target_arch,
    },
    bootstrap_mounts,
  )
}

proc execute_proof_toolchain_key(context: ExecuteContext) -> Result[Str?, Error] {
  for node in context.plan.nodes {
    if node.name == "llvm-toolchain" and store.artifact_available(context.store_root, node.artifact_key)? {
      return node.artifact_key
    }
  }

  null
}

proc execute_compose_proof_toolchain(
  context: ExecuteContext,
  node: types.PlanNode,
  pkg: types.Package,
  payload: Path,
  tool_root: Path,
) -> Result[Unit, Error] {
  if pkg.name == "llvm-toolchain" {
    let dependencies = execute_receipt_closure(context, store.receipt_dependency_keys(node))?
    execute_compose_root(context.plan.target, tool_root, dependencies)
    archive.extract(payload, tool_root, .Tar, collision: .Replace, modes: .Exact)
  } else if let key = execute_proof_toolchain_key(context)? {
    let dependencies = execute_receipt_closure(context, [key])?
    execute_compose_root(context.plan.target, tool_root, dependencies)
  } else {
    tool_root.mkdir()
  }
  pm_build.seed_executor_substrate(tool_root)
}

proc execute_run_proof(
  context: ExecuteContext,
  node: types.PlanNode,
  pkg: types.Package,
  payload: Path,
  payload_sha256: Str,
  proof: Path,
) {
  if pkg.kind == .Meta {
    pm_proof.write_artifact_receipt(proof, node, payload_sha256)
    return
  }

  let proof_keys = [
    dependency.artifact_key
    for dependency in node.dependencies
    if dependency.kind == .Runtime or dependency.kind == .Proof
  ]
  let proof_artifacts = execute_receipt_closure(context, proof_keys)?
  let root_handle = fs.tempdir()?
  let proof_root = fp"{root_handle.host_path()?}/proof-root"
  execute_compose_root(context.plan.target, proof_root, proof_artifacts)
  archive.extract(payload, proof_root, .Tar, collision: .Replace, modes: .Exact)
  let target_arch = types.pm_target_arch(context.plan.target)
  let native_view = context.native_build
  let bootstrap_llvm = execute_uses_bootstrap_llvm(node, pkg)
  var tool_handle: FsRoot? = null
  var view_root = p""
  if native_view {
    let handle = fs.tempdir()?
    tool_handle = handle
    view_root = fp"{handle.host_path()?}/proof-toolchain"
    execute_compose_proof_toolchain(context, node, pkg, payload, view_root)?
  }
  var bootstrap_bin: Path? = null
  var bootstrap_mounts: List[ExecuteMount] = []
  let llvm_target = fp"{pm_policy.bootstrap_llvm_root}".relative_to(p"/").display()
  if native_view and bootstrap_llvm and ! fp"{view_root}/{llvm_target}".exists()? {
    bootstrap_bin = execute_prepare_bootstrap_bin(root_handle.host_path()?)?
    bootstrap_mounts = execute_native_bootstrap_mounts(view_root, target_arch, true)?
  }
  env ({XSH_PM_TARGET_ARCH: target_arch}) {
    ctx f"proving package {node.package_id}" {
      if native_view {
        execute_run_native_proof_view(
          context,
          view_root,
          root_handle.host_path()?,
          proof_root,
          pkg,
          target_arch,
          bootstrap_bin,
          bootstrap_mounts,
        )?
      } else {
        pm_proof.run_artifact_proof(proof_root, pkg)
      }
    }
  }
  pm_proof.write_artifact_receipt(proof, node, payload_sha256)
}

proc execute_build_local(context: ExecuteContext, node: types.PlanNode) -> Result[types.ArtifactReceipt] {
  let pkg = execute_load_package(context.plan, node, context.repo_root)?
  let root_handle = fs.tempdir()?
  let work = root_handle.host_path()?
  let substrate_handle: FsRoot? = if context.confinement == null { null } else { fs.tempdir()? }
  let build_root = if let handle = substrate_handle {
    fp"{handle.host_path()?}/build-root"
  } else {
    fp"{work}/build-root"
  }

  if pkg.kind == .Meta {
    build_root.mkdir()
  } else {
    let dependencies = execute_receipt_closure(context, store.receipt_dependency_keys(node))?
    execute_compose_root(context.plan.target, build_root, dependencies)
    pm_build.seed_executor_substrate(build_root)
  }

  let staged = execute_stage_local(context, node, pkg, build_root, work)?
  execute_run_proof(context, node, pkg, staged.payload, staged.payload_sha256, staged.proof)

  let receipt = store.commit(context.plan.target, context.store_root, node, staged)?
  execute_require_receipt(context.plan, node, receipt)
  receipt
}

proc execute_existing_local(context: ExecuteContext, node: types.PlanNode) -> Result[types.ArtifactReceipt] {
  let receipt = store.reuse(context.store_root, node.artifact_key)?
  execute_require_receipt(context.plan, node, receipt)

  return receipt when receipt.proof_key == node.proof_key

  let cached = store.reproof_receipt_path(context.store_root, node.artifact_key, node.proof_key)

  if cached.exists() and pm_proof.verify_artifact_receipt(cached, node, receipt.payload_sha256) is Ok(_) {
    return receipt
  }

  let pkg = execute_load_package(context.plan, node, context.repo_root)?
  let root_handle = fs.tempdir()?
  let proof = fp"{root_handle.host_path()?}/proof.json"
  execute_run_proof(context, node, pkg, fp"{receipt.artifact_dir}/payload.tar.gz", receipt.payload_sha256, proof)
  execute_publish_proof_cache(context.store_root, node, receipt.payload_sha256, proof)
  receipt
}

proc execute_remote_node(context: ExecuteContext, node: types.PlanNode) -> Result[types.ArtifactReceipt] {
  if node.action == .ReusePackage {
    return Err(types.PmError.PackageContract(f"static package {node.package_id} was not staged"))
  }
  guard node.remote != null else {
    return Err(
      types.PmError.PackageContract(f"remote plan node {node.package_id} has no immutable retrieval coordinates"),
    )
  }

  let cache_handle = fs.tempdir()?
  let cache = cache_handle.host_path()?
  let receipt = store.import_remote(context.plan.target, context.store_root, node, context.remote_repo, cache)?
  execute_require_receipt(context.plan, node, receipt)
  receipt
}

proc execute_node(context: ExecuteContext, node: types.PlanNode) -> Result[types.ArtifactReceipt] {
  if store.artifact_available(context.store_root, node.artifact_key) {
    return execute_existing_local(context, node)
  }

  # Keep action dispatch out of a constructor-pattern boundary.  The pinned
  # published runner parses qualified tag patterns differently from the newer
  # host checker; the typed predicate is stable across both runners.
  return execute_build_local(context, node) when types.plan_action_is_build(node.action)

  execute_remote_node(context, node)
}

pure execute_wait_keys(node: types.PlanNode) -> List[Str] {
  [dependency.artifact_key for dependency in node.dependencies if dependency.kind != .RuntimeOnly]
}

type RunningNode = {handle: ProcessHandle, node: types.PlanNode, log: Path, started_ns: Int}

type FinishedNode = {name: Str, seconds: Int, log: Path}

proc execute_log_tail(log: Path, count: Int) -> Result[Str] {
  return "" unless log.exists()

  let lines = log.read_lines()?
  let first = if lines.len() > count { lines.len() - count } else { 0 }
  lines[first..].join("\n")
}

proc execute_log_errors(log: Path) -> Result[Str] {
  return "" unless log.exists()

  let errors = [line.trim() for line in log.read_lines()? if line.trim().starts_with("err:")]

  return execute_log_tail(log, 12)? when errors.is_empty()

  let first = if errors.len() > 6 { errors.len() - 6 } else { 0 }
  errors[first..].join("\n")
}

proc execute_report_slowest(finished: List[FinishedNode]) {
  return when finished.is_empty()

  let ascending = finished |> sort-by .seconds |> collect()
  var index = ascending.len() - 1
  var shown = 0
  print "repo build slowest packages:"

  while index >= 0 and shown < 10 {
    print f"  {ascending[index].seconds}s {ascending[index].name}"
    index -= 1
    shown += 1
  }
}

proc execute_scheduled(
  context: ExecuteContext,
  plan_path: Path,
  logs: Path,
  jobs: Int,
) -> Result[Map[types.ArtifactReceipt]] {
  let pm_root = pm_build.pm_source_root()?
  let xsh = process.which("xsh")?
  var done: Map[types.ArtifactReceipt] = {}
  var pending = context.plan.nodes
  var running: List[RunningNode] = []
  var finished: List[FinishedNode] = []
  var failure = ""
  logs.mkdir()

  while ! pending.is_empty() or ! running.is_empty() {
    var waiting: List[types.PlanNode] = []

    for node in pending {
      let ready = [key for key in execute_wait_keys(node) if key not in done].is_empty()

      if failure != "" or ! ready or running.len() >= jobs {
        waiting += [node]
        continue
      }

      let stored = store.artifact_available(context.store_root, node.artifact_key)?

      if stored or ! types.plan_action_is_build(node.action) {
        let receipt = execute_node({...context, published: done}, node)?
        execute_require_receipt(context.plan, node, receipt)
        done[node.artifact_key] = receipt
        continue
      }

      let log = fp"{logs}/{node.name}.log"
      log.write("")
      print f"repo build start {node.name}"
      let command = process.command_argv(
        xsh,
        [
          "xsh",
          fp"{pm_root}/pm.xsh",
          "--",
          "repo",
          "build-node",
          plan_path,
          "--repo",
          context.repo_root,
          "--store",
          context.store_root,
          "--node",
          node.artifact_key,
        ],
        context.repo_root,
        stdout: log,
        stderr: log,
        stdout_append: true,
        stderr_append: true,
      )
      let started_ns = time.monotonic()?
      let handle = spawn command?
      running += [{handle, node, log, started_ns}]
    }

    pending = waiting

    if running.is_empty() {
      return Err(types.PmError.ExtensionFailed(failure)) when failure != ""

      return Err(types.PmError.PackageContract(f"no plan node can start; {pending.len()} wait on missing dependencies")) when ! pending.is_empty()

      break
    }

    let next = process.wait_any([entry.handle for entry in running])?
    let entry = running[next.index]
    running = [other for other in running if other.node.artifact_key != entry.node.artifact_key]
    let finished_ns = time.monotonic()?
    let elapsed_ns = finished_ns - entry.started_ns
    let seconds = elapsed_ns / 1000000000

    if next.status.ok {
      let receipt = store.lookup(context.store_root, entry.node.artifact_key)?
      execute_require_receipt(context.plan, entry.node, receipt)
      done[entry.node.artifact_key] = receipt
      finished += [{name: entry.node.name, seconds, log: entry.log}]
      print f"repo build done {entry.node.name} {seconds}s"
      continue
    }

    eprint --flush f"repo build FAILED {entry.node.name} after {seconds}s; log {entry.log}:"
    if entry.log.exists() {
      let text = entry.log.read_bytes()?.decode_lossy()
      if text != "" {
        eprint --flush $text
      }
    }

    if failure == "" {
      failure = f"build log {entry.log}:\n{execute_log_errors(entry.log)?}"

      for other in running {
        print f"repo build cancel {other.node.name}"
        other.handle.cancel(signal: "TERM", kill_after: 5s)
      }

      running = []
    }
  }

  execute_report_slowest(finished)

  return Err(types.PmError.ExtensionFailed(failure)) when failure != ""

  done
}

## Build the one plan node `key` names, in a `pm repo build-node` child of the scheduler: every node it waits for is already in the store.
export proc build_plan_node(
  plan_value: types.BuildPlan,
  repo_root: Path,
  store_root: Path,
  remote_repo: Str,
  key: Str,
  confinement: types.BuildConfinement? = null,
) [fs, net, process, env, time, error] -> Result[types.ArtifactReceipt, Error] {
  build_plan.validate(plan_value)
  build_plan.require_current_build_epoch(plan_value)
  let matches = [node for node in plan_value.nodes if node.artifact_key == key]

  guard matches.len() == 1 else {
    return Err(types.PmError.Usage(f"plan has no node with artifact key {key}"))
  }

  let node = matches[0]
  let context: ExecuteContext = {
    plan: plan_value,
    repo_root,
    store_root,
    remote_repo,
    executor: if execute_plan_builds({...plan_value, nodes: [node]}, store_root) {
      pm_build.executor_provenance()?
    } else {
      null
    },
    published: {},
    confinement,
    native_build: execute_native_build(),
  }
  let receipt = execute_node(context, node)?
  execute_require_receipt(plan_value, node, receipt)
  receipt
}

proc execute_plan_builds(plan_value: types.BuildPlan, store_root: Path) -> Result[Bool] {
  for node in plan_value.nodes {
    if types.plan_action_is_build(node.action) and ! store.artifact_available(store_root, node.artifact_key) {
      return true
    }
  }

  false
}

## Executes a BuildPlan into `store_root`; `jobs` bounds concurrent package builds and `logs` holds one log per built package. Artifact-store receipts are the only resume state, and results come back in plan order. `confinement` runs every package build child through `linux.run_confined`; it requires `jobs` of one, because a scheduled `build-node` child cannot carry a profile.
export proc build_plan(
  plan_value: types.BuildPlan,
  repo_root: Path,
  store_root: Path,
  remote_repo: Str,
  jobs: Int,
  logs = p"",
  confinement: types.BuildConfinement? = null,
) [fs, net, process, env, time, error] -> Result[types.BuildResult, Error] {
  build_plan.validate(plan_value)
  build_plan.require_current_build_epoch(plan_value)

  return Err(types.PmError.Usage("build jobs must be at least one")) when jobs < 1
  return Err(types.PmError.Usage("confined builds require jobs of one")) when confinement != null and jobs != 1

  let context: ExecuteContext = {
    plan: plan_value,
    repo_root,
    store_root,
    remote_repo,
    executor: if execute_plan_builds(plan_value, store_root) { pm_build.executor_provenance()? } else { null },
    published: {},
    confinement,
    native_build: execute_native_build(),
  }
  var done: Map[types.ArtifactReceipt] = {}

  if jobs == 1 {
    for node in plan_value.nodes {
      let receipt = execute_node({...context, published: done}, node)?
      execute_require_receipt(plan_value, node, receipt)
      done[node.artifact_key] = receipt
    }
  } else {
    let handle = fs.tempdir()?
    let scratch = handle.host_path()?
    let plan_path = fp"{scratch}/plan.json"
    plan_json.write_plan(plan_path, plan_value)
    let log_dir = if logs == "" { fp"{scratch}/logs" } else { logs }
    done = execute_scheduled(context, plan_path, log_dir, jobs)?
  }

  let artifacts = [done.get(node.artifact_key)? for node in plan_value.nodes]

  let result: types.BuildResult = types.BuildResult(
    format: "laputa-build-result-1",
    plan_sha256: plan_value.plan_sha256,
    artifacts:,
  )
  result
}
