##! Regression coverage for Linux recipe modules that must parse under the published runner.
use packages.linux.PKGBUILD-shared as linux_shared
use packages.linux.linux_config
use pm.build as pm_build
use pm.catalog
use pm.fingerprint
use pm.local
use pm.plan
use pm.policy
use pm.recipe
use pm.sources
use pm.types
use pm.util

pure fixture(name: Str) -> Path {
  fp"tests/pm/fixtures/linux-recipe/{name}"
}

proc runner() [fs, process, env, error] -> Result[Path] {
  let configured = (e"XSH_HOST" ?? "").trim()

  return path.absolute(fp"{configured}")? when configured != ""

  process.which("xsh")?
}

proc module_root() [fs, error] -> Result[Path] {
  path.absolute(p".")?
}

proc linux_config_source(pkg: types.Package) [error] -> Result[types.UpstreamSource] {
  for source in pkg.upstream_sources {
    return source when source.source.display().starts_with("files/config/aarch64/")
  }

  Err(types.PmError.PackageContract("linux is missing its aarch64 config input"))
}

test test_linux_x86_efi_stubcopy_rejects_absolute_relocations [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-efi-stubcopy")?
  let xsh = runner()?
  let script = path.absolute(p"packages/linux/efi-stubcopy.xsh")?
  let helper_digest = hash.sha256(script)?.hex()
  let input = fp"{root}/input.o"
  let output = fp"{root}/stub.o"
  let fake_path = f"{root}:{e"PATH" ?? ""}"
  input.write("object bytes\n")
  fp"{root}/llvm-strip".write("#!/bin/sh\n[ \"$EFI_RELOCATION_TEST\" != strip-failure ] || exit 9\nexec /bin/cp \"$4\" \"$3\"\n", mode: 0o755)
  fp"{root}/llvm-objcopy".write("#!/bin/sh\n[ \"$EFI_RELOCATION_TEST\" != copy-failure ] || exit 9\nexec /bin/cp \"$2\" \"$3\"\n", mode: 0o755)
  fp"{root}/llvm-objdump".write("""#!/bin/sh
case "$EFI_RELOCATION_TEST" in
  absolute) printf '00000000 R_X86_64_64 symbol\\n' ;;
  failure) exit 9 ;;
  *) printf '00000000 R_X86_64_PC32 symbol\\n' ;;
esac
""", mode: 0o755)
  let good = run.capture --text PATH=$fake_path EFI_RELOCATION_TEST="relative" $xsh $script "--" $input $output $script $helper_digest
  assert good.status.ok, good.stderr
  assert output.read_text()? == "object bytes\n"
  for kind in ["absolute", "failure", "strip-failure", "copy-failure"] {
    output.write("unchanged\n")
    let rejected = run.capture --text PATH=$fake_path EFI_RELOCATION_TEST=$kind $xsh $script "--" $input $output $script $helper_digest
    assert ! rejected.status.ok
    assert output.read_text()? == "unchanged\n"
  }
  let changed = run.capture --text PATH=$fake_path EFI_RELOCATION_TEST="relative" $xsh $script "--" $input $output $script "wrong-digest"
  assert ! changed.status.ok
  assert "helper changed after planning" in changed.stderr
  assert output.read_text()? == "unchanged\n"
}

test test_linux_kbuild_modules_parse_and_preserve_job_error_branch [fs, process, env, error] { |ctx|
  let stderr = test.temp_path(ctx, name: "linux-kbuild-jobs.err")
  let xsh = runner()?
  let modules = module_root()?
  let script = fixture("published-runner-shared.xsh")
  let success = run.status XSH_MODULE_PATH=$modules XSH_LINUX_KBUILD_JOBS="1" $xsh $script 2> $stderr ?
  assert success.ok
  let failure = run.status XSH_MODULE_PATH=$modules XSH_LINUX_KBUILD_JOBS="0" $xsh $script 2> $stderr ?
  assert failure.ok == false
  let observed_output_1 = stderr.read_text()?
  assert "linux-kbuild-jobs" in observed_output_1
}

