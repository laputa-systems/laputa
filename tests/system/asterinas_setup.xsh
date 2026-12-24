##! The XSH ports of the Asterinas setup and Firecracker fetch scripts: fetch-mode setup cases from asterinas_host.sh, lock and digest failures, local source modes, child failure, and the standalone Firecracker fetch.
use infra.asterinas.setup_inputs

const INFRA = "infra/asterinas"
const VERSION = "v1.19.0"
const ARCHIVE_NAME = "firecracker-v1.19.0-x86_64.tgz"
const IMAGE_ID = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const IMAGE_DIGEST = "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
const SOURCE_COMMIT = "37b7b61cc31ff564965366e7b29afb23eb6cda9c"

type Ran = {code: Int, out: Str, err: Str}
type SetupFixture = {
  root: Path,
  base: Path,
  fake_bin: Path,
  source_commit: Str,
  binary_hash: Str,
  archive: Path,
  archive_name: Str,
  checksum: Path,
  marker: Path,
  hash_tool: Str,
  sysroot: Path,
  rust_archive: Path,
  docker_log: Path,
}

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

proc init_repo(dir: Path) [process, fs, error] {
  (dir / ".git").remove()
  dir.mkdir(parents: true)?
  let init = run.capture --text git -C $dir init -q
  assert init.status.ok, init.stderr
  let _ = run.capture --text git -C $dir config user.email "asterinas-test@example.invalid"
  let _ = run.capture --text git -C $dir config user.name "Asterinas"
}

proc git(dir: Path, arguments: List[Str]) -> Result[Str, Error] {
  let out = run.capture --text git -C $dir @arguments
  assert out.status.ok, out.stderr
  out.stdout.trim()
}

proc write_firecracker(path: Path) [fs, error] {
  write_script(
    path,
    r"""#!/bin/sh
if [ "${1:-}" = --version ]; then
  printf 'ran\n' > "$ASTERINAS_TEST_FIRECRACKER_MARKER"
  printf 'Firecracker v1.19.0\n'
fi
""",
  )
}

proc write_setup_lock(
  root: Path,
  source_commit: Str,
  image_version: Str,
  image_digest: Str,
  binary_sha: Str,
) {
  fp"{root}/{INFRA}/inputs.lock".write(
    f"""ASTERINAS_REPOSITORY=https://github.com/laputa-systems/asterinas.git
ASTERINAS_COMMIT={source_commit}
ASTERINAS_DEV_IMAGE_VERSION={image_version}
ASTERINAS_DEV_IMAGE_DIGEST={image_digest}
FIRECRACKER_VERSION={VERSION}
FIRECRACKER_BINARY_SHA256={binary_sha}
XSH_REPOSITORY=https://github.com/laputa-systems/xsh.git
XSH_COMMIT=0000000000000000000000000000000000000000
""",
  )
}

proc write_rust_sums(root: Path, date: Str, sha256: Str) {
  fp"{root}/{INFRA}/rust-toolchain.sums".write(f"{sha256}  https://static.rust-lang.org/dist/{date}/rustc-nightly.tar.xz\n")
}

