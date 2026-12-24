##! The XSH Asterinas viability driver: bundle identity and JSON bytes, options, host checks, inputs, seeds, packages, initramfs reuse, immutable bundles, guest modes and signals.
use infra.asterinas.viability_bundle
use tests.system.fixtures.kvm_host

const INFRA = "infra/asterinas"
const FIXTURES = "tests/system/fixtures/asterinas_viability"
const SCRIPTS = [
  "viability.xsh", "viability_bundle.xsh", "setup_inputs.xsh", "cancellable.xsh",
  "ktest.xsh", "rust_toolchain.xsh", "xsh_source.xsh",
]
const HASHES = {
  prep: "1111111111111111111111111111111111111111111111111111111111111111",
  stage: "3333333333333333333333333333333333333333333333333333333333333333",
  gen: "2222222222222222222222222222222222222222222222222222222222222222",
  ast_commit: "4444444444444444444444444444444444444444444444444444444444444444",
  ast_digest: "sha256:5555555555555555555555555555555555555555555555555555555555555555",
  xsh_commit: "6666666666666666666666666666666666666666666666666666666666666666",
  fc_sha: "7777777777777777777777777777777777777777777777777777777777777777",
  dev_image_id: "sha256:8888888888888888888888888888888888888888888888888888888888888888",
}

type Ran = {code: Int, out: Str, err: Str}
type Fixture = {root: Path, repo: Path, templates: Path, tools_log: Path}
type Identity = {
  mode: Str,
  generation: Str,
  xsh_commit: Str,
  xsh_build_inputs_sha256: Str,
  asterinas_commit: Str,
  asterinas_source_snapshot_sha256: Str,
  asterinas_source_state: Str,
  toolchain_channel: Str,
  kernel_build_config: Str,
  dev_version: Str,
  dev_image_id: Str,
  dev_image_digest: Str,
  cargo_version: Str,
  rustc_version: Str,
  gcc_version: Str,
  firecracker_version: Str,
  firecracker_binary_sha256: Str,
  package_tools_image: Str,
  kernel_sha256: Str,
  root_sha256: Str,
  initramfs_sha256: Str,
  proof_source_path: Str,
  proof_source_sha256: Str,
  xsh_test_sha256: Str,
  guest_memory_mib: Int,
}

proc overlay(fx: Fixture, extra: Map[Str, Str]) -> Result[Map[Str, Bytes], Error] {
  var merged: Map[Str, Bytes] = {
    PATH: bytes.from_text(f"{fx.templates}/bin:{env.get_or("PATH", "/usr/bin:/bin")?}"),
    XSH_MODULE_PATH: bytes.from_text(f"{fx.repo}"),
    TMPDIR: bytes.from_text(f"{fx.root}/tmp"),
    FAKE_ROOT: bytes.from_text(f"{fx.repo}"),
    FAKE_TEMPLATE_DIR: bytes.from_text(f"{fx.templates}"),
    FAKE_PREP_HASH: bytes.from_text(HASHES.prep),
    FAKE_STAGE_SHA: bytes.from_text(HASHES.stage),
    FAKE_GEN: bytes.from_text(HASHES.gen),
    FAKE_AST_COMMIT: bytes.from_text(HASHES.ast_commit),
    FAKE_DEV_IMAGE_ID: bytes.from_text(HASHES.dev_image_id),
    FAKE_TOOL_LOG: bytes.from_text(f"{fx.tools_log}"),
  }
  for {key, value} in extra {
    merged[key] = bytes.from_text(value)
  }
  merged
}