test test_linux_config_fragment_is_explicit_staged_fingerprinted_input [fs, net, process, env, time, error] { |ctx|
  let original = recipe.load_package(p"packages/linux")?
  let config = linux_config_source(original)?
  let stage_root = test.temp_dir(ctx, name: "linux-config-stage")?
  let source = fp"{stage_root}/source"
  source.mkdir()
  sources.stage_package_sources({...original, upstream_sources: [config]}, source)
  let staged = fp"{source}/.laputa-inputs/files/config/aarch64/base-aarch64.fragment"
  assert staged.exists()?

  let copied_root = test.temp_dir(ctx, name: "linux-config-fingerprint")?
  let copied = fp"{copied_root}/packages/linux"
  let _ = fs.copy_tree(p"packages/linux", copied, parents: true, overwrite: true)?
  let before = recipe.load_package(copied)?
  let first = fingerprint.package_build_input(copied_root, before, types.Aarch64LinuxMusl)?
  fp"{copied}/files/config/aarch64/base-aarch64.fragment".write("# changed staged config input\n")
  let after = recipe.load_package(copied)?
  assert fingerprint.package_build_input(copied_root, after, types.Aarch64LinuxMusl)? == first == false
}

test test_linux_generated_inputs_are_staged_at_build_source_root [fs, net, process, env, time, error] { |ctx|
  let original = recipe.load_package(p"packages/linux")?
  let required = [
    "timeconst.h",
    "cpufeaturemasks-x86.h",
    "rq-offsets.h",
    "inat-tables-x86.c",
    "poly1305-core.S",
    "poly1305-x86_64-cryptogams.S",
    "x86-jump-label-patch.c",
  ]
  let local_sources = [
    input
    for input in original.upstream_sources
    if input.source.name in required
  ]
  assert local_sources.len() == required.len()

  let stage_root = test.temp_dir(ctx, name: "linux-generated-inputs")?
  let source = fp"{stage_root}/source"
  source.mkdir()
  sources.stage_package_sources({...original, upstream_sources: local_sources}, source)

  for name in required {
    assert fp"{source}/{name}".exists()?, f"missing staged {name}"
  }
}

test test_laputa_pm_repository_inputs_stage_and_fingerprint_from_an_isolated_recipe [fs, net, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "laputa-pm-repository-input")?
  let package_dir = fp"{root}/packages/laputa-pm"
  let source = fp"{root}/source"
  let _ = fs.copy_tree(p"packages/laputa-pm", package_dir, parents: true, overwrite: true)?
  p"pm.xsh".copy(to: fp"{root}/pm.xsh", overwrite: true)
  let _ = fs.copy_tree(p"pm", fp"{root}/pm", parents: true, overwrite: true)?
  for module in ["c_build.xsh", "confined_task.xsh"] {
    fs.install(fp"vmlib/{module}", fp"{root}/vmlib/{module}", 0o644, parents: true, overwrite: true)
  }
  p"trust.xsh".copy(to: fp"{root}/trust.xsh", overwrite: true)
  let _ = fs.copy_tree(p"trust", fp"{root}/trust", parents: true, overwrite: true)?
  source.mkdir()
  let pkg = recipe.load_package(package_dir)?
  let first = fingerprint.package_build_input(root, pkg, types.Aarch64LinuxMusl)?

  env ({
    XSH_PM_REPOSITORY_ROOT: root.display(),
  }) {
    sources.stage_package_sources(pkg, source)
  }

  assert fp"{source}/pm.xsh".exists()?
  assert fp"{source}/pm/execute.xsh".exists()?
  assert fp"{source}/vmlib/c_build.xsh".is_file()?
  assert fp"{source}/vmlib/confined_task.xsh".is_file()?
  assert fp"{source}/trust.xsh".exists()?
  assert fp"{source}/trust/store.xsh".exists()?
  fp"{root}/pm/execute.xsh".write("changed PM executor input\n")
  let second = fingerprint.package_build_input(root, pkg, types.Aarch64LinuxMusl)?
  assert second == first == false
  fp"{root}/vmlib/c_build.xsh".write("changed C build module\n")
  assert fingerprint.package_build_input(root, pkg, types.Aarch64LinuxMusl)? != second
}

test test_baselayout_directory_input_stages_into_the_prepared_source_root [fs, net, process, env, time, error] { |ctx|
  let pkg = recipe.load_package(p"packages/baselayout")?
  let root = test.temp_dir(ctx, name: "baselayout-directory-input")?
  let source = fp"{root}/source"
  source.mkdir()

  sources.stage_package_sources(pkg, source)

  assert fp"{source}/etc/passwd".exists()?
  assert fp"{source}/usr/lib/init/rc.boot".exists()?
}

