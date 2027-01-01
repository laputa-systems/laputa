##! Behavior coverage for native Docker command construction.
use system.docker
use system.profile

type StaticFixture = {checkout: Path, state_home: Path, state: Path, config: Path}

proc static_fixture(ctx: TestContext, label: Str) -> Result[StaticFixture, Error] {
  let root = test.temp_dir(ctx, name: label)?
  let checkout = root / "checkout"
  let state_home = root / "state-home"
  let state = state_home / "laputa/package-state/builder"
  let config = root / "packages.json"
  checkout.mkdir()
  state.mkdir(parents: true)?
  state.parent().chmod(0o700)?
  state.chmod(0o700)?
  config.write("""{"origins":[{"heads":"https://packages.example.test/v3/heads/","objects":"https://packages.example.test/v3/objects/"}],"roots":[{"algorithm":"ed25519","key":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="}]}""")?
  {checkout, state_home, state, config}
}

pure fixture_config() -> docker.DockerConfig {
  {
    docker: p"docker",
    arch: "aarch64",
    platform: "linux/arm64",
    laputa_root: p"/work/laputa",
    seed: p"/work/laputa/.out/seed/aarch64",
    output_root: p"/work/laputa/target/laputa/qemu-tinyland-ghostty",
    artifact_root: docker.artifact_store_root(p"/work/laputa", "aarch64"),
    image: "laputa-package-tools:aarch64-test",
    source: .Offline,
    owner: {uid: 1000, gid: 1000},
  }
}

test test_profile_plan_command_has_exact_direct_roots_and_kernel [fs, error] {
  let value = profile.load_system_profile("qemu-tinyland-ghostty", p"profiles")?
  assert docker.docker_pm_plan_argv(value, "x86_64") == [
    "/bin/xsh",
    "/src/laputa/pm.xsh",
    "--",
    "repo",
    "plan",
    "--repo",
    "/src/laputa",
    "--root",
    "baselayout",
    "--root",
    "ca-certificates",
    "--root",
    "xsh",
    "--root",
    "laputa-pm",
    "--root",
    "xinit",
    "--root",
    "laputa-seat",
    "--root",
    "laputa-doas",
    "--root",
    "tinyland",
    "--root",
    "ghostty-custom",
    "--root",
    "play",
    "--root",
    "ffmpeg",
    "--root",
    "font-ttf-noto-sans-devanagari",
    "--root",
    "font-ttc-noto-sans-cjk",
    "--root",
    "font-ttf-noto-color-emoji",
    "--root",
    "e2fsprogs",
    "--root",
    "xfsprogs",
    "--root",
    "laputa-efi-stub",
    "--root",
    "linux",
    "--target",
    "x86_64-linux-musl",
    "--output",
    "/output/build-plan.json",
  ]
  assert ! (docker.docker_pm_plan_argv(value, "x86_64") |> any "llvm-toolchain" in .)
}

test test_docker_rejects_a_runner_image_of_another_architecture [error] {
  docker.require_image_architecture("linux/arm64", "arm64")
  docker.require_image_architecture("linux/amd64", "amd64")

  for mismatch in [["linux/arm64", "amd64"], ["linux/amd64", "arm64"]] {
    match docker.require_image_architecture(mismatch[0], mismatch[1]) {
      Ok(_) => test.fail(f"{mismatch[1]} image accepted for {mismatch[0]}")
      Err(_) => {}
    }
  }
}

test test_docker_places_optional_repository_configuration_before_image [error] {
  let argv = docker.docker_command_argv({...fixture_config(), source: .Legacy("https://packages.example.test")}, [])
  var image = 0

  while argv[image] != "laputa-package-tools:aarch64-test" {
    image += 1
  }

  assert argv[image - 2] == "--env"
  assert argv[image - 1] == "XSH_PM_REPO=https://packages.example.test"
  assert ! (argv |> any "XSH_PM_PUBLIC_REPO" in .)
  assert ! ("--network" in argv)
}

