##! Behavior coverage for the local XSH seed and the content-keyed Laputa images.
use pm.fingerprint as pm_fingerprint
use pm.plan_json as pm_plan_json
use pm.recipe as pm_recipe
use pm.types as pm_types
use seed.images
use seed.world
use seed.xsh_seed

test test_seed_arch_names_each_tool_target [error] {
  let arm = xsh_seed.xsh_seed_arch("aarch64")?
  assert arm.triple == "aarch64-unknown-linux-musl"
  assert arm.docker_platform == "linux/arm64"
  let amd = xsh_seed.xsh_seed_arch("x86_64")?
  assert amd.triple == "x86_64-unknown-linux-musl"
  assert amd.docker_platform == "linux/amd64"

  match xsh_seed.xsh_seed_arch("riscv64") {
    Ok(_) => assert false
    Err(_) => {}
  }
}

test test_locked_xsh_commit_reads_the_pin_from_the_inputs_lock [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "locked xsh")?
  let commit = "0123456789abcdef0123456789abcdef01234567"
  fp"{root}/infra/asterinas".mkdir(true)
  fp"{root}/infra/asterinas/inputs.lock".write(f"# pins\nXSH_REPOSITORY=https://example.test/xsh.git\nXSH_COMMIT={commit}\n")
  assert xsh_seed.locked_xsh_commit(root)? == commit

  fp"{root}/infra/asterinas/inputs.lock".write("XSH_COMMIT=abc\n")
  assert xsh_seed.locked_xsh_commit(root) is Err(_)

  let repository = xsh_seed.locked_xsh_commit(path.absolute(p".")?)?
  assert repository.byte_len() == 40
}

test test_locked_inputs_refuse_what_a_shell_would_interpret [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "locked syntax")?
  let lock = fp"{root}/infra/asterinas/inputs.lock"
  let commit = "0123456789abcdef0123456789abcdef01234567"
  fp"{root}/infra/asterinas".mkdir(true)
  lock.write(f"A=1\nXSH_COMMIT=0000000000000000000000000000000000000000\nXSH_COMMIT={commit}\n")
  assert xsh_seed.locked_input(root, "XSH_COMMIT")? == commit
  assert xsh_seed.locked_input(root, "ABSENT") is Err(_)

  for line in [f"export XSH_COMMIT={commit}", f"XSH_COMMIT=\"{commit}\"", f"XSH_COMMIT='{commit}'", f"XSH_COMMIT={commit} # pinned", "XSH_COMMIT=$OTHER", "XSH_COMMIT=`id`", f"XSH_COMMIT={commit};true", "xsh_commit=abc"] {
    lock.write(f"{line}\n")
    assert xsh_seed.locked_input(root, "XSH_COMMIT") is Err(_), f"accepted: {line}"
  }
}

test test_the_seed_target_repair_only_removes_a_dangling_link [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "seed target")?
  let target = fp"{root}/target"
  xsh_seed.xsh_seed_clear_dangling_target(target)?
  assert !target.exists()?

  target.symlink(to: fp"{root}/missing")?
  xsh_seed.xsh_seed_clear_dangling_target(target)?
  let remains = target.is_symlink() ?? false
  assert !remains

  fp"{root}/real".mkdir()?
  target.symlink(to: fp"{root}/real")?
  xsh_seed.xsh_seed_clear_dangling_target(target)?
  assert target.is_symlink()?
  target.remove()?
  target.mkdir()?
  xsh_seed.xsh_seed_clear_dangling_target(target)?
  assert target.is_dir()?
}

test test_developer_revisions_are_refs_or_commit_ids_only [error] {
  for revision in ["HEAD", "master", "feat/sh1-no-bash", "v1.2.3", "50bcdcc51ee65cb8fbb4c5edc61b4c97367a336a"] {
    assert xsh_seed.developer_revision(revision)? == revision
  }

  for revision in ["", "-x", "a b", "a..b", "a;b", "x\ny", "a=b", "topic/", "name.lock", "$(id)", "a\\b"] {
    assert xsh_seed.developer_revision(revision) is Err(_), f"accepted: {revision}"
  }
}

