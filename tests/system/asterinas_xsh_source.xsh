##! The pinned XSH source snapshot the Asterinas scripts and `make test-ci` build from, and the target link that keeps one build directory per snapshot.
use infra.asterinas.xsh_source

const COMMITTER = ["-c", "user.name=Asterinas", "-c", "user.email=asterinas-test@example.invalid"]
const INFRA = "infra/asterinas"

proc git(dir: Path, arguments: List[Str]) [process, error] -> Result[Str, Error] {
  let out = run.capture --text git -C $dir @arguments
  assert out.status.ok, f"git {arguments.join(" ")}: {out.stderr.trim()}"
  out.stdout.trim()
}

proc fixture_source(root: Path) [fs, process, error] -> Result[Str, Error] {
  let source = fp"{root}/source"
  fp"{source}/tests/xsh".mkdir()
  fp"{source}/docs".mkdir()
  fp"{source}/core/tests/fixtures/util-linux/paths/bind/target".mkdir()
  fp"{source}/.gitignore".write("target\n")
  fp"{source}/tests/xsh/test.xsh".write("test xsh_fixture { assert true }\n")
  fp"{source}/docs/SPEC.md".write("XSH specification fixture\n")
  fp"{source}/core/tests/fixtures/util-linux/paths/bind/target/sentinel".write("keep\n")
  let _ = git(source, ["init", "-q"])?
  let _ = git(source, [@COMMITTER, "add", "--force", "--all"])?
  let _ = git(source, [@COMMITTER, "commit", "-qm", "pinned fixture source"])?
  git(source, ["rev-parse", "HEAD"])?
}

proc fixture_root(root: Path, commit: Str) [fs, process, error] -> Result[Path, Error] {
  let checkout = fp"{root}/checkout"
  fp"{checkout}/infra/asterinas".mkdir()
  fp"{checkout}/.cache/asterinas".mkdir()
  fp"{checkout}/infra/asterinas/inputs.lock".write(
    f"XSH_REPOSITORY=https://github.com/laputa-systems/xsh.git\nXSH_COMMIT={commit}\n",
  )
  let cache = fp"{checkout}/.cache/asterinas/xsh.git"
  let _ = git(root, ["init", "--bare", "-q", f"{cache}"])?
  let _ = git(root, ["--git-dir", f"{cache}", "fetch", "--quiet", "--no-tags", "--depth=1", f"{root}/source", commit])?
  checkout
}

proc assert_read_only(root: Path) [fs, error] {
  let entries = [entry.path for entry in fs.walk(root, gitignore: false, hidden: true)? if entry.kind != "symlink"]

  for path in [root, @entries] {
    let mode = path.metadata()?.mode % 0o1000
    assert mode / 0o200 % 2 == 0 and mode / 0o020 % 2 == 0 and mode / 0o002 % 2 == 0, f"{path} is writable (mode {mode})"
  }
}

test test_prepare_checks_out_the_locked_commit_read_only_and_reuses_it [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "xsh-source")?
  let commit = fixture_source(root)?
  let checkout = fixture_root(root, commit)?
  let prepared = xsh_source.prepare(checkout)?
  defer { run chmod -R u+w $prepared.snapshot }
  assert git(prepared.snapshot, ["rev-parse", "HEAD"])? == commit
  assert git(prepared.snapshot, ["rev-parse", "HEAD^{tree}"])? == git(fp"{root}/source", ["rev-parse", "HEAD^{tree}"])?
  assert fp"{prepared.snapshot}/core/tests/fixtures/util-linux/paths/bind/target/sentinel".read_text()? == "keep\n"
  assert_read_only(prepared.snapshot)?
  assert prepared.snapshot.display().ends_with(f"{commit}-{prepared.build_inputs_sha256}")
  assert fp"{checkout}/.out/xsh-target".readlink()?.display() == f"asterinas-firecracker/xsh-targets/{prepared.build_inputs_sha256}"
  let again = xsh_source.prepare(checkout)?
  assert again.snapshot == prepared.snapshot
  assert again.build_inputs_sha256 == prepared.build_inputs_sha256
  let leftovers = fs.children(fp"{checkout}/.out/asterinas-firecracker/xsh-snapshots")? |> map .name
  assert leftovers == [prepared.snapshot.display().split("/")[-1]]
  run chmod u+w $prepared.snapshot
  fp"{prepared.snapshot}/extra".write("changed")

  match xsh_source.prepare(checkout) {
    Ok(_) => test.fail("a modified cached snapshot was accepted")
    Err(problem) => assert "does not match the locked source" in problem.message
  }
}

