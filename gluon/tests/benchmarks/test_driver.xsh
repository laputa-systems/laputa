##! Behavior coverage for benchmark selection, preflight and failure reporting.

type Output = {status: Int, stdout: Str, stderr: Str}

proc gluon_root(ctx: TestContext) -> Result[Path] {
  ctx.file.resolve()?.parent().parent().parent()
}

proc invoke(ctx: TestContext, root: Path, args: List[Str], overlay: Map[Str]) -> Result[Output] {
  let driver = fp"{root}/tests/benchmarks/driver.xsh"
  let out = cd (root) {
    env (overlay) {
      run.capture --text $ctx.xsh_bin $driver "--" @args
    }?
  }?
  Output(status: out.status.exit_code()?, stdout: out.stdout, stderr: out.stderr)
}

proc write_script(file: Path, body: Str) {
  file.write(f"#!/bin/sh\n{body}\n", mode: 0o755)
}

proc staged_harness(ctx: TestContext) -> Result[Path] {
  let source = gluon_root(ctx)?
  let root = test.temp_dir(ctx, name: "harness")?
  fp"{root}/tests/benchmarks".mkdir()
  for script in ["driver.xsh", "libdrm.xsh"] {
    fp"{source}/tests/benchmarks/{script}".copy(to: fp"{root}/tests/benchmarks/{script}")
  }

  root
}

proc tree(root: Path) -> Result[List[Str]] {
  [entry.path.display() for entry in fs.walk(root, gitignore: false, hidden: true)?] |> sort
}

test test_selection_and_dry_run [fs, process, env, error] { |ctx|
  let root = staged_harness(ctx)?
  let before = tree(root)?
  let result = invoke(ctx, root, ["run", "--tier", "Change", "--area", "engine", "--dry-run"], {})?
  assert result.status == 0, result.stderr
  assert "engine: cargo bench" in result.stdout
  assert "excluded cli-corpus: tier ceiling" in result.stdout
  assert tree(root)? == before
  let rejected = [
    ["--name", "bad"],
    ["--area", "bad"],
    ["--skip", "bad"],
    ["--tier", "Edit", "--name", "engine"],
    ["--name", "engine", "--skip", "engine"],
  ]
  for selectors in rejected {
    let refused = invoke(ctx, root, ["run", @selectors], {})?
    assert refused.status == 2, refused.stderr
    assert "driver.xsh: error:" in refused.stderr
  }
}

test test_failed_workload_is_recorded [fs, process, env, error] { |ctx|
  let directory = test.temp_dir(ctx, name: "tools")?
  directory.mkdir()
  write_script(fp"{directory}/cargo", "exit 7")
  let search = e"PATH"?
  let result = invoke(ctx, gluon_root(ctx)?, ["run", "--name", "engine"], {PATH: f"{directory}:{search}"})?
  assert result.status != 0
  assert "engine: exit=7" in result.stdout
  let run_dir = fp"{result.stdout.split("run directory: ")[1].trim()}"
  assert "engine: exit=7" in fp"{run_dir}/summary.txt".read_text()?
}

test test_corpus_rejects_failed_build_commands [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "corpus")?
  let scripts = fp"{root}/tests/benchmarks"
  scripts.mkdir()
  fp"{gluon_root(ctx)?}/tests/benchmarks/run.sh".copy(to: fp"{scripts}/run.sh")
  let binaries = fp"{root}/target/release"
  binaries.mkdir()
  let fakebin = fp"{root}/bin"
  fakebin.mkdir()
  for file in [fp"{fakebin}/meson", fp"{fakebin}/ninja", fp"{binaries}/meson", fp"{binaries}/ninja"] {
    write_script(file, "exit 7")
  }

  for tool in ["perf-gate-ready", "python3", "sleep"] {
    write_script(fp"{fakebin}/{tool}", "exit 0")
  }

  let search = e"PATH"?
  let script = fp"{scripts}/run.sh"
  let out = env ({PATH: f"{fakebin}:{search}", XSH: ctx.xsh_bin.display()}) {
    run.capture --text bash $script
  }?
  assert ! out.status.ok, out.stdout
  assert "benchmarks: PASS" not in out.stdout
  assert "meson setup" in out.stderr
}

test test_corpus_preflight_is_available [fs, process, env, error] { |ctx|
  let result = invoke(ctx, gluon_root(ctx)?, ["check", "--tier", "Scenario", "--name", "cli-corpus"], {})?
  assert result.status == 0, result.stderr
}