proc fixture(root: Path) [fs, process, error] -> Result[Fixture, Error] {
  let repo = root / "repo"
  let templates = root / "templates"
  let bin = templates / "bin"
  bin.mkdir(parents: true)?
  fp"{root}/tmp".mkdir(parents: true)?
  for name in ["host-xsh", "fake-firecracker"] {
    fp"{FIXTURES}/{name}".copy(to: fp"{templates}/{name}", overwrite: true)?
    fp"{templates}/{name}".chmod(0o755)?
  }
  for name in ["make", "docker", "cc"] {
    fp"{FIXTURES}/{name}".copy(to: fp"{bin}/{name}", overwrite: true)?
    fp"{bin}/{name}".chmod(0o755)?
  }
  fp"{repo}/{INFRA}".mkdir(parents: true)?
  for name in SCRIPTS {
    fp"{INFRA}/{name}".copy(to: fp"{repo}/{INFRA}/{name}", overwrite: true)?
  }
  fp"{repo}/seed".mkdir(parents: true)?
  p"seed/xsh_seed.xsh".copy(to: fp"{repo}/seed/xsh_seed.xsh", overwrite: true)?
  fp"{INFRA}/inputs.lock".copy(to: fp"{repo}/{INFRA}/inputs.lock", overwrite: true)?
  fp"{repo}/asterinas".mkdir()?
  fp"{repo}/asterinas/DOCKER_IMAGE_VERSION".write("0.19.0\n")
  fp"{repo}/guest/asterinas/initramfs".mkdir(parents: true)?
  p"guest/asterinas/initramfs/init.c".copy(to: fp"{repo}/guest/asterinas/initramfs/init.c", overwrite: true)?
  fp"{repo}/guest/asterinas/viability/overlay/usr/lib/asterinas".mkdir(parents: true)?
  fp"{repo}/guest/asterinas/viability/overlay/usr/lib/asterinas/boot-proof.xsh".write("##! proof\nproc main() [io, error] { print \"proof\" }\nmain()\n")
  fp"{repo}/guest/asterinas/shell/overlay/usr/lib/asterinas".mkdir(parents: true)?
  fp"{repo}/guest/asterinas/shell/overlay/usr/lib/asterinas/shell-ready.xsh".write("##! shell\nproc main() [io, error] { print \"shell\" }\nmain()\n")
  Ok(Fixture(root:, repo:, templates:, tools_log: fp"{root}/tools.log"))
}

proc run_viability(ctx: TestContext, fx: Fixture, args: List[Str], extra: Map[Str, Str]) -> Result[Ran, Error] {
  let out = fp"{fx.root}/stdout"
  let err = fp"{fx.root}/stderr"
  let command = process.command_argv(
    ctx.xsh_bin,
    [ctx.xsh_bin.display(), f"{fx.repo}/{INFRA}/viability.xsh", "--", @args],
    cwd: fx.repo,
    env: overlay(fx, extra)?,
    stdout: out,
    stderr: err,
    timeout: 60s,
  )
  let status = process.run(command)?
  {code: status.shell_code()?, out: out.read_text()?, err: err.read_text()?}
}

proc build_identity() -> Identity {
  Identity(
    mode: "viability",
    generation: "gen",
    xsh_commit: "xshc",
    xsh_build_inputs_sha256: "xshh",
    asterinas_commit: "asc",
    asterinas_source_snapshot_sha256: "ass",
    asterinas_source_state: "clean",
    toolchain_channel: "nightly",
    kernel_build_config: "cfg",
    dev_version: "0.19.0",
    dev_image_id: "sha256:id",
    dev_image_digest: "sha256:dig",
    cargo_version: "cargo1",
    rustc_version: "rustc1",
    gcc_version: "gcc1",
    firecracker_version: "v1",
    firecracker_binary_sha256: "fcsha",
    package_tools_image: "pkgimg",
    kernel_sha256: "ksha",
    root_sha256: "rsha",
    initramfs_sha256: "isha",
    proof_source_path: "guest/proof.xsh",
    proof_source_sha256: "psha",
    xsh_test_sha256: "",
    guest_memory_mib: 1024,
  )
}