test test_native_docker_command_mounts_only_declared_inputs [error] {
  let argv = docker.docker_command_argv(fixture_config(), ["/bin/xsh", "/src/laputa/pm.xsh", "--", "repo", "check"])
  assert argv[0] == "docker"
  assert "linux/arm64" in argv
  assert argv |> any "/src/laputa,readonly" in .
  assert ! (argv |> any "/src/packages" in .)
  assert "type=bind,src=/work/laputa/target/laputa/qemu-tinyland-ghostty,dst=/output" in argv
  assert "type=bind,src=/work/laputa/.out/artifacts/aarch64,dst=/artifacts" in argv
  assert "type=bind,src=/work/laputa/.out/cache/linux-kbuild,dst=/var/cache/laputa/linux-kbuild" in argv
  assert ! (argv |> any "type=volume" in .)
  assert "XSH_MODULE_PATH=/src/laputa" in argv
  assert "XSH_PM_BOOTSTRAP_LLVM_ROOT=/usr/lib/llvm23" in argv
  assert ! (argv |> any "amd64" in .)
  assert ! (argv |> any "x86_64" in .)
}

test test_local_profile_commands_cannot_use_the_container_network [error] {
  let argv = docker.docker_command_argv(fixture_config(), ["/bin/xsh", "/src/laputa/pm.xsh", "--", "repo", "check"])
  let network_options = [index for index in range(argv.len()) if argv[index] == "--network"]
  assert network_options.len() == 1
  assert argv[network_options[0] + 1] == "none"
}

test test_container_xsh_and_core_come_from_one_seed [error] {
  let argv = docker.docker_command_argv(fixture_config(), ["/bin/xsh", "--help"])
  for product in ["xsh", "xshi", "xsht"] {
    assert f"type=bind,src=/work/laputa/.out/seed/aarch64/{product},dst=/bin/{product},readonly" in argv
  }

  assert "type=bind,src=/work/laputa/.out/seed/aarch64/core,dst=/usr/lib/xsh/core,readonly" in argv
  assert ! (argv |> any "/work/xsh" in .)
}

test test_generation_projection_and_build_use_the_single_container_adapter [fs, error] {
  let value = profile.load_system_profile("qemu-tinyland-ghostty", p"profiles")?
  assert docker.docker_generation_plan_argv(value) == [
    "/bin/xsh",
    "/src/laputa/system/container_build.xsh",
    "--",
    "plan",
    "qemu-tinyland-ghostty",
    "1",
  ]
  assert docker.docker_profile_build_argv(value, 3) == [
    "/bin/xsh",
    "/src/laputa/system/container_build.xsh",
    "--",
    "build",
    "qemu-tinyland-ghostty",
    "3",
  ]
}

test test_x86_64_docker_command_uses_the_amd64_platform_and_store [error] {
  let config = {
    ...fixture_config(),
    arch: "x86_64",
    platform: "linux/amd64",
    seed: p"/work/laputa/.out/seed/x86_64",
    artifact_root: docker.artifact_store_root(p"/work/laputa", "x86_64"),
  }
  let argv = docker.docker_command_argv(config, ["/bin/xsh", "--help"])
  assert "linux/amd64" in argv
  assert ! (argv |> any "arm64" in .)
  assert "type=bind,src=/work/laputa/.out/artifacts/x86_64,dst=/artifacts" in argv
  assert "type=bind,src=/work/laputa/.out/seed/x86_64/core,dst=/usr/lib/xsh/core,readonly" in argv
}

