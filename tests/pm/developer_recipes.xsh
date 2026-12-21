##! The Developer closure recipes each consume one pinned release archive per architecture.
use packages.buildlib.PKGBUILD as buildlib_recipe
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

test gzip_recipe_builds_the_checksummed_gnu_release_without_an_interpreter [fs, env, error] {
  let root = path.absolute(p".")?

  for arch in ["x86_64", "aarch64"] {
    let target = if arch == "x86_64" { types.X86_64LinuxMusl } else { types.Aarch64LinuxMusl }
    let pkg = recipe.load_package_for_target(fp"{root}/packages/gzip", target)?
    assert pkg.upstream_sources.len() == 1
    let source = pkg.upstream_sources[0]
    let url = util.expand_source(source.source.display(), pkg, arch, arch)
    assert url == "https://ftp.gnu.org/gnu/gzip/gzip-1.15.tar.xz", url
    assert source.checksums.len() == 1
    assert source.checksums[0].sha256.byte_len() == 64
    assert pkg.mkdeps_host == ["llvm-toolchain"]
  }
}

test epsh_recipe_builds_the_pinned_ish_commit_with_its_locked_crates_and_the_nightly_toolchain [fs, env, error] {
  let root = path.absolute(p".")?
  let commit = "b8e76110fe3a076bdf8108b04e36c48454badd65"

  for arch in ["x86_64", "aarch64"] {
    let target = if arch == "x86_64" { types.X86_64LinuxMusl } else { types.Aarch64LinuxMusl }
    let pkg = recipe.load_package_for_target(fp"{root}/packages/epsh", target)?
    assert pkg.upstream_sources.len() == 2
    let archive = pkg.upstream_sources[0]
    assert util.expand_source(archive.source.display(), pkg, arch, arch) == f"https://github.com/joshuarli/ish/archive/{commit}.tar.gz"
    let lock = pkg.upstream_sources[1]
    assert util.expand_source(lock.source.display(), pkg, arch, arch).starts_with(f"https://raw.githubusercontent.com/joshuarli/ish/{commit}/Cargo.lock")

    for source in pkg.upstream_sources {
      assert source.checksums.len() == 1
      assert source.checksums[0].sha256.byte_len() == 64
    }

    assert pkg.mkdeps_host == ["rust-nightly", "llvm-toolchain"]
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
