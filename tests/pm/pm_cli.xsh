##! Behavior coverage for explicit typed repository planning commands.
use pm.catalog
use pm.execute
use pm.generation
use pm.plan
use pm.plan_json
use pm.policy
use pm.store
use pm.types
use pm.util
use pm.signed_head

type PublishFixture = {plan: Path, store: Path}
type PublishResult = {status: Status, stdout: Str, stderr: Str}

proc publish_fixture(ctx: TestContext, name: Str) -> Result[PublishFixture, Error] {
  let root = test.temp_dir(ctx, name:)?
  let source = root / "source"
  let _ = fs.copy_tree(fixture("execute/packages"), source / "packages")?
  (source / "pm").mkdir()
  p"pm/proof.xsh".copy(to: source / "pm/proof.xsh")
  let target = types.X86_64LinuxMusl
  let snapshot: types.RemoteSnapshot = {target, index_sha256: "empty", packages: []}
  let value = plan.resolve(catalog.load_for_target(source, target)?, snapshot, policy.x86_64_docker(), ["execute-dep"], false)?
  let destination = root / "store"
  let _ = execute.build_plan(value, source, destination, "", 1)?
  let saved = root / "plan.json"
  plan_json.write_plan(saved, value)
  {plan: saved, store: destination}
}

proc publish_command(fixture: PublishFixture, settings: Map[Bytes]) -> Result[PublishResult, Error] {
  let xsh = runner()?
  var variables = settings
  variables["XSH_HOST"] = bytes.from_text(xsh.display())
  variables["XSH_MODULE_PATH"] = bytes.from_text((module_root()?).display())
  variables["PATH"] = bytes.from_text(e"PATH" ?? "")
  variables["TMPDIR"] = bytes.from_text(e"TMPDIR" ?? "")
  variables["XSH_ROOT"] = bytes.from_text(e"XSH_ROOT" ?? "")
  let command = process.command_argv(xsh, [xsh.display(), "pm.xsh", "--", "repo", "publish", fixture.plan.display(), "--store", fixture.store.display()], env: variables, env_clear: true, timeout: 10s)
  let result = process.capture(command)?
  {status: result.status, stdout: result.stdout.utf8()?, stderr: result.stderr.utf8()?}
}

test test_static_publish_refuses_empty_output [fs, process, env, net, time, error] { |ctx|
  let fixture = publish_fixture(ctx, "publish-invalid-output")?
  let result = publish_command(fixture, {XSH_PM_PACKAGE_OUTPUT: b""})?
  assert !result.status.ok and result.stdout == "" and "XSH_PM_PACKAGE_OUTPUT" in result.stderr, result.stderr
}

test test_static_publish_refuses_undecodable_setting [fs, process, env, net, time, error] { |ctx|
  let fixture = publish_fixture(ctx, "publish-undecodable")?
  let output = test.temp_dir(ctx, name: "publish-undecodable-output")?
  let result = publish_command(fixture, {XSH_PM_PACKAGE_OUTPUT: bytes.from_text(output.display()), XSH_PM_PACKAGE_CONFIG: b"\xff"})?
  assert !result.status.ok and result.stdout == "", result.stderr
  assert (fs.children(output)? |> count()) == 0
}

test test_static_publish_refuses_relative_output [fs, process, env, net, time, error] { |ctx|
  let fixture = publish_fixture(ctx, "publish-relative-output")?
  let result = publish_command(fixture, {XSH_PM_PACKAGE_OUTPUT: b"relative-output"})?
  assert !result.status.ok and result.stdout == "" and "XSH_PM_PACKAGE_OUTPUT" in result.stderr, result.stderr
}