test test_bundle_identity_manifest_and_firecracker_bytes [error] {
  let identity = build_identity()
  assert viability_bundle.bundle_key(identity) == "4367a6d7817f75fc269f4dfd233314ba71b193e6a5de52274cdb2e092dccc744"
  let key = "bundlekey"
  let manifest = viability_bundle.manifest_json(identity, key)?
  let expected = """{
  "schema_version": 1,
  "build_key": "bundlekey",
  "profile": "viability",
  "pm_generation": "gen",
  "machine": {
    "vcpu_count": 2,
    "memory_mib": 1024
  },
  "xsh": {
    "commit": "xshc",
    "build_inputs_sha256": "xshh"
  },
  "asterinas": {
    "commit": "asc",
    "source_snapshot_sha256": "ass",
    "source_state": "clean",
    "kernel_build_config": "cfg"
  },
  "toolchain": {
    "dev_image": "asterinas/dev:0.19.0",
    "image_id": "sha256:id",
    "digest": "sha256:dig",
    "rust_channel": "nightly",
    "cargo": "cargo1",
    "rustc": "rustc1",
    "gcc": "gcc1"
  },
  "firecracker": {
    "version": "v1",
    "binary_sha256": "fcsha"
  },
  "package_tools_image": "pkgimg",
  "guest_tests": {
    "profile_proof": {
      "path": "guest/proof.xsh",
      "sha256": "psha"
    },
    "xsh_corpus": null
  },
  "artifacts": {
    "kernel": {
      "path": "kernel.elf",
      "sha256": "ksha"
    },
    "rootfs": {
      "path": "laputa-root.ext2",
      "format": "ext2",
      "sha256": "rsha"
    },
    "initramfs": {
      "path": "laputa-initramfs.cpio.gz",
      "format": "newc+gzip",
      "sha256": "isha"
    }
  }
}
"""
  assert json.decode(manifest)? == json.decode(expected)?, manifest
  let with_corpus = build_identity()
  let corpus_identity = { ...with_corpus, xsh_test_sha256: "tsha" }
  let corpus_manifest = viability_bundle.manifest_json(corpus_identity, key)?
  assert json.get(json.decode(corpus_manifest)?, ["guest_tests", "xsh_corpus", "source_sha256"])? == "tsha", corpus_manifest
  let firecracker = viability_bundle.firecracker_json(p"/b/kernel.elf", p"/b/initramfs.img", p"/r/root.ext2", 4096)?
  let expected_firecracker = """{
  "boot-source": {
    "kernel_image_path": "/b/kernel.elf",
    "initrd_path": "/b/initramfs.img",
    "boot_args": "console=ttyS0 earlycon loglevel=error i8042.exist rdinit=/init"
  },
  "drives": [
    {
      "drive_id": "laputa-root",
      "path_on_host": "/r/root.ext2",
      "is_root_device": true,
      "is_read_only": false
    }
  ],
  "machine-config": {
    "vcpu_count": 2,
    "mem_size_mib": 4096
  }
}
"""
  assert json.decode(firecracker)? == json.decode(expected_firecracker)?, firecracker
}

test test_viability_validates_arguments_and_host_checks [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "viability-args")?
  let fx = fixture(root)?
  let bad = run_viability(ctx, fx, ["bogus"], {})?
  assert bad.code == 2
  assert bad.err.ends_with("/viability.xsh [build|test|boot]\n"), bad.err
  let xsh_boot = run_viability(ctx, fx, ["boot"], {XSH_TEST: "tests/xsh/stdlib/numeric.xsh"})?
  assert xsh_boot.code == 2
  assert xsh_boot.err == "asterinas-boot: XSH_TEST is supported only with the automated viability profile\n"
  let docker_fail = run_viability(ctx, fx, ["build"], {FAKE_DOCKER_INFO_FAIL: "1"})?
  assert docker_fail.code == 1
  assert docker_fail.err == "asterinas-build: Docker is unavailable to this user\n"
  let missing_tool = run_viability(ctx, fx, ["build"], {PATH: f"{fx.root}/empty-bin"})?
  assert missing_tool.code == 1
  assert missing_tool.err == "asterinas-build: required host command is missing: cc\n"
}