proc setup_fixture(ctx: TestContext, root: Path) [fs, process, env, error] -> Result[SetupFixture, Error] {
  root.mkdir(parents: true)?
  let base = root.resolve()?
  let fixture = base / "fixture"
  let fake_bin = base / "fake-bin"
  let archive_dir = base / "archive"
  let source = fixture / "asterinas"
  let toolchain = fixture / "toolchain"
  copy_files(fixture, ["setup.xsh", "setup_inputs.xsh", "cancellable.xsh", "cpu_budget.xsh", "ktest.xsh", "rust_toolchain.xsh"])
  copy_seed(fixture)
  fp"{source}/osdk".mkdir(parents: true)?
  fp"{source}/.cargo".mkdir(parents: true)?
  fp"{toolchain}/lib/rustlib/src/rust/library".mkdir(parents: true)?
  fake_bin.mkdir(parents: true)?
  archive_dir.mkdir(parents: true)?
  fp"{source}/rust-toolchain.toml".write("[toolchain]\nchannel = \"nightly-2026-09-01\"\n")
  fp"{source}/DOCKER_IMAGE_VERSION".write("0.18.1-test\n")
  fp"{source}/Cargo.lock".write("version = 4\n")
  fp"{source}/osdk/Cargo.lock".write("version = 4\n")
  fp"{source}/.cargo/config.toml".write("version = 4\n")
  fp"{toolchain}/lib/rustlib/src/rust/library/Cargo.lock".write("version = 4\n")
  init_repo(source)
  let _ = git(source, ["remote", "add", "origin", "https://github.com/laputa-systems/asterinas.git"])?
  let _ = git(source, ["add", "--all"])?
  let _ = git(source, ["commit", "-qm", "test(asterinas): pin setup fixture"])?
  let source_commit = git(source, ["rev-parse", "HEAD"])?
  init_repo(fixture)
  let _ = git(fixture, ["update-index", "--add", "--cacheinfo", f"160000,{source_commit},asterinas"])?
  let fake_firecracker = base / "fake-firecracker"
  write_firecracker(fake_firecracker)
  fake_firecracker.copy(
    to: archive_dir / f"firecracker-{VERSION}-x86_64",
    overwrite: true,
  )?
  let archive = base / ARCHIVE_NAME
  let tar_status = run.status tar -czf $archive -C $archive_dir f"firecracker-{VERSION}-x86_64"
  assert tar_status.ok
  let archive_hash = hash.digest_file(archive, "sha256")?.hex()
  let checksum = base / f"{ARCHIVE_NAME}.sha256.txt"
  checksum.write(f"{archive_hash} *{ARCHIVE_NAME}\n")
  let binary_hash = hash.digest_file(fake_firecracker, "sha256")?.hex()
  fp"{archive_dir}/rustc-nightly/rustc/bin".mkdir(parents: true)?
  fp"{archive_dir}/rustc-nightly/rustc/bin/rustc".write("pinned rustc\n")
  let rust_archive = base / "rustc-nightly.tar.xz"
  let rust_status = run.status tar -cJf $rust_archive -C $archive_dir rustc-nightly
  assert rust_status.ok
  write_rust_sums(fixture, "2026-09-01", hash.digest_file(rust_archive, "sha256")?.hex())
  let hash_tool = process.which("sha256sum")?
  write_script(
    fake_bin / "docker",
    r"""#!/bin/sh
set -eu
if [ "${1:-}" = image ] && [ "${2:-}" = inspect ]; then
  case "$*" in
    *RepoDigests*) printf 'asterinas/dev@%s\n' "$ASTERINAS_TEST_IMAGE_DIGEST" ;;
    *'.Id'*) printf '%s\n' "$ASTERINAS_TEST_IMAGE_ID" ;;
    *) exit 2 ;;
  esac
  exit 0
fi
if [ "${1:-}" = info ] && [ $# = 1 ]; then exit 0; fi
[ "${1:-}" = run ] || exit 2
printf '%s\n' "$*" >> "$ASTERINAS_TEST_DOCKER_LOG"
shift
entrypoint=''
while [ $# -gt 0 ]; do
  if [ "$1" = --entrypoint ]; then entrypoint="$2"; shift 2
  elif [ "$1" = "$ASTERINAS_TEST_IMAGE_ID" ]; then shift; break
  else shift
  fi
done
[ -n "$entrypoint" ] && [ $# -gt 0 ] || exit 2
if [ -n "${ASTERINAS_TEST_DOCKER_FAIL:-}" ] && [ "$entrypoint" = /usr/bin/env ] && [ "${1:-}" = cargo ] && [ "${2:-}" = fetch ]; then
  printf 'fake docker failure\n' >&2
  exit "$ASTERINAS_TEST_DOCKER_FAIL"
fi
case "$entrypoint" in
  /usr/bin/tar)
    cat >/dev/null
    printf 'asterinas setup fixture archive\n'
    ;;
  /usr/bin/env)
    case "${1:-}" in
      rustc)
        if [ "${2:-}" = --print ] && [ "${3:-}" = sysroot ]; then printf '%s\n' "$ASTERINAS_TEST_SYSROOT"
        elif [ "${2:-}" = --version ]; then printf '%s\n' 'rustc fake version'
        else exit 2; fi
        ;;
      cargo)
        if [ "${2:-}" = --version ]; then printf '%s\n' 'cargo fake version'
        elif [ "${2:-}" != fetch ]; then exit 2; fi
        ;;
      gcc)
        [ "${2:-}" = --version ] || exit 2
        printf '%s\n' 'gcc fake version'
        ;;
      cpio|gzip|jq)
        [ "${2:-}" = --version ] || exit 2
        printf '%s\n' 'fake tool version'
        ;;
      *) exit 2 ;;
    esac
    ;;
  /usr/bin/sha256sum)
    exec "$ASTERINAS_TEST_HASH_TOOL_PATH" "$@"
    ;;
  /usr/bin/test)
    [ "${1:-}" = -d ] && [ "${2:-}" = /root/linux_vdso ] || exit 2
    ;;
  *) exit 2 ;;
esac
""",
  )
  write_script(
    fake_bin / "curl",
    r"""#!/bin/sh
set -eu
output=''
url=''
while [ $# -gt 0 ]; do
  case "$1" in
    --output) output="$2"; shift ;;
    --retry) shift ;;
    --*) ;;
    *) url="$1" ;;
  esac
  shift
done
[ -n "$output" ] && [ -n "$url" ] || exit 2
case "$url" in
  *.sha256.txt) cp "$ASTERINAS_TEST_FIRECRACKER_CHECKSUM" "$output" ;;
  */"$ASTERINAS_TEST_FIRECRACKER_ARCHIVE_NAME") cp "$ASTERINAS_TEST_FIRECRACKER_ARCHIVE" "$output" ;;
  https://static.rust-lang.org/dist/2026-09-01/rustc-nightly.tar.xz) cp "$ASTERINAS_TEST_RUST_ARCHIVE" "$output" ;;
  *) exit 2 ;;
esac
""",
  )
  write_script(fake_bin / "readelf", "#!/bin/sh\nexit 2\n")
  let marker = base / "setup-version-ran"
  write_setup_lock(fixture, source_commit, "0.18.1-test", IMAGE_DIGEST, binary_hash)
  SetupFixture(
    root: fixture,
    base: base,
    fake_bin: fake_bin,
    source_commit: source_commit,
    binary_hash: binary_hash,
    archive: archive,
    archive_name: ARCHIVE_NAME,
    checksum: checksum,
    marker: marker,
    hash_tool: f"{hash_tool}",
    sysroot: toolchain,
    rust_archive: rust_archive,
    docker_log: base / "docker.log",
  )
}