test test_static_source_is_mounted_for_both_profile_commands_without_broadening_offline [fs, process, error] { |ctx|
  let paths = static_fixture(ctx, "docker-static-source")?
  let source = docker.static_source(paths.checkout, paths.state_home, paths.config, paths.state)?
  let config = {...fixture_config(), laputa_root: paths.checkout, source}
  let value = profile.load_system_profile("qemu-tinyland-ghostty", p"profiles")?
  for inner in [docker.docker_pm_plan_argv(value, "x86_64"), docker.docker_profile_build_argv(value, 2)] {
    let argv = docker.docker_command_argv(config, inner)
    assert f"type=bind,src={paths.config.resolve()?},dst=/run/laputa/package-config.json,readonly" in argv
    assert f"type=bind,src={paths.state.resolve()?},dst=/var/lib/laputa/package-state" in argv
    assert "XSH_PM_PACKAGE_CONFIG=/run/laputa/package-config.json" in argv
    assert "XSH_PM_REPO_STATE_DIR=/var/lib/laputa/package-state" in argv
    assert ! ("--network" in argv)
    assert ! (argv |> any "XSH_PM_REPO=" in .)
    assert ! (argv |> any f"src={paths.state_home}," in .)
    assert ! ("/var/lib/laputa/package-state" in argv)
  }
  let offline = docker.docker_command_argv(fixture_config(), [])
  assert "--network" in offline and "none" in offline
  assert ! (offline |> any "XSH_PM_PACKAGE_CONFIG=" in .)
}

test test_static_source_refuses_unsafe_paths_and_untrusted_configs [fs, process, error] { |ctx|
  let paths = static_fixture(ctx, "docker-static-invalid")?
  let initial = paths.config.read_text()?
  assert docker.static_source(paths.checkout, paths.state_home, p"relative", paths.state) is Err(_)
  assert docker.static_source(paths.checkout, paths.state_home, paths.config, paths.state_home) is Err(_)
  let missing = paths.state_home / "laputa/package-state/missing"
  assert docker.static_source(paths.checkout, paths.state_home, paths.config, missing) is Err(_)
  let linked = paths.state_home / "laputa/package-state/linked"
  linked.symlink(to: paths.state)?
  assert docker.static_source(paths.checkout, paths.state_home, paths.config, linked) is Err(_)
  let linked_config = paths.config.parent() / "linked-config"
  linked_config.symlink(to: paths.config)?
  assert docker.static_source(paths.checkout, paths.state_home, linked_config, paths.state) is Err(_)
  let nested_config = paths.state / "config.json"
  nested_config.write(initial)?
  assert docker.static_source(paths.checkout, paths.state_home, nested_config, paths.state) is Err(_)
  for text in [
    "{}",
    "x".repeat(65537)?,
    initial.replace("https://packages.example.test", with: "http://packages.example.test"),
    initial.replace("https://packages.example.test", with: "https://user:secret@packages.example.test"),
    initial.replace("ed25519", with: "unknown"),
    initial.replace("\"roots\":", with: "\"token\":\"secret\",\"roots\":"),
  ] {
    paths.config.write(text)?
    assert docker.static_source(paths.checkout, paths.state_home, paths.config, paths.state) is Err(_)
  }
  paths.config.write(initial)?
  paths.config.chmod(0o666)?
  assert docker.static_source(paths.checkout, paths.state_home, paths.config, paths.state) is Err(_)
  paths.config.chmod(0o600)?
  paths.state.chmod(0o777)?
  assert docker.static_source(paths.checkout, paths.state_home, paths.config, paths.state) is Err(_)
  paths.state.chmod(0o700)?
  let comma = paths.config.parent() / "bad,bind.json"
  comma.write(initial)?
  assert docker.static_source(paths.checkout, paths.state_home, comma, paths.state) is Err(_)
  let in_checkout = paths.checkout / "target/package-config.json"
  in_checkout.parent().mkdir(parents: true)?
  in_checkout.write(initial)?
  assert docker.static_source(paths.checkout, paths.state_home, in_checkout, paths.state) is Err(_)
}