test test_seed_build_is_an_offline_static_release_build_in_xsh_test [error] {
  let value = xsh_seed.xsh_seed_arch("aarch64")?
  let argv = xsh_seed.xsh_seed_cargo_build_argv(p"docker", "xsh-test:0123456789abcdef", p"/work/laputa", p"/work/xsh", value, 4)?
  assert "xsh-test:0123456789abcdef" in argv
  assert "--network" in argv and "none" in argv
  assert "--locked" in argv and "--offline" in argv and "--release" in argv
  assert ! ("--profile" in argv)
  assert ! (argv |> any "dist" in .)
  assert "CARGO_PROFILE_RELEASE_INCREMENTAL=true" in argv
  assert "aarch64-unknown-linux-musl" in argv
  assert "type=bind,src=/work/xsh,dst=/work,readonly" in argv
  assert "type=bind,src=/work/laputa/.out/xsh-target,dst=/target" in argv
  assert "type=bind,src=/work/laputa/.cache/cargo/registry,dst=/root/.cargo/registry" in argv
  assert "type=bind,src=/work/laputa/.cache/cargo/git,dst=/root/.cargo/git" in argv
  let rustflags = argv |> where .starts_with("CARGO_TARGET_AARCH64_UNKNOWN_LINUX_MUSL_RUSTFLAGS=")
  assert rustflags.len() == 1
  assert "+crt-static" in rustflags[0]
  assert "__isoc23_sscanf=sscanf" in rustflags[0]
  let programs = [argv[index + 1] for index in range(argv.len()) if argv[index] == "--bin"]
  assert programs == ["xsh"], "xshi is a link to xsh, not a program of its own"
  assert "xsht/native-tests" not in argv.join(" ")

  let test_tool = xsh_seed.xsh_seed_cargo_test_tool_argv(p"docker", "xsh-test:0123456789abcdef", p"/work/laputa", p"/work/xsh", value, 4)?
  assert "-p" in test_tool and "xsht" in test_tool
  assert "xsht/native-tests" in test_tool
}

test test_seed_fetch_retains_cargo_git_checkouts [error] {
  let value = xsh_seed.xsh_seed_arch("x86_64")?
  let argv = xsh_seed.xsh_seed_cargo_fetch_argv(p"docker", "xsh-test:0123456789abcdef", p"/work/laputa", p"/work/xsh", value)
  assert "type=bind,src=/work/laputa/.cache/cargo/registry,dst=/root/.cargo/registry" in argv
  assert "type=bind,src=/work/laputa/.cache/cargo/git,dst=/root/.cargo/git" in argv
}

test test_seed_rejects_registry_cache_after_cargo_source_changes [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "seed-registry-source")?
  let xsh_root = fp"{root}/xsh"
  fp"{xsh_root}/core".mkdir()
  fp"{xsh_root}/.cargo".mkdir()
  fp"{xsh_root}/Cargo.lock".write("locked dependencies")
  fp"{xsh_root}/Dockerfile.test".write("image")
  let init = process.run(process.command_argv(p"git", ["git", "init", "-q", xsh_root], root))?
  assert init.ok
  let commit = process.run(process.command_argv(p"git", ["git", "-C", xsh_root, "-c", "user.name=Seed test", "-c", "user.email=seed@example.invalid", "commit", "-q", "--allow-empty", "-m", "fixture"], root))?
  assert commit.ok
  let revision = (run.text git -C $xsh_root rev-parse HEAD).trim()
  fp"{root}/infra/asterinas".mkdir()
  fp"{root}/infra/asterinas/inputs.lock".write(f"XSH_COMMIT={revision}\n")
  let config = fp"{xsh_root}/.cargo/config.toml"
  config.write("first source")
  let arch = xsh_seed.xsh_seed_arch("x86_64")?
  let noop = process.which("true")?
  xsh_seed.xsh_seed_fetch(noop, root, xsh_root, arch)
  config.write("different source")

  match xsh_seed.xsh_seed_build(noop, root, xsh_root, arch, 1) {
    Ok(_) => test.fail("a cache for a different Cargo source was accepted")
    Err(problem) => assert "cached crate registry" in problem.message
  }
}