test test_static_publish_refuses_legacy_settings_before_network [fs, process, env, net, time, error] { |ctx|
  test.timeout(ctx, 60s)
  let fixture = publish_fixture(ctx, "publish-legacy-settings")?
  let repository = test.temp_dir(ctx, name: "publish-legacy-origin")?
  let xsh = ctx.xsh_bin
  let script = path.absolute(p"tests/system/fixtures/static_store.xsh")?
  let server = spawn run $xsh $script -- $repository ?
  defer { let _ = process.kill(server.pid, signal: "KILL"); let _ = process.wait_any([server]) }
  let url_file = fp"{repository}.url"
  wait until url_file.exists() within 10s every 20ms
  let url = url_file.read_text()?
  let output = test.temp_dir(ctx, name: "publish-static-output")?
  let cases: List[Map[Bytes]] = [
    {XSH_PM_PACKAGE_OUTPUT: bytes.from_text(output.display()), XSH_PM_REPO: bytes.from_text(url)},
    {XSH_PM_PACKAGE_OUTPUT: bytes.from_text(output.display()), XSH_PM_REPO_KEY_FILE: bytes.from_text("/synthetic/key")},
    {XSH_PM_PACKAGE_CONFIG: bytes.from_text("/synthetic/config"), XSH_PM_REPO: bytes.from_text(url)},
  ]
  var outcomes: List[Bool] = []
  for settings in cases {
    let result = publish_command(fixture, settings)?
    let refused = !result.status.ok and result.stdout == "" and "XSH_PM_PACKAGE" in result.stderr
    outcomes += [refused]
    if !refused { eprint f"unexpected publication result: {result.stderr}" }
  }
  assert outcomes == [true, true, true]
  assert (fp"{repository}.log").read_lines()?.is_empty()
  assert (fs.children(output)? |> count()) == 0
}

test test_static_publish_refuses_invalid_previous_head_without_writing [fs, process, env, net, time, error] { |ctx|
  test.timeout(ctx, 60s)
  let fixture = publish_fixture(ctx, "publish-bad-head")?
  let repository = test.temp_dir(ctx, name: "publish-bad-origin")?
  let head = repository / "v3/heads/packages-x86_64"
  head.parent().mkdir(parents: true)?
  head.write("invalid head")?
  let xsh = ctx.xsh_bin
  let script = path.absolute(p"tests/system/fixtures/static_store.xsh")?
  let server = spawn run $xsh $script -- $repository ?
  defer { let _ = process.kill(server.pid, signal: "KILL"); let _ = process.wait_any([server]) }
  let url_file = fp"{repository}.url"
  wait until url_file.exists() within 10s every 20ms
  let url = url_file.read_text()?
  let key = bytes.from_ints([1 for _ in range(32)])?
  let config = repository / "config.json"
  config.write(json.encode({origins: [{heads: f"{url}/v3/heads/", objects: f"{url}/v3/objects/"}], roots: [signed_head.public_key(key)?]})?)?
  let output = test.temp_dir(ctx, name: "publish-bad-output")?
  let state = test.temp_dir(ctx, name: "publish-bad-state")?
  let result = publish_command(fixture, {
    XSH_PM_PACKAGE_OUTPUT: bytes.from_text(output.display()), XSH_PM_PACKAGE_CONFIG: bytes.from_text(config.display()),
    XSH_PM_REPO_STATE_DIR: bytes.from_text(state.display()),
  })?
  assert !result.status.ok and result.stdout == "", result.stderr
  assert (fp"{repository}.log").read_lines()? == ["200 /v3/heads/packages-x86_64 "]
  assert (fs.children(output)? |> count()) == 0
}

pure fixture(name: Str) -> Path {
  fp"tests/pm/fixtures/{name}"
}

proc runner() [fs, process, env, error] -> Result[Path] {
  let configured = (e"XSH_HOST" ?? "").trim()

  return path.absolute(fp"{configured}")? when configured != ""

  process.which("xsh")?
}

proc module_root() [fs, error] -> Result[Path] {
  path.absolute(p".")?
}

proc copied_repository(ctx: TestContext, name: Str) -> Result[Path] {
  let root = test.temp_dir(ctx, name:)?
  let _ = fs.copy_tree(fixture("graph-catalog/packages"), fp"{root}/packages", parents: true, overwrite: true)?
  fp"{root}/pm".mkdir()
  p"pm/proof.xsh".copy(to: fp"{root}/pm/proof.xsh", overwrite: true)
  root
}

pure cli_empty_remote() -> types.RemoteSnapshot {
  {target: types.Aarch64LinuxMusl, index_sha256: "cli-empty-remote", packages: []}
}

