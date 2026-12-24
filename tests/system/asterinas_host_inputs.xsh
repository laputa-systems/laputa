##! The XSH ports of the Asterinas host tools that lived in asterinas_host.sh: clean, preflight, stage-xsh-test, cargo-input-digest, checkout-kernel and published-inputs.
use infra.asterinas.setup_inputs

const INFRA = "infra/asterinas"
const COMMITTER = ["-c", "user.name=Asterinas", "-c", "user.email=asterinas-test@example.invalid"]

type Ran = {code: Int, out: Str, err: Str}
type Published = {kernel: Path, xsh: Path, kernel_commit: Str, xsh_commit: Str}

proc overlay(root: Path, extra: Map[Str, Str]) -> Result[Map[Str, Bytes], Error] {
  var merged: Map[Str, Bytes] = {
    PATH: bytes.from_text(f"{root}/bin:{env.get_or("PATH", "/usr/bin:/bin")?}"),
    XSH_MODULE_PATH: bytes.from_text(f"{root}"),
  }
  for {key, value} in extra {
    merged[key] = bytes.from_text(value)
  }
  merged
}

proc run_script(
  ctx: TestContext,
  cwd: Path,
  script: Path,
  arguments: List[Str],
  extra: Map[Str, Str],
) -> Result[Ran, Error] {
  let out = fp"{cwd}/test.stdout"
  let err = fp"{cwd}/test.stderr"
  let command = process.command_argv(
    f"{ctx.xsh_bin}",
    [f"{ctx.xsh_bin}", f"{script}", "--", @arguments],
    cwd: cwd,
    env: overlay(cwd, extra)?,
    stdout: out,
    stderr: err,
    timeout: 120s,
  )
  let status = process.run(command)?
  {code: status.shell_code()?, out: out.read_text()?, err: err.read_text()?}
}

proc write_script(path: Path, body: Str) {
  path.write(body, mode: 0o755)
}

proc copy_files(root: Path, names: List[Str]) {
  fp"{root}/{INFRA}".mkdir(parents: true)
  for name in names {
    fp"{INFRA}/{name}".copy(to: fp"{root}/{INFRA}/{name}", overwrite: true)
  }
}

proc copy_seed(root: Path) {
  fp"{root}/seed".mkdir(parents: true)
  p"seed/xsh_seed.xsh".copy(to: fp"{root}/seed/xsh_seed.xsh", overwrite: true)
}

proc git(dir: Path, arguments: List[Str]) [process, error] -> Result[Str, Error] {
  let out = run.capture --text git -C $dir @arguments
  assert out.status.ok, out.stderr
  out.stdout.trim()
}

proc init_repo(dir: Path) [process, fs, error] {
  dir.mkdir(parents: true)?
  let status = run.status git -C $dir init -q
  assert status.ok
  let _ = run.status git -C $dir config user.email "asterinas-test@example.invalid"
  let _ = run.status git -C $dir config user.name "Asterinas"
}

proc git_digest(dir: Path, archive: Path) [process, fs, error] -> Result[Str, Error] {
  let status = process.run(
    process.command_argv("git", ["git", "-C", f"{dir}", "archive", "--format=tar", "HEAD"], stdout: archive),
  )?
  assert status.ok
  hash.digest_file(archive, "sha256")?.hex()
}

