##! Behavior coverage for the private view a build runs in on an installed system.
use seed.native_seed
use seed.xsh_seed
use system.docker
use system.native

const config = native.NativeConfig(
  arch: "x86_64",
  xsh: p"/usr/bin/xsh",
  system: p"/",
  laputa_root: p"/home/u/laputa",
  seed: p"/home/u/laputa/.out/seed/x86_64",
  output_root: p"/home/u/laputa/target/laputa/qemu-developer",
  artifact_root: p"/home/u/laputa/.out/artifacts/x86_64",
)

test test_a_profile_build_sees_the_docker_runners_paths_and_the_checkouts_own_seed [error] {
  let mounts = native.native_profile_mounts(config)
  let sources = {mount.target: mount.source for mount in mounts}
  let seed = f"{docker.container_checkout.relative_to(p"/")}/.out/seed/x86_64"
  for product in xsh_seed.xsh_seed_binaries {
    assert sources[f"usr/bin/{product}"] == f"{seed}/{product}"
  }
  assert sources["usr/lib/xsh/core"] == f"{seed}/core"
  assert sources["output"] == "/home/u/laputa/target/laputa/qemu-developer"
  assert sources["artifacts"] == "/home/u/laputa/.out/artifacts/x86_64"
}

test test_a_native_seed_build_is_offline_static_and_uses_the_installed_toolchain [error] {
  let value = xsh_seed.xsh_seed_arch("x86_64")?
  let command = native_seed.native_seed_command(p"/l", p"/x", value, xsh_seed.xsh_seed_products_command(value, 2))?
  assert command.checkout == p"/x"
  assert command.argv[0] == "/usr/lib/rust-nightly/bin/cargo"
  assert "--offline" in command.argv and "--locked" in command.argv
  assert command.environment["CARGO_NET_OFFLINE"] == "true"
  assert command.environment["CARGO_PROFILE_RELEASE_LTO"] == "false"
  let flags = command.environment["CARGO_TARGET_X86_64_UNKNOWN_LINUX_MUSL_RUSTFLAGS"]
  assert flags == "-C link-arg=-Wl,-u,sscanf -C link-arg=-Wl,-u,strtol -C target-feature=+crt-static -C link-arg=-Wl,--defsym=__isoc23_sscanf=sscanf -C link-arg=-Wl,--defsym=__isoc23_strtol=strtol"
  assert {source: "/l/.cache/cargo", target: "cargo"} in command.mounts
}

test test_a_view_has_only_its_mounts_no_network_and_a_read_only_checkout [fs, process, env, error] { |ctx|
  test.skip("private views need Linux") when system.uname()?.sysname != "Linux"
  let root = test.temp_dir(ctx, name: "view")?
  let namespaces = run.capture --text unshare -Urm mount -t tmpfs tmpfs $root
  test.skip("unprivileged user and mount namespaces are unavailable") when ! namespaces.status.ok
  let checkout = fp"{root}/checkout"
  let shared = fp"{root}/shared"
  let shared_link = fp"{root}/shared-link"
  checkout.mkdir()
  shared.mkdir()
  shared_link.symlink(to: shared)
  fp"{checkout}/probe.xsh".write("""proc main() [fs, net, error] {
  assert p"/work/probe.xsh".write("changed") is Err(_)
  assert ! p"/home".exists()?
  assert p"/linked".exists()?
  let interfaces = [line.split(":")[0].trim() for line in p"/proc/net/dev".lines()? if ":" in line]
  p"/shared/result".write(interfaces.join(" "))
}
""")
  let xsh = applet.current_exe()?
  let laputa = path.absolute(p".")?
  let tool = fp"{root}/tool"
  tool.mkdir()
  let _ = fs.copy_file(fp"{xsh.parent}/xsh", fp"{tool}/xsh")?
  let command = native.NativeCommand(checkout:, cwd: p"/work", mounts: [{source: f"{shared}", target: "shared"}, {source: f"{shared_link}", target: "linked"}, {source: f"{tool}", target: "tool"}], argv: ["/tool/xsh", "/work/probe.xsh"], environment: {})
  let status = native.native_enter(fp"{tool}/xsh", laputa, p"/", fp"{root}/work", command)?
  assert status.ok
  assert fp"{shared}/result".read_text()? == "lo"
  assert fp"{checkout}/probe.xsh".read_text()? != "changed"
}

