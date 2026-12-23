##! The XSH ports of the Asterinas cpu-budget and run-cancellable libraries and of run-ktest and build-native-fixture: the docker argument rewrite, the cancellation exit statuses, and the two command lines against a fake docker.
use infra.asterinas.cpu_budget
use infra.asterinas.ktest
use tests.system.fixtures.kvm_host

const RUNNER = p"tests/system/fixtures/cancellable-runner.xsh"
const INFRA = "infra/asterinas"
const IMAGE = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const COMMITTER = ["-c", "user.name=Asterinas", "-c", "user.email=asterinas-test@example.invalid"]

type Ran = {code: Int, out: Str, err: Str}
type Fixture = {format: Str, image: Str, xsh_commit: Str, root_sha256: Str, init_sha256: Str, products: Map[Str, Str], uid: Int, gid: Int, jobs: Int}

proc overlay(root: Path, extra: Map[Str, Str]) [env, error] -> Result[Map[Str, Bytes], Error] {
  var merged: Map[Str, Bytes] = {PATH: bytes.from_text(f"{root}/bin:{env.get_or("PATH", "/usr/bin:/bin")?}")}
  for {key, value} in extra {
    merged[key] = bytes.from_text(value)
  }
  merged
}

proc fake_docker(root: Path, body: Str) [fs, error] {
  fp"{root}/bin".mkdir(parents: true)?
  fp"{root}/bin/docker".write(f"#!/bin/sh\nfor a in \"$@\"; do printf '%s\\n' \"$a\"; done >> {root}/calls\nprintf -- '--\\n' >> {root}/calls\n{body}\n", mode: 0o755)?
}

proc calls(root: Path) [fs, error] -> Result[List[Str], Error] {
  if fp"{root}/calls".exists()? { fp"{root}/calls".read_text()?.split("--\n") |> where .!= "" } else { [] }
}

proc run_script(ctx: TestContext, root: Path, script: Path, arguments: List[Str], extra: Map[Str, Str]) [fs, process, env, error] -> Result[Ran, Error] {
  let out = fp"{root}/stdout"
  let err = fp"{root}/stderr"
  let command = process.command_argv(ctx.xsh_bin, [ctx.xsh_bin.display(), f"{script}", "--", @arguments], env: overlay(root, extra)?, stdout: out, stderr: err, timeout: 60s)
  let status = process.run(command)?
  {code: status.shell_code()?, out: out.read_text()?, err: err.read_text()?}
}

test test_docker_run_gets_the_granted_cpus_and_other_commands_do_not [error] {
  assert cpu_budget.docker_args(["run", "--rm", "image", "true"], "") == ["run", "--rm", "image", "true"]
  assert cpu_budget.docker_args(["run", "--rm", "image", "true"], "8,9,10,11") == ["run", "--cpuset-cpus=8,9,10,11", "--rm", "image", "true"]
  assert cpu_budget.docker_args(["image", "inspect", "image"], "8,9") == ["image", "inspect", "image"]
  assert cpu_budget.docker_args([], "8,9") == []
  assert cpu_budget.docker_args(["rm", "-f", "run"], "8") == ["rm", "-f", "run"]
}

test test_a_finished_command_returns_its_status_and_removes_its_container [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "cancellable-status")?
  fake_docker(root, "")?
  let ran = run_script(ctx, root, RUNNER, ["cname", "/bin/sh", "-c", "exit 7"], {})?
  assert ran.code == 7, ran.err
  assert calls(root)? == ["rm\n-f\ncname\n"]
  let unnamed = run_script(ctx, root, RUNNER, ["", "/bin/sh", "-c", "exit 0"], {})?
  assert unnamed.code == 0
  assert calls(root)? == ["rm\n-f\ncname\n"]
}

test test_nested_runners_get_a_shorter_grace_period [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "cancellable-grace")?
  fake_docker(root, "")?
  let expected: Map[Str, Str] = {"20": "17", "6": "3", "4": "1", "3": "1", "1": "1"}
  for {key: grace, value: nested} in expected {
    let ran = run_script(ctx, root, RUNNER, ["", "/bin/sh", "-c", "echo $LAPUTA_CANCEL_GRACE_SECONDS"], {LAPUTA_CANCEL_GRACE_SECONDS: grace})?
    assert ran.out.trim() == nested, f"grace {grace}: {ran.out} {ran.err}"
  }
}