test test_seed_check_names_the_inputs_a_build_without_network_would_miss [fs, process, env, error] { |ctx|
  let checkout = path.absolute(p".")?
  let root = image_fixture(ctx)?
  let value = xsh_seed.xsh_seed_arch("aarch64")?
  let key = images.package_tools_key(root, value)?
  let lock = fp"{root}/seed/images.lock"
  lock.write(lock.read_text()?.replace("}", with: f""","package_key_aarch64":"{key}","package_digest_aarch64":"sha256:{key}"}}"""))
  fp"{root}/pm.xsh".write("")
  let xsh_root = fp"{root}/xsh"
  fp"{xsh_root}/core".mkdir()
  fp"{xsh_root}/.cargo".mkdir()
  fp"{xsh_root}/Cargo.lock".write("locked dependencies")
  fp"{xsh_root}/.cargo/config.toml".write("source")
  fp"{xsh_root}/Dockerfile.test".write("image")
  # Knows the images listed in `images`, and fails the test on anything but an inspection.
  let docker = fp"{root}/docker"
  docker.write(f"#!/bin/sh\n[ \"$1 $2\" = 'image inspect' ] || {{ echo \"$*\" >> '{root}/calls'; exit 2; }}\ngrep -qxF -- \"$3\" '{root}/images'\n")
  docker.chmod(0o755)
  let known = fp"{root}/images"
  known.write("")
  let tags = [xsh_seed.xsh_seed_build_image(xsh_root)?, images.host_tools_tag(root, value)?, images.package_tools_image(root, value)?]
  let xsh = process.which("xsh")?
  let argv = [xsh.display(), f"{checkout}/seed/seed.xsh", "--", "check", "--arch", "aarch64", "--xsh-root", xsh_root.display()]

  cd (root) {
    let empty = run.capture --text DOCKER=$docker XSH_MODULE_PATH=$checkout @argv
    assert ! empty.status.ok
    assert "missing XSH crates: the cached crate registry does not match" in empty.stdout, empty.stderr
    for tag in tags { assert f"missing Docker image {tag}" in empty.stdout }
    assert "4 seed input(s) are missing; run `make fetch`" in empty.stderr

    let native = run.capture --text DOCKER=/nonexistent XSH_MODULE_PATH=$checkout @argv --native
    assert "1 seed input(s) are missing" in native.stderr

    known.write(tags.join("\n") + "\n")
    xsh_seed.xsh_seed_cargo_home(root).mkdir()
    xsh_seed.xsh_seed_record_registry(root, xsh_root)
    let complete = run.capture --text DOCKER=$docker XSH_MODULE_PATH=$checkout @argv
    assert complete.status.ok, complete.stderr
    assert "every input is stored" in complete.stdout
  }

  assert ! fp"{root}/calls".exists()?
}

test test_seed_build_image_names_the_xsh_root_dockerfile [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "seed-build-image")?
  fp"{root}/current".mkdir()
  fp"{root}/pinned".mkdir()
  fp"{root}/current/Dockerfile.test".write("RUN rustup toolchain install nightly-2026-11-09\n")
  fp"{root}/pinned/Dockerfile.test".write("RUN rustup toolchain install nightly-2026-09-15\n")
  let current = xsh_seed.xsh_seed_build_image(fp"{root}/current")?
  let pinned = xsh_seed.xsh_seed_build_image(fp"{root}/pinned")?
  let digest = hash.sha256(fp"{root}/current/Dockerfile.test")?.hex()

  assert current == f"xsh-test:{digest[..16]}"
  assert current != pinned
}

test test_seed_core_layout_matches_xsh_release_packaging [error] {
  assert xsh_seed.xsh_seed_core_install_path(p"ls.xsh") == p"core/ls"
  assert xsh_seed.xsh_seed_core_install_path(p"system-report.xsh") == p"core/system-report"
  assert xsh_seed.xsh_seed_core_install_path(p"lib/auth.xsh") == p"core/lib/auth.xsh"
}

proc lock_xsh(root: Path, commit: Str) [fs, error] {
  fp"{root}/infra/asterinas".mkdir()
  fp"{root}/infra/asterinas/inputs.lock".write(f"XSH_COMMIT={commit}\n")
}

