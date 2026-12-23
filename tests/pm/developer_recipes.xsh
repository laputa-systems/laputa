##! The Developer closure and Workstation tool recipes each consume one pinned release archive per architecture.
use packages.buildlib.PKGBUILD as buildlib_recipe
use packages.e.PKGBUILD as e_recipe
use packages.fastermod.PKGBUILD as fastermod_recipe
use packages.fz.PKGBUILD as fz_recipe
use packages.gh.PKGBUILD as gh_recipe
use packages.git.PKGBUILD as git_recipe
use packages.jaq.PKGBUILD as jaq_recipe
use pm.recipe
use pm.types
use pm.util

proc lock_rows(lock: Path) [fs, error] -> Result[Map[List[Str]]] {
  var rows: Map[List[Str]] = {}

  for line in lock.read_text()?.split("\n") {
    let words = line.words()
    rows[f"{words[0]} {words[1]}"] = words[2..] when words.len() >= 3
  }

  rows
}

test developer_recipes_pin_one_immutable_release_per_architecture [fs, env, error] {
  let root = path.absolute(p".")?
  let producers = [
    {name: "git", prefix: "https://github.com/laputa-systems/git-build/releases/download/release-"},
    {name: "jaq", prefix: "https://github.com/laputa-systems/jaq/releases/download/release-"},
  ]

  for {name, prefix} in producers {
    for arch in ["x86_64", "aarch64"] {
      let target = if arch == "x86_64" { types.X86_64LinuxMusl } else { types.Aarch64LinuxMusl }
      let pkg = recipe.load_package_for_target(fp"{root}/packages/{name}", target)?
      assert pkg.upstream_sources.len() == 1
      let source = pkg.upstream_sources[0]
      let url = util.expand_source(source.source.display(), pkg, arch, arch)
      assert url.starts_with(prefix), url
      assert url.ends_with(f".tar.xz => {name}"), url
      assert "{" not in url and "VERSION" not in url and "ARCH" not in url
      let arches = source.checksums |> map .arch |> collect
      assert arches == ["aarch64", "x86_64"]

      for checksum in source.checksums {
        assert checksum.sha256.byte_len() == 64
      }
    }
  }
}

test rust_nightly_recipe_pins_three_archives_of_one_dist_date_per_architecture [fs, env, error] {
  let root = path.absolute(p".")?

  for arch in ["x86_64", "aarch64"] {
    let target = if arch == "x86_64" { types.X86_64LinuxMusl } else { types.Aarch64LinuxMusl }
    let pkg = recipe.load_package_for_target(fp"{root}/packages/rust-nightly", target)?
    assert pkg.upstream_sources.len() == 3

    for source in pkg.upstream_sources {
      let url = util.expand_source(source.source.display(), pkg, arch, arch)
      assert url.starts_with("https://static.rust-lang.org/dist/2026-11-09/"), url
      assert f"-nightly-{arch}-unknown-linux-musl.tar.xz" in url, url
      assert (source.checksums |> map .arch |> collect) == ["aarch64", "x86_64"]
    }

    var binaries: List[Str] = []

    for entry in pkg.filetree {
      binaries = binaries.push(entry.path.display()) when types.file_kind_text(entry.kind) == "binary"
    }

    assert "usr/lib/rust-nightly/bin/rustc" in binaries
    assert "usr/lib/rust-nightly/bin/cargo" in binaries
  }
}

test buildlib_recipe_pins_the_release_the_host_vm_module_comes_from [fs, env, error] {
  let root = path.absolute(p".")?
  let pkg = recipe.load_package_for_target(fp"{root}/packages/buildlib", types.X86_64LinuxMusl)?
  let source = pkg.upstream_sources[0]
  let url = util.expand_source(source.source.display(), pkg, "x86_64", "x86_64")
  let rows = lock_rows(fp"{root}/ci/vm-module.lock")?
  var archive_url = ""
  var archive_sha256 = ""

  for {key, value} in rows {
    if key.starts_with("archive ") {
      archive_url = key.replace("archive ", with: "")
      archive_sha256 = value[1]
    }
  }

  assert url == f"{archive_url} => buildlib"
  assert source.checksums[0].sha256 == archive_sha256
}

proc stage_release(root: Path, names: List[Str]) [fs, error] -> Result[Path] {
  let release = fp"{root}/release"
  release.mkdir()

  for name in names {
    fp"{release}/{name}".write(f"#!{name}\n")
  }

  release
}

test git_recipe_installs_the_release_under_usr_and_keeps_symlinks [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "git install")?
  let release = fp"{root}/release"
  fp"{release}/bin".mkdir()
  fp"{release}/libexec/git-core".mkdir()
  fp"{release}/bin/git".write("git\n")
  fp"{release}/bin/git-upload-pack".symlink(to: p"git")
  fp"{release}/libexec/git-core/git".symlink(to: p"../../bin/git")
  let dest = fp"{root}/dest"
  git_recipe.install_release(release, dest)
  assert fp"{dest}/usr/bin/git".read_text()? == "git\n"
  assert fp"{dest}/usr/bin/git-upload-pack".readlink()? == p"git"
  assert fp"{dest}/usr/libexec/git-core/git".readlink()? == p"../../bin/git"
}