proc wait_for(path: Path) [fs, time, error] {
  for _ in range(200) {
    return when path.exists()?
    time.sleep(50ms)
  }
  test.fail(f"{path} never appeared")?
}

proc interrupted(ctx: TestContext, root: Path, signal: Str, child_script: Str, grace: Str) [fs, process, env, time, error] -> Result[Int, Error] {
  fake_docker(root, "")?
  let command = process.command_argv(
    ctx.xsh_bin,
    [ctx.xsh_bin.display(), f"{RUNNER}", "--", "cname", "/bin/sh", "-c", child_script],
    env: overlay(root, {LAPUTA_CANCEL_GRACE_SECONDS: grace, MARKER_DIR: f"{root}"})?,
    stdout: fp"{root}/stdout",
    stderr: fp"{root}/stderr",
  )
  let runner = spawn command?
  defer runner.cancel(signal: "KILL", kill_after: 1s)
  wait_for(fp"{root}/started")?
  process.kill(runner.pid, signal)?
  let done = process.wait_timeout([runner], timeout: 30s)?
  assert done != null, "the runner did not stop"
  done.status.shell_code()?
}

test test_a_term_stops_the_client_removes_the_container_and_exits_143 [fs, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "cancellable-term")?
  let code = interrupted(ctx, root, "TERM", r"trap 'echo term > $MARKER_DIR/got; exit 0' TERM; echo $$ > $MARKER_DIR/started; while true; do sleep 0.1; done", "20")?
  assert code == 143
  assert fp"{root}/got".read_text()? == "term\n"
  assert calls(root)? == ["rm\n-f\ncname\n"]
}

test test_an_int_exits_130 [fs, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "cancellable-int")?
  let code = interrupted(ctx, root, "INT", r"echo $$ > $MARKER_DIR/started; while true; do sleep 0.1; done", "20")?
  assert code == 130
  assert calls(root)? == ["rm\n-f\ncname\n"]
}

test test_a_client_that_ignores_term_is_killed_after_the_grace_period [fs, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "cancellable-kill")?
  let code = interrupted(ctx, root, "TERM", r"trap '' TERM; echo $$ > $MARKER_DIR/started; while true; do sleep 0.1; done", "1")?
  assert code == 143
  let pid = fp"{root}/started".read_text()?.trim()
  assert !fp"/proc/{pid}".exists()?, "the client outlived the runner"
}

test test_a_failing_removal_is_retried_after_the_client_stops [fs, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "cancellable-retry")?
  let code = interrupted(ctx, root, "TERM", r"echo $$ > $MARKER_DIR/started; while true; do sleep 0.1; done", "20")?
  assert code == 143
  fp"{root}/calls".remove()?
  let flaky = test.temp_dir(ctx, name: "cancellable-retry-flaky")?
  fake_docker(flaky, "exit 1")?
  let command = process.command_argv(
    ctx.xsh_bin,
    [ctx.xsh_bin.display(), f"{RUNNER}", "--", "cname", "/bin/sh", "-c", r"echo $$ > $MARKER_DIR/started; while true; do sleep 0.1; done"],
    env: overlay(flaky, {MARKER_DIR: f"{flaky}"})?,
    stdout: fp"{flaky}/stdout",
    stderr: fp"{flaky}/stderr",
  )
  let runner = spawn command?
  defer runner.cancel(signal: "KILL", kill_after: 1s)
  wait_for(fp"{flaky}/started")?
  process.kill(runner.pid, "TERM")?
  let done = process.wait_timeout([runner], timeout: 30s)?
  assert done != null
  assert done.status.shell_code()? == 143
  assert calls(flaky)?.len() == 6
}