proc setup_environment(fixture: SetupFixture) [env, error] -> Result[Map[Str, Str], Error] {
  Ok({
    PATH: f"{fixture.fake_bin}:{env.get_or("PATH", "/usr/bin:/bin")?}",
    ASTERINAS_TEST_SYSROOT: f"{fixture.sysroot}",
    ASTERINAS_TEST_IMAGE_ID: IMAGE_ID,
    ASTERINAS_TEST_IMAGE_DIGEST: IMAGE_DIGEST,
    ASTERINAS_TEST_FIRECRACKER_ARCHIVE: f"{fixture.archive}",
    ASTERINAS_TEST_FIRECRACKER_ARCHIVE_NAME: fixture.archive_name,
    ASTERINAS_TEST_FIRECRACKER_CHECKSUM: f"{fixture.checksum}",
    ASTERINAS_TEST_FIRECRACKER_MARKER: f"{fixture.marker}",
    ASTERINAS_TEST_HASH_TOOL_PATH: fixture.hash_tool,
    ASTERINAS_TEST_RUST_ARCHIVE: f"{fixture.rust_archive}",
    ASTERINAS_TEST_DOCKER_LOG: f"{fixture.docker_log}",
  })
}

proc run_setup(
  ctx: TestContext,
  fixture: SetupFixture,
  arguments: List[Str],
  extra: Map[Str, Str],
) -> Result[Ran, Error] {
  var environment = setup_environment(fixture)?
  for {key, value} in extra {
    environment[key] = value
  }
  run_script(ctx, fixture.root, fixture.root / INFRA / "setup.xsh", arguments, environment)
}

test test_setup_rejects_a_missing_lock_bad_mode_and_bad_pins [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "asterinas-setup-invalid")?
  let base = root.resolve()?
  let fixture = setup_fixture(ctx, base)?
  let lock = fixture.root / INFRA / "inputs.lock"
  lock.remove()
  let missing = run_setup(ctx, fixture, ["fetch"], {})?
  assert missing.code == 1
  assert missing.err == f"asterinas-setup: pinned input lock is missing: {lock}\n"
  write_setup_lock(fixture.root, fixture.source_commit, "0.18.1-test", IMAGE_DIGEST, fixture.binary_hash)
  let bad_mode = run_setup(ctx, fixture, ["bogus"], {})?
  assert bad_mode.code == 2
  assert bad_mode.out == ""
  assert bad_mode.err.starts_with("usage: ") and bad_mode.err.ends_with("/setup.xsh [setup|fetch|build]\n"), bad_mode.err
  write_setup_lock(fixture.root, fixture.source_commit, "0.18.1-test", IMAGE_DIGEST, "0000000000000000000000000000000000000000000000000000000000000000")
  let wrong_pin = run_setup(ctx, fixture, ["fetch"], {})?
  assert wrong_pin.code == 1
  assert "Firecracker binary checksum mismatch" in wrong_pin.err, wrong_pin.err
  assert !fixture.marker.exists()?
  assert ! (fixture.root / ".out/asterinas-firecracker/bin/firecracker").exists()?
  assert ! (fixture.root / ".out/asterinas-firecracker/firecracker.version").exists()?
  assert ! (fixture.root / ".out/asterinas-firecracker/firecracker.sha256").exists()?
}