test test_viability_build_writes_bundle_and_clears_inherited_xsh_variables [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "viability-build")?
  let fx = fixture(root)?
  let built = run_viability(ctx, fx, ["build"], {
    XSH_BIN_DIR: "inherited-bin",
    XSH_HOST: "inherited-host",
    ASTERINAS_EXTRA_PACKAGES: "ntpd-rs curl",
  })?
  assert built.code == 0, built.err
  let out = fx.repo / ".out/asterinas-firecracker"
  assert (out / "extra-packages").read_text()? == "ntpd-rs\ncurl\n"
  assert (out / "viability-result.txt").exists()? == false
  let current = out / "current"
  assert current.readlink()?.display().starts_with("builds/")
  let bundle = out / current.readlink()?.display()
  for name in ["kernel.elf", "laputa-root.ext2", "laputa-initramfs.cpio.gz", "pm-plan.json", "generation.json", "inputs.lock", "package-tools-image", "manifest.json", "firecracker.json", "SHA256SUMS"] {
    assert (bundle / name).exists()?, name
  }
  let manifest = json.read(bundle / "manifest.json")?.require(Record)?
  assert json.get(manifest, ["profile"], "").require(Str)? == "viability"
  assert json.get(manifest, ["machine", "memory_mib"], 0).require(Int)? == 1024
  let tools = fx.tools_log.read_text()?
  let lines = tools.lines()
  let first_make = [line for line in lines if line.starts_with("make")][0]
  assert "XSH_BIN_DIR=<unset>" in first_make and "XSH_HOST=<unset>" in first_make, first_make
  assert "inherited-bin" not in tools and "inherited-host" not in tools
  assert "PKGS=baselayout xsh laputa-pm xinit mdevd-rs ntpd-rs curl" in tools
  assert "host-xsh prepare-xsh.xsh" in tools
  assert "host-xsh setup.xsh [--] [build]" in tools
  assert "host-xsh compose-image.xsh [--] [x86_64] [/src/laputa/guest/asterinas/viability/overlay]" in tools
  for name in ["kernel.elf", "laputa-root.ext2", "laputa-initramfs.cpio.gz", "pm-plan.json", "generation.json", "inputs.lock", "package-tools-image", "manifest.json", "firecracker.json"] {
    assert (bundle / name).metadata()?.mode % 0o1000 == 0o444, f"{name} is writable"
  }
  let second = run_viability(ctx, fx, ["build"], {})?
  assert second.code == 0, second.err
  assert "Laputa initramfs is unchanged.\n" in second.out, second.out
  for name in ["kernel.elf", "laputa-root.ext2", "laputa-initramfs.cpio.gz", "pm-plan.json", "generation.json", "inputs.lock", "package-tools-image", "manifest.json", "firecracker.json"] {
    assert f"{name}: OK\n" in second.out
  }
}

test test_viability_packages_initramfs_and_immutable_bundle_failures [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "viability-failures")?
  let fx = fixture(root)?
  let unset = run_viability(ctx, fx, ["build"], {})?
  assert unset.code == 0, unset.err
  assert (fx.repo / ".out/asterinas-firecracker/extra-packages").read_text()? == "\n"
  let out = fx.repo / ".out/asterinas-firecracker"
  let bundle = out / (out / "current").readlink()?.display()
  let kernel = bundle / "kernel.elf"
  kernel.chmod(0o644)?
  kernel.write("corrupted\n")
  let corrupt = run_viability(ctx, fx, ["build"], {})?
  assert corrupt.code == 1
  assert f"kernel.elf: FAILED\n" in corrupt.out, corrupt.out
  assert "sha256sum: WARNING: 1 of 9 computed checksums did NOT match\n" in corrupt.err, corrupt.err
  assert f"asterinas-build: immutable bundle failed checksum verification: {bundle}\n" in corrupt.err, corrupt.err
  kernel.write("kernel-one\n")
  kernel.chmod(0o444)?
  let missing_field = run_viability(ctx, fx, ["build"], {FAKE_SETUP_DROP_FIELD: "Kernel build config"})?
  assert missing_field.code == 1
  assert missing_field.err.starts_with("asterinas-build: Asterinas setup did not record its build configuration and toolchain versions\n"), missing_field.err
  let restore_source = fx.repo / "guest/asterinas/initramfs/init.c"
  restore_source.write("int main(void) { return 1; }\n")
  let changed = run_viability(ctx, fx, ["build"], {FAKE_CC_SALT: "two"})?
  assert changed.code == 0, changed.err
  assert !("Laputa initramfs is unchanged.\n" in changed.out), changed.out
  let new_bundle = out / (out / "current").readlink()?.display()
  assert new_bundle != bundle
}

