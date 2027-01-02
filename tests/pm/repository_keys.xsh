##! Artifact-key and runtime-closure behavior of the checked-in recipes.
use pm.catalog
use pm.fingerprint
use pm.generation
use pm.plan
use pm.policy
use pm.types

const seed_independent = ["laputa-fs", "laputa-net", "laputa-pm", "oxish", "oxish-client", "oxish-keygen", "tailscale", "xinit"]

proc repository_with_seeds(ctx: TestContext, name: Str) -> Result[Path] {
  let checkout = fs.cwd()?
  let root = test.temp_dir(ctx, name:)?

  for entry in ["packages", "pm", "pm.xsh", "system", "trust", "trust.xsh", "vmlib", "xinit", "xinfra", "ntpd-rs", "gluon"] {
    fp"{root}/{entry}".symlink(to: fp"{checkout}/{entry}")
  }

  for arch in ["aarch64", "x86_64"] {
    let seed = fp"{root}/.out/seed/{arch}"
    seed.mkdir()

    for product in ["xsh", "xshi", "xsht", "core.tar.xz", "manifest.json"] {
      fp"{seed}/{product}".write(f"fixture {arch} {product}\n")
    }
  }

  root
}

proc rebuild_seed(root: Path, arch: Str) [fs, error] {
  fp"{root}/.out/seed/{arch}/xsh".write(f"rebuilt {arch} xsh\n")
}

proc plan_for(value: types.PackageCatalog, target: types.Target, roots: List[Str]) -> Result[types.BuildPlan] {
  let policy_value = if target == .Aarch64LinuxMusl { policy.aarch64_docker() } else { policy.x86_64_docker() }
  plan.resolve(value, {target, index_sha256: "repository-keys-empty-remote", packages: []}, policy_value, roots, false)?
}

proc plan_repository(root: Path, target: types.Target) -> Result[types.BuildPlan] {
  plan_for(catalog.load_for_target(root, target)?, target, ["xsh"].extend(seed_independent))?
}

proc changed_key_names(before: types.BuildPlan, after: types.BuildPlan) -> Result[List[Str]] {
  var keys = {node.name: node.artifact_key for node in after.nodes}
  var changed = [node.name for node in before.nodes if keys.get(node.name)? != node.artifact_key]
  changed |> sort
}

proc with_release(value: types.PackageCatalog, name: Str, rel: Str) -> Result[types.PackageCatalog] {
  catalog.from_packages(value.root, [if pkg.name == name { {...pkg, rel} } else { pkg } for pkg in value.packages])?
}

pure generation_names(value: types.GenerationPlan) -> List[Str] {
  [artifact.package_name for artifact in value.artifacts]
}

test test_seed_rebuild_changes_only_the_xsh_key [fs, env, error] { |ctx|
  let root = repository_with_seeds(ctx, "repository-keys-seed")?
  let before = plan_repository(root, types.Aarch64LinuxMusl)?

  for name in seed_independent {
    assert name in [node.name for node in before.nodes]
  }

  rebuild_seed(root, "aarch64")
  assert changed_key_names(before, plan_repository(root, types.Aarch64LinuxMusl)?)? == ["xsh"]
}

test test_seed_rebuild_changes_only_its_own_target_key [fs, env, error] { |ctx|
  let root = repository_with_seeds(ctx, "repository-keys-arch")?
  let arm_before = plan_repository(root, types.Aarch64LinuxMusl)?
  let x86_before = plan_repository(root, types.X86_64LinuxMusl)?

  rebuild_seed(root, "x86_64")
  assert changed_key_names(arm_before, plan_repository(root, types.Aarch64LinuxMusl)?)? == []
  assert changed_key_names(x86_before, plan_repository(root, types.X86_64LinuxMusl)?)? == ["xsh"]
}

test test_build_dependency_cascades_and_runtime_only_dependency_does_not [fs, env, error] { |ctx|
  let root = repository_with_seeds(ctx, "repository-keys-cascade")?
  let value = catalog.load_for_target(root, types.Aarch64LinuxMusl)?
  let roots = ["libpng", "oxish", "laputa-net", "tailscale"]
  let before = plan_for(value, types.Aarch64LinuxMusl, roots)?

  let zlib = plan_for(with_release(value, "zlib", "999")?, types.Aarch64LinuxMusl, roots)?
  assert "zlib" in changed_key_names(before, zlib)?
  assert "libpng" in changed_key_names(before, zlib)?

  let xinit = plan_for(with_release(value, "xinit", "999")?, types.Aarch64LinuxMusl, roots)?
  assert changed_key_names(before, xinit)? == ["xinit"]
}