test test_clean_removes_outputs_and_only_digest_named_xsh_test_images [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "asterinas-clean")?
  let base = root.resolve()?
  let test_root = base / "repo"
  let fake_bin = base / "clean-bin"
  copy_files(test_root, ["clean.xsh", "cancellable.xsh"])
  copy_seed(test_root)
  p"infra/asterinas/inputs.lock".copy(to: test_root / "infra/asterinas/inputs.lock", overwrite: true)?
  for path in [
    ".out/asterinas-firecracker/builds/test",
    ".cache/asterinas/source",
    ".out/artifacts/x86_64",
    ".out/world/x86_64",
    ".cache/sources/sha256",
    "target/laputa",
  ] {
    (test_root / path).mkdir(parents: true)?
  }
  fp"{test_root}/.out/asterinas-firecracker/builds/test/kernel.elf".write("backend output\n")
  fp"{test_root}/.cache/asterinas/source/HEAD".write("backend source\n")
  fp"{test_root}/.out/artifacts/x86_64/receipt.json".write("shared artifact\n")
  fp"{test_root}/.out/world/x86_64/plan.json".write("shared plan\n")
  fp"{test_root}/.cache/sources/sha256/input".write("shared source\n")
  fp"{test_root}/target/laputa/profile.img".write("profile output\n")
  fake_bin.mkdir(parents: true)?
  write_script(
    fake_bin / "make",
    r"""#!/bin/sh
set -eu
[ "$1" = -C ] && [ "$2" = "$ASTERINAS_TEST_REPO" ] && [ "$3" = distclean ]
rm -rf -- "$2/.out" "$2/target" "$2/.cache"
""",
  )
  write_script(
    fake_bin / "docker",
    r"""#!/bin/sh
set -eu
[ "$1" = image ] || exit 2
case "$2" in
  ls)
    [ "$3" = --format ] && [ "$5" = xsh-test ] || exit 2
    printf '%s\n' xsh-test:latest xsh-test:e813657fed6650ee xsh-test:0123456789abcdef
    ;;
  inspect)
    case "$3" in
      xsh-test:e813657fed6650ee|xsh-test:0123456789abcdef|asterinas/dev:"$ASTERINAS_TEST_DEV_IMAGE") ;;
      *) exit 2 ;;
    esac
    ;;
  rm)
    [ "$3" = --force ] && [ "$4" != xsh-test:latest ] || exit 2
    printf '%s\n' "$*" >> "$ASTERINAS_TEST_DOCKER_LOG"
    ;;
  *) exit 2 ;;
esac
""",
  )
  let log = base / "clean-images.log"
  let ran = run_script(
    ctx,
    test_root,
    test_root / INFRA / "clean.xsh",
    [],
    {
      PATH: f"{fake_bin}:{env.get_or("PATH", "/usr/bin:/bin")?}",
      ASTERINAS_TEST_REPO: f"{test_root}",
      ASTERINAS_TEST_DOCKER_LOG: f"{log}",
      ASTERINAS_TEST_DEV_IMAGE: "0.19.0-20261119",
    },
  )?
  assert ran.code == 0, ran.err
  assert ran.out == "" and ran.err == ""
  assert ran.code == 0
  assert ! (test_root / ".out").exists()? and ! (test_root / "target").exists()? and ! (test_root / ".cache").exists()?
  assert log.read_text()? ==
    "image rm --force xsh-test:e813657fed6650ee\nimage rm --force xsh-test:0123456789abcdef\nimage rm --force asterinas/dev:0.19.0-20261119\n"
}

test test_clean_rejects_a_missing_or_malformed_inputs_lock [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "asterinas-clean-lock")?
  let test_root = root.resolve()? / "repo"
  copy_files(test_root, ["clean.xsh", "cancellable.xsh"])
  copy_seed(test_root)
  let missing = run_script(ctx, test_root, test_root / INFRA / "clean.xsh", [], {})?
  assert missing.code == 1
  assert "inputs.lock" in missing.err
  fp"{test_root}/infra/asterinas/inputs.lock".write("export ASTERINAS_DEV_IMAGE_VERSION=0.19.0\n")
  let malformed = run_script(ctx, test_root, test_root / INFRA / "clean.xsh", [], {})?
  assert malformed.code == 1
  assert "inputs.lock" in malformed.err
}

test test_host_validation_rejects_unsupported_systems [error] {
  assert setup_inputs.host_error("Darwin", "x86_64", "Firecracker") == "Firecracker requires a Linux host"
  assert setup_inputs.host_error("Linux", "aarch64", "Firecracker") == "Firecracker requires x86_64, found aarch64"
  assert setup_inputs.host_error("Linux", "x86_64", "Firecracker") == null
  assert setup_inputs.host_error("Darwin", "x86_64", "Firecracker setup") == "Firecracker setup requires a Linux host"
  assert setup_inputs.host_error("Linux", "aarch64", "Firecracker setup") == "Firecracker setup requires x86_64, found aarch64"
}