proc published_generation_receipt(ctx: TestContext) -> Result[Path] {
  let repository = copied_repository(ctx, "root-inspect-receipt")?
  let build_value = plan.resolve(
    catalog.load(repository)?,
    cli_empty_remote(),
    policy.aarch64_docker(),
    ["app"],
    false,
  )?
  let overlay = test.temp_dir(ctx, name: "root-inspect-overlay")?
  fp"{overlay}/overlay".mkdir()
  let generation_value = generation.plan(build_value, ["app"], generation.overlay_digest(fp"{overlay}/overlay")?)?
  let receipt = test.temp_path(ctx, name: "published-generation.json")
  json.write(
    receipt,
    {
      format: "laputa-generation-1",
      generation_sha256: generation_value.generation_sha256,
      build_plan_sha256: generation_value.build_plan_sha256,
      profile: generation_value.profile.name,
      overlay_sha256: generation_value.profile.overlay_sha256,
      replacements: generation_value.profile.replacements,
      target: "aarch64-linux-musl",
      runtime_roots: generation_value.runtime_roots,
      artifacts: [
        {
          package_name: artifact.package_name,
          package_id: artifact.package_id,
          artifact_key: artifact.artifact_key,
        }
        for artifact in generation_value.artifacts
      ],
      root_sha256: "0000000000000000000000000000000000000000000000000000000000000000",
    },
  )
  receipt
}

proc pm_output(args: List[Str]) -> Result[Str] {
  let xsh = runner()?
  let modules = module_root()?
  return run.text XSH_HOST=$xsh XSH_MODULE_PATH=$modules XSH_PM_REPO="" $xsh pm.xsh -- @args
}

proc pm_status(args: List[Str], err: Path) -> Result[Status] {
  let xsh = runner()?
  let modules = module_root()?
  return run.status XSH_HOST=$xsh XSH_MODULE_PATH=$modules XSH_PM_REPO="" $xsh pm.xsh -- @args 2> $err
}

test test_repo_help_is_explicit [fs, process, env, error] { |_|
  let top = pm_output(["--help"])?
  let repository = pm_output(["repo", "--help"])?
  let plan = pm_output(["repo", "plan", "--help"])?

  assert "repo plan [--repo PATH] (--all [--without PACKAGE...] | --root PACKAGE...) [--target TARGET] --output PLAN" in top
  assert "x86_64-linux-musl (default: the host's)" in plan
  assert "repo build-node PLAN --repo PATH --store STORE --node ARTIFACT_KEY" in top
  assert "repo build PLAN --store STORE" in top
  assert "root compose PLAN --store STORE --runtime-root PACKAGE... --output GENERATION" in top
  assert "world-plan" not in top
  assert "checksum [--repo PATH] PACKAGE..." in repository
  assert "repo plan [--repo PATH] (--all [--without PACKAGE...] | --root PACKAGE...)" in plan
  assert "--without PACKAGE drops from --all" in plan
}

test test_final_cli_rejects_removed_legacy_command [fs, process, env, error] { |ctx|
  let err = test.temp_path(ctx, name: "legacy-command.err")
  let status = pm_status(["build-set", "repo"], err)?

  assert status.ok == false
  let observed_output_1 = err.read_text()?
  assert "unknown pm command build-set" in observed_output_1
}

test test_store_verify_accepts_explicit_empty_store [fs, process, env, error] { |ctx|
  let store_root = test.temp_dir(ctx, name: "empty-store")?
  let output = pm_output(["store", "verify", "--store", store_root.display()])?

  assert "store verify 0 artifacts" in output
}