test test_runtime_roots_compose_runtime_only_dependencies [fs, env, error] { |ctx|
  let root = repository_with_seeds(ctx, "repository-keys-generation")?
  let value = plan_for(
    catalog.load_for_target(root, types.Aarch64LinuxMusl)?,
    types.Aarch64LinuxMusl,
    ["tinyland", "laputa-net", "oxish", "tailscale"],
  )?
  let overlay = generation.overlay_digest(test.temp_dir(ctx, name: "repository-keys-overlay")?)?

  let tailscale = generation_names(generation.plan(value, ["tailscale"], overlay)?)
  assert tailscale == ["ca-certificates", "iptables", "musl", "tailscale", "xinit", "xsh"]

  let login = generation_names(generation.plan(value, ["oxish"], overlay)?)
  assert login == ["oxish", "oxish-keygen", "xinit", "xsh"]

  let network = generation_names(generation.plan(value, ["laputa-net"], overlay)?)
  assert network == ["laputa-net", "xinit", "xsh"]

  assert "xkeyboard-config" in generation_names(generation.plan(value, ["tinyland"], overlay)?)
}

test test_c_build_epoch_enters_the_input_of_exactly_the_packages_that_build_with_the_module [fs, env, error] { |ctx|
  let root = repository_with_seeds(ctx, "repository-keys-c-build")?
  let recipes = catalog.load_for_target(root, types.X86_64LinuxMusl)?
  var users: List[Str] = []

  for listed in recipes.packages {
    let pkg = {...listed, dir: fp"{recipes.root}/packages/{listed.name}"}
    let digests = [
      fingerprint.package_build_input_with_encoding(recipes.root, pkg, types.X86_64LinuxMusl, "encoding", c_build_epoch: epoch)?
      for epoch in [1, 2]
    ]
    var mentions = false

    for entry in fs.walk(pkg.dir) {
      let rel = entry.path.strip_prefix(pkg.dir)?.display()
      continue when entry.kind != "file" or ! rel.ends_with(".xsh") or rel.starts_with("tests/")
      mentions = mentions or "vmlib.c_build" in entry.path.read_text()?
    }

    let follows_epoch = digests[0] != digests[1]
    assert follows_epoch == mentions, f"{pkg.name} builds with the module: {mentions}"
    users += [pkg.name] when mentions
  }

  for name in ["linux", "musl", "tmux", "zlib"] {
    assert name in users, name
  }

  assert "buildlib" not in users and "laputa-pm" not in users
}

test test_sdk_metadata_invalidates_every_recipe_that_installs_it [fs, env, error] { |ctx|
  let recipes = catalog.load_for_target(p".", types.X86_64LinuxMusl)?
  let first = test.temp_dir(ctx, name: "original-sdk")?
  let second = test.temp_dir(ctx, name: "changed-sdk")?
  for root in [first, second] {
    fp"{root}/pm".mkdir()
    fp"{root}/pm/native_build.xsh".write(if root == first { "original" } else { "changed" })
  }
  var checked = 0
  for listed in recipes.packages {
    let pkg = {...listed, dir: fp"{recipes.root}/packages/{listed.name}"}
    let uses = "use pm.native_build" in fp"{pkg.dir}/PKGBUILD.xsh".read_text()?
    continue unless uses or pkg.name == "libevent"
    let keys = [
      fingerprint.package_build_input_with_encoding(root, pkg, types.X86_64LinuxMusl, "encoding")?
      for root in [first, second]
    ]
    assert keys[0] != keys[1] == uses, pkg.name
    checked += 1 when uses
  }
  assert checked > 0
}

test test_no_pm_module_hides_the_c_build_module_from_recipe_inputs [fs, error] {
  for source in p"pm".glob("*.xsh")? {
    let imports = [line for line in source.read_lines()? if line.starts_with("use vmlib.c_build")]
    assert imports.is_empty() or source.name == "fingerprint.xsh", f"{source}: a recipe importing it would build with the module and keep its key"
  }
}