test test_setup_installs_matching_firecracker_and_reuses_an_existing_output [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "asterinas-setup-fetch")?
  let base = root.resolve()?
  let fixture = setup_fixture(ctx, base)?
  let first = run_setup(ctx, fixture, ["fetch"], {})?
  assert first.code == 0, first.err
  assert first.err == ""
  let expected_installed = f"Installed Firecracker {VERSION} at {fixture.root}/.out/asterinas-firecracker/bin/firecracker.\n"
  let expected_summary = f"Fetched pinned Asterinas Cargo inputs, dev image, and Firecracker {VERSION}.\n"
  assert first.out.ends_with(f"{expected_installed}{expected_summary}"), first.out
  assert fixture.marker.exists()? and fixture.marker.read_text()? == "ran\n"
  let binary = fixture.root / ".out/asterinas-firecracker/bin/firecracker"
  assert fs.access(binary, execute: true) ?? false
  assert hash.digest_file(binary, "sha256")?.hex() == fixture.binary_hash
  assert (fixture.root / ".out/asterinas-firecracker/firecracker.version").read_text()? == f"{VERSION}\n"
  assert (fixture.root / ".out/asterinas-firecracker/firecracker.sha256").read_text()? == f"{fixture.binary_hash}\n"
  let stamp = fixture.root / ".cache/asterinas/cargo.lock.sha256"
  assert stamp.exists()? and stamp.read_text()?.trim().byte_len() == 64
  fixture.marker.remove()
  let second = run_setup(ctx, fixture, ["fetch"], {})?
  assert second.code == 0, second.err
  assert second.err == ""
  assert second.out.ends_with(f"Firecracker {VERSION} is already installed.\n{expected_summary}"), second.out
  assert fixture.marker.exists()?
  assert hash.digest_file(binary, "sha256")?.hex() == fixture.binary_hash
}

test test_setup_installs_the_pinned_rust_and_every_rust_step_uses_it [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "asterinas-setup-rust")?
  let fixture = setup_fixture(ctx, root.resolve()?)?
  let installed = "Installed Rust nightly-2026-09-01 from its pinned archives.\n"
  let first = run_setup(ctx, fixture, ["fetch"], {})?
  assert first.code == 0, first.err
  assert installed in first.out, first.out
  let toolchain = fixture.root / ".cache/asterinas/toolchains/nightly-2026-09-01"
  assert (toolchain / "bin/rustc").read_text()? == "pinned rustc\n"
  let mount = f"src={toolchain},dst=/root/.rustup/toolchains/nightly-2026-09-01-x86_64-unknown-linux-gnu,readonly"
  let rust_steps = [
    line for line in fixture.docker_log.read_text()?.split("\n") if " cargo " in line or " rustc " in line
  ]
  assert rust_steps.len() == 6
  let settings = fixture.root / ".cache/asterinas/toolchains/nightly-2026-09-01.settings.toml"
  assert "default_toolchain = \"nightly-2026-09-01-x86_64-unknown-linux-gnu\"\n" in settings.read_text()?
  let default_mount = f"src={settings},dst=/root/.rustup/settings.toml,readonly"
  for line in rust_steps {
    assert mount in line and default_mount in line and "RUSTUP_TOOLCHAIN=nightly-2026-09-01" in line, line
    let offline = "--network none" in line
    let fetches = " cargo fetch " in line
    assert offline != fetches, line
  }
  let second = run_setup(ctx, fixture, ["fetch"], {})?
  assert second.code == 0, second.err
  assert installed not in second.out, second.out
}

test test_setup_refuses_a_rust_nightly_it_does_not_pin_or_cannot_verify [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "asterinas-setup-rust-refused")?
  let fixture = setup_fixture(ctx, root.resolve()?)?
  let toolchain = fixture.root / ".cache/asterinas/toolchains/nightly-2026-09-01"
  let offline = run_setup(ctx, fixture, ["build"], {})?
  assert offline.code == 1
  assert offline.err == "asterinas-setup: Rust nightly-2026-09-01 is not fetched; run make asterinas-fetch\n"

  let zeros = "0000000000000000000000000000000000000000000000000000000000000000"
  write_rust_sums(fixture.root, "2026-09-01", zeros)
  let mismatch = run_setup(ctx, fixture, ["fetch"], {})?
  assert mismatch.code == 1
  assert "asterinas-setup: Rust archive checksum mismatch for https://static.rust-lang.org/dist/2026-09-01/" in mismatch.err, mismatch.err

  write_rust_sums(fixture.root, "2026-09-02", zeros)
  let other = run_setup(ctx, fixture, ["fetch"], {})?
  assert other.code == 1
  assert "the kernel names Rust nightly-2026-09-01, but infra/asterinas/rust-toolchain.sums pins https://static.rust-lang.org/dist/2026-09-02/" in other.err, other.err
  assert !toolchain.exists()?
}