proc stage_snapshot(root: Path) -> Result[Path, Error] {
  let snapshot = root / "xsh"
  fp"{snapshot}/tests/xsh/stdlib".mkdir(parents: true)?
  (snapshot / "docs").mkdir(parents: true)?
  (snapshot / "core/tests").mkdir(parents: true)?
  (snapshot / "dev/tests").mkdir(parents: true)?
  (snapshot / "showcase/tests").mkdir(parents: true)?
  (snapshot / "core/tests/fixtures/util-linux/paths/bind/target").mkdir(parents: true)?
  fp"{snapshot}/tests/xsh/stdlib/fs.xsh".write("test selected_module { assert true }\n")
  fp"{snapshot}/docs/SPEC.md".write("XSH specification fixture\n")
  fp"{snapshot}/xsht-config.ini".write(
    "module_path = .\ntest_roots = core/tests\n  dev/tests\n  tests\n  showcase/tests\n",
  )
  fp"{snapshot}/core/tests/test-core.xsh".write("test core_suite_fixture { assert true }\n")
  fp"{snapshot}/dev/tests/test-dev.xsh".write("test dev_suite_fixture { assert true }\n")
  fp"{snapshot}/showcase/tests/test-showcase.xsh".write("test showcase_suite_fixture { assert true }\n")
  fp"{snapshot}/core/tests/fixtures/util-linux/paths/bind/target/sentinel".write("keep\n")
  (snapshot / ".envrc").write("export UNRELATED=1\n")
  init_repo(snapshot)
  let _ = git(snapshot, ["add", "tests", "docs", "core", "dev", "showcase", "xsht-config.ini", ".envrc"])?
  let _ = git(snapshot, ["commit", "-qm", "initial"])?
  snapshot
}

test test_stage_xsh_test_stages_selections_and_replaces_the_overlay [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "asterinas-stage")?
  let base = root.resolve()?
  let snapshot = stage_snapshot(base)?
  let output = base / "out"
  let script = p"infra/asterinas/stage-xsh-test.xsh"
  let repo_root = fs.cwd()?
  let first = run_script(ctx, base, repo_root / script, [f"{snapshot}", "tests/xsh/stdlib/fs.xsh", f"{output}"], {})?
  assert first.code == 0, first.err
  assert first.err == ""
  let initial_sha = git_digest(snapshot, base / "initial.tar")?
  assert first.out == f"{output}/xsh-test-overlay\ntests/xsh/stdlib/fs.xsh\n{initial_sha}\n", first.out
  let overlay = output / "xsh-test-overlay"
  let source = overlay / "usr/lib/asterinas/xsh-source"
  assert fp"{source}/tests/xsh/stdlib/fs.xsh".read_text()? == "test selected_module { assert true }\n"
  assert fp"{source}/docs/SPEC.md".read_text()? == "XSH specification fixture\n"
  assert !(source / ".git").exists()?
  assert !(source / ".envrc").exists()?
  assert "profile\": \"asterinas-viability-xsh-test\"" in fp"{overlay}/overlay.json".read_text()?
  assert fp"{source}/core/tests/fixtures/util-linux/paths/bind/target/sentinel".read_text()? == "keep\n"
  assert (output / "xsh-test.selection").read_text()? == "tests/xsh/stdlib/fs.xsh\n"

  fp"{snapshot}/tests/xsh/stdlib/fs.xsh".write("test selected_module { assert 42 == 42 }\n")
  let _ = git(snapshot, ["add", "tests/xsh/stdlib/fs.xsh"])?
  let _ = git(snapshot, ["commit", "-qm", "change selected XSH test"])?
  let changed = run_script(ctx, base, repo_root / script, [f"{snapshot}", "tests/xsh/stdlib/fs.xsh", f"{output}"], {})?
  assert changed.code == 0, changed.err
  let changed_sha = git_digest(snapshot, base / "changed.tar")?
  let changed_lines = changed.out.split("\n")
  assert changed_lines[2] == changed_sha and changed_sha != initial_sha
  assert fp"{source}/tests/xsh/stdlib/fs.xsh".read_text()? == fp"{snapshot}/tests/xsh/stdlib/fs.xsh".read_text()?

  let core = run_script(ctx, base, repo_root / script, [f"{snapshot}", "core/tests/test-core.xsh", f"{output}"], {})?
  assert core.code == 0, core.err
  assert core.out.split("\n")[1] == "core/tests/test-core.xsh"
  assert fp"{source}/core/tests/test-core.xsh".exists()?

  let exact = run_script(
    ctx,
    base,
    repo_root / script,
    [f"{snapshot}", "core/tests/test-core.xsh::core_suite_fixture", f"{output}"],
    {},
  )?
  assert exact.code == 0, exact.err
  assert exact.out.split("\n")[1] == "core/tests/test-core.xsh::core_suite_fixture"
  assert (output / "xsh-test.selection").read_text()? == "core/tests/test-core.xsh::core_suite_fixture\n"
  assert !(overlay / "usr/lib/asterinas/xsh-test.selection").exists()?

  let batch = run_script(
    ctx,
    base,
    repo_root / script,
    [f"{snapshot}", "core/tests/test-core.xsh  tests/xsh/stdlib/fs.xsh", f"{output}"],
    {},
  )?
  assert batch.code == 0, batch.err
  assert batch.out.split("\n")[1] == "core/tests/test-core.xsh tests/xsh/stdlib/fs.xsh"
  assert (output / "xsh-test.selection").read_text()? == "core/tests/test-core.xsh\ntests/xsh/stdlib/fs.xsh\n"
}

