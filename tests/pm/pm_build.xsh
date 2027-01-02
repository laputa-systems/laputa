##! Behavior coverage for typed package payload boundaries in the prepared builder.
use pm.build
use pm.local
use pm.recipe
use pm.types

pure fixture(name: Str) -> Path {
  fp"tests/pm/fixtures/{name}"
}

## Builds write a runner and trace beside the recipe, so build a copy instead of the checkout fixture.
proc staged_fixture(workspace: Path, name: Str) -> Result[Path] {
  let pkg_dir = fp"{workspace}/recipes/{name}"
  let _ = fs.copy_tree(fixture(name), pkg_dir, parents: true, overwrite: true)?
  pkg_dir
}

test test_build_prepared_metapackage_has_no_payload_or_package_database [fs, process, env, error] { |ctx|
  let workspace = test.temp_dir(ctx, name: "prepared-meta")?
  let pkg_dir = staged_fixture(workspace, "recipe-valid-meta")?
  let dest = fp"{workspace}/dest"
  let payload = fp"{workspace}/payload.tar.gz"
  build.build_prepared_package(pkg_dir, workspace, dest, payload)
  let pkg = recipe.load_package(pkg_dir)?
  let built = local.load_built_package_from_dest(pkg, "recipe-valid-meta-1.0.0-1", payload, dest)?

  assert built.manifest == []
  assert built.metadata_files == []
  assert fp"{dest}/var/lib/xsh-pm/packages/recipe-valid-meta".exists()? == false
  assert payload.read_text()? == "laputa metapackage payload marker\n"
}

test test_build_prepared_archives_every_empty_directory_recorded_in_metadata [fs, process, env, error] { |ctx|
  let workspace = test.temp_dir(ctx, name: "prepared-empty-parent")?
  let pkg_dir = staged_fixture(workspace, "recipe-empty-parent")?
  let dest = fp"{workspace}/dest"
  let payload = fp"{workspace}/payload.tar.gz"
  let extracted = fp"{workspace}/extracted"
  build.build_prepared_package(pkg_dir, workspace, dest, payload)
  let pkg = recipe.load_package(pkg_dir)?
  let built = local.load_built_package_from_dest(pkg, "recipe-empty-parent-1.0.0-1", payload, dest)?

  assert "usr/share" in [entry.path for entry in built.metadata_files]
  archive.extract(payload, extracted, .Tar)
  assert fp"{extracted}/usr/share".is_dir()?
}

## Stage the same pair of declared outputs as the package walk sees.
proc staged_mtab(dest: Path) {
  fp"{dest}/etc".mkdir()
  fp"{dest}/etc/mtab".symlink(to: p"../proc/self/mounts")
}

test test_declared_dangling_symlink_is_a_staged_package_output [fs, process, env, error] { |ctx|
  let workspace = test.temp_dir(ctx, name: "staged-mtab")?
  let pkg_dir = staged_fixture(workspace, "recipe-staged-symlink")?
  let dest = fp"{workspace}/dest"
  let payload = fp"{workspace}/payload.tar.gz"
  let extracted = fp"{workspace}/extracted"
  build.build_prepared_package(pkg_dir, workspace, dest, payload)
  archive.extract(payload, extracted, .Tar)
  assert fp"{extracted}/etc/mtab".readlink()? == p"../proc/self/mounts"
  assert fp"{extracted}/etc/config".read_text()? == "configured"
}

test test_missing_declared_symlink_is_not_a_staged_package_output [fs, process, env, error] { |ctx|
  let dest = test.temp_dir(ctx, name: "missing-mtab")?
  let pkg = recipe.load_package(fixture("recipe-staged-symlink"))?
  fp"{dest}/etc".mkdir()
  fp"{dest}/etc/config".write("configured")
  match local.validate_and_strip_package(pkg, dest, [p"etc/config"]) {
    Ok(_) => test.fail("missing declared symlink accepted")
    Err(e) => assert "etc/mtab" in e.message
  }
}

test test_missing_regular_file_is_not_a_staged_package_output [fs, process, env, error] { |ctx|
  let dest = test.temp_dir(ctx, name: "missing-config")?
  let pkg = recipe.load_package(fixture("recipe-staged-symlink"))?
  staged_mtab(dest)
  match local.validate_and_strip_package(pkg, dest, [p"etc/mtab"]) {
    Ok(_) => test.fail("missing declared regular file accepted")
    Err(e) => assert "etc/config" in e.message
  }
}

test test_strip_uses_the_explicit_bootstrap_llvm_tool [fs, process, env, error] { |ctx|
  test.skip("strip validation needs a Linux ELF") when system.uname()?.sysname != "Linux"
  let workspace = test.temp_dir(ctx, name: "strip-tool-root")?
  let rootfs = fp"{workspace}/bootstrap"
  fp"{rootfs}/bin".mkdir(parents: true)?
  let marker = fp"{workspace}/strip-marker"
  let strip = fp"{rootfs}/bin/llvm-strip"
  strip.write(f"#!/bin/sh\nprintf 'stripped\\n' > '{marker.display()}'\n", mode: 0o755)?
  let dest = fp"{workspace}/dest"
  let source = p"/bin/sh".resolve()?
  fs.install(source, fp"{dest}/usr/bin/strip-fixture", 0o755, parents: true, overwrite: true)?
  let pkg: types.Package = types.Package(
    dir: workspace,
    name: "strip-fixture",
    ver: "1.0.0",
    rel: "1",
    kind: types.Payload,
    deps: [],
    runtime_only_deps: [],
    proof_deps: [],
    mkdeps_host: [],
    mkdeps_target: [],
    upstream_sources: [],
    filetree: [{path: p"usr/bin/strip-fixture", kind: types.Binary}],
    nostrip: false,
    source_mirror: false,
    architectures: ["x86_64"],
  )
  env ({XSH_PM_BOOTSTRAP_LLVM_ROOT: rootfs.display()}) {
    local.validate_and_strip_package(pkg, dest, [p"usr/bin/strip-fixture"])?
  }
  assert marker.read_text()? == "stripped\n"
}
