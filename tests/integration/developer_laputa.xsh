##! The Developer guest's second stage: clone Laputa, Buildlib and usr with the packaged git, build laputa-mirror with
##! the packaged cargo, and run each repository's own XSH test entry point with installed tools only. The guest proof
##! runs this file with the xsh it built, as: xsh tests/integration/developer_guest.xsh -- --tests NONE --script
##! tests/integration/developer_laputa.xsh. Every suite runs and reports its own status; one failing suite does not
##! end the stage.

const WORK = p"/work"
const GIT = "/usr/bin/git"
const CARGO = "/usr/lib/rust-nightly/bin/cargo"
const TRIPLE = "x86_64-unknown-linux-musl"
const SUITE_LIMIT = 5400s
const FAILURES_SHOWN = 25
const OUTPUT_SHOWN = 12

type Executed = {code: Int, text: Str}

proc say(text: Str) {
  print f"LAPUTA_STAGE {text}"
}

## Run argv in dir with the overlay on the environment; the combined output goes to the named log.
proc execute(name: Str, dir: Path, argv: List[Str], overlay: Map[Str]) [fs, process, env, error] -> Result[Executed] {
  let log = fp"{WORK}/logs/{name}.log"
  log.parent.mkdir()?
  let ran = cd (dir) { env (overlay) { try run.capture --text --timeout=SUITE_LIMIT @argv }? }?
  match ran {
    Ok(out) => {
      let text = f"{out.stdout}{out.stderr}"
      log.write(text)?
      Executed(code: out.status.shell_code()?, text: text)
    }
    Err(e) => {
      log.write(e.message)?
      Executed(code: 255, text: e.message)
    }
  }
}

## Run argv in dir with umask 022, matching the xinit test target.
proc execute_umask_022(name: Str, dir: Path, argv: List[Str], overlay: Map[Str]) [fs, process, env, error] -> Result[Executed] {
  let log = fp"{WORK}/logs/{name}.log"
  log.parent.mkdir()?
  let ran = cd (dir) { env (overlay) { try run.capture --text --timeout=SUITE_LIMIT --umask=022 @argv }? }?
  match ran {
    Ok(out) => {
      let text = f"{out.stdout}{out.stderr}"
      log.write(text)?
      Executed(code: out.status.shell_code()?, text: text)
    }
    Err(e) => {
      log.write(e.message)?
      Executed(code: 255, text: e.message)
    }
  }
}

proc git(dir: Path, overlay: Map[Str], arguments: List[Str]) [fs, process, env, error] -> Result[Str] {
  let ran = execute("git", dir, [GIT, @arguments], overlay)?
  guard ran.code == 0 else { fail f"git {arguments.join(" ")} exited {ran.code}: {ran.text.trim()}" }
  ran.text.trim()
}

proc fetch_repo(name: Str, url: Str, revision: Str, overlay: Map[Str]) [fs, process, env, error] {
  let dir = fp"{WORK}/{name}"
  dir.mkdir()?

  if !fp"{dir}/.git".exists()? {
    let _ = git(dir, overlay, ["init", "-q"])?
  }

  let _ = git(dir, overlay, ["fetch", "-q", "--depth", "1", "--no-tags", url, revision])?
  let _ = git(dir, overlay, ["checkout", "-q", "--detach", "FETCH_HEAD"])?
  say(f"clone {name} {git(dir, overlay, ["rev-parse", "HEAD"])?}")
}

## Run an xsht suite in a session of its own, as a login or a service has, and report its exit status, its totals and its
## first failing tests with their first message line. The guest proof itself runs in PID 1's session.
proc suite(name: Str, dir: Path, argv: List[Str], overlay: Map[Str], umask_022: Bool = false) [fs, process, env, error] {
  let command = ["/usr/lib/xsh/core/setsid", "--wait", @argv]
  let ran = if umask_022 {
    execute_umask_022(name, dir, command, overlay)?
  } else {
    execute(name, dir, command, overlay)?
  }
  var failed: List[Str] = []
  var totals: List[Str] = []
  var reasons: Map[Str] = {}
  var explained = ""

  for line in ran.text.split("\n") {
    if explained != "" {
      reasons[explained] = line
      explained = ""
    } else if line.starts_with("---- ") and line.ends_with(" ----") {
      explained = line.split("---- ", 1)[1].split(" ----", 1)[0]
    } else if line.starts_with("test result:") {
      totals += [f"[{line.split("test result:", 1)[1].trim()}]"]
    } else if " ... FAILED" in line {
      failed += [line.split(" ... FAILED", 1)[0]]
    }
  }

  let shown = failed |> take(FAILURES_SHOWN)

  for test in shown {
    say(f"  failed {test}: {reasons.get(test) ?? ""}")
  }

  say(f"result {name} rc={ran.code} failed_tests={failed.len()} {totals.join(" ")}")

  if ran.code != 0 and failed.len() == 0 {
    let head = ran.text.split("\n") |> take(OUTPUT_SHOWN)

    for line in head {
      say(f"  output {line}")
    }
  }
}

## Run a usr sync module through usr's own launcher on the guest's xsh, which exercises the guest's /bin/sh.
proc usr_module(module: Str, overlay: Map[Str]) [fs, process, env, error] {
  let ran = execute(f"usr-{module}", fp"{WORK}/usr", ["sh", "tools/sync/run-xsh.sh", module], overlay)?
  var passed = 0
  var last = ""

  for line in ran.text.split("\n") {
    last = line when line != ""
    passed += 1 when line.starts_with("PASS ")
    say(f"  failed {line.split("FAIL ", 1)[1]}") when line.starts_with("FAIL ")
  }

  say(f"result usr-{module} rc={ran.code} pass_lines={passed} last={last}")
}