test test_stage_xsh_test_rejects_invalid_selections_without_touching_the_previous_one [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "asterinas-stage-invalid")?
  let base = root.resolve()?
  let snapshot = stage_snapshot(base)?
  let output = base / "out"
  let script = fs.cwd()? / "infra/asterinas/stage-xsh-test.xsh"
  let seeded = run_script(ctx, base, script, [f"{snapshot}", "tests/xsh/stdlib/fs.xsh", f"{output}"], {})?
  assert seeded.code == 0, seeded.err
  let before = hash.digest_file(output / "xsh-test.selection", "sha256")?.hex()
  fp"{snapshot}/tests/xsh/stdlib/escape.xsh".symlink(to: base / "outside-test.xsh")
  (base / "outside-test.xsh").write("outside\n")
  for selection in [
    "../tests/xsh/stdlib/fs.xsh",
    "core/tests/../../tests/xsh/stdlib/fs.xsh",
    "tests/xsh/stdlib/escape.xsh",
    "tests/xsh/stdlib/missing.xsh",
    "core/tests/test-core.xsh tests/xsh/stdlib/missing.xsh",
    "all core/tests/test-core.xsh",
    "",
  ] {
    let rejected = run_script(ctx, base, script, [f"{snapshot}", selection, f"{output}"], {})?
    assert rejected.code == 2, f"{selection}: {rejected.code} {rejected.err}"
    assert rejected.err != "", selection
    assert hash.digest_file(output / "xsh-test.selection", "sha256")?.hex() == before, selection
  }
  let usage = run_script(ctx, base, script, [f"{snapshot}", "tests/xsh/stdlib/fs.xsh"], {})?
  assert usage.code == 2
  assert usage.err == "asterinas-test: usage: stage-xsh-test.xsh XSH_SNAPSHOT TEST_SELECTION OUTPUT_DIR\n"
}