test test_store_extract_copies_only_manifest_declared_file_from_saved_plan [fs, process, env, error] { |ctx|
  let repository = copied_repository(ctx, "store-extract-repository")?
  let build_plan = plan.resolve(
    catalog.load(repository)?,
    cli_empty_remote(),
    policy.aarch64_docker(),
    ["app"],
    false,
  )?
  let selected = [node for node in build_plan.nodes if node.name == "runtime-lib"][0]
  let plan_path = test.temp_path(ctx, name: "store-extract-plan.json")
  plan_json.write_plan(plan_path, build_plan)
  let stage = test.temp_dir(ctx, name: "store-extract-stage")?
  let contents = fp"{stage}/contents"
  let kernel = fp"{contents}/boot/vmlinuz"
  kernel.parent.mkdir()
  kernel.write("kernel payload\n")
  let payload = fp"{stage}/payload.tar.gz"
  archive.create(payload, contents, [p"."], .Tar, compression: .Gzip)
  let metadata = fp"{stage}/metadata.json"
  json.write(
    metadata,
    {
      name: selected.name,
      ver: selected.ver,
      rel: selected.rel,
      package_kind: "payload",
      files: [
        {
          path: "boot/vmlinuz",
          kind: "file",
          mode: 0o644,
          sha256: bytes.from_text("kernel payload\n").sha256().hex(),
          target: "",
        },
      ],
    },
  )
  let proof = fp"{stage}/proof.json"
  proof.write("proof\n")
  let store_root = test.temp_dir(ctx, name: "store-extract-store")?
  let _ = store.commit(
    types.Aarch64LinuxMusl,
    store_root,
    selected,
    {
      payload,
      payload_sha256: hash.sha256(payload)?.hex(),
      metadata,
      proof,
      executor_sha256: bytes.from_text("test executor").sha256().hex(),
    },
  )?
  let output = test.temp_path(ctx, name: "extracted-vmlinuz")

  let _ = pm_output(
    [
      "store",
      "extract",
      plan_path.display(),
      "--store",
      store_root.display(),
      "--package",
      selected.name,
      "--path",
      "boot/vmlinuz",
      "--output",
      output.display(),
    ],
  )?
  assert output.read_text()? == "kernel payload\n"

  output.write("previous output\n")
  let error_output = test.temp_path(ctx, name: "store-extract-error.txt")
  let missing = pm_status(
    [
      "store",
      "extract",
      plan_path.display(),
      "--store",
      store_root.display(),
      "--package",
      selected.name,
      "--path",
      "boot/missing",
      "--output",
      output.display(),
    ],
    error_output,
  )?
  assert missing.ok == false
  let observed_output_2 = error_output.read_text()?
  assert "artifact metadata does not declare boot/missing" in observed_output_2
  assert output.read_text()? == "previous output\n"

  let traversal = pm_status(
    [
      "store",
      "extract",
      plan_path.display(),
      "--store",
      store_root.display(),
      "--package",
      selected.name,
      "--path",
      "../outside",
      "--output",
      output.display(),
    ],
    error_output,
  )?
  assert traversal.ok == false
  let observed_output_3 = error_output.read_text()?
  assert "store extraction path must stay relative" in observed_output_3
  assert output.read_text()? == "previous output\n"
}

test test_root_inspect_accepts_published_generation_receipt_file [fs, process, env, error] { |ctx|
  let receipt = published_generation_receipt(ctx)?
  let output = pm_output(["root", "inspect", receipt.display()])?

  assert "root inspect" in output
  assert "runtime-roots app" in output
  assert "artifacts 2" in output
}

test test_repo_check_validates_catalog [fs, process, env, error] { |ctx|
  let root = copied_repository(ctx, "repo-check")?
  let output = pm_output(["repo", "check", "--repo", root.display()])?
  let discovered = pm_output(["repo", "check"])?
  assert "repo check 4 packages 3 edges" in output
  assert "repo check" in discovered
}

test test_repo_plan_requires_explicit_selection_output_and_target [fs, process, env, error] { |ctx|
  let root = copied_repository(ctx, "repo-arguments")?
  let err = test.temp_path(ctx, name: "repo-arguments.err")
  let output = fp"{root}/out/plan.json"

  let missing_selection = pm_status(["repo", "plan", "--repo", root.display(), "--output", output.display()], err)?
  assert missing_selection.ok == false
  let observed_output_4 = err.read_text()?
  assert "requires exactly one of --all or one-or-more --root" in observed_output_4

  let both = pm_status(
    ["repo", "plan", "--repo", root.display(), "--all", "--root", "app", "--output", output.display()],
    err,
  )?
  assert both.ok == false
  let observed_output_5 = err.read_text()?
  assert "requires exactly one of --all or one-or-more --root" in observed_output_5

  let missing_output = pm_status(["repo", "plan", "--repo", root.display(), "--root", "app"], err)?
  assert missing_output.ok == false
  let observed_output_6 = err.read_text()?
  assert "missing required argument --output" in observed_output_6

  let unsupported_target = pm_status(
    [
      "repo",
      "plan",
      "--repo",
      root.display(),
      "--root",
      "app",
      "--output",
      output.display(),
      "--target",
      "not-a-target",
    ],
    err,
  )?
  assert unsupported_target.ok == false
  let observed_output_7 = err.read_text()?
  assert "unsupported target not-a-target" in observed_output_7
}