test test_static_selection_rejects_conflicts_and_missing_pair [fs, process, env, error] { |ctx|
  let paths = static_fixture(ctx, "docker-static-env")?
  let base = {XDG_STATE_HOME: paths.state_home.display(), XSH_PM_PACKAGE_CONFIG: paths.config.display(), XSH_PM_REPO_STATE_DIR: paths.state.display(), LAPUTA_REPO_URL: "", XSH_PM_REPO: "", XSH_PM_REPO_KEY_FILE: ""}
  env (base) {
    assert docker.package_source(paths.checkout)? is docker.Static(_)
  }
  for overrides in [
    {...base, XSH_PM_PACKAGE_CONFIG: ""}, {...base, XSH_PM_REPO_STATE_DIR: ""},
    {...base, LAPUTA_REPO_URL: "https://legacy.example.test"}, {...base, XSH_PM_REPO: "https://legacy.example.test"},
    {...base, XSH_PM_REPO_KEY_FILE: "/legacy/key"},
  ] {
    env (overrides) { assert docker.package_source(paths.checkout) is Err(_) }
  }
  let source = docker.static_source(paths.checkout, paths.state_home, paths.config, paths.state)?
  let config = {...fixture_config(), laputa_root: paths.checkout, output_root: paths.state / "nested-output", source}
  assert docker.command(config, []) is Err(_)
  let redirect = paths.checkout / "redirect"
  redirect.symlink(to: paths.state)?
  assert docker.command({...config, output_root: redirect / "nested-output"}, []) is Err(_)
  assert !(paths.state / "nested-output").exists()?
  assert docker.command({...config, output_root: paths.checkout / "output", artifact_root: paths.config.parent()}, []) is Err(_)
  let good = {...config, output_root: paths.checkout / "output"}
  assert docker.command({...good, output_root: p"/"}, []) is Err(_)
  assert docker.command({...good, artifact_root: p"/"}, []) is Err(_)
  paths.config.write("{}")?
  assert docker.command(good, []) is Err(_)
  assert !(paths.checkout / "output").exists()?
}

test test_legacy_state_alone_does_not_select_static_packages [fs, process, env, error] { |ctx|
  let paths = static_fixture(ctx, "docker-legacy-state")?
  let script = paths.state_home / "probe.xsh"
  script.write("""use system.docker
cli main(root: Path) {
  let source = docker.package_source(root)?
  match source {
    docker.Offline => { print "offline" }
    docker.Legacy(url) => { print f"legacy {url}" }
    docker.Static(_) => { print "static" }
  }
}
""")?
  let xsh = ctx.xsh_bin
  let shared = {XSH_MODULE_PATH: env.get_or("XSH_MODULE_PATH")?, XSH_ROOT: env.get_or("XSH_ROOT")?, PATH: env.get_or("PATH")?, TMPDIR: env.get_or("TMPDIR")?, XSH_PM_REPO_STATE_DIR: paths.state.display()}
  let args = [xsh.display(), script.display(), "--", paths.checkout.display()]
  let offline = process.capture(process.command_argv(xsh, args, env: shared, env_clear: true))?
  assert offline.status.ok and offline.stdout.utf8()? == "offline\n", offline.stderr.utf8()?
  let legacy = process.capture(process.command_argv(xsh, args, env: {...shared, LAPUTA_REPO_URL: "https://legacy.example.test"}, env_clear: true))?
  assert legacy.status.ok and legacy.stdout.utf8()? == "legacy https://legacy.example.test\n", legacy.stderr.utf8()?
}

test test_inner_pm_process_inherits_declared_package_environment [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "docker-package-env")?
  let script = root / "environment.xsh"
  script.write("""print (env.get_or("XSH_PM_PACKAGE_CONFIG")?)
print (env.get_or("XSH_PM_REPO_STATE_DIR")?)
""")?
  let xsh = ctx.xsh_bin
  env ({XSH_PM_PACKAGE_CONFIG: "/run/laputa/package-config.json", XSH_PM_REPO_STATE_DIR: "/var/lib/laputa/package-state"}) {
    let child = process.capture(process.command_argv(xsh, [xsh.display(), script.display()], root))?
    assert child.status.ok, child.stderr.utf8()?
    assert child.stdout.utf8()? == "/run/laputa/package-config.json\n/var/lib/laputa/package-state\n"
  }
}