test git_recipe_refuses_a_release_without_the_git_executable [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "git refuse")?
  let release = stage_release(root, ["README"])?
  assert git_recipe.install_release(release, fp"{root}/dest") is Err(_)
}

test jaq_recipe_installs_the_release_executable_for_its_architecture [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "jaq install")?
  let release = stage_release(root, ["jaq-x86_64-unknown-linux-musl"])?
  let dest = fp"{root}/dest"
  jaq_recipe.install_release(release, "x86_64", dest)
  assert fp"{dest}/usr/bin/jaq".read_text()? == "#!jaq-x86_64-unknown-linux-musl\n"
  assert fp"{dest}/usr/bin/jaq".metadata()?.mode.bit_and(0o777) == 0o755
  assert jaq_recipe.install_release(release, "aarch64", fp"{root}/other") is Err(_)
}

test workstation_tool_recipes_pin_the_release_and_its_license_at_one_commit [fs, env, error] {
  let root = path.absolute(p".")?
  let tools = [
    {name: "e", owner: "laputa-systems", licenses: ["LICENSE"]},
    {name: "fastermod", owner: "laputa-systems", licenses: ["LICENSE", "LICENSE-APACHE"]},
    {name: "fz", owner: "laputa-systems", licenses: ["LICENSE"]},
    {name: "gh", owner: "joshuarli", licenses: ["LICENSE"]},
  ]

  for {name, owner, licenses} in tools {
    for arch in ["x86_64", "aarch64"] {
      let target = if arch == "x86_64" { types.X86_64LinuxMusl } else { types.Aarch64LinuxMusl }
      let pkg = recipe.load_package_for_target(fp"{root}/packages/{name}", target)?
      let urls = [util.expand_source(source.source.display(), pkg, arch, arch) for source in pkg.upstream_sources]
      let prefix = f"https://github.com/{owner}/{name}/releases/download/release-"
      assert urls[0].starts_with(prefix), urls[0]
      assert urls[0].ends_with(f".tar.xz => {name}"), urls[0]
      let commit = urls[0].replace(prefix, with: "").split("/")[0]
      assert commit.byte_len() == 40, commit
      assert urls[1..] == [f"https://raw.githubusercontent.com/{owner}/{name}/{commit}/{license} => licenses" for license in licenses]
      assert (pkg.upstream_sources[0].checksums |> map .arch |> collect) == ["aarch64", "x86_64"]
    }
  }
}

proc require_installed_tool(dest: Path, name: Str, member: Str, licenses: List[Str]) [fs, error] {
  assert fp"{dest}/usr/bin/{name}".read_text()? == f"#!{member}\n"
  assert fp"{dest}/usr/bin/{name}".metadata()?.mode.bit_and(0o777) == 0o755
  for license in licenses {
    assert fp"{dest}/usr/share/licenses/{name}/{license}".read_text()? == f"#!{license}\n"
  }
}

test workstation_tool_recipes_install_an_executable_and_the_license_text [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "tools install")?
  let static = "x86_64-unknown-linux-musl-static"
  let release = stage_release(root, [f"e-{static}", f"fastermod-{static}", f"fz-{static}", "gh-x86_64-unknown-linux-musl", "LICENSE", "LICENSE-APACHE"])?
  fp"{release}/e-{static}".chmod(0o644)
  let dest = fp"{root}/dest"
  e_recipe.install_release(release, release, "x86_64", dest)
  fastermod_recipe.install_release(release, release, "x86_64", dest)
  fz_recipe.install_release(release, release, "x86_64", dest)
  gh_recipe.install_release(release, release, "x86_64", dest)
  require_installed_tool(dest, "e", f"e-{static}", ["LICENSE"])
  require_installed_tool(dest, "fastermod", f"fastermod-{static}", ["LICENSE", "LICENSE-APACHE"])
  require_installed_tool(dest, "fz", f"fz-{static}", ["LICENSE"])
  require_installed_tool(dest, "gh", "gh-x86_64-unknown-linux-musl", ["LICENSE"])

  let other = fp"{root}/other"
  assert e_recipe.install_release(release, release, "aarch64", other) is Err(_)
  assert fastermod_recipe.install_release(release, release, "aarch64", other) is Err(_)
  assert fz_recipe.install_release(release, release, "aarch64", other) is Err(_)
  assert gh_recipe.install_release(release, release, "aarch64", other) is Err(_)
}

test buildlib_recipe_installs_the_modules_and_refuses_a_release_without_vm [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "buildlib install")?
  let release = stage_release(root, ["buildlib.xsh", "vm.xsh", "install.xsh"])?
  let dest = fp"{root}/dest"
  buildlib_recipe.install_release(release, dest)

  for name in ["buildlib.xsh", "vm.xsh", "install.xsh"] {
    assert fp"{dest}/usr/lib/buildlib/{name}".read_text()? == f"#!{name}\n"
  }

  fp"{release}/vm.xsh".remove()
  assert buildlib_recipe.install_release(release, fp"{root}/other") is Err(_)
}