test test_a_native_profile_view_fails_an_undeclared_tool_by_name [fs, process, env, time, error] { |ctx|
  test.skip("private views need Linux") when system.uname()?.sysname != "Linux"
  let root = test.temp_dir(ctx, name: "native-profile-view")?
  let namespaces = run.capture --text unshare -Urm mount -t tmpfs tmpfs $root
  test.skip("unprivileged user and mount namespaces are unavailable") when ! namespaces.status.ok
  let tool = fp"{root}/tool"
  let fixture = fp"{root}/fixture"
  tool.mkdir()
  fp"{fixture}/packages".mkdir(parents: true)
  let current = applet.current_exe()?
  let source_xsh = fp"{current.parent}/xsh"
  let _ = fs.copy_file(source_xsh, fp"{tool}/xsh")?
  let _ = fs.copy_file(fp"{current.parent}/xsht", fp"{tool}/xsht")?
  fp"{tool}/xshi".symlink(to: p"xsh")?
  let _ = fs.copy_tree(
    p"tests/pm/fixtures/execute/packages",
    fp"{fixture}/packages",
    parents: true,
    overwrite: true,
  )?
  fp"{fixture}/pm".mkdir()
  let _ = fs.copy_file(p"pm/proof.xsh", fp"{fixture}/pm/proof.xsh")?
  fp"{fixture}/run.xsh".write(
    r"""use pm.catalog
use pm.execute
use pm.plan
use pm.policy
use pm.types

proc main(repo: Path) [fs, net, process, env, time, error] {
  let remote: types.RemoteSnapshot = {target: types.Aarch64LinuxMusl, index_sha256: "native-view-fixture", packages: []}
  let missing_plan = plan.resolve(catalog.load(repo)?, remote, policy.aarch64_docker(), ["undeclared-tool"], false)?
  match execute.build_plan(missing_plan, repo, p"/tmp/store", "", 1) {
    Ok(_) => fail "native fixture resolved undeclared cmake",
    Err(problem) => print f"native fixture error: {problem.message}",
  }
  let dependency_plan = plan.resolve(catalog.load(repo)?, remote, policy.aarch64_docker(), ["execute-dep"], false)?
  let _ = execute.build_plan(dependency_plan, repo, p"/tmp/store", "", 1)?
  print "native fixture proof ok"
  let stderr_plan = plan.resolve(catalog.load(repo)?, remote, policy.aarch64_docker(), ["stderr-failure"], false)?
  match execute.build_plan(stderr_plan, repo, p"/tmp/store", "", 2) {
    Ok(_) => fail "native fixture built stderr-failure",
    Err(problem) => print f"native stderr error: {problem.message}",
  }
  let proof_plan = plan.resolve(catalog.load(repo)?, remote, policy.aarch64_docker(), ["readelf-proof"], false)?
  let _ = execute.build_plan(proof_plan, repo, p"/tmp/store", "", 1)?
  print "native readelf proof ok"
}

main(@args)?
""",
  )
  let checkout = path.absolute(p".")?
  let work = fp"{root}/work"
  let output = fp"{root}/output"
  let command = native.NativeCommand(
    checkout:,
    cwd: p"/src/laputa",
    mounts: [
      {source: f"{tool}", target: "usr/bin"},
      {source: f"{fixture}", target: "fixture"},
    ],
    argv: ["/bin/xsh", "/fixture/run.xsh", "--", "/fixture"],
    environment: {XSH_MODULE_PATH: "/src/laputa", XSH_HOST: "/bin/xsh", PATH: "/bin:/usr/lib/xsh/core:/usr/bin", LAPUTA_NATIVE_BUILD: "1"},
  )
  let status = native.native_enter(source_xsh, checkout, p"/", work, command, output, false)?
  let text = output.read_text()?
  assert status.ok, text
  assert "cmake" in text, text
  assert "native fixture proof ok" in text, text
  assert "first stderr line" in text, text
  assert "second stderr line" in text, text
  assert "native stderr error:" in text, text
  assert "native readelf proof ok" in text, text
}