test test_an_interrupted_nested_runner_stops_its_child_and_exits_130 [fs, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "cancellable-nested")?
  fake_docker(root, "")?
  let inner_pid = fp"{root}/inner.pid"
  let child_pid = fp"{root}/started"
  let wrapper = fp"{root}/inner-wrapper.sh"
  wrapper.write(
    r"""#!/bin/sh
printf '%s\n' "$$" > "$MARKER_DIR/inner.pid"
exec "$XSH_BIN" "$RUNNER_SCRIPT" -- "" /bin/sh -c 'echo $$ > "$MARKER_DIR/started"; while true; do sleep 0.1; done'
""",
    mode: 0o755,
  )?
  let command = process.command_argv(
    ctx.xsh_bin,
    [ctx.xsh_bin.display(), f"{RUNNER}", "--", "", f"{wrapper}"],
    env: overlay(root, {MARKER_DIR: f"{root}", XSH_BIN: ctx.xsh_bin.display(), RUNNER_SCRIPT: RUNNER.display()})?,
    stdout: fp"{root}/stdout",
    stderr: fp"{root}/stderr",
  )
  let outer = spawn command?
  defer outer.cancel(signal: "KILL", kill_after: 1s)
  wait_for(inner_pid)?
  wait_for(child_pid)?
  let sleeper = child_pid.read_text()?.trim()
  let inner = inner_pid.read_text()?.trim().parse_int() ?? 0
  process.kill(inner, "INT")?
  let done = process.wait_timeout([outer], timeout: 30s)?
  assert done != null, "the outer runner did not stop"
  assert done.status.shell_code()? == 130
  for _ in range(200) {
    break when !fp"/proc/{sleeper}".exists()?
    time.sleep(25ms)
  }
  assert !fp"/proc/{sleeper}".exists()?, "the child of the interrupted nested runner outlived it"
}

test test_a_term_while_spawning_removes_the_created_child [fs, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "cancellable-spawn-race")?
  fake_docker(root, "")?
  let started = fp"{root}/started"
  let ready = fp"{root}/ready"
  let command = process.command_argv(
    ctx.xsh_bin,
    [ctx.xsh_bin.display(), f"{RUNNER}", "--", "", "/bin/sh", "-c", r"echo $$ > $MARKER_DIR/started; exec sleep 30"],
    env: overlay(root, {MARKER_DIR: f"{root}", RUNNER_READY_FILE: f"{ready}"})?,
    stdout: fp"{root}/stdout",
    stderr: fp"{root}/stderr",
  )
  let runner = spawn command?
  defer runner.cancel(signal: "KILL", kill_after: 1s)
  wait_for(ready)?
  process.kill(runner.pid, "TERM")?
  let done = process.wait_timeout([runner], timeout: 30s)?
  assert done != null, "the runner did not stop"
  assert done.status.shell_code()? == 143
  time.sleep(200ms)
  if started.exists() {
    let child = started.read_text()?.trim()
    for _ in range(200) {
      break when !fp"/proc/{child}".exists()?
      time.sleep(25ms)
    }
    assert !fp"/proc/{child}".exists()?, "a child spawned during termination survived"
  }
}

test test_a_container_created_after_termination_is_removed [fs, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "cancellable-delayed-container")?
  let state = fp"{root}/state"
  state.mkdir()?
  fake_docker(
    root,
    r"""case "$1" in
  rm)
    [ -e "$FAKE_DOCKER_STATE/$3" ] || exit 1
    rm -f -- "$FAKE_DOCKER_STATE/$3"
    ;;
  run)
    ( sleep 0.6; : > "$FAKE_DOCKER_STATE/$3" ) > /dev/null 2>&1 &
    if [ -n "${FAKE_DOCKER_RUN_PID:-}" ]; then printf '%s\n' "$$" > "$FAKE_DOCKER_RUN_PID"; exec sleep 30; fi
    ;;
esac""",
  )?
  let client = fp"{root}/client.pid"
  let command = process.command_argv(
    ctx.xsh_bin,
    [ctx.xsh_bin.display(), f"{RUNNER}", "--", "case-3", "docker", "run", "--name", "case-3"],
    env: overlay(root, {FAKE_DOCKER_STATE: f"{state}", FAKE_DOCKER_RUN_PID: f"{client}"})?,
    stdout: fp"{root}/stdout",
    stderr: fp"{root}/stderr",
  )
  let runner = spawn command?
  defer runner.cancel(signal: "KILL", kill_after: 1s)
  wait_for(client)?
  process.kill(runner.pid, "TERM")?
  let done = process.wait_timeout([runner], timeout: 30s)?
  assert done != null, "the runner did not stop"
  assert done.status.shell_code()? == 143
  time.sleep(1200ms)
  assert !(state / "case-3").exists()?, "a container created after termination survived"
}