proc write_seed(ctx: TestContext, arch = "aarch64", triple = "aarch64-unknown-linux-musl", features = "xsh/net xsh/ssh xsh/tools xsht/native-tests") -> Result[Path] {
  let root = test.temp_dir(ctx, name: "seed-root")?
  let locked = "0123456789abcdef0123456789abcdef01234567"
  lock_xsh(root, locked)
  let seed = xsh_seed.xsh_seed_dir(root, "aarch64")
  fp"{seed}/core".mkdir()
  var files: Map[Str] = {}

  for name in ["xsh", "xsht", "core.tar.xz"] {
    fp"{seed}/{name}".write(f"{name} bytes\n")
    files[name] = hash.sha256(fp"{seed}/{name}")?.hex()
  }
  fp"{seed}/xshi".symlink(to: p"xsh")

  json.write(xsh_seed.xsh_seed_manifest_path(root, "aarch64"), {format: "laputa-xsh-seed-3", arch, triple, features, xsh_locked: locked, files})
  root
}

test test_seed_smoke_requires_the_packaged_applets [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "mounted applets")?
  fp"{root}/core".mkdir()
  let command = fp"{root}/core/cat"
  command.write("original", mode: 0o755)
  archive.create(fp"{root}/core.tar.xz", root, [p"core/cat"], .Tar, compression: .Xz)
  xsh_seed.verify_mounted_core(root)
  let core = fp"{root}/core"
  let access = core.metadata()?.mode % 512
  core.chmod(if access == 0o700 { 0o755 } else { 0o700 })
  assert xsh_seed.verify_mounted_core(root) is Err(_)
  core.chmod(access)
  xsh_seed.verify_mounted_core(root)
  command.chmod(0o644)
  assert xsh_seed.verify_mounted_core(root) is Err(_)
  command.chmod(0o755)
  command.write("stale", mode: 0o755)
  assert xsh_seed.verify_mounted_core(root) is Err(_)
  command.write("original", mode: 0o755)
  xsh_seed.verify_mounted_core(root)
  fp"{root}/core/.extra".write("unexpected")
  assert xsh_seed.verify_mounted_core(root) is Err(_)
  fp"{root}/core/.extra".remove()
  command.remove()
  assert xsh_seed.verify_mounted_core(root) is Err(_)
  command.symlink(to: p"other")
  assert xsh_seed.verify_mounted_core(root) is Err(_)
}

test test_seed_require_accepts_a_seed_matching_its_manifest [fs, error] { |ctx|
  let root = write_seed(ctx)?
  assert xsh_seed.xsh_seed_require(root, "aarch64")? == xsh_seed.xsh_seed_dir(root, "aarch64")
}

test test_seed_require_rejects_another_architecture [fs, error] { |ctx|
  let root = write_seed(ctx, arch: "x86_64")?
  assert xsh_seed.xsh_seed_require(root, "aarch64") is Err(_)
}

test test_seed_require_rejects_another_abi [fs, error] { |ctx|
  let root = write_seed(ctx, triple: "aarch64-unknown-linux-gnu")?
  assert xsh_seed.xsh_seed_require(root, "aarch64") is Err(_)
}

test test_seed_require_rejects_missing_features [fs, error] { |ctx|
  let root = write_seed(ctx, features: "xsh/net xsh/ssh xsh/tools")?
  assert xsh_seed.xsh_seed_require(root, "aarch64") is Err(_)
}

test test_seed_require_rejects_a_missing_seed [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "no-seed")?

  match xsh_seed.xsh_seed_require(root, "aarch64") {
    Ok(_) => test.fail("a missing seed was accepted")
    Err(problem) => assert "make seed" in problem.message
  }
}

test test_seed_require_rejects_a_seed_built_for_another_lock [fs, error] { |ctx|
  let root = write_seed(ctx)?
  let moved = "89abcdef0123456789abcdef0123456789abcdef"
  lock_xsh(root, moved)

  match xsh_seed.xsh_seed_require(root, "aarch64") {
    Ok(_) => test.fail("a seed for an older lock was accepted")
    Err(problem) => {
      assert moved in problem.message
      assert "make seed" in problem.message
    }
  }
}