proc stage() [fs, process, env, error] {
  let products = fp"{e"XSH_PRODUCTS" ?? ""}"
  guard products != fp"" else { fail "XSH_PRODUCTS is not set" }
  let mirror = fp"{WORK}/target/{TRIPLE}/release/laputa-mirror"
  let tls_fixture = fp"{WORK}/target/{TRIPLE}/release/trust-fixture-server"
  let laputa = fp"{WORK}/laputa"
  let bin = fp"{laputa}/.out/host/x86_64"
  let overlay: Map[Str] = {
    XSH_ROOT: "/work/xsh",
    XSH_HOST: f"{products}/xsh",
    XSH_MODULE_PATH: "/work/laputa:/work/xsh/core",
    PATH: f"{bin}:{e"PATH" ?? ""}:/usr/lib/xsh/core",
    LAPUTA_MIRROR_BIN: f"{bin}/laputa-mirror",
    LAPUTA_TLS_FIXTURE_BIN: f"{bin}/trust-fixture-server",
  }
  fp"{WORK}/logs".mkdir()?
  fetch_repo("laputa", "https://github.com/laputa-systems/laputa", e"LAPUTA_REF" ?? "HEAD", overlay)?
  fetch_repo("buildlib", "https://github.com/laputa-systems/buildlib", "HEAD", overlay)?
  fetch_repo("usr", "https://github.com/joshuarli/usr", "HEAD", overlay)?
  bin.mkdir(parents: true)?
  fp"{laputa}/vmlib".mkdir()?

  for name in ["vm.xsh", "c_build.xsh", "confined_task.xsh"] {
    let _ = fs.copy_file(fp"/usr/lib/buildlib/{name}", fp"{laputa}/vmlib/{name}", overwrite: true)?
  }

  for tool in ["xsh", "xshi", "xsht"] {
    fp"{bin}/{tool}".remove()?
    fp"{bin}/{tool}".symlink(to: fp"{products}/{tool}")?
  }

  let built = execute("mirror", fp"{laputa}/mirror", [CARGO, "build", "--locked", "--release", "-j", "2", "--target", TRIPLE, "-p", "laputa-mirror", "--bin", "laputa-mirror", "-p", "trust-fixture-server", "--bin", "trust-fixture-server"], overlay)?
  say("mirror build FAILED") when built.code != 0
  fp"{bin}/laputa-mirror".remove()?
  fp"{bin}/laputa-mirror".symlink(to: mirror)?
  fp"{bin}/trust-fixture-server".remove()?
  fp"{bin}/trust-fixture-server".symlink(to: tls_fixture)?
  say(f"mirror built={mirror.exists()?}")
  suite("laputa-test-pm", laputa, [f"{products}/xsht", "test", "tests/pm"], overlay)?
  suite("laputa-test-system", laputa, [f"{products}/xsht", "test", "tests/system"], overlay)?
  suite("laputa-test-integration", laputa, [f"{products}/xsht", "test", "tests/integration"], overlay)?
  suite("laputa-test-xinit", laputa, [f"{products}/xsht", "test", "--fail-fast", "xinit/tests"], overlay, true)?
  suite("laputa-test-linux", laputa, [f"{products}/xsht", "test", "packages/linux/tests"], overlay)?
  suite("laputa-test-linux-headers", laputa, [f"{products}/xsht", "test", "packages/linux-headers/tests"], overlay)?
  suite("laputa-prepare-xsh", laputa, [f"{products}/xsh", "infra/asterinas/prepare-xsh.xsh"], overlay)?
  let buildlib = fp"{WORK}/buildlib"
  let buildlib_xsh = fp"{buildlib}/src/buildlib/xsh"

  suite("buildlib-test-vm-check", buildlib_xsh, [f"{products}/xsht", "check", "vm.xsh", "vm_test.xsh", "fixtures/vm/fake_console.xsh", "fixtures/vm/fake_qmp.xsh"], overlay)?
  suite("buildlib-test-vm", buildlib_xsh, [f"{products}/xsht", "test", "./vm_test.xsh"], overlay)?
  suite("buildlib-test-ci-filter-check", buildlib_xsh, [f"{products}/xsht", "check", "ci_filter.xsh", "ci_filter_test.xsh"], overlay)?
  suite("buildlib-test-ci-filter", buildlib_xsh, [f"{products}/xsht", "test", "./ci_filter_test.xsh"], overlay)?
  suite("buildlib-test-release-gate-check", buildlib_xsh, [f"{products}/xsht", "check", "release_gate.xsh", "release_gate_run.xsh", "release_gate_test.xsh"], overlay)?
  suite("buildlib-test-release-gate", buildlib_xsh, [f"{products}/xsht", "test", "./release_gate_test.xsh"], overlay)?

  var usr = overlay
  usr["SYNC_LINKS_XSH"] = f"{products}/xsh"
  usr["SYNC_LINKS_XSH_BUILDLIB"] = "/work/buildlib/src/buildlib/xsh"

  for module in ["test_json_text", "test_links", "test_xsh_lock"] {
    usr_module(module, usr)?
  }

  say("done")
}

stage()