test test_checkout_directory_input_stages_with_checkout_modes [fs, net, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "baselayout-checkout-modes")?
  let package_dir = fp"{root}/baselayout"
  let source = fp"{root}/source"
  let _ = fs.copy_tree(p"packages/baselayout", package_dir, parents: true, overwrite: true)?
  fp"{package_dir}/files/rootfs/usr".chmod(0o2775)
  fp"{package_dir}/files/rootfs/etc/passwd".chmod(0o664)
  source.mkdir()

  sources.stage_package_sources(recipe.load_package(package_dir)?, source)

  assert fp"{source}/usr".metadata()?.mode % 4096 == 0o755
  assert fp"{source}/etc/passwd".metadata()?.mode % 4096 == 0o644
  assert fp"{source}/usr/lib/init/rc.boot".metadata()?.mode % 4096 == 0o755
}

test test_baselayout_declares_boot_mount_directories_as_payload [fs, env, error] { |_|
  let pkg = recipe.load_package(p"packages/baselayout")?
  let trees = [entry.path.display() for entry in pkg.filetree if entry.kind == .Tree]

  for required in ["dev", "dev/pts", "dev/shm", "home", "proc", "run", "sys", "tmp"] {
    assert required in trees
  }
}

test test_baselayout_build_materializes_empty_boot_mount_directories [fs, net, process, env, time, error] { |ctx|
  let pkg = recipe.load_package(p"packages/baselayout")?
  let root = test.temp_dir(ctx, name: "baselayout-empty-directories")?
  let source = fp"{root}/source"
  let dest = fp"{root}/dest"
  source.mkdir()
  sources.stage_package_sources(pkg, source)
  recipe.call_build(pkg, source, dest)

  for required in ["dev", "dev/pts", "dev/shm", "home", "proc", "run", "sys", "tmp"] {
    assert fp"{dest}/{required}".is_dir()?
  }
  for entry in fs.children(fp"{dest}/home")? {
    test.fail(f"home contains {entry.name}")
  }

  for scratch in ["tmp", "var/tmp"] {
    assert fp"{dest}/{scratch}".metadata()?.mode % 8192 == 0o1777
  }
}

test test_baselayout_rejects_unexpected_home_contents [fs, net, process, env, time, error] { |ctx|
  let pkg = recipe.load_package(p"packages/baselayout")?
  let root = test.temp_dir(ctx, name: "baselayout-unexpected-home")?
  let source = fp"{root}/source"
  let dest = fp"{root}/dest"
  source.mkdir()
  sources.stage_package_sources(pkg, source)
  fp"{source}/home/laputa/keep".write("keep")

  assert recipe.call_build(pkg, source, dest) is Err(_)
  assert fp"{dest}/home/laputa/keep".read_text()? == "keep"
}

test test_baselayout_build_links_the_merged_usr_layout [fs, net, process, env, time, error] { |ctx|
  let pkg = recipe.load_package(p"packages/baselayout")?
  let root = test.temp_dir(ctx, name: "baselayout-links")?
  let source = fp"{root}/source"
  let dest = fp"{root}/dest"
  source.mkdir()
  sources.stage_package_sources(pkg, source)
  recipe.call_build(pkg, source, dest)

  let expected = [
    {path: "bin", target: "usr/bin"},
    {path: "etc/mtab", target: "../proc/self/mounts"},
    {path: "lib", target: "usr/lib"},
    {path: "lib64", target: "usr/lib"},
    {path: "sbin", target: "usr/bin"},
    {path: "usr/lib64", target: "lib"},
    {path: "usr/sbin", target: "bin"},
    {path: "var/lock", target: "../run/lock"},
    {path: "var/mail", target: "spool/mail"},
    {path: "var/run", target: "../run"},
  ]
  let declared = [entry.path.display() for entry in pkg.filetree if entry.kind == .Symlink]
  assert declared.len() == expected.len()
  for link in expected {
    assert link.path in declared
    assert fp"{dest}/{link.path}".readlink()? == fp"{link.target}"
  }
}

test test_laputa_net_hook_directories_are_empty_package_payload [fs, net, process, env, time, error] { |ctx|
  let pkg = recipe.load_package(p"packages/laputa-net")?
  let root = test.temp_dir(ctx, name: "laputa-net-hook-directories")?
  let source = fp"{root}/source"
  let dest = fp"{root}/dest"
  source.mkdir()
  sources.stage_package_sources(pkg, source)
  recipe.call_build(pkg, source, dest)

  for hook in ["if-pre-up.d", "if-up.d", "if-down.d", "if-pre-down.d", "if-post-down.d"] {
    let relative = fp"etc/network/{hook}"
    assert {path: relative, kind: types.Tree} in pkg.filetree
    assert fp"{dest}/{relative}".is_dir()?
    for entry in fs.children(fp"{dest}/{relative}")? {
      test.fail(f"network hook directory contains {entry.name}")
    }
  }
}