const OSDK_OUTPUT = "test a ... ok\ntest result: ok. 3 passed; 0 failed\n"

test test_ktest_reads_the_toolchain_and_the_result_lines [error] {
  assert ktest.toolchain("[toolchain]\nchannel = \"nightly-2025-02-01\"\n") == "nightly-2025-02-01"
  assert ktest.toolchain("[toolchain]\nchannel = \"stable\"\n") == null
  assert ktest.passed(0, OSDK_OUTPUT)
  assert !ktest.passed(3, OSDK_OUTPUT)
  assert !ktest.passed(0, "test result: ok. 0 passed; 0 failed\n")
  assert !ktest.passed(0, "test result: FAILED. 1 passed; 1 failed\ntest result: ok. 3 passed; 0 failed\n")
  assert !ktest.passed(0, "nothing\n")
  assert ktest.passed(0, "\x1b[32mtest result: ok. 2 passed; 0 failed\x1b[0m\r\n")
  assert ktest.summary("\x1b[32mtest a ... ok\x1b[0m\r\nnoise\r\npanicked at x\nktest runner\ntest result: ok. 1 passed; 0 failed\n") == ["test a ... ok", "panicked at x", "ktest runner", "test result: ok. 1 passed; 0 failed"]
}

test test_ktest_tail_keeps_the_last_lines [error] {
  let lines = [f"line {n}" for n in range(60)]
  let text = lines.join("\n") + "\n"
  let tail = ktest.tail(text, 40)
  assert tail.split("\n")[0] == "line 20"
  assert tail.ends_with("line 59\n")
  assert ktest.tail("a\nb\n", 40) == "a\nb\n"
  assert ktest.tail("a\nb", 40) == "a\nb"
}

test test_ktest_docker_arguments_name_the_newest_osdk_and_the_toolchain [error] {
  let argv = ktest.docker_args(p"/r/asterinas", p"/r/.cache/asterinas", "kernel/core", "asterinas/dev:0.1", ["--env", "RUSTUP_TOOLCHAIN=nightly-2025-02-01"], "8", "0.10.0")
  assert argv[0] == "run" and argv[1] == "--rm"
  assert "type=bind,src=/r/asterinas,dst=/src/asterinas" in argv
  assert "/src/asterinas/kernel/core" in argv
  assert "RUSTUP_TOOLCHAIN=nightly-2025-02-01" in argv
  assert "/work/asterinas/osdk/0.10.0/bin/cargo-osdk" in argv
  assert argv[argv.len() - 4..] == ["asterinas/dev:0.1", "osdk", "test", "--target-arch=x86_64"]
}