test test_setup_rejects_archive_and_checksum_failures_before_installing [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "asterinas-setup-checksum")?
  let base = root.resolve()?
  let fixture = setup_fixture(ctx, base)?
  let zeros = "0000000000000000000000000000000000000000000000000000000000000000"
  let bad_hash_checksum = base / "bad-hash.sha256.txt"
  bad_hash_checksum.write(f"{zeros} *{ARCHIVE_NAME}\n")
  let mismatch = run_setup(ctx, fixture, ["fetch"], {ASTERINAS_TEST_FIRECRACKER_CHECKSUM: f"{bad_hash_checksum}"})?
  assert mismatch.code == 1
  assert mismatch.err == f"asterinas-setup: Firecracker archive checksum mismatch for {VERSION}\n"
  assert !fixture.marker.exists()?
  let bad_name_checksum = base / "bad-name.sha256.txt"
  let archive_hash = hash.digest_file(fixture.archive, "sha256")?.hex()
  bad_name_checksum.write(f"{archive_hash} *other.tgz\n")
  let invalid = run_setup(ctx, fixture, ["fetch"], {ASTERINAS_TEST_FIRECRACKER_CHECKSUM: f"{bad_name_checksum}"})?
  assert invalid.code == 1
  assert invalid.err == f"asterinas-setup: invalid checksum file for {ARCHIVE_NAME}\n"
  assert !fixture.marker.exists()?
}

test test_setup_local_source_modes_and_child_failure [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "asterinas-setup-local")?
  let base = root.resolve()?
  let dirty = setup_fixture(ctx, base / "dirty")?
  fp"{dirty.root}/asterinas/local-change".write("change\n")
  let modes: List[Map[Str, Str]] = [{}, {ASTERINAS_LOCAL: "0"}]
  for extra in modes {
    let ran = run_setup(ctx, dirty, ["fetch"], extra)?
    assert ran.code == 1
    assert ran.err == "asterinas-setup: Asterinas source has local changes; use ASTERINAS_LOCAL=1 for a fingerprinted developer build\n"
    assert !dirty.marker.exists()?
  }
  let invalid_dirty = run_setup(ctx, dirty, ["fetch"], {ASTERINAS_LOCAL: "2"})?
  assert invalid_dirty.code == 1
  assert invalid_dirty.err == "asterinas-setup: Asterinas source has local changes; use ASTERINAS_LOCAL=1 for a fingerprinted developer build\n"
  let allowed = run_setup(ctx, dirty, ["fetch"], {ASTERINAS_LOCAL: "1"})?
  assert allowed.code == 0, allowed.err
  assert dirty.marker.exists()?

  let clean = setup_fixture(ctx, base / "clean")?
  let invalid = run_setup(ctx, clean, ["fetch"], {ASTERINAS_LOCAL: "2"})?
  assert invalid.code == 1
  assert invalid.err == "asterinas-setup: ASTERINAS_LOCAL must be 0 or 1\n"

  let failing = setup_fixture(ctx, base / "failing")?
  let child = run_setup(ctx, failing, ["fetch"], {ASTERINAS_TEST_DOCKER_FAIL: "7"})?
  assert child.code == 7, child.err
  assert "fake docker failure" in child.err
  assert !failing.marker.exists()?
}