test test_stage_xsh_test_stages_the_full_suite_and_removes_envrc [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "asterinas-stage-all")?
  let base = root.resolve()?
  let snapshot = stage_snapshot(base)?
  let output = base / "out"
  let script = fs.cwd()? / "infra/asterinas/stage-xsh-test.xsh"
  let initial = run_script(ctx, base, script, [f"{snapshot}", "all", f"{output}"], {})?
  assert initial.code == 0, initial.err
  let initial_sha = git_digest(snapshot, base / "all-initial.tar")?
  let lines = initial.out.split("\n")
  assert lines[0] == f"{output}/xsh-test-overlay" and lines[1] == "all" and lines[2] == initial_sha
  let source = output / "xsh-test-overlay/usr/lib/asterinas/xsh-source"
  assert fp"{source}/xsht-config.ini".exists()?
  assert fp"{source}/core/tests/test-core.xsh".exists()?
  assert fp"{source}/dev/tests/test-dev.xsh".exists()?
  assert fp"{source}/tests/xsh/stdlib/fs.xsh".exists()?
  assert fp"{source}/showcase/tests/test-showcase.xsh".exists()?
  assert !(source / ".git").exists()?
  assert !(source / ".envrc").exists()?
  fp"{snapshot}/dev/tests/test-dev.xsh".write("test dev_suite_fixture { assert 42 == 42 }\n")
  let _ = git(snapshot, ["add", "dev/tests/test-dev.xsh"])?
  let _ = git(snapshot, ["commit", "-qm", "change full XSH suite input"])?
  let changed = run_script(ctx, base, script, [f"{snapshot}", "all", f"{output}"], {})?
  assert changed.code == 0, changed.err
  let changed_sha = git_digest(snapshot, base / "all-changed.tar")?
  assert changed.out.split("\n")[2] == changed_sha and changed_sha != initial_sha
}

test test_cargo_input_digest_is_location_independent_and_covers_each_input [fs, process, env, error] { |ctx|
  let first = test.temp_dir(ctx, name: "cargo-digest-first")?
  let second = test.temp_dir(ctx, name: "cargo-digest-second")?
  for directory in [first / "kernel", second / "another-name"] {
    (directory / "osdk").mkdir(parents: true)?
    (directory / ".cargo").mkdir(parents: true)?
    fp"{directory}/Cargo.lock".write("lock\n")
    fp"{directory}/osdk/Cargo.lock".write("osdk lock\n")
    fp"{directory}/.cargo/config.toml".write("registry\n")
  }
  let one = setup_inputs.cargo_input_digest(first / "kernel")?
  let two = setup_inputs.cargo_input_digest(second / "another-name")?
  assert one == two
  let listing = cd (first / "kernel") {
    run.capture --text sha256sum Cargo.lock osdk/Cargo.lock .cargo/config.toml
  }?
  assert listing.status.ok
  assert one == hash.sha256(bytes.from_text(listing.stdout)).hex()
  for input in ["Cargo.lock", "osdk/Cargo.lock", ".cargo/config.toml"] {
    let original = fp"{first}/kernel/{input}".read_text()?
    fp"{first}/kernel/{input}".write(f"{original}changed\n")
    assert setup_inputs.cargo_input_digest(first / "kernel")? != one, input
    fp"{first}/kernel/{input}".write(original)
  }
  assert setup_inputs.cargo_input_digest(first / "missing") is Err(_)
}

proc checkout_driver(root: Path) [fs, error] {
  let driver = root / "checkout-driver.xsh"
  driver.write(
    r"""use infra.asterinas.cancellable
use infra.asterinas.setup_inputs

proc main() [fs, process, env, io, time, error] {
  cancellable.install()
  setup_inputs.checkout_kernel(fp"{args[0]}")
}

main()
""",
    mode: 0o755,
  )
}

proc run_checkout(ctx: TestContext, cwd: Path, driver: Path, repo: Path, extra: Map[Str, Str]) -> Result[Ran, Error] {
  let out = fp"{cwd}/checkout.stdout"
  let err = fp"{cwd}/checkout.stderr"
  let repo_root = fs.cwd()?
  var environment: Map[Str, Bytes] = {
    PATH: bytes.from_text(env.get_or("PATH", "/usr/bin:/bin")?),
    XSH_MODULE_PATH: bytes.from_text(f"{repo_root}"),
  }
  for {key, value} in extra {
    environment[key] = bytes.from_text(value)
  }
  let command = process.command_argv(
    f"{ctx.xsh_bin}",
    [f"{ctx.xsh_bin}", f"{driver}", "--", f"{repo}"],
    cwd: cwd,
    env: environment,
    stdout: out,
    stderr: err,
    timeout: 120s,
  )
  let status = process.run(command)?
  {code: status.shell_code()?, out: out.read_text()?, err: err.read_text()?}
}