proc ktest_root(ctx: TestContext) [fs, process, error] -> Result[Path, Error] {
  let root = test.temp_dir(ctx, name: "ktest")?
  fp"{root}/{INFRA}".mkdir(parents: true)?
  for name in ["run-ktest.xsh", "ktest.xsh", "cpu_budget.xsh", "rust_toolchain.xsh", "setup_inputs.xsh", "cancellable.xsh"] {
    fp"{INFRA}/{name}".copy(to: fp"{root}/{INFRA}/{name}")?
  }
  fp"{root}/asterinas/ostd".mkdir(parents: true)?
  fp"{root}/asterinas/.cargo".mkdir(parents: true)?
  fp"{root}/asterinas/ostd/Cargo.toml".write("[package]\n")?
  fp"{root}/asterinas/.cargo/config.toml".write("cfg\n")?
  fp"{root}/asterinas/DOCKER_IMAGE_VERSION".write("0.1.0\n")?
  fp"{root}/asterinas/rust-toolchain.toml".write("[toolchain]\nchannel = \"nightly-2025-02-01\"\n")?
  let rust_archive = fp"{root}/.cache/asterinas/rust-toolchain/nightly-2025-02-01/rustc-nightly.tar.xz"
  rust_archive.parent().mkdir(parents: true)?
  fp"{root}/rustc-nightly/rustc/bin".mkdir(parents: true)?
  fp"{root}/rustc-nightly/rustc/bin/rustc".write("rustc\n")?
  archive.create(rust_archive, root, [p"rustc-nightly/rustc/bin/rustc"], .Tar, compression: .Xz)?
  fp"{root}/{INFRA}/rust-toolchain.lock".write(f"channel nightly-2025-02-01\narchive rustc-nightly.tar.xz {hash.digest_file(rust_archive, "sha256")?.hex()}\n")?
  for version in ["0.9.4", "0.10.0"] {
    fp"{root}/.cache/asterinas/osdk/{version}/bin".mkdir(parents: true)?
    fp"{root}/.cache/asterinas/osdk/{version}/bin/cargo-osdk".write("#!/bin/sh\n", mode: 0o755)?
  }
  let old = process.run(process.command_argv("touch", ["touch", "-d", "2024-01-01", f"{root}/.cache/asterinas/osdk/0.9.4/bin/cargo-osdk"]))?
  assert old.ok
  root
}

test test_run_ktest_refuses_a_missing_crate_and_extra_arguments [fs, process, env, error] { |ctx|
  let root = ktest_root(ctx)?
  let missing = run_script(ctx, root, fp"{root}/{INFRA}/run-ktest.xsh", ["nocrate"], {})?
  assert missing.code == 2
  assert f"run-ktest: no crate at {root.resolve()?}/asterinas/nocrate" in missing.err, missing.err
  let none = run_script(ctx, root, fp"{root}/{INFRA}/run-ktest.xsh", [], {})?
  assert none.code == 2
  let extra = run_script(ctx, root, fp"{root}/{INFRA}/run-ktest.xsh", ["ostd", "extra"], {})?
  assert extra.code == 2
}

test test_run_ktest_runs_the_newest_osdk_in_docker_and_reports_the_result [fs, process, env, error] { |ctx|
  test.skip("needs a writable /dev/kvm") unless kvm_host.kvm_usable()?
  let root = ktest_root(ctx)?
  fp"{root}/output".write("\x1b[32mtest a ... ok\x1b[0m\r\nnoise\r\ntest result: ok. 2 passed; 0 failed\r\n")?
  fake_docker(root, f"cat {root}/output")?
  let script = fp"{root}/{INFRA}/run-ktest.xsh"
  let passed = run_script(ctx, root, script, ["ostd"], {CPU_SLOT_CPUS: "4,5", CARGO_BUILD_JOBS: "3"})?
  assert passed.code == 0, passed.err
  assert passed.out == "test a ... ok\ntest result: ok. 2 passed; 0 failed\n"
  let argv = calls(root)?[0].split("\n")
  assert argv[0] == "run" and argv[1] == "--cpuset-cpus=4,5"
  assert "CARGO_BUILD_JOBS=3" in argv
  assert "/work/asterinas/osdk/0.10.0/bin/cargo-osdk" in argv
  assert "RUSTUP_TOOLCHAIN=nightly-2025-02-01" in argv
  assert "asterinas/dev:0.1.0" in argv
  for image in ["ext2", "exfat", "ltp_dev", "nvme0n1"] {
    assert fp"{root}/asterinas/test/initramfs/build/{image}.img".metadata()?.size == 8 * 1024 * 1024
  }
  fp"{root}/output".write("test a ... FAILED\ntest result: FAILED. 0 passed; 1 failed\n")?
  let failed = run_script(ctx, root, script, ["ostd"], {})?
  assert failed.code == 1
  assert "run-ktest: ostd kernel tests failed; tail follows" in failed.err
  assert "test result: FAILED" in failed.err
  fp"{root}/output".write(OSDK_OUTPUT)?
  fake_docker(root, f"cat {root}/output; exit 3")?
  assert run_script(ctx, root, script, ["ostd"], {})?.code == 1
  let rust_archive = fp"{root}/.cache/asterinas/rust-toolchain/nightly-2025-02-01/rustc-nightly.tar.xz"
  rust_archive.remove()?
  let unfetched = run_script(ctx, root, script, ["ostd"], {})?
  assert unfetched.code == 1
  assert "run-ktest: Rust archive rustc-nightly.tar.xz is not fetched; run make asterinas-fetch" in unfetched.err, unfetched.err
  fp"{root}/.cache/asterinas/osdk".remove()?
  let absent = run_script(ctx, root, script, ["ostd"], {})?
  assert absent.code == 1
  assert "cargo-osdk is not installed" in absent.err
}