test test_seed_prepare_refuses_a_checkout_without_the_locked_commit [fs, process, error] { |ctx|
  let root = write_seed(ctx)?
  let checkout = fp"{root}/xsh"
  fp"{checkout}/.cargo".mkdir()
  fp"{checkout}/core".mkdir()
  for name in ["Cargo.lock", ".cargo/config.toml", "Dockerfile.test"] { fp"{checkout}/{name}".write("") }
  run git -C $checkout init -q
  run git -C $checkout -c user.name=Seed -c "user.email=seed@example.invalid" commit -q --allow-empty -m fixture

  match xsh_seed.xsh_seed_prepare(root, checkout) {
    Ok(_) => test.fail("a checkout without the locked commit was accepted")
    Err(problem) => assert "update XSH_ROOT to a descendant of 0123456789abcdef0123456789abcdef01234567" in problem.message
  }
}

test test_seed_require_rejects_a_product_that_differs_from_its_manifest [fs, error] { |ctx|
  let root = write_seed(ctx)?
  fp"{xsh_seed.xsh_seed_dir(root, "aarch64")}/xsht".write("a different build\n")

  match xsh_seed.xsh_seed_require(root, "aarch64") {
    Ok(_) => test.fail("a mismatched seed product was accepted")
    Err(problem) => assert "xsht" in problem.message
  }
}

test test_seed_require_rejects_a_shell_that_is_not_a_link_to_xsh [fs, error] { |ctx|
  let root = write_seed(ctx)?
  let shell = fp"{xsh_seed.xsh_seed_dir(root, "aarch64")}/xshi"
  shell.remove()
  assert xsh_seed.xsh_seed_require(root, "aarch64") is Err(_), "a seed without xshi was accepted"

  shell.write("xsh bytes\n")
  match xsh_seed.xsh_seed_require(root, "aarch64") {
    Ok(_) => test.fail("a copy of xsh was accepted as xshi")
    Err(problem) => assert "not a link to xsh" in problem.message
  }
}

test test_seed_mounts_binaries_and_core_from_one_directory [error] {
  let argv = xsh_seed.xsh_seed_mount_argv(p"/s")
  assert argv == [
    "--mount",
    "type=bind,src=/s/xsh,dst=/bin/xsh,readonly",
    "--mount",
    "type=bind,src=/s/xshi,dst=/bin/xshi,readonly",
    "--mount",
    "type=bind,src=/s/xsht,dst=/bin/xsht,readonly",
    "--mount",
    "type=bind,src=/s/core,dst=/usr/lib/xsh/core,readonly",
  ]
}

proc image_fixture(ctx: TestContext) -> Result[Path] {
  let root = test.temp_dir(ctx, name: "images")?
  fp"{root}/seed".mkdir()
  fp"{root}/pm".mkdir()
  fp"{root}/packages/llvm-toolchain".mkdir()
  fp"{root}/seed/Dockerfile.host-tools".write("FROM alpine\n")
  let digest = hash.sha256(fp"{root}/seed/Dockerfile.host-tools")?.hex()
  fp"{root}/seed/images.lock".write(f"""{{"dockerfile_sha256":"{digest}","aarch64":"sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}}""")
  fp"{root}/Dockerfile.package-tools".write("FROM base\n")
  fp"{root}/bootstrap-llvm-seed.xsh".write("seed helper\n")
  fp"{root}/packages/llvm-toolchain/PKGBUILD.xsh".write("llvm recipe\n")
  fp"{root}/pm/cli.xsh".write("pm module\n")
  root
}