test test_checkout_kernel_checks_out_the_gitlink_with_plain_git [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "asterinas-checkout")?
  let base = root.resolve()?
  let origin = base / "kernel-origin"
  let fixture = base / "kernel-fixture"
  let no_submodule_bin = base / "no-submodule-bin"
  init_repo(origin)
  fp"{origin}/kernel.txt".write("first\n")
  let _ = git(origin, ["add", "kernel.txt"])?
  let _ = git(origin, ["commit", "-qm", "first"])?
  let first_kernel = git(origin, ["rev-parse", "HEAD"])?
  init_repo(fixture)
  fp"{fixture}/.gitmodules".write(f"[submodule \"asterinas\"]\n\tpath = asterinas\n\turl = {origin}\n")
  let _ = git(fixture, ["update-index", "--add", "--cacheinfo", f"160000,{first_kernel},asterinas"])?
  no_submodule_bin.mkdir(parents: true)?
  let real_git = process.which("git")?
  write_script(
    no_submodule_bin / "git",
    r"""#!/bin/sh
for argument in "$@"; do
  if [ "$argument" = submodule ]; then
    printf "git: 'submodule' is not a git command\n" >&2
    exit 1
  fi
done
exec "$ASTERINAS_TEST_REAL_GIT" "$@"
""",
  )
  checkout_driver(base)
  let driver = base / "checkout-driver.xsh"
  let extra: Map[Str, Str] = {
    PATH: f"{no_submodule_bin}:{env.get_or("PATH", "/usr/bin:/bin")?}",
    ASTERINAS_TEST_REAL_GIT: f"{real_git}",
  }
  let first = run_checkout(ctx, base, driver, fixture, extra)?
  assert first.code == 0, first.err
  assert git(fixture / "asterinas", ["rev-parse", "HEAD"])? == first_kernel
  assert (fixture / "asterinas/.git").kind()? == "file"
  assert git(fixture / "asterinas", ["remote", "get-url", "origin"])? == f"{origin}"
  assert fp"{fixture}/asterinas/kernel.txt".read_text()? == "first\n"
  assert git(fixture / "asterinas", ["status", "--porcelain"])? == ""
  let again = run_checkout(ctx, base, driver, fixture, extra)?
  assert again.code == 0, again.err
  assert git(fixture / "asterinas", ["rev-parse", "HEAD"])? == first_kernel

  fp"{origin}/kernel.txt".write("second\n")
  let _ = git(origin, ["commit", "-qam", "second"])?
  let second_kernel = git(origin, ["rev-parse", "HEAD"])?
  let _ = git(fixture, ["update-index", "--cacheinfo", f"160000,{second_kernel},asterinas"])?
  let updated = run_checkout(ctx, base, driver, fixture, extra)?
  assert updated.code == 0, updated.err
  assert git(fixture / "asterinas", ["rev-parse", "HEAD"])? == second_kernel
  assert fp"{fixture}/asterinas/kernel.txt".read_text()? == "second\n"

  let _ = git(fixture, ["update-index", "--force-remove", "asterinas"])?
  (fixture / "asterinas").remove()
  (fixture / "asterinas").mkdir()
  fp"{fixture}/asterinas/stray.txt".write("stray\n")
  let _ = git(fixture, ["update-index", "--add", "--cacheinfo", f"160000,{second_kernel},asterinas"])?
  let stray = run_checkout(ctx, base, driver, fixture, extra)?
  assert stray.code == 1
  assert "not a git checkout" in stray.err, stray.err
  assert fp"{fixture}/asterinas/stray.txt".read_text()? == "stray\n"

  let bare = base / "not-gitlink"
  init_repo(bare)
  let rejected = run_checkout(ctx, base, driver, bare, extra)?
  assert rejected.code == 1
  assert "asterinas is not a gitlink of this repository" in rejected.err
}

proc write_rust_sums(root: Path, date: Str) {
  let sha256 = hash.sha256(b"rustc").hex()
  fp"{root}/{INFRA}/rust-toolchain.sums".write(f"{sha256}  https://static.rust-lang.org/dist/{date}/rustc-nightly.tar.xz\n")
}