const BUILDING_DOCKER = r"""case "$1" in
  image) echo '[{"Config":{"Env":["A=1","SPACED=a b"]}}]' ;;
  create) echo cid123 ;;
  export) printf 'tar' > "$3" ;;
  run) for a in "$@"; do case "$a" in type=bind,src=*,dst=/stage) s=${a#type=bind,src=}; printf 'root-image' > "${s%,dst=/stage}/root.ext2" ;; esac; done ;;
esac"""

proc git(dir: Path, arguments: List[Str]) [process, error] -> Result[Str, Error] {
  let out = run.capture --text git -C $dir @arguments
  assert out.status.ok, out.stderr
  out.stdout.trim()
}

proc fixture_inputs(ctx: TestContext) [fs, process, error] -> Result[Path, Error] {
  let root = test.temp_dir(ctx, name: "native-fixture")?
  fp"{root}/{INFRA}".mkdir(parents: true)?
  for name in ["build-native-fixture.xsh", "cancellable.xsh", "xsh_source.xsh", "native-fixture-root.xsh"] {
    fp"{INFRA}/{name}".copy(to: fp"{root}/{INFRA}/{name}")?
  }
  fp"{root}/guest/asterinas/native".mkdir(parents: true)?
  fp"{root}/guest/asterinas/native/init.sh".write("echo init\n")?
  fp"{root}/xsh/dev".mkdir(parents: true)?
  fp"{root}/xsh/dev/musl-linker.sh".write("#!/bin/sh\n")?
  let _ = git(fp"{root}/xsh", ["init", "-q"])?
  let _ = git(fp"{root}/xsh", [@COMMITTER, "add", "--all"])?
  let _ = git(fp"{root}/xsh", [@COMMITTER, "commit", "-qm", "xsh"])?
  fp"{root}/products".mkdir()?
  for product in ["xsh", "xsht", "xshi", "xsh-test-helper"] {
    fp"{root}/products/{product}".write(f"binary {product}", mode: 0o755)?
  }
  root
}

proc fixture_arguments(root: Path, image: Str, output: Str) -> List[Str] {
  [f"{root}/xsh", f"{root}/products", image, output]
}

test test_native_fixture_refuses_bad_inputs_before_it_touches_docker [fs, process, env, error] { |ctx|
  let root = fixture_inputs(ctx)?
  fake_docker(root, "")?
  let script = fp"{root}/{INFRA}/build-native-fixture.xsh"
  let bad = run_script(ctx, root, script, fixture_arguments(root, "sha256:short", f"{root}/out"), {})?
  assert bad.code == 2
  assert "native fixture requires an immutable Docker image ID" in bad.err
  fp"{root}/exists".mkdir()?
  let present = run_script(ctx, root, script, fixture_arguments(root, IMAGE, f"{root}/exists"), {})?
  assert present.code == 2
  assert f"native fixture output already exists: {root.resolve()?}/exists" in present.err, present.err
  fp"{root}/xsh/untracked".write("dirty")?
  let dirty = run_script(ctx, root, script, fixture_arguments(root, IMAGE, f"{root}/out"), {})?
  assert dirty.code == 2
  assert "native fixture requires a clean XSH checkout" in dirty.err
  fp"{root}/xsh/untracked".remove()?
  fp"{root}/products/xshi".remove()?
  let missing = run_script(ctx, root, script, fixture_arguments(root, IMAGE, f"{root}/out"), {})?
  assert missing.code == 2
  assert "native fixture product missing: xshi" in missing.err
  assert calls(root)? == []
}

