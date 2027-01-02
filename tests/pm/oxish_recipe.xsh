##! The oxish, oxish-client and oxish-keygen recipes split the executables of one pinned ssh-build release archive between them.
use packages.oxish-client.PKGBUILD as client_recipe
use packages.oxish-keygen.PKGBUILD as keygen_recipe
use packages.oxish.PKGBUILD as oxish_recipe
use pm.recipe
use pm.types
use pm.util

const executables = ["oxish", "oxish-keygen", "oxish-scp", "oxish-server", "oxish-session", "oxish-sftp"]
const documents = ["LICENSE-APACHE", "LICENSE-MIT", "THIRD-PARTY.md", "provenance.json"]

proc stage_release(root: Path, omit: Str) -> Result[Path] {
  let release = fp"{root}/release"

  for tool in executables {
    if f"bin/{tool}" != omit {
      fp"{release}/bin/{tool}".parent.mkdir()
      fp"{release}/bin/{tool}".write(bytes.from_text(f"#!{tool}\n"))
    }
  }

  for document in documents {
    if document != omit {
      fp"{release}/{document}".parent.mkdir()
      fp"{release}/{document}".write(bytes.from_text(f"{document}\n"))
    }
  }

  release
}

test the_oxish_recipes_pin_one_release_archive_per_architecture [fs, env, error] {
  let root = path.absolute(p".")?
  assert client_recipe.upstream_sources == [oxish_recipe.upstream_sources[0]]
  assert client_recipe.ver == oxish_recipe.ver
  assert keygen_recipe.upstream_sources == client_recipe.upstream_sources
  assert keygen_recipe.ver == oxish_recipe.ver

  for arch in ["x86_64", "aarch64"] {
    let target = if arch == "x86_64" { types.X86_64LinuxMusl } else { types.Aarch64LinuxMusl }
    let pkg = recipe.load_package_for_target(fp"{root}/packages/oxish", target)?
    let release_source = pkg.upstream_sources[0]
    let url = util.expand_source(release_source.source.display(), pkg, arch, arch)
    assert url.starts_with("https://github.com/laputa-systems/ssh-build/releases/download/release-")
    assert url.ends_with(f"/oxish-{pkg.ver}-{arch}-unknown-linux-musl.tar.xz => oxish")
    assert "{" not in url and "VERSION" not in url and "ARCH" not in url
    let arches = release_source.checksums |> map .arch |> collect
    assert arches == ["aarch64", "x86_64"]

    for checksum in release_source.checksums {
      assert checksum.sha256.byte_len() == 64
    }

    for source in pkg.upstream_sources[1..] {
      assert source.checksums |> all .sha256 == "SKIP"
    }
  }
}

test oxish_recipe_installs_the_release_executables_and_service_modules [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "oxish install")?
  let release = stage_release(root, "")?
  let dest = fp"{root}/dest"
  oxish_recipe.install_release(release, p"packages/oxish", dest)

  let installed_tools = [entry.name for entry in fs.children(fp"{dest}/usr/bin")?] |> sort
  assert installed_tools == ["oxish-server", "oxish-session"]

  for tool in installed_tools {
    let installed = fp"{dest}/usr/bin/{tool}"
    assert installed.read_text()? == f"#!{tool}\n"
    assert installed.metadata()?.mode.bit_and(0o777) == 0o755
  }

  for document in documents {
    assert fp"{dest}/usr/share/oxish/{document}".read_text()? == f"{document}\n"
  }

  assert fp"{dest}/usr/lib/xinit/services/oxish.xsh".read_bytes()? == p"packages/oxish/service.xsh".read_bytes()?
  assert fp"{dest}/usr/lib/xinit/services/oxish-hostkey.xsh".read_bytes()? == p"packages/oxish/hostkey.xsh".read_bytes()?

  let declared = oxish_recipe.filetree |> map .path |> map .display() |> collect

  for entry in declared {
    assert fp"{dest}/{entry}".exists()?, f"declared but not installed: {entry}"
  }
}

test oxish_client_recipe_installs_the_clients_as_ssh_scp_and_sftp_without_the_server [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "oxish client install")?
  let release = stage_release(root, "")?
  let dest = fp"{root}/dest"
  client_recipe.install_release(release, dest)
  assert fp"{dest}/usr/bin/ssh".read_text()? == "#!oxish\n"
  assert fp"{dest}/usr/bin/ssh".metadata()?.mode.bit_and(0o777) == 0o755

  let installed = [file.path.relative_to(dest).display() for file in fs.walk(dest)? if file.kind == "file"] |> sort
  assert installed == ([entry.path.display() for entry in client_recipe.filetree] |> sort), installed.join(" ")

  for omit in ["bin/oxish", "bin/oxish-scp", "THIRD-PARTY.md"] {
    let partial = stage_release(fp"{root}/{omit.replace("/", with: "-")}", omit)?
    assert client_recipe.install_release(partial, fp"{root}/other") is Err(_)
  }
}

test the_server_and_the_client_each_bring_the_generator_and_not_each_other [fs, env, error] {
  let root = path.absolute(p".")?
  for target in [types.X86_64LinuxMusl, types.Aarch64LinuxMusl] {
    let server = recipe.load_package_for_target(fp"{root}/packages/oxish", target)?
    let client = recipe.load_package_for_target(fp"{root}/packages/oxish-client", target)?
    assert "oxish-keygen" in server.runtime_only_deps and "oxish-client" not in server.runtime_only_deps
    assert "oxish-keygen" in client.runtime_only_deps and "oxish" not in client.runtime_only_deps
  }
  let owners = [entry.path for recipe_files in [oxish_recipe.filetree, client_recipe.filetree, keygen_recipe.filetree] for entry in recipe_files if entry.path == p"usr/bin/oxish-keygen"]
  assert owners.len() == 1
}

test oxish_recipe_refuses_a_release_missing_an_executable_or_document [fs, error] { |ctx|
  for omit in ["bin/oxish-server", "bin/oxish-session", "provenance.json"] {
    let root = test.temp_dir(ctx, name: f"oxish missing {omit.replace("/", with: "-")}")?
    let release = stage_release(root, omit)?
    assert oxish_recipe.install_release(release, p"packages/oxish", fp"{root}/dest") is Err(_)
  }
}