test test_image_tags_are_content_keys_over_their_own_inputs [fs, error] { |ctx|
  let root = image_fixture(ctx)?
  let value = xsh_seed.xsh_seed_arch("aarch64")?
  let host = images.host_tools_tag(root, value)?
  let tools = images.package_tools_tag(root, value)?
  assert "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" in host
  assert tools.starts_with("laputa-package-tools:aarch64-")
  assert images.package_tools_tag(root, value)? == tools

  fp"{root}/pm/cli.xsh".write("changed pm module\n")
  assert images.package_tools_tag(root, value)? == tools
  assert images.host_tools_tag(root, value)? == host

  fp"{root}/packages/llvm-toolchain/PKGBUILD.xsh".write("changed llvm recipe\n")
  assert images.package_tools_tag(root, value)? != tools
  assert images.host_tools_tag(root, value)? == host

  let before_digest_change = images.package_tools_tag(root, value)?
  let digest = hash.sha256(fp"{root}/seed/Dockerfile.host-tools")?.hex()
  fp"{root}/seed/images.lock".write(f"""{{"dockerfile_sha256":"{digest}","aarch64":"sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}}""")
  assert images.host_tools_tag(root, value)? != host
  assert images.package_tools_tag(root, value)? != before_digest_change
  fp"{root}/seed/Dockerfile.host-tools".write("FROM alpine\nRUN true\n")
  match images.package_tools_tag(root, value) {
    Ok(_) => test.fail("a stale image lock was accepted")
    Err(problem) => {
      assert "stale" in problem.message
      assert "seed/images.xsh" in problem.message
    }
  }
}

test test_checkout_package_images_match_both_seed_keys [fs, error] {
  for arch in ["aarch64", "x86_64"] {
    let value = xsh_seed.xsh_seed_arch(arch)?
    let image = images.package_tools_image(fs.cwd()?, value)?
    assert image.starts_with("oci.17166969.xyz/laputa-package-tools@sha256:")
  }
}

test test_package_image_requires_the_locked_input_key [fs, error] { |ctx|
  let root = image_fixture(ctx)?
  let value = xsh_seed.xsh_seed_arch("aarch64")?
  let key = images.package_tools_key(root, value)?
  let digest = hash.sha256(fp"{root}/seed/Dockerfile.host-tools")?.hex()
  fp"{root}/seed/images.lock".write(f"""{{"dockerfile_sha256":"{digest}","aarch64":"sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","package_key_aarch64":"{key}","package_digest_aarch64":"sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"}}""")
  assert "sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc" in images.package_tools_image(root, value)?
  fp"{root}/Dockerfile.package-tools".write("FROM changed\n")
  match images.package_tools_image(root, value) {
    Ok(_) => test.fail("a package image with stale inputs was accepted")
    Err(problem) => assert "stale image lock" in problem.message
  }
}

test test_package_tools_requires_its_dockerfile [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "images-missing")?
  fp"{root}/seed".mkdir()
  fp"{root}/seed/Dockerfile.host-tools".write("FROM alpine\n")

  match images.package_tools_tag(root, xsh_seed.xsh_seed_arch("aarch64")?) {
    Ok(_) => test.fail("a missing Dockerfile.package-tools was accepted")
    Err(problem) => assert "Dockerfile.package-tools" in problem.message
  }
}

test test_package_tools_build_is_offline_and_native [error] {
  let value = xsh_seed.xsh_seed_arch("aarch64")?
  let argv = images.package_tools_build_argv(
    p"docker",
    p"/work/laputa",
    value,
    "laputa-host-tools:aarch64-a",
    "laputa-package-tools:aarch64-b",
    p"/work/laputa/.out/package-tools/aarch64/sources",
  )
  assert "--network" in argv and "none" in argv
  assert "linux/arm64" in argv
  assert "HOST_TOOLS_IMAGE=laputa-host-tools:aarch64-a" in argv
  assert "seed=/work/laputa/.out/seed/aarch64" in argv
  assert "sources=/work/laputa/.out/package-tools/aarch64/sources" in argv
  assert ! (argv |> any "amd64" in .)
}

test test_image_dockerfiles_take_only_local_inputs [fs, error] {
  let host = p"seed/Dockerfile.host-tools".read_text()?
  assert "FROM alpine:3.21@sha256:" in host
  assert "e2fsprogs" in host
  assert "util-linux" in host

  let tools = p"Dockerfile.package-tools".read_text()?
  assert r"FROM ${HOST_TOOLS_IMAGE}" in tools
  assert "bootstrap-llvm-seed.xsh" in tools
  assert "/src/laputa" in tools
  assert ! ("ADD " in tools)
  assert ! ("http" in tools)
  assert ! ("COPY --from=seed" in tools)
  assert ! ("/src/packages" in tools)
}