proc published_fixture(ctx: TestContext, root: Path) -> Result[Published, Error] {
  copy_files(root, ["published-inputs.xsh", "setup_inputs.xsh", "cancellable.xsh", "ktest.xsh", "rust_toolchain.xsh"])
  write_rust_sums(root, "2026-09-01")
  copy_seed(root)
  let kernel = root / "origin-kernel"
  let xsh = root / "origin-xsh"
  init_repo(kernel)
  init_repo(xsh)
  fp"{kernel}/DOCKER_IMAGE_VERSION".write("1.2.3\n")
  fp"{kernel}/rust-toolchain.toml".write("[toolchain]\nchannel = \"nightly-2026-09-01\"\n")
  let _ = git(kernel, ["add", "DOCKER_IMAGE_VERSION", "rust-toolchain.toml"])?
  let _ = git(kernel, ["commit", "-qm", "kernel"])?
  fp"{xsh}/Dockerfile.test".write("FROM scratch\n")
  let _ = git(xsh, ["add", "Dockerfile.test"])?
  let _ = git(xsh, ["commit", "-qm", "xsh"])?
  let kernel_commit = git(kernel, ["rev-parse", "HEAD"])?
  let xsh_commit = git(xsh, ["rev-parse", "HEAD"])?
  init_repo(root)
  let _ = git(root, ["update-index", "--add", "--cacheinfo", f"160000,{kernel_commit},asterinas"])?
  Published(kernel: kernel, xsh: xsh, kernel_commit: kernel_commit, xsh_commit: xsh_commit)
}

proc write_published_lock(
  root: Path,
  kernel: Path,
  kernel_commit: Str,
  xsh: Path,
  xsh_commit: Str,
  dev_version: Str = "1.2.3",
) {
  fp"{root}/infra/asterinas/inputs.lock".write(
    f"ASTERINAS_REPOSITORY={kernel}\nASTERINAS_COMMIT={kernel_commit}\nASTERINAS_DEV_IMAGE_VERSION={dev_version}\nXSH_REPOSITORY={xsh}\nXSH_COMMIT={xsh_commit}\n",
  )
}

