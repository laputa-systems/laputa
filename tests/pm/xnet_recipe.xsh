##! The xnet recipe pins the xnet sources, the XSH runtime they need and the adapter release for both architectures, and installs them with the xinit service module.
use packages.xnet.PKGBUILD as xnet_recipe
use pm.recipe
use pm.types
use pm.util
use pm.util as pm_util

const sha256_length = 64

const xsh_release = "release-34d13701b43f9850420efc98e68b0f87bec74565"

proc stage_tree(dir: Path, arch: Str, omit: Str) {
  if omit != "xsh" {
    fp"{dir}/xsh".mkdir()
    fp"{dir}/xsh/xsh-{xsh_release}-{arch}-linux-musl".write("#!/bin/xsh\n", mode: 0o755)
  }
  if omit != "adapter" {
    fp"{dir}/adapter".mkdir()
    fp"{dir}/adapter/xnet-adapter-{arch}-linux-musl".write("adapter\n", mode: 0o755)
  }
  if omit != "service.xsh" {
    fs.install(p"packages/xnet/service.xsh", fp"{dir}/service.xsh", 0o644, overwrite: true)
  }
  if omit != "xnet/src" {
    fp"{dir}/xnet/src/node".mkdir(parents: true)
    fp"{dir}/xnet/src/node/daemon.xsh".write("##! daemon\n")
  }
}

test the_xnet_recipe_pins_every_source_for_both_architectures [fs, env, error] {
  let root = path.absolute(p".")?

  for arch in ["x86_64", "aarch64"] {
    let target = if arch == "x86_64" { types.X86_64LinuxMusl } else { types.Aarch64LinuxMusl }
    let pkg = recipe.load_package_for_target(fp"{root}/packages/xnet", target)?
    assert pkg.name == "xnet"
    assert pkg.deps.is_empty() and pkg.mkdeps_host.is_empty()
    assert pkg.runtime_only_deps == ["xinit"]

    let urls = [pm_util.expand_source(source.source.display(), pkg, arch, arch) for source in pkg.upstream_sources]
    assert urls.len() == 4
    assert urls[0].starts_with("https://github.com/laputa-systems/xnet/archive/") and urls[0].ends_with(".tar.gz => xnet")
    assert urls[1].starts_with("https://github.com/laputa-systems/xsh/releases/download/release-")
    assert "/xsh-release-" in urls[1] and urls[1].ends_with(f"-{arch}-linux-musl => xsh")
    assert urls[2].starts_with("https://github.com/laputa-systems/xnet/releases/download/")
    assert urls[2].ends_with(f"/xnet-adapter-{arch}-linux-musl => adapter")
    for url in urls {
      assert "ARCH" not in url and "VERSION" not in url and "{" not in url, url
    }

    let archive_checksum = pkg.upstream_sources[0].checksums
    assert archive_checksum.len() == 1 and archive_checksum[0].arch == "all"
    assert archive_checksum[0].sha256.byte_len() == sha256_length, urls[0]

    for index in [1, 2] {
      let checksum = pkg.upstream_sources[index].checksums |> where .arch == arch |> collect
      assert checksum.len() == 1, urls[index]
      assert checksum[0].sha256.byte_len() == sha256_length, urls[index]
    }

    assert pkg.upstream_sources[3].checksums |> all .sha256 == "SKIP"
  }
}

test xnet_recipe_installs_the_runtime_adapter_sources_and_service [fs, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "xnet install")?
  let arch = pm_util.target_arch()?
  let staged = fp"{root}/cwd"
  staged.mkdir()
  stage_tree(staged, arch, "")
  let dest = fp"{root}/dest"

  cd (staged) {
    xnet_recipe.build(dest)
  }

  assert fp"{dest}/usr/lib/xnet/bin/xsh".read_text()? == "#!/bin/xsh\n"
  assert fp"{dest}/usr/lib/xnet/bin/xsh".metadata()?.mode.bit_and(0o777) == 0o755
  assert fp"{dest}/usr/lib/xnet/bin/xnet-adapter".metadata()?.mode.bit_and(0o777) == 0o755
  assert fp"{dest}/usr/lib/xnet/src/node/daemon.xsh".read_text()? == "##! daemon\n"
  assert fp"{dest}/usr/lib/xinit/services/xnet.xsh".read_bytes()? == p"packages/xnet/service.xsh".read_bytes()?
  assert fp"{dest}/etc/xnet".metadata()?.kind == "dir"
  assert fp"{dest}/var/lib/xnet".metadata()?.kind == "dir"
  assert fp"{dest}/var/lib/xnet".metadata()?.mode.bit_and(0o777) == 0o700

  for entry in xnet_recipe.filetree {
    assert fp"{dest}/{entry.path}".exists()?, f"declared but not installed: {entry.path}"
  }

  for missing in ["xsh", "adapter", "xnet/src", "service.xsh"] {
    let broken = fp"{root}/broken-{missing.replace("/", with: "-")}"
    broken.mkdir()
    stage_tree(broken, arch, missing)
    cd (broken) {
      match xnet_recipe.build(fp"{root}/other-dest") {
        Ok(_) => test.fail(f"build accepted a staged tree missing {missing}")
        Err(_) => {}
      }
    }
  }
}