test test_viability_runs_guest_proofs_and_reports_failures [fs, process, env, error] { |ctx|
  test.skip("needs a writable /dev/kvm") unless kvm_host.kvm_usable()?
  let root = test.temp_dir(ctx, name: "viability-test-mode")?
  let fx = fixture(root)?
  let passed = run_viability(ctx, fx, ["test"], {FAKE_VM_STDOUT: "LAPUTA_ASTERINAS_TEST_OK", FAKE_VM_STDERR: ""})?
  assert passed.code == 0, passed.err
  let result = (fx.repo / ".out/asterinas-firecracker/viability-result.txt").read_text()?
  assert "Guest memory: 1024 MiB\n" in result, result
  assert "XSH test selection: none\n" in result
  assert "Selected XSH test SHA-256: none\n" in result
  assert "Guest proofs: LAPUTA_ASTERINAS_EXT2_MOUNT_OK, LAPUTA_ASTERINAS_SWITCH_ROOT_START, LAPUTA_ASTERINAS_BOOT_SETUP_OK, LAPUTA_ASTERINAS_XINIT_PID1_OK, LAPUTA_ASTERINAS_ROOTFS_OK, LAPUTA_ASTERINAS_LOOPBACK_OK, LAPUTA_ASTERINAS_XSH_OK, LAPUTA_ASTERINAS_TEST_OK\n" in result, result
  assert "Guest serial log contains every required Asterinas proof marker." in passed.out, passed.out
  assert passed.out.ends_with(f"Guest serial log: {fx.repo}/.out/asterinas-firecracker/test-console.log\n"), passed.out
  let failed = run_viability(ctx, fx, ["test"], {FAKE_VM_EXIT: "1", FAKE_VM_STDOUT: "Kernel panic: fixture", FAKE_VM_STDERR: "firecracker failure"})?
  assert failed.code == 1
  assert "asterinas-test: fixture guest failure\n" in failed.err, failed.err
  let check_failed = run_viability(ctx, fx, ["test"], {FAKE_CHECK_FAIL: "1"})?
  assert check_failed.code == 1
  assert "asterinas-boot: " not in check_failed.err
  assert "asterinas-test: guest completion is missing a required proof marker\n" in check_failed.err, check_failed.err
  assert "--- Asterinas guest console ---" in check_failed.err
  let xsh_test = run_viability(ctx, fx, ["test"], {
    XSH_TEST: "tests/xsh/stdlib/numeric.xsh",
    FAKE_VM_STDOUT: "LAPUTA_ASTERINAS_TEST_OK",
  })?
  assert xsh_test.code == 0, xsh_test.err
  let selection_result = (fx.repo / ".out/asterinas-firecracker/viability-result.txt").read_text()?
  assert "Guest memory: 4096 MiB\n" in selection_result
  assert "XSH test selection: tests/xsh/stdlib/numeric.xsh\n" in selection_result
  assert f"Selected XSH test SHA-256: {HASHES.stage}\n" in selection_result
  assert "LAPUTA_ASTERINAS_TEST_OK, LAPUTA_ASTERINAS_XSH_TEST_OK\n" in selection_result
  assert "run-test-vm.xsh [--] [" in fx.tools_log.read_text()?
}

