##! Verify the two target pins and the service installation on the shared XSH runtime.
use packages.xnet.PKGBUILD as xnet_recipe
use pm.recipe
use pm.types
use pm.util as pm_util

const sha256_length = 64

proc stage_tree(dir: Path, arch: Str, omit: Str) {
  if omit != "adapter" {
    fp"{dir}/adapter".mkdir()
    fp"{dir}/adapter/xnet-adapter-{arch}-linux-musl".write("adapter\n", mode: 0o755)
  }
  for file in ["service.xsh", "LICENSE", "THIRD-PARTY.txt"] {
    if omit != file {
      fs.install(fp"packages/xnet/{file}", fp"{dir}/{file}", 0o644, overwrite: true)
    }
  }
  if omit != "xnet/src" {
    fp"{dir}/xnet/src/node".mkdir()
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
    assert pkg.runtime_only_deps == ["xinit", "xsh", "crabtables", "laputa-net"]
    assert pkg.proof_deps == ["xsh", "llvm-toolchain"]

    let urls = [pm_util.expand_source(source.source.display(), pkg, arch, arch) for source in pkg.upstream_sources]
    assert urls.len() == 5
    assert urls[3] == "LICENSE" and urls[4] == "THIRD-PARTY.txt"
    assert urls[0].starts_with("https://github.com/laputa-systems/xnet/archive/") and urls[0].ends_with(".tar.gz => xnet")
    assert urls[1].starts_with("https://github.com/laputa-systems/xnet/releases/download/")
    assert urls[1].ends_with(f"/xnet-adapter-{arch}-linux-musl => adapter")
    for url in urls {
      assert "ARCH" not in url and "VERSION" not in url and "{" not in url, url
    }

    let archive_checksum = pkg.upstream_sources[0].checksums
    assert archive_checksum.len() == 1 and archive_checksum[0].arch == "all"
    assert archive_checksum[0].sha256.byte_len() == sha256_length, urls[0]

    let checksum = pkg.upstream_sources[1].checksums |> where .arch == arch |> collect
    assert checksum.len() == 1, urls[1]
    assert checksum[0].sha256.byte_len() == sha256_length, urls[1]

    assert pkg.upstream_sources[2].checksums |> all .sha256 == "SKIP"
  }
}

test xnet_proof_rejects_changed_license_and_adapter_notices [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "xnet notices")?
  let metadata = fp"{root}/var/lib/xsh-pm/packages/xnet"
  metadata.mkdir()
  json.write(fp"{metadata}/metadata.json", {deps: []})
  let licenses = fp"{root}/usr/share/licenses/xnet"
  licenses.mkdir()
  let xsh = process.which("xsh")?
  for file in ["LICENSE", "THIRD-PARTY.txt"] {
    fs.install(fp"packages/xnet/{file}", fp"{licenses}/{file}", 0o644)
  }
  for item in [{file: "LICENSE", expected: "wrong Xnet license"}, {file: "THIRD-PARTY.txt", expected: "wrong adapter notices"}] {
    let installed = fp"{licenses}/{item.file}"
    installed.write("changed")
    let stderr = fp"{root}/error-{item.file}"
    let command = process.command_argv(xsh, [xsh, p"packages/xnet/proof.xsh", "--", root], stderr:)
    assert ! process.run(command)?.ok
    assert item.expected in stderr.read_text()?, stderr.read_text()?
    fs.install(fp"packages/xnet/{item.file}", installed, 0o644, overwrite: true)
  }
}

test xnet_recipe_installs_adapter_sources_and_service_without_a_private_runtime [fs, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "xnet install")?
  let arch = pm_util.target_arch()?
  let staged = fp"{root}/cwd"
  staged.mkdir()
  stage_tree(staged, arch, "")
  let dest = fp"{root}/dest"

  cd (staged) {
    xnet_recipe.build(dest)
  }

  assert ! fp"{dest}/usr/lib/xnet/bin/xsh".exists()?
  assert ! fp"{dest}/usr/bin/xsh".exists()?
  assert fp"{dest}/usr/lib/xnet/bin/xnet-adapter".metadata()?.mode.bit_and(0o777) == 0o755
  assert fp"{dest}/usr/lib/xnet/src/node/daemon.xsh".read_text()? == "##! daemon\n"
  assert fp"{dest}/usr/lib/xinit/services/xnet.xsh".read_bytes()? == p"packages/xnet/service.xsh".read_bytes()?
  assert fp"{dest}/etc/xnet".is_dir()?
  assert fp"{dest}/var/lib/xnet".is_dir()?
  assert fp"{dest}/var/lib/xnet".metadata()?.mode.bit_and(0o777) == 0o700

  for entry in xnet_recipe.filetree {
    assert fp"{dest}/{entry.path}".exists()?, f"declared but not installed: {entry.path}"
  }

  for file in ["LICENSE", "THIRD-PARTY.txt"] {
    assert fp"{dest}/usr/share/licenses/xnet/{file}".read_bytes()? == fp"packages/xnet/{file}".read_bytes()?
  }

  for missing in ["adapter", "xnet/src", "service.xsh", "LICENSE", "THIRD-PARTY.txt"] {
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