proc firecracker_fixture(ctx: TestContext, root: Path) [fs, process, env, error] -> Result[SetupFixture, Error] {
  root.mkdir(parents: true)?
  let base = root.resolve()?
  let fixture = base / "fixture"
  let fake_bin = base / "fake-bin"
  let archive_dir = base / "archive"
  let payload = base / "payload"
  copy_files(fixture, ["fetch-firecracker.xsh", "setup_inputs.xsh", "cancellable.xsh"])
  copy_seed(fixture)
  fake_bin.mkdir(parents: true)?
  archive_dir.mkdir(parents: true)?
  payload.mkdir(parents: true)?
  let fake_firecracker = payload / f"firecracker-{VERSION}-x86_64"
  write_script(
    fake_firecracker,
    r"""#!/bin/sh
if [ "${1:-}" = --version ]; then
  printf 'Firecracker v1.19.0\n'
fi
""",
  )
  let member = f"release-{VERSION}-x86_64/firecracker-{VERSION}-x86_64"
  (archive_dir / f"release-{VERSION}-x86_64").mkdir(parents: true)?
  fake_firecracker.copy(to: archive_dir / member, overwrite: true)?
  let archive = base / ARCHIVE_NAME
  let tar_status = run.status tar -czf $archive -C $archive_dir $member
  assert tar_status.ok
  let binary_hash = hash.digest_file(fake_firecracker, "sha256")?.hex()
  let checksum = base / f"{ARCHIVE_NAME}.sha256.txt"
  let archive_hash = hash.digest_file(archive, "sha256")?.hex()
  checksum.write(f"{archive_hash} *{ARCHIVE_NAME}\n")
  write_script(
    fake_bin / "curl",
    r"""#!/bin/sh
set -eu
if [ -n "${FAKE_CURL_PID:-}" ]; then printf '%s\n' "$$" > "$FAKE_CURL_PID"; fi
if [ -n "${FAKE_CURL_SLEEP:-}" ]; then sleep 30; fi
output=''
url=''
while [ $# -gt 0 ]; do
  case "$1" in
    --output) output="$2"; shift ;;
    --retry) shift ;;
    --*) ;;
    *) url="$1" ;;
  esac
  shift
done
[ -n "$output" ] && [ -n "$url" ] || exit 2
case "$url" in
  *.sha256.txt) cp "$ASTERINAS_TEST_FIRECRACKER_CHECKSUM" "$output" ;;
  */"$ASTERINAS_TEST_FIRECRACKER_ARCHIVE_NAME") cp "$ASTERINAS_TEST_FIRECRACKER_ARCHIVE" "$output" ;;
  *) exit 2 ;;
esac
""",
  )
  fp"{fixture}/{INFRA}/inputs.lock".write(
    f"""ASTERINAS_REPOSITORY=https://github.com/laputa-systems/asterinas.git
ASTERINAS_COMMIT={SOURCE_COMMIT}
ASTERINAS_DEV_IMAGE_VERSION=0.19.0-20261119
ASTERINAS_DEV_IMAGE_DIGEST={IMAGE_DIGEST}
FIRECRACKER_VERSION={VERSION}
FIRECRACKER_BINARY_SHA256={binary_hash}
XSH_REPOSITORY=https://github.com/laputa-systems/xsh.git
XSH_COMMIT=0000000000000000000000000000000000000000
""",
  )
  SetupFixture(
    root: fixture,
    base: base,
    fake_bin: fake_bin,
    source_commit: SOURCE_COMMIT,
    binary_hash: binary_hash,
    archive: archive,
    archive_name: ARCHIVE_NAME,
    checksum: checksum,
    marker: base / "marker",
    hash_tool: f"{process.which("sha256sum")?}",
    sysroot: base,
    rust_archive: p"",
    docker_log: p"",
  )
}

proc run_firecracker_fetch(
  ctx: TestContext,
  fixture: SetupFixture,
  extra: Map[Str, Str],
) -> Result[Ran, Error] {
  var environment: Map[Str, Str] = {
    PATH: f"{fixture.fake_bin}:{env.get_or("PATH", "/usr/bin:/bin")?}",
    ASTERINAS_TEST_FIRECRACKER_ARCHIVE: f"{fixture.archive}",
    ASTERINAS_TEST_FIRECRACKER_ARCHIVE_NAME: fixture.archive_name,
    ASTERINAS_TEST_FIRECRACKER_CHECKSUM: f"{fixture.checksum}",
  }
  for {key, value} in extra {
    environment[key] = value
  }
  run_script(ctx, fixture.root, fixture.root / INFRA / "fetch-firecracker.xsh", [], environment)
}