test test_baselayout_artifact_archives_empty_boot_mount_directories [fs, net, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "baselayout-artifact-directories")?
  let recipe_dir = fp"{root}/recipe"
  let source = fp"{root}/source"
  let dest = fp"{root}/dest"
  let archive_path = fp"{root}/baselayout.tar.gz"
  let extracted = fp"{root}/extracted"
  let _ = fs.copy_tree(p"packages/baselayout", recipe_dir, parents: true, overwrite: true)?
  source.mkdir()
  let pkg = recipe.load_package(recipe_dir)?
  sources.stage_package_sources(pkg, source)
  pm_build.build_prepared_package(recipe_dir, source, dest, archive_path)

  if ! fp"{dest}/dev".exists() {
    test.fail("baselayout prepared payload is missing dev")
  }

  archive.extract(archive_path, extracted, .Tar)

  for required in ["dev", "dev/pts", "dev/shm", "home", "proc", "run", "sys", "tmp"] {
    if ! fp"{extracted}/{required}".exists() {
      test.fail(f"baselayout archive is missing {required}")
    }

    assert fp"{extracted}/{required}".is_dir()?
  }
  for entry in fs.children(fp"{extracted}/home")? {
    test.fail(f"home archive contains {entry.name}")
  }
}

test test_baselayout_enforces_a_root_only_shadow_payload [fs, net, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "baselayout-shadow-mode")?
  let recipe_dir = fp"{root}/recipe"
  let source = fp"{root}/source"
  let dest = fp"{root}/dest"
  let archive_path = fp"{root}/baselayout.tar.gz"
  let extracted = fp"{root}/extracted"
  let _ = fs.copy_tree(p"packages/baselayout", recipe_dir, parents: true, overwrite: true)?
  fp"{recipe_dir}/files/rootfs/etc/shadow".chmod(0o666)
  source.mkdir()
  let pkg = recipe.load_package(recipe_dir)?
  sources.stage_package_sources(pkg, source)
  pm_build.build_prepared_package(recipe_dir, source, dest, archive_path)

  assert fp"{dest}/etc/shadow".metadata()?.mode % 4096 == 0o600
  let entries = local.collect_artifact_entries(dest, pkg.filetree)?
  let shadow = [entry for entry in entries if entry.path == "etc/shadow"]
  assert shadow.len() == 1
  assert shadow[0].mode == 0o600
  archive.extract(archive_path, extracted, .Tar, modes: .Exact)
  assert fp"{extracted}/etc/shadow".metadata()?.mode % 4096 == 0o600
}

test test_xsh_proof_uses_declared_usr_bin_runners_without_baselayout [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "xsh-proof-runtime-closure")?
  let stderr = fp"{root}/xsh-proof.stderr"
  let modules = module_root()?
  let xsh = runner()?
  fp"{root}/usr/bin".mkdir()
  fp"{root}/usr/lib/xsh/core".mkdir()
  fp"{root}/var/lib/xsh-pm/packages/xsh".mkdir()

  for path_value in [
    fp"{root}/usr/bin/sh",
    fp"{root}/usr/bin/xsh",
    fp"{root}/usr/bin/xsht",
    fp"{root}/usr/bin/cat",
    fp"{root}/usr/bin/ifup",
    fp"{root}/usr/bin/env",
    fp"{root}/usr/bin/su",
    fp"{root}/usr/lib/xsh/core/cat",
  ] {
    path_value.write("typed xsh proof fixture\n")
  }

  fp"{root}/usr/bin/xshi".symlink(to: p"xsh")
  fp"{root}/var/lib/xsh-pm/packages/xsh/metadata.json".write("{}\n")
  let status = process.run(
    process.command_argv(
      xsh,
      [xsh, "packages/xsh/proof.xsh", "--", root],
      cwd: modules,
      env: {XSH_MODULE_PATH: modules},
      stderr:,
    ),
  )?
  if ! status.ok {
    test.fail(stderr.read_text()?)
  }
}