proc wait_file(path: Path) [fs, time, error] {
  for _ in range(400) {
    return when path.exists()? and path.metadata()?.size > 0
    time.sleep(25ms)
  }
  test.fail(f"{path} never appeared")?
}

proc pty_run(ctx: TestContext, fx: Fixture, args: List[Str], extra: Map[Str, Str]) [fs, process, env, time, error] -> Result[Ran, Error] {
  let repo_root = fs.cwd()?
  let output = fp"{fx.root}/pty.out"
  let pid_file = fp"{fx.root}/pty.pid"
  let helper = fp"{repo_root}/tests/system/fixtures/asterinas_viability/pty-runner.xsh"
  var environment: Map[Str, Str] = {}
  for {key, value} in extra { environment[key] = value }
  let command = process.command_argv(
    ctx.xsh_bin,
    [
      ctx.xsh_bin.display(), f"{helper}", "--", f"{output}", f"{pid_file}",
      ctx.xsh_bin.display(), f"{fx.repo}/{INFRA}/viability.xsh", "--", @args,
    ],
    cwd: fx.repo,
    env: overlay(fx, environment)?,
    stdout: fp"{fx.root}/pty-helper.out",
    stderr: fp"{fx.root}/pty-helper.err",
    timeout: 60s,
  )
  let status = process.run(command)?
  let out = if output.exists()? { output.read_text()? } else { "" }
  let err = if fp"{fx.root}/pty-helper.err".exists()? { fp"{fx.root}/pty-helper.err".read_text()? } else { "" }
  let code = status.shell_code()?
  {code: code, out: out, err: err}
}

test test_viability_shell_mode_attaches_the_console_and_stops_signals [fs, process, env, time, error] { |ctx|
  test.skip("needs a writable /dev/kvm") unless kvm_host.kvm_usable()?
  let root = test.temp_dir(ctx, name: "viability-shell")?
  let fx = fixture(root)?
  let non_tty = run_viability(ctx, fx, ["boot"], {})?
  assert non_tty.code == 1
  assert non_tty.err == "asterinas-boot: make asterinas-boot needs an interactive terminal\n"
  let shell = pty_run(ctx, fx, ["boot"], {FAKE_VM_MODE: "shell-ready", FAKE_SHELL_EXIT_DELAY: "0.2"})?
  assert shell.code == 0, shell.err
  let shell_output = shell.out.replace("\r", with: "")
  assert "Laputa xshi is ready. Run laputa-exit in the guest to stop Firecracker; Ctrl-C interrupts the guest shell.\n" in shell_output, shell_output
  assert "Firecracker shell session ended.\n" in shell_output, shell_output
  assert "LAPUTA_ASTERINAS_SHELL_READY\n" in shell_output and "LAPUTA_ASTERINAS_SHELL_EXIT\n" in shell_output, shell_output
  let console = (fx.repo / ".out/asterinas-firecracker/boot-console.log").read_text()?
  assert "LAPUTA_ASTERINAS_SHELL_READY\n" in console and "LAPUTA_ASTERINAS_SHELL_EXIT\n" in console
  let typed = pty_run(ctx, fx, ["boot"], {FAKE_VM_MODE: "shell-input", PTY_INPUT: "laputa-exit"})?
  assert typed.code == 0, typed.out
  assert "guest read: laputa-exit\n" in typed.out.replace("\r", with: ""), typed.out
  let failed = pty_run(ctx, fx, ["boot"], {FAKE_VM_MODE: "shell-failed"})?
  assert failed.code == 1
  let failed_output = failed.out.replace("\r", with: "")
  assert "asterinas-boot: guest reported a failed shell boot check\n" in failed_output, failed_output
  let early = pty_run(ctx, fx, ["boot"], {FAKE_VM_MODE: "shell-early"})?
  assert early.code == 1
  let early_output = early.out.replace("\r", with: "")
  assert "asterinas-boot: Firecracker exited with status 3 before xshi started\n" in early_output, early_output
}