test test_fetch_firecracker_installs_reuses_and_rejects_bad_pins [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "firecracker-fetch")?
  let base = root.resolve()?
  let fixture = firecracker_fixture(ctx, base)?
  let first = run_firecracker_fetch(ctx, fixture, {})?
  assert first.code == 0, first.err
  assert first.err == ""
  let binary = fixture.root / ".out/asterinas-firecracker/bin/firecracker"
  assert first.out == f"Installed Firecracker {VERSION} at {binary}.\n", first.out
  assert hash.digest_file(binary, "sha256")?.hex() == fixture.binary_hash
  assert (fixture.root / ".out/asterinas-firecracker/firecracker.version").read_text()? == f"{VERSION}\n"
  assert (fixture.root / ".out/asterinas-firecracker/firecracker.sha256").read_text()? == f"{fixture.binary_hash}\n"
  let scratch_dir = fixture.root / ".work/tmp"
  let leftover_count = fs.children(scratch_dir)? |> count()
  assert leftover_count == 0
  let second = run_firecracker_fetch(ctx, fixture, {})?
  assert second.code == 0, second.err
  assert second.out == f"Firecracker {VERSION} is already installed at {binary}.\n"
  assert second.err == ""

  let wrong_base = base / "wrong"
  let wrong = firecracker_fixture(ctx, wrong_base)?
  let lock = wrong.root / INFRA / "inputs.lock"
  let lock_text = lock.read_text()?
  let zeros = "0000000000000000000000000000000000000000000000000000000000000000"
  lock.write(lock_text.replace(fixture.binary_hash, with: zeros))
  let mismatch = run_firecracker_fetch(ctx, wrong, {})?
  assert mismatch.code == 1
  assert mismatch.err == f"firecracker-fetch: binary checksum mismatch for {VERSION}: expected {zeros}, found {fixture.binary_hash}\n"
  assert ! (wrong.root / ".out/asterinas-firecracker/bin/firecracker").exists()?

  lock.remove()
  let missing_lock = run_firecracker_fetch(ctx, wrong, {})?
  assert missing_lock.code == 1
  assert missing_lock.err == f"firecracker-fetch: pinned input lock is missing: {lock}\n"

  lock.write("XSH_REPOSITORY=https://github.com/laputa-systems/xsh.git\nXSH_COMMIT=0000000000000000000000000000000000000000\n")
  let missing_pins = run_firecracker_fetch(ctx, wrong, {})?
  assert missing_pins.code == 1
  assert missing_pins.err == "firecracker-fetch: inputs.lock must pin FIRECRACKER_VERSION and FIRECRACKER_BINARY_SHA256\n"

  lock.write(f"FIRECRACKER_VERSION=bad\nFIRECRACKER_BINARY_SHA256={wrong.binary_hash}\n")
  let bad_version = run_firecracker_fetch(ctx, wrong, {})?
  assert bad_version.code == 1
  assert bad_version.err == "firecracker-fetch: invalid Firecracker version pin: bad\n"

  lock.write(f"FIRECRACKER_VERSION={VERSION}\nFIRECRACKER_BINARY_SHA256={wrong.binary_hash}\n")
  assert setup_inputs.host_error("Darwin", "x86_64", "Firecracker") == "Firecracker requires a Linux host"
  assert setup_inputs.host_error("Linux", "aarch64", "Firecracker") == "Firecracker requires x86_64, found aarch64"
  assert setup_inputs.host_error("Linux", "x86_64", "Firecracker") == null
}

proc wait_for_text(path: Path) -> Result[Str, Error] {
  for _ in range(400) {
    if let Ok(text) = path.read_text() {
      let trimmed = text.trim()
      return trimmed when trimmed != ""
    }
    time.sleep(25ms)
  }
  test.fail(f"{path} never appeared")
  ""
}

proc wait_gone(pid: Str) -> Result[Bool, Error] {
  for _ in range(400) {
    guard fp"/proc/{pid}".exists() else { return true }
    time.sleep(25ms)
  }
  false
}

test test_fetch_firecracker_stops_curl_and_removes_scratch_on_term_and_int [fs, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "firecracker-fetch-signal")?
  let base = root.resolve()?
  for signal in ["TERM", "INT"] {
    let fixture = firecracker_fixture(ctx, base / signal)?
    let expected = if signal == "TERM" { 143 } else { 130 }
    let pid_file = fixture.base / "curl.pid"
    let out = fixture.base / "run.stdout"
    let err = fixture.base / "run.stderr"
    let repo_root = fs.cwd()?
    var environment: Map[Str, Bytes] = {
      PATH: bytes.from_text(f"{fixture.fake_bin}:{env.get_or("PATH", "/usr/bin:/bin")?}"),
      XSH_MODULE_PATH: bytes.from_text(f"{repo_root}"),
      ASTERINAS_TEST_FIRECRACKER_ARCHIVE: bytes.from_text(f"{fixture.archive}"),
      ASTERINAS_TEST_FIRECRACKER_ARCHIVE_NAME: bytes.from_text(fixture.archive_name),
      ASTERINAS_TEST_FIRECRACKER_CHECKSUM: bytes.from_text(f"{fixture.checksum}"),
      FAKE_CURL_PID: bytes.from_text(f"{pid_file}"),
      FAKE_CURL_SLEEP: bytes.from_text("1"),
    }
    let command = process.command_argv(
      f"{ctx.xsh_bin}",
      [f"{ctx.xsh_bin}", f"{fixture.root}/{INFRA}/fetch-firecracker.xsh", "--"],
      cwd: fixture.root,
      env: environment,
      stdout: out,
      stderr: err,
    )
    let runner = spawn command?
    defer runner.cancel(signal: "KILL", kill_after: 1s)
    let pid = wait_for_text(pid_file)?
    process.kill(runner.pid, signal)?
    let done = process.wait_timeout([runner], timeout: 30s)?
    assert done != null, "fetch-firecracker did not stop"
    assert done.status.shell_code()? == expected
    assert wait_gone(pid)?
    assert out.read_text()? == "" and err.read_text()? == ""
    assert ! (fixture.root / ".out/asterinas-firecracker/bin/firecracker").exists()?
    assert (fs.children(fixture.root / ".work/tmp")? |> count()) == 0
  }
}