test test_xsh_package_key_follows_the_seed_bytes [fs, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "xsh-package-key")?
  fp"{root}/packages".symlink(to: fp"{fs.cwd()?}/packages")
  let seed = xsh_seed.xsh_seed_dir(root, "aarch64")
  fp"{seed}/core".mkdir()

  for name in ["xsh", "xsht", "core.tar.xz", "manifest.json", "core/ls"] {
    fp"{seed}/{name}".write(f"first {name}\n")
  }
  fp"{seed}/xshi".symlink(to: p"xsh")

  let target = pm_types.parse_target("aarch64")?
  let pkg = pm_recipe.load_package_for_target(fp"{root}/packages/xsh", target)?
  let first = pm_fingerprint.package_build_input(root, pkg, target)?
  assert pm_fingerprint.package_build_input(root, pkg, target)? == first

  fp"{seed}/xsh".write("rebuilt xsh\n")
  assert pm_fingerprint.package_build_input(root, pkg, target)? != first
}

test test_world_selection_maps_packages_stop_lines_and_everything [error] {
  assert world.world_selection_argv(["xsh", "m4"], "")? == ["--root", "xsh", "--root", "m4"]
  assert world.world_selection_argv([], "pre-linux")? == ["--all", "--without", "linux"]
  assert world.world_selection_argv([], "")? == ["--all"]

  match world.world_selection_argv([], "pre-rust") {
    Ok(_) => test.fail("an unknown stop line was accepted")
    Err(problem) => assert "unknown stop line pre-rust" in problem.message
  }
}

test test_world_args_reject_ambiguous_or_incomplete_commands [error] {
  let build = world.parse_world_args(["build", "--arch", "aarch64", "--stop", "pre-linux", "--jobs", "2"])?
  assert build.stop == "pre-linux" and build.jobs == 2

  for argv in [
    ["build", "--arch", "aarch64", "--package", "xsh", "--stop", "pre-linux"],
    ["publish", "--arch", "aarch64"],
    ["root", "--arch", "aarch64", "--repo", "http://127.0.0.1:3000"],
    ["build", "--stop", "pre-linux"],
  ] {
    match world.parse_world_args(argv) {
      Ok(_) => test.fail(f"{argv.join(" ")} was accepted")
      Err(_) => {}
    }
  }
}

pure offline_world_argv(confine_kernel: Bool) -> Result[List[Str], Error] {
  world.world_container_argv(
    p"docker",
    p"/work/laputa",
    p"/s",
    xsh_seed.xsh_seed_arch("aarch64")?,
    "laputa-package-tools:aarch64-b",
    p"/work/laputa/.out/world/aarch64",
    p"/work/laputa/.out/artifacts/aarch64",
    {uid: 1000, gid: 1000},
    ["/bin/xsh", "pm.xsh"],
    confine_kernel:,
  )
}

test test_world_containers_are_offline_with_a_read_only_checkout [error] {
  let argv = offline_world_argv(confine_kernel: false)?
  assert [item for item in argv if item == "--network"].len() == 1
  assert "none" in argv
  assert "linux/arm64" in argv
  assert "type=bind,src=/work/laputa,dst=/src/laputa,readonly" in argv
  assert "type=bind,src=/s/xsh,dst=/bin/xsh,readonly" in argv
  assert "type=bind,src=/work/laputa/.out/world/aarch64,dst=/output" in argv
  assert "type=bind,src=/work/laputa/.out/artifacts/aarch64,dst=/artifacts" in argv
  assert "type=bind,src=/work/laputa/.out/cache/linux-kbuild,dst=/var/cache/laputa/linux-kbuild" in argv
  assert ! (argv |> any .starts_with("XSH_PM_REPO"))
  assert argv[-2] == "/bin/xsh"
  assert "/src/laputa/seed/container_entry.xsh" in argv
  assert "1000" in argv
}