test test_prepare_script_prints_the_snapshot_and_inputs_digest [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "prepare-xsh-cli")?
  let commit = fixture_source(root)?
  let checkout = fixture_root(root, commit)?
  fp"{checkout}/{INFRA}".mkdir(parents: true)?
  fp"{INFRA}/prepare-xsh.xsh".copy(to: fp"{checkout}/{INFRA}/prepare-xsh.xsh", overwrite: true)?
  fp"{INFRA}/xsh_source.xsh".copy(to: fp"{checkout}/{INFRA}/xsh_source.xsh", overwrite: true)?
  fp"{checkout}/seed".mkdir(parents: true)?
  p"seed/xsh_seed.xsh".copy(to: fp"{checkout}/seed/xsh_seed.xsh", overwrite: true)?
  let out = fp"{root}/stdout"
  let err = fp"{root}/stderr"
  let child_env: Map[Str, Bytes] = {
    PATH: bytes.from_text(env.get_or("PATH", "/usr/bin:/bin")?),
    XSH_MODULE_PATH: bytes.from_text(f"{checkout}"),
  }
  let command = process.command_argv(
    ctx.xsh_bin,
    [ctx.xsh_bin.display(), f"{checkout}/{INFRA}/prepare-xsh.xsh"],
    cwd: checkout,
    env: child_env,
    stdout: out,
    stderr: err,
    timeout: 60s,
  )
  let status = process.run(command)?
  assert status.ok, err.read_text()?
  let lines = out.read_text()?.lines()
  assert lines.len() == 2
  let snapshot = lines[0]
  assert snapshot.ends_with(f"{commit}-{lines[1]}")
  assert fp"{snapshot}/tests/xsh/test.xsh".exists()?
  run chmod -R u+w $snapshot
}

test test_prepare_rejects_an_unpinned_repository_and_a_malformed_commit [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "xsh-source-pins")?
  let commit = fixture_source(root)?
  let checkout = fixture_root(root, commit)?
  fp"{checkout}/infra/asterinas/inputs.lock".write(
    f"XSH_REPOSITORY=https://example.test/xsh.git\nXSH_COMMIT={commit}\n",
  )

  match xsh_source.prepare(checkout) {
    Ok(_) => test.fail("an unpinned XSH repository was accepted")
    Err(problem) => assert "XSH repository pin is invalid" in problem.message
  }

  fp"{checkout}/infra/asterinas/inputs.lock".write(
    "XSH_REPOSITORY=https://github.com/laputa-systems/xsh.git\nXSH_COMMIT=abc\n",
  )

  match xsh_source.prepare(checkout) {
    Ok(_) => test.fail("a short XSH commit was accepted")
    Err(problem) => assert "not a full commit id" in problem.message
  }
}

proc build(root: Path, source: Path) [fs, process, error] -> Result[Str, Error] {
  let program = fp"{root}/.out/xsh-target/program"
  let makefile = fp"{root}/build.mk"
  let result = run.capture --text make --silent -f $makefile f"SOURCE={source}/main.c" f"TARGET={program}"
  assert result.status.ok, result.stderr
  run.text $program
}

test test_selecting_a_target_switches_to_a_separate_reusable_build_directory [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "xsh-target")?
  let first = "1111111111111111111111111111111111111111111111111111111111111111"
  let second = "2222222222222222222222222222222222222222222222222222222222222222"
  fp"{root}/snapshot-one".mkdir()
  fp"{root}/snapshot-two".mkdir()
  fp"{root}/.out/xsh-target".mkdir()
  fp"{root}/.out/xsh-target/legacy".write("preserved legacy cache\n")
  fp"{root}/snapshot-one/main.c".write("#include <stdio.h>\nint main(void) { puts(\"first-api\"); }\n")
  fp"{root}/snapshot-two/main.c".write("#include <stdio.h>\nint main(void) { puts(\"second-api\"); }\n")
  fp"{root}/build.mk".write("$(TARGET): $(SOURCE)\n\t$(CC) $(SOURCE) -o $(TARGET)\n")
  let one = fp"{root}/snapshot-one/main.c"
  let two = fp"{root}/snapshot-two/main.c"
  run touch -t 200001010000 $one $two
  xsh_source.select_target(root, first)
  assert build(root, fp"{root}/snapshot-one")?.trim() == "first-api"
  let first_binary = hash.sha256(fp"{root}/.out/xsh-target/program")?.hex()
  assert build(root, fp"{root}/snapshot-two")?.trim() == "first-api"
  xsh_source.select_target(root, second)
  assert build(root, fp"{root}/snapshot-two")?.trim() == "second-api"
  assert hash.sha256(fp"{root}/.out/xsh-target/program")?.hex() != first_binary
  xsh_source.select_target(root, first)
  assert hash.sha256(fp"{root}/.out/xsh-target/program")?.hex() == first_binary
  let legacy = fp"{root}/.out/asterinas-firecracker/xsh-targets/legacy.0/legacy"
  assert legacy.read_text()? == "preserved legacy cache\n"
  assert fp"{root}/.out/xsh-target".readlink()?.display() == f"asterinas-firecracker/xsh-targets/{first}"
}

test test_selecting_a_target_repairs_a_dangling_link_and_rejects_bad_input [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "xsh-target-repair")?
  let digest = "1111111111111111111111111111111111111111111111111111111111111111"
  fp"{root}/.out".mkdir()
  fp"{root}/.out/xsh-target".symlink(to: fp"{root}/old-location/missing")
  xsh_source.select_target(root, digest)
  assert fp"{root}/.out/xsh-target".readlink()?.display() == f"asterinas-firecracker/xsh-targets/{digest}"
  assert xsh_source.select_target(root, "short") is Err(_)
  fp"{root}/.out/xsh-target".remove()
  fp"{root}/.out/xsh-target".write("a file")
  assert xsh_source.select_target(root, digest) is Err(_)
}