test test_repo_plan_without_selects_packages_that_build_before_the_excluded_ones [fs, process, env, error] { |ctx|
  let root = copied_repository(ctx, "repo-without")?
  let err = test.temp_path(ctx, name: "repo-without.err")
  let output = fp"{root}/out/plan.json"
  let _ = pm_output(
    ["repo", "plan", "--repo", root.display(), "--all", "--without", "host-tool", "--output", output.display()],
  )?
  let value = plan_json.read(output)?
  assert value.roots == ["runtime-lib", "target-sdk"]
  assert ([node.name for node in value.nodes] |> sort) == ["runtime-lib", "target-sdk"]

  let with_roots = pm_status(
    ["repo", "plan", "--repo", root.display(), "--root", "app", "--without", "host-tool", "--output", output.display()],
    err,
  )?
  assert with_roots.ok == false
  assert "--without requires --all" in err.read_text()?

  let unknown = pm_status(
    ["repo", "plan", "--repo", root.display(), "--all", "--without", "absent", "--output", output.display()],
    err,
  )?
  assert unknown.ok == false
  assert "excluded package absent is not in the catalog" in err.read_text()?
}

test test_repo_plan_does_not_infer_path_arguments [fs, process, env, error] { |ctx|
  let root = copied_repository(ctx, "repo-no-inference")?
  let err = test.temp_path(ctx, name: "repo-no-inference.err")
  let package_like = fp"{root}/looks-like-package"
  package_like.mkdir()
  fp"{package_like}/PKGBUILD.xsh".write("not a command argument\n")

  let status = pm_status(
    [
      "repo",
      "plan",
      "--repo",
      root.display(),
      "--all",
      "--output",
      fp"{root}/out/plan.json".display(),
      package_like.display(),
    ],
    err,
  )?

  assert status.ok == false
  let observed_output_8 = err.read_text()?
  assert "unexpected positional argument" in observed_output_8
}

test test_repo_plan_writes_and_show_renders_verified_fields [fs, process, env, error] { |ctx|
  let root = copied_repository(ctx, "repo-plan")?
  let output = fp"{root}/out/plan.json"
  let planned = pm_output(["repo", "plan", "--repo", root.display(), "--root", "app", "--output", output.display()])?
  let value = plan_json.read(output)?
  let shown = pm_output(["repo", "show", output.display()])?

  assert output.exists()?
  assert types.target_text(value.target) == f"{util.host_arch()?}-linux-musl"
  assert "level 1 app build" in planned
  assert "level 1 app build" in shown
  assert "new package" in shown
  assert value.nodes[0].artifact_key in shown
}

test test_repo_plan_records_x86_64_target_and_distinct_artifact_keys [fs, process, env, error] { |ctx|
  let root = copied_repository(ctx, "repo-x86-plan")?
  let arm_output = fp"{root}/out/arm-plan.json"
  let x86_output = fp"{root}/out/x86-plan.json"
  let _ = pm_output(
    [
      "repo",
      "plan",
      "--repo",
      root.display(),
      "--root",
      "app",
      "--target",
      "aarch64-linux-musl",
      "--output",
      arm_output.display(),
    ],
  )?
  let _ = pm_output(
    [
      "repo",
      "plan",
      "--repo",
      root.display(),
      "--root",
      "app",
      "--target",
      "x86_64-linux-musl",
      "--output",
      x86_output.display(),
    ],
  )?
  let arm = plan_json.read(arm_output)?
  let x86 = plan_json.read(x86_output)?

  assert types.target_text(x86.target) == "x86_64-linux-musl"
  assert arm.nodes.len() == x86.nodes.len()
  assert arm.nodes[0].artifact_key == x86.nodes[0].artifact_key == false

  return when system.uname()?.sysname == "Linux" and system.uname()?.machine == "x86_64"

  let store = fp"{root}/store"
  let err = test.temp_path(ctx, name: "repo-x86-build.err")
  let build_status = pm_status(["repo", "build", x86_output.display(), "--store", store.display()], err)?
  assert build_status.ok == false
  let observed_output_9 = err.read_text()?
  assert "repo build requires a native Linux x86_64 runner" in observed_output_9
  assert store.exists()? == false
}

test test_repo_show_rejects_corrupt_plan [fs, process, env, error] { |ctx|
  let root = copied_repository(ctx, "repo-corrupt")?
  let output = fp"{root}/out/plan.json"
  let _ = pm_output(["repo", "plan", "--repo", root.display(), "--root", "app", "--output", output.display()])?
  let value = plan_json.read(output)?
  output.write(output.read_text()?.replace(value.plan_sha256, with: "corrupt-plan-digest"))
  let err = test.temp_path(ctx, name: "repo-corrupt.err")
  let status = pm_status(["repo", "show", output.display()], err)?

  assert status.ok == false
  let observed_output_10 = err.read_text()?
  assert "build plan digest does not match" in observed_output_10
}