test test_native_fixture_stages_the_root_through_docker_and_records_it [fs, process, env, error] { |ctx|
  test.skip("needs the qualified mold linker at /usr/local/bin/mold") unless p"/usr/local/bin/mold".exists()?
  let root = fixture_inputs(ctx)?
  fake_docker(root, BUILDING_DOCKER)?
  let script = fp"{root}/{INFRA}/build-native-fixture.xsh"
  let built = run_script(ctx, root, script, fixture_arguments(root, IMAGE, f"{root}/sub/fixture"), {})?
  assert built.code == 0, built.err
  let output = fp"{root.resolve()?}/sub/fixture"
  assert built.out == f"native fixture: {output}\n"
  assert fp"{output}/image.env".read_text()? == "A=1\nSPACED=a b\n"
  assert fp"{output}/build-root.xsh".read_text()? == fp"{INFRA}/native-fixture-root.xsh".read_text()?
  assert fp"{output}/root.ext2".metadata()?.mode % 0o1000 == 0o444
  assert !fp"{output}/source".exists()?
  let fixture = json.decode(fp"{output}/fixture.json".read_text()?)?.require(Fixture)?
  assert fixture.format == "xsh-native-fixture-1"
  assert fixture.image == IMAGE
  assert fixture.xsh_commit == git(fp"{root}/xsh", ["rev-parse", "HEAD"])?
  assert fixture.root_sha256 == hash.digest_file(fp"{output}/root.ext2", "sha256")?.hex()
  assert fixture.init_sha256 == hash.digest_file(fp"{root}/guest/asterinas/native/init.sh", "sha256")?.hex()
  assert fixture.products["xsh-test-helper"] == hash.digest_file(fp"{root}/products/xsh-test-helper", "sha256")?.hex()
  assert fixture.uid == 1000 and fixture.gid == 1000 and fixture.jobs == 1
  let run_call = (calls(root)? |> where .starts_with("run\n") |> collect)[0].split("\n")
  assert "--cpus=2" in run_call and "--memory=4g" in run_call and "--network" in run_call
  let mounts = [word for word in run_call if "dst=/inputs/xsh,readonly" in word]
  assert mounts.len() == 1, run_call.join(" ")
  assert run_call[run_call.len() - 5..] == ["--entrypoint", "/inputs/xsh", IMAGE, "/stage/build-root.xsh", ""]
}

test test_native_fixture_removes_its_container_when_interrupted [fs, process, env, error] { |ctx|
  test.skip("needs the qualified mold linker at /usr/local/bin/mold") unless p"/usr/local/bin/mold".exists()?
  let root = fixture_inputs(ctx)?
  let script = fp"{root}/{INFRA}/build-native-fixture.xsh"
  fake_docker(root, BUILDING_DOCKER.replace("echo cid123", with: r"echo cid123; kill -TERM $PPID"))?
  let creating = run_script(ctx, root, script, fixture_arguments(root, IMAGE, f"{root}/creating"), {})?
  assert creating.code == 143, creating.err
  assert "rm\ncid123\n" in calls(root)?
  assert (calls(root)? |> where .starts_with("export\n") |> collect).is_empty()
  assert !fp"{root}/creating".exists()?
  fp"{root}/calls".remove()?
  fake_docker(root, BUILDING_DOCKER.replace("  run) ", with: r"  run) kill -INT $PPID; exec sleep 30; "))?
  let building = run_script(ctx, root, script, fixture_arguments(root, IMAGE, f"{root}/building"), {})?
  assert building.code == 130, building.err
  let removed = calls(root)? |> where .starts_with("rm\n-f\nlaputa-native-fixture-build-") |> collect
  assert removed.len() == 1
  assert !fp"{root}/building".exists()?
}