test test_world_containers_confine_the_kernel_tasks_only_when_asked [error] {
  let ordinary = offline_world_argv(confine_kernel: false)?
  let confined = offline_world_argv(confine_kernel: true)?
  assert "XSH_LINUX_KBUILD_CONFINE=1" not in ordinary
  assert "--env XSH_LINUX_KBUILD_CONFINE=1 --workdir /src/laputa laputa-package-tools:aarch64-b" in confined.join(" ")
}

test test_host_trust_fixture_refuses_a_toolchain_other_than_xsh_roots [fs, process, error] { |ctx|
  test.skip("needs make") when process.which("make") is Err(_)
  let fixture_toolchain = p"tests/pm/fixtures/trust-server/rust-toolchain.toml".read_text()?
  for accepted in [false, true] {
    let xsh_root = test.temp_dir(ctx, name: "fixture-toolchain")?
    let toolchain = if accepted { fixture_toolchain } else { "[toolchain]\nchannel = \"nightly-1999-01-01\"\n" }
    fp"{xsh_root}/rust-toolchain.toml".write(toolchain)
    fp"{xsh_root}/Dockerfile.test".write("FROM no-such-image\n")
    let stdout = fp"{xsh_root}/stdout"
    let stderr = fp"{xsh_root}/stderr"
    let make = process.which("make")?
    let argv = ["make", "--no-print-directory", "host-trust-fixture", "HOST_OS=Linux", f"XSH_ROOT={xsh_root}"]
    let status = process.run(process.command_argv(make, argv, stdout:, stderr:, timeout: 30s))?
    let errors = stderr.read_text()?
    let refused = "does not match XSH_ROOT" in errors
    assert refused != accepted, errors
    assert ! status.ok, errors
  }
}

test test_xsh_test_image_is_built_with_buildkit_as_the_seed_fetch_does [fs, process, error] { |ctx|
  test.skip("needs make") when process.which("make") is Err(_)
  let xsh_root = test.temp_dir(ctx, name: "xsh-test-image")?
  fp"{xsh_root}/Dockerfile.test".write("FROM alpine\n")
  let image = xsh_seed.xsh_seed_build_image(xsh_root)?
  let xsh_root_arg = f"XSH_ROOT={xsh_root}"

  for arch in ["aarch64", "x86_64"] {
    let host_arch = f"HOST_ARCH={arch}"
    let dry_run = run.text make -n --no-print-directory xsh-test-image HOST_OS=Linux $host_arch $xsh_root_arg
    let builds = dry_run.replace("\\\n", with: " ").lines() |> where "--tag" in .
    assert builds.len() == 1, dry_run
    let seed_argv = xsh_seed.xsh_seed_image_build_argv(p"docker", image, xsh_root, xsh_seed.xsh_seed_arch(arch)?)
    let seed_build = seed_argv.join(" ")
    let made_build = builds[0].replace("\"", with: "")
    assert seed_build.starts_with("docker buildx build --load "), seed_build
    assert made_build.ends_with(seed_build), f"{made_build}\n{seed_build}"
  }
}

test test_world_host_plan_scopes_the_mirror_and_keeps_typed_selection [fs, net, process, env, time, error] { |ctx|
  let repository = test.temp_dir(ctx, name: "world-host-plan")?
  let _ = fs.copy_tree(p"tests/pm/fixtures/graph-catalog/packages", fp"{repository}/packages", parents: true, overwrite: true)?
  fp"{repository}/pm".mkdir()
  p"pm/proof.xsh".copy(to: fp"{repository}/pm/proof.xsh", overwrite: true)
  let output = fp"{repository}/plan.json"
  let outer_repo = f"file://{repository}/missing-mirror"

  env ({XSH_PM_REPO: outer_repo}) {
    world.host_pm_plan("", repo_root: repository, roots: ["app"], target: "aarch64-linux-musl", output:)
    let value = pm_plan_json.read(output)?
    assert value.roots == ["app"]
    assert value.target == .Aarch64LinuxMusl
    assert e"XSH_PM_REPO"? == outer_repo

    match world.host_pm_plan("", repo_root: repository, roots: [], target: "aarch64-linux-musl", output:) {
      Ok(_) => test.fail("an empty explicit root selection was accepted")
      Err(problem) => assert "requires exactly one" in problem.message
    }
    assert e"XSH_PM_REPO"? == outer_repo
  }?
}
