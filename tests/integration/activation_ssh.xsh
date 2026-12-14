##! Disconnect SSH while a guest activation write is inside fsync, then
##! reconnect and verify the recorded state.
##!   xsh tests/integration/activation_ssh.xsh XSH PORT KEY PIN

type Target = {root: Path, xsh: Str, port: Str, key: Str, pin: Str}
type DrillEnv = {XSH_MODULE_PATH: Str, TMPDIR: Str}

proc client_argv(target: Target, operation: Str) -> List[Str] {
  [target.xsh, f"{target.root}/tests/integration/fixtures/activation-ssh-client.xsh", "--", target.port, target.key, target.pin, operation]
}

proc environment(target: Target) -> DrillEnv {
  {XSH_MODULE_PATH: f"{target.root}", TMPDIR: f"{target.root}/.work/tmp"}
}

proc call(target: Target, operation: Str, source = "") -> Result[Str] {
  var argv = client_argv(target, operation)
  if source != "" {
    argv += [f"{target.root}/{source}"]
  }
  let overlay = environment(target)
  let result = cd (target.root) { env (overlay) { run.capture --text --timeout=20s @argv }? }?
  if !result.status.ok {
    fail f"{operation}: {result.stderr}"
  }
  result.stdout.trim()
}

proc wait_for(target: Target, operation: Str, expected: Str, seconds: Int) {
  let deadline = time.monotonic()? + seconds * 1000000000
  while time.monotonic()? < deadline {
    return when call(target, operation)? == expected
    time.sleep(200ms)
  }
  fail f"timed out waiting for {operation}"
}

proc disconnect(target: Target, stage: ProcessHandle, output: Path) {
  wait_for(target, "writing", "true", 30)
  if process.wait_timeout([stage], 0ms)? != null {
    fail "stage returned before the write was interrupted"
  }
  stage.cancel(signal: "KILL")
  let reply = output.read_text()?
  if reply != "" {
    fail f"stage replied before disconnect: {reply}"
  }
  wait_for(target, "poll", "true", 60)
  let inspected = call(target, "inspect")?
  assert inspected == "acknowledged", inspected
  let _ = call(target, "release")?
  wait_for(target, "reaped", "true", 30)
  print "PASS: SSH disconnected during activation.next fsync; reconnect verified state and selected the candidate"
}

proc drill(target: Target) {
  let probe = call(target, "probe")?
  assert probe == "ssh-stdin", probe
  let _ = call(target, "setup")?
  let home = call(target, "home-write")?
  assert home == "home-ok", home
  for {operation, source} in [
    {operation: "activation", source: "system/activation.xsh"},
    {operation: "launcher", source: "system/launcher.xsh"},
    {operation: "fixture", source: "tests/integration/fixtures/activation-ssh-guest.xsh"},
  ] {
    let _ = call(target, operation, source)?
  }
  let prepared = call(target, "prepare")?
  assert prepared == "acknowledged", prepared
  with scratch = fs.tempdir_in(fp"{target.root}/.work/tmp")? {
    let output = fp"{scratch.host_path()?}/stage.stdout"
    let argv = client_argv(target, "trace-stage")
    let stage = spawn process.command_argv(
      argv[0],
      argv,
      cwd: target.root,
      env: environment(target),
      stdout: output,
      stderr: fp"{scratch.host_path()?}/stage.stderr",
    )?
    let outcome = try { disconnect(target, stage, output)? }
    let _ = call(target, "release")
    stage.cancel(signal: "KILL")
    outcome?
  }
}

proc main(...argv: List[Str]) {
  guard argv.len() == 4 else {
    eprint "usage: activation_ssh.xsh XSH PORT KEY PIN"
    exit 1
  }
  let outcome = try {
    let root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
    drill({root, xsh: argv[0], port: argv[1], key: argv[2], pin: argv[3]})?
  }
  if let Err(problem) = outcome {
    eprint $problem.message
    exit 1
  }
}