test test_fetch_clears_inherited_xsh_variables_before_host_xsh_and_prepare [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "asterinas-fetch-env")?
  let base = root.resolve()?
  let fixture = base / "fixture"
  let origin = base / "origin"
  copy_files(fixture, ["fetch.xsh", "setup_inputs.xsh", "cancellable.xsh"])
  copy_seed(fixture)
  init_repo(origin)
  fp"{origin}/kernel.txt".write("first\n")
  let _ = git(origin, ["add", "kernel.txt"])?
  let _ = git(origin, ["commit", "-qm", "test: first"])?
  let kernel_commit = git(origin, ["rev-parse", "HEAD"])?
  init_repo(fixture)
  fp"{fixture}/.gitmodules".write(f"[submodule \"asterinas\"]\n\tpath = asterinas\n\turl = {origin}\n")
  let _ = git(fixture, ["update-index", "--add", "--cacheinfo", f"160000,{kernel_commit},asterinas"])?
  let fake_bin = fixture / "bin"
  fake_bin.mkdir(parents: true)?
  write_script(
    fake_bin / "make",
    r"""#!/bin/sh
set -eu
printf 'make' >> "$FAKE_LOG"
for a in "$@"; do printf ' [%s]' "$a" >> "$FAKE_LOG"; done
printf ' XSH_BIN_DIR=%s XSH_HOST=%s XSH_ROOT=%s\n' "${XSH_BIN_DIR-<unset>}" "${XSH_HOST-<unset>}" "${XSH_ROOT-<unset>}" >> "$FAKE_LOG"
target=""
for a in "$@"; do target="$a"; done
if [ "$target" = host-xsh ]; then
  mkdir -p "$FAKE_ROOT/.out/host/x86_64"
  cat > "$FAKE_ROOT/.out/host/x86_64/xsh" <<'XSH'
#!/bin/sh
printf 'xsh' >> "$FAKE_LOG"
for a in "$@"; do printf ' [%s]' "$a" >> "$FAKE_LOG"; done
printf ' XSH_BIN_DIR=%s XSH_HOST=%s XSH_MODULE_PATH=%s XSH_ROOT=%s\n' "${XSH_BIN_DIR-<unset>}" "${XSH_HOST-<unset>}" "${XSH_MODULE_PATH-<unset>}" "${XSH_ROOT-<unset>}" >> "$FAKE_LOG"
case "$1" in
  */prepare-xsh.xsh)
    printf '%s\n%s\n' "$FAKE_ROOT/snapshot" "1111111111111111111111111111111111111111111111111111111111111111"
    ;;
  */setup.xsh)
    printf 'setup fetch\n' >> "$FAKE_LOG"
    ;;
esac
XSH
  chmod 755 "$FAKE_ROOT/.out/host/x86_64/xsh"
fi
""",
  )
  let log = fixture / "fetch.log"
  let ran = run_script(
    ctx,
    fixture,
    fixture / INFRA / "fetch.xsh",
    [],
    {
      PATH: f"{fake_bin}:{env.get_or("PATH", "/usr/bin:/bin")?}",
      XSH_BIN_DIR: "inherited-bin",
      XSH_HOST: "inherited-host",
      FAKE_LOG: f"{log}",
      FAKE_ROOT: f"{fixture}",
    },
  )?
  assert ran.code == 0, ran.err
  assert ran.out == "Fetched the pinned Asterinas and Laputa build inputs.\n"
  let text = log.read_text()?
  assert "inherited-bin" not in text and "inherited-host" not in text, text
  let host_line = [line for line in text.split("\n") if " [host-xsh] " in line]
  assert host_line.len() == 1
  assert "XSH_BIN_DIR=<unset> XSH_HOST=<unset>" in host_line[0], host_line[0]
  let prepare_line = [line for line in text.split("\n") if "prepare-xsh.xsh" in line and line.starts_with("xsh ")]
  assert prepare_line.len() == 1
  assert "XSH_BIN_DIR=<unset> XSH_HOST=<unset>" in prepare_line[0], prepare_line[0]
  let seed_line = [line for line in text.split("\n") if " [fetch-seed] " in line]
  assert seed_line.len() == 1
  assert f"XSH_HOST={fixture}/.out/host/x86_64/xsh" in seed_line[0], seed_line[0]
  assert text.ends_with("setup fetch\n"), text
}