test test_repo_plan_ignores_xsh_runner_bytes_and_pm_modules [fs, process, env, error] { |ctx|
  let repository = copied_repository(ctx, "plan-executor-repository")?
  let pm_copy = test.temp_dir(ctx, name: "plan-executor-pm")?
  # Stop module discovery here even when TMPDIR is inside a full checkout.
  fp"{pm_copy}/xsht-config.ini".write("")
  p"pm.xsh".copy(to: fp"{pm_copy}/pm.xsh")
  let _ = fs.copy_tree(p"pm", fp"{pm_copy}/pm", parents: true, overwrite: true)?
  fs.install(p"vmlib/c_build.xsh", fp"{pm_copy}/vmlib/c_build.xsh", 0o644, parents: true, overwrite: true)
  let runners = test.temp_dir(ctx, name: "plan-executor-runners")?
  let _ = fs.copy_tree(fixture("fingerprint-executor/runners"), runners, parents: true, overwrite: true)?
  let xsh = runner()?
  let entrypoint = fp"{pm_copy}/pm.xsh"
  let declared_runner = fp"{runners}/xsh"
  let cli_module = fp"{pm_copy}/pm/cli.xsh"
  var plans: List[types.BuildPlan] = []

  for revision in ["first", "second"] {
    let output = test.temp_path(ctx, name: f"plan-executor-{revision}.json")
    let _ = run.text XSH_HOST=$declared_runner XSH_MODULE_PATH=$pm_copy XSH_PM_REPO="" $xsh $entrypoint -- repo plan \
      --repo $repository --root app --output $output
    plans += [plan_json.read(output)?]

    for name in ["xsh", "xshi", "xsht"] {
      fp"{runners}/{name}".write(f"rebuilt {name} runner\n")
    }

    cli_module.write(cli_module.read_text()? + "\n# A PM revision that must not change any artifact key.\n")
  }

  assert plans[1] == plans[0]
}

test test_cli_keeps_parser_and_domain_error_statuses [fs, process, env, error] { |ctx|
  for {arguments, message, code} in [
    {arguments: ["repo", "build"], message: "missing required argument PLAN", code: 2},
    {arguments: ["repo", "build", "plan", "--store", "store", "-j", "0"], message: "option --jobs expects value >= 1", code: 2},
    {arguments: ["repo", "--unknown"], message: "PmError.Usage: unknown pm repo command --unknown", code: 3},
    {arguments: ["repo", "plan", "--output", "unused"], message: "PmError.Usage: pm repo plan requires exactly one", code: 3},
  ] {
    let err = test.temp_path(ctx, name: f"cli-status-{code}-{arguments.len()}.err")
    let status = pm_status(arguments, err)?
    assert status.exited_with(code), err.read_text()?
    assert message in err.read_text()?
  }
}

test test_cli_empty_groups_and_declared_help_remain_successful [fs, process, env, error] { |_|
  for command_group in ["repo", "root", "store", "sources"] {
    let text = pm_output([command_group])?
    assert f"usage: pm {command_group}" in text
  }
  assert pm_output(["repo", "plan", "help"])? == pm_output(["repo", "plan", "--help"])?
  assert pm_output(["--", "repo", "plan", "--help"])? == pm_output(["repo", "plan", "--help"])?
}

test test_repo_lint_reports_defaults_without_rewriting_recipes [fs, process, env, error] { |ctx|
  let root = copied_repository(ctx, "repo-lint")?
  let source = fp"{root}/packages/app/PKGBUILD.xsh"
  let before = source.read_text()?
  let report = pm_output(["repo", "lint", "--repo", root.display()])?
  assert "app: redundant name" in report
  assert "app: redundant rel" in report
  assert source.read_text()? == before
}

test test_repo_outdated_requires_explicit_reviewed_source [fs, process, env, error] { |ctx|
  let root = copied_repository(ctx, "repo-outdated")?
  let err = test.temp_path(ctx, name: "outdated.err")
  let missing = pm_status(["repo", "outdated", "app", "--repo", root.display()], err)?
  assert missing.exited_with(2)
  assert "missing required argument --github-release" in err.read_text()?
  let invalid = pm_status(["repo", "outdated", "app", "--repo", root.display(), "--github-release", "../escape/repo"], err)?
  assert invalid.exited_with(3)
  assert "requires OWNER/REPO" in err.read_text()?
}