test test_published_inputs_accepts_matching_pins_and_rejects_unpublished_or_mismatched_ones [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "asterinas-published")?
  let base = root.resolve()?
  let fixture_root = base / "fixture"
  let published = published_fixture(ctx, fixture_root)?
  write_published_lock(fixture_root, published.kernel, published.kernel_commit, published.xsh, published.xsh_commit)
  let script = fixture_root / INFRA / "published-inputs.xsh"
  let ok = run_script(ctx, fixture_root, script, [], {})?
  assert ok.code == 0, ok.err
  assert ok.out == f"published-inputs: no kernel is built, so its compiler was not checked\npublished-inputs: kernel {published.kernel_commit} and XSH {published.xsh_commit} match the lock and the gitlink\n"

  let bundle = fixture_root / ".out/asterinas-firecracker/current"
  bundle.mkdir(parents: true)?
  (bundle / "kernel.elf").write("elf\n")
  (bundle / "manifest.json").write("{\"toolchain\": {\"rustc\": \"rustc 1.0.0-nightly (aaaaaaaaa 2026-08-31)\"}}\n")
  let tools = base / "tools"
  tools.mkdir(parents: true)?
  write_script(tools / "readelf", "#!/bin/sh\nprintf '  [     0]  rustc version %s\\n  [    36]  Linker: LLD 1\\n' \"$FAKE_KERNEL_RUSTC\"\n")
  let tool_path = f"{tools}:{env.get_or("PATH", "/usr/bin:/bin")?}"
  let recorded = run_script(ctx, fixture_root, script, [], {PATH: tool_path, FAKE_KERNEL_RUSTC: "1.0.0-nightly (aaaaaaaaa 2026-08-31)"})?
  assert recorded.code == 0, recorded.err
  let other = run_script(ctx, fixture_root, script, [], {PATH: tool_path, FAKE_KERNEL_RUSTC: "1.0.0-nightly (bbbbbbbbb 2026-09-05)"})?
  assert other.code == 1
  assert "was compiled by rustc 1.0.0-nightly (bbbbbbbbb 2026-09-05), but its manifest records rustc 1.0.0-nightly (aaaaaaaaa 2026-08-31)" in other.err, other.err
  bundle.remove()
  assert ok.err == ""
  let work_entries = fs.children(fixture_root / ".work/tmp")?
  var leftovers = 0
  for entry in work_entries {
    if entry.name.starts_with("published-inputs.") {
      leftovers += 1
    }
  }
  assert leftovers == 0

  fp"{published.kernel}/unpublished.txt".write("unpublished\n")
  let _ = git(published.kernel, ["add", "unpublished.txt"])?
  let _ = git(published.kernel, ["commit", "-qm", "unpublished"])?
  let unpublished = git(published.kernel, ["rev-parse", "HEAD"])?
  let _ = git(published.kernel, ["reset", "-q", "--hard", published.kernel_commit])?
  let _ = git(published.kernel, ["reflog", "expire", "--expire=now", "--all"])?
  let _ = git(published.kernel, ["gc", "-q", "--prune=now"])?
  write_published_lock(fixture_root, published.kernel, unpublished, published.xsh, published.xsh_commit)
  let _ = git(fixture_root, ["update-index", "--cacheinfo", f"160000,{unpublished},asterinas"])?
  let missing = run_script(ctx, fixture_root, script, [], {})?
  assert missing.code == 1
  assert "is not published" in missing.err, missing.err

  write_published_lock(fixture_root, published.kernel, published.kernel_commit, published.xsh, published.xsh_commit)
  let gitlink = run_script(ctx, fixture_root, script, [], {})?
  assert gitlink.code == 1
  assert "gitlink" in gitlink.err, gitlink.err

  let _ = git(fixture_root, ["update-index", "--cacheinfo", f"160000,{published.kernel_commit},asterinas"])?
  write_published_lock(fixture_root, published.kernel, published.kernel_commit, published.xsh, "0000000000000000000000000000000000000000")
  let missing_xsh = run_script(ctx, fixture_root, script, [], {})?
  assert missing_xsh.code == 1
  assert "xsh commit" in missing_xsh.err, missing_xsh.err

  write_published_lock(fixture_root, published.kernel, published.kernel_commit, published.xsh, published.xsh_commit, "1.2.4")
  let wrong_version = run_script(ctx, fixture_root, script, [], {})?
  assert wrong_version.code == 1
  assert "the published kernel expects dev image 1.2.3, the lock selects 1.2.4" in wrong_version.err

  write_published_lock(fixture_root, published.kernel, published.kernel_commit, published.xsh, published.xsh_commit)
  write_rust_sums(fixture_root, "2026-09-02")
  let wrong_rust = run_script(ctx, fixture_root, script, [], {})?
  assert wrong_rust.code == 1
  assert "the kernel names Rust nightly-2026-09-01, but infra/asterinas/rust-toolchain.sums pins" in wrong_rust.err, wrong_rust.err
  write_rust_sums(fixture_root, "2026-09-01")

  write_published_lock(fixture_root, published.kernel, published.kernel_commit, published.xsh, published.xsh_commit)
  write_published_lock(fixture_root, published.kernel, published.kernel_commit, published.xsh, "abc")
  let short = run_script(ctx, fixture_root, script, [], {})?
  assert short.code == 1
  assert "xsh pin is not a full commit id: abc" in short.err

  let second_xsh = base / "origin-xsh-no-dockerfile"
  init_repo(second_xsh)
  fp"{second_xsh}/README".write("xsh\n")
  let _ = git(second_xsh, ["add", "README"])?
  let _ = git(second_xsh, ["commit", "-qm", "xsh without dockerfile"])?
  let second_commit = git(second_xsh, ["rev-parse", "HEAD"])?
  write_published_lock(fixture_root, published.kernel, published.kernel_commit, second_xsh, second_commit)
  let no_dockerfile = run_script(ctx, fixture_root, script, [], {})?
  assert no_dockerfile.code == 1
  assert "the published XSH pin has no Dockerfile.test" in no_dockerfile.err

  write_published_lock(fixture_root, published.kernel, published.kernel_commit, published.xsh, published.xsh_commit)
  let again = run_script(ctx, fixture_root, script, [], {})?
  assert again.code == 0, again.err
}