test test_viability_stops_firecracker_on_sigterm_with_term_then_kill_and_reaps [fs, process, env, time, error] { |ctx|
  test.skip("needs a writable /dev/kvm") unless kvm_host.kvm_usable()?
  let root = test.temp_dir(ctx, name: "viability-shell-term")?
  let fx = fixture(root)?
  let repo_root = fs.cwd()?
  let output = fp"{fx.root}/pty.out"
  let pty_pid = fp"{fx.root}/pty.pid"
  let marker = fp"{fx.root}/shell.ready"
  let pid_file = fp"{fx.root}/firecracker.pid"
  let helper = fp"{repo_root}/tests/system/fixtures/asterinas_viability/pty-runner.xsh"
  var environment: Map[Str, Str] = {
    FAKE_VM_MODE: "shell-stubborn",
    FAKE_SHELL_MARKER: f"{marker}",
    FAKE_FIRECRACKER_PID: f"{pid_file}",
  }
  let command = process.command_argv(
    ctx.xsh_bin,
    [
      ctx.xsh_bin.display(), f"{helper}", "--", f"{output}", f"{pty_pid}",
      ctx.xsh_bin.display(), f"{fx.repo}/{INFRA}/viability.xsh", "--", "boot",
    ],
    cwd: fx.repo,
    env: overlay(fx, environment)?,
    stdout: fp"{fx.root}/helper.out",
    stderr: fp"{fx.root}/helper.err",
  )
  let helper_process = spawn command?
  defer helper_process.cancel(signal: "KILL", kill_after: 1s)
  wait_file(marker)?
  wait_file(pid_file)?
  wait_file(pty_pid)?
  let firecracker_pid = pid_file.read_text()?.trim().parse_int() ?? 0
  let runner_pid = pty_pid.read_text()?.trim().parse_int() ?? 0
  process.kill(runner_pid, "TERM")?
  let done = process.wait_timeout([helper_process], timeout: 30s)?
  assert done != null, "the shell driver did not stop on TERM"
  assert done.status.shell_code()? == 143
  assert !fp"/proc/{firecracker_pid}".exists()?, "the shell driver left Firecracker running"
}

test test_viability_build_stops_on_sigterm [fs, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "viability-build-term")?
  let fx = fixture(root)?
  let marker = fp"{fx.root}/build.ready"
  let command = process.command_argv(
    ctx.xsh_bin,
    [ctx.xsh_bin.display(), f"{fx.repo}/{INFRA}/viability.xsh", "--", "build"],
    cwd: fx.repo,
    env: overlay(fx, {FAKE_BUILD_SLEEP: "2", FAKE_BUILD_MARKER: f"{marker}"})?,
    stdout: fp"{fx.root}/stdout",
    stderr: fp"{fx.root}/stderr",
  )
  let runner = spawn command?
  defer runner.cancel(signal: "KILL", kill_after: 1s)
  wait_file(marker)?
  process.kill(runner.pid, "TERM")?
  let done = process.wait_timeout([runner], timeout: 30s)?
  assert done != null, "the build did not stop on TERM"
  assert done.status.shell_code()? == 143
  assert !(fx.repo / ".out/asterinas-firecracker/generation.path").exists()?
}

test test_viability_restores_the_seed_when_the_test_seed_fails [fs, process, env, error] { |ctx|
  test.skip("needs a writable /dev/kvm") unless kvm_host.kvm_usable()?
  let restore_root = test.temp_dir(ctx, name: "viability-restore")?
  let restore_fx = fixture(restore_root)?
  let failed = run_viability(ctx, restore_fx, ["test"], {
    XSH_TEST: "tests/xsh/stdlib/numeric.xsh",
    FAKE_COMPOSE_FAIL: "3",
  })?
  assert failed.code == 3
  assert (restore_fx.repo / ".out/seed-runs").read_text()? == "seed-asterinas-shell\nseed\n"
}
