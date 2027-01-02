##! Contract coverage for shared package upstream pins.
use pm.fingerprint
use pm.recipe
use pm.types

pure serialized_source(source: types.UpstreamSource) -> Record {
  {
    source: source.source.display(),
    kind: types.source_kind_text(source.kind),
    architectures: source.architectures,
    checksums: [{arch: checksum.arch, sha256: checksum.sha256} for checksum in source.checksums],
  }
}

proc serialized_sources(pkg: types.Package) -> Result[Str] {
  json.encode([serialized_source(source) for source in pkg.upstream_sources])?
}

test test_all_rust_recipes_use_the_nightly_standard_library [fs, env, error] {
  let root = path.absolute(p".")?
  assert ! fp"{root}/packages/cargo/PKGBUILD.xsh".exists()?
  for target in [types.X86_64LinuxMusl, types.Aarch64LinuxMusl] {
    let nightly = recipe.load_package_for_target(fp"{root}/packages/rust-nightly", target)?
    let rust_std = nightly.upstream_sources[2]
    for name in ["gluon", "rust-fontconfig", "rustic", "tinyland-launcher", "zlib-rs"] {
      let pkg = recipe.load_package_for_target(fp"{root}/packages/{name}", target)?
      assert "rust-nightly" in pkg.mkdeps_host, name
      assert "cargo" not in pkg.mkdeps_host, name
      let matching = [source for source in pkg.upstream_sources if source.source.display() == rust_std.source.display()]
      assert matching.len() == 1, name
      assert json.encode(serialized_source(matching[0]))? == json.encode(serialized_source(rust_std))?, name
    }
    for entry in fs.children(fp"{root}/packages")? {
      continue unless entry.kind == "dir" and fp"{entry.path}/PKGBUILD.xsh".exists()?
      let pkg = recipe.load_package_for_target(entry.path, target)?
      assert "cargo" not in pkg.deps and "cargo" not in pkg.mkdeps_host and "cargo" not in pkg.mkdeps_target, entry.name
    }
  }
}

test test_nightly_std_target_checksum_affects_only_that_target [fs, env, error] {
  let root = path.absolute(p".")?
  let nightly = recipe.load_package_for_target(fp"{root}/packages/rust-nightly", types.Aarch64LinuxMusl)?
  let rust_std = nightly.upstream_sources[2]
  let changed_std = {...rust_std, checksums: [{...rust_std.checksums[0], sha256: "changed-aarch64"}, rust_std.checksums[1]]}
  let changed = {...nightly, upstream_sources: [nightly.upstream_sources[0], nightly.upstream_sources[1], changed_std]}
  let arm_key = fingerprint.package_build_input(root, nightly, types.Aarch64LinuxMusl)?
  let x86_key = fingerprint.package_build_input(root, nightly, types.X86_64LinuxMusl)?
  assert fingerprint.package_build_input(root, changed, types.Aarch64LinuxMusl)? != arm_key
  assert fingerprint.package_build_input(root, changed, types.X86_64LinuxMusl)? == x86_key
}

test test_kernel_source_record_and_release_are_shared_by_all_recipes [fs, env, error] {
  let root = path.absolute(p".")?
  let linux_aarch64 = recipe.load_package_for_target(fp"{root}/packages/linux", types.Aarch64LinuxMusl)?
  let linux_x86_64 = recipe.load_package_for_target(fp"{root}/packages/linux", types.X86_64LinuxMusl)?
  let headers_aarch64 = recipe.load_package_for_target(fp"{root}/packages/linux-headers", types.Aarch64LinuxMusl)?
  let headers_x86_64 = recipe.load_package_for_target(fp"{root}/packages/linux-headers", types.X86_64LinuxMusl)?
  let perf_aarch64 = recipe.load_package_for_target(fp"{root}/packages/perf", types.Aarch64LinuxMusl)?
  let perf_x86_64 = recipe.load_package_for_target(fp"{root}/packages/perf", types.X86_64LinuxMusl)?
  let expected_kernel_source = {
    source: "https://cdn.kernel.org/pub/linux/kernel/v7.x/linux-7.2.15.tar.xz",
    kind: "auto",
    architectures: ["all"],
    checksums: [{arch: "all", sha256: "d0f6b1d7324c937ccaeb5c4ca7084bfcf71db2edb3e2d3a31f0ad83a681809ab"}],
  }

  for pkg in [linux_aarch64, linux_x86_64, headers_aarch64, headers_x86_64, perf_aarch64, perf_x86_64] {
    assert pkg.ver == "7.2.15"
    assert json.encode(serialized_source(pkg.upstream_sources[0]))? == json.encode(expected_kernel_source)?
  }

  assert serialized_sources(linux_aarch64)? == serialized_sources(linux_x86_64)?
  assert serialized_sources(headers_aarch64)? == serialized_sources(headers_x86_64)?
  assert serialized_sources(perf_aarch64)? == serialized_sources(perf_x86_64)?

  let source = headers_aarch64.upstream_sources[0]
  let changed_source = {
    ...source,
    checksums: [{...source.checksums[0], sha256: "changed-kernel-source"}],
  }
  let changed_headers = {...headers_aarch64, upstream_sources: [changed_source]}
  let arm_target = types.Aarch64LinuxMusl
  let x86_target = types.X86_64LinuxMusl
  let arm_key = fingerprint.package_build_input(root, headers_aarch64, arm_target)?
  let x86_key = fingerprint.package_build_input(root, headers_x86_64, x86_target)?

  assert fingerprint.package_build_input(root, changed_headers, arm_target)? != arm_key
  assert fingerprint.package_build_input(root, changed_headers, x86_target)? != x86_key
}

test test_every_recipe_source_url_is_fully_interpolated [fs, env, error] {
  let root = path.absolute(p".")?
  for entry in fs.children(fp"{root}/packages")? |> sort-by .name {
    continue unless entry.kind == "dir" and fp"{entry.path}/PKGBUILD.xsh".exists()?
    let pkg = recipe.load_package_for_target(entry.path, types.X86_64LinuxMusl)?
    for source in pkg.upstream_sources {
      assert ! ("{" in source.source.display()), f"{entry.name}: {source.source}"
    }
  }
}