test test_linux_config_resolves_staged_fragment_from_isolated_cwd_and_rejects_missing [fs, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-config-resolve")?
  let source = fp"{root}/source"
  let staged = fp"{source}/.laputa-inputs/files/config/aarch64/base-aarch64.fragment"
  let recipe_root = fp"{root}/recipe"
  let unrelated = fp"{root}/unrelated"
  staged.parent.mkdir()
  recipe_root.mkdir()
  unrelated.mkdir()
  staged.write("CONFIG_LAPUTA_STAGE=y\n")

  env ({
    XSH_PM_SOURCE_DIR: source.display(),
    XSH_PM_RECIPE_DIR: recipe_root.display(),
  }) {
    cd (unrelated) {
      let resolved = linux_config.resolve_config_fragments([p"files/config/aarch64/base-aarch64.fragment"])?
      assert resolved == [staged]
    }
  }

  staged.remove(missing_ok: false)

  env ({
    XSH_PM_SOURCE_DIR: source.display(),
    XSH_PM_RECIPE_DIR: recipe_root.display(),
  }) {
    match linux_config.resolve_config_fragments([p"files/config/aarch64/base-aarch64.fragment"]) {
      Ok(_) => test.fail("missing staged Linux config fragment unexpectedly resolved")
      Err(error) => assert "missing kernel config fragment files/config/aarch64/base-aarch64.fragment" in error.message
    }
  }?

}

test test_linux_discovery_pool_executes_worker_from_staged_recipe [fs, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-staged-discovery-worker")?
  let recipe_root = fp"{root}/recipe"
  let source = fp"{root}/source"
  let worker = fp"{recipe_root}/kbuild-pool-worker.xsh"
  let _ = fs.copy_tree(p"packages/linux", recipe_root, parents: true, overwrite: true)?
  source.mkdir()
  let config = fp"{source}/.config"
  config.write("CONFIG_TEST=y\n")
  fp"{source}/Kbuild".write("obj-$(CONFIG_TEST) += one.o sub/\n")
  fp"{source}/sub".mkdir()
  fp"{source}/sub/Kbuild".write("obj-$(CONFIG_TEST) += two.o\n")
  assert worker.exists()?
  let original = worker.read_text()?
  let change_config = f"""  fp"{source}/.config".write("# CONFIG_TEST is not set\\n")?
"""
  let instrumented = original.replace("  let root = ", with: f"{change_config}  let root = ")
  assert instrumented != original
  worker.write(instrumented)

  env ({
    XSH_PM_SOURCE_DIR: source.display(),
    XSH_PM_RECIPE_DIR: recipe_root.display(),
    XSH_LINUX_KBUILD_DISCOVER_JOBS: "2",
  }) {
    cd (source) {
      let plan = linux_shared.discover_package_plan("arm64")?
      assert p"one.o" in plan.objects
      assert p"sub/two.o" in plan.objects
      assert config.read_text()? == "# CONFIG_TEST is not set\n"
    }
  }
  env ({XSH_PM_RECIPE_DIR: recipe_root.display(), XSH_LINUX_KBUILD_DISCOVER_JOBS: "1", TMPDIR: ""}) {
    cd (source) {
      match linux_shared.discover_package_plan("arm64") {
        Ok(_) => test.fail("empty TMPDIR unexpectedly accepted")
        Err(problem) => assert problem.message == "TMPDIR must not be empty"
      }
    }
  }?
}

test test_linux_plan_cache_rejects_inputs_changed_after_worker_scan [fs, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-plan-worker-input")?
  let recipe_root = fp"{root}/recipe"
  let source = fp"{root}/source"
  let cache = fp"{root}/cache"
  let worker = fp"{recipe_root}/kbuild-pool-worker.xsh"
  let _ = fs.copy_tree(p"packages/linux", recipe_root, parents: true, overwrite: true)?
  source.mkdir()
  fp"{source}/.config".write("")
  fp"{source}/Makefile".write("")
  fp"{source}/Kbuild".write("obj-y += before.o\n")
  let original = worker.read_text()?
  let change_input = f"""    fp"{source}/Kbuild".write("obj-y += after.o\\n")?
"""
  let instrumented = original.replace("    if let Ok(scan) = scan_result {", with: change_input + "    if let Ok(scan) = scan_result {")
  assert instrumented != original
  worker.write(instrumented)
  env ({
    XSH_PM_RECIPE_DIR: recipe_root.display(),
    XSH_LINUX_KBUILD_PLAN_CACHE_DIR: cache.display(),
    XSH_LINUX_KBUILD_DISCOVER_JOBS: "1",
    XSH_LINUX_KBUILD_TRUST_PLAN_CACHE: "0",
    XSH_LINUX_KBUILD_FORCE_DISCOVER: "0",
    XSH_LINUX_KBUILD_LOCAL_RECORD_CACHE: "0",
  }) {
    cd (source) {
      let first = linux_shared.cached_package_plan("arm64")?
      assert p"before.o" in first.objects
      let second = linux_shared.cached_package_plan("arm64")?
      assert p"after.o" in second.objects
      assert p"before.o" not in second.objects
      worker.remove(missing_ok: false)
      let third = linux_shared.cached_package_plan("arm64")?
      assert p"after.o" in third.objects
    }
  }?
}
