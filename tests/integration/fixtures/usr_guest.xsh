##! Set up usr in the home of the user who runs this, from the files beside it: tests/integration/usr_guest.xsh puts them on a disk.
type Setup = {checkout: Path, inputs: Path}

# Run LINES in the user's interactive shell, which reads the configuration that usr linked, and return what they print.
proc in_user_shell(home: Path, lines: List[Str]) -> Result[Str, Error] {
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let input = fp"{scratch.host_path()?}/input"
  let output = fp"{scratch.host_path()?}/output"
  input.write(f"{lines.join("\n")}\nexit\n")
  let environment = {HOME: home.display(), PATH: "/usr/bin:/bin", LANG: "C.UTF-8", TERM: "linux", XSHI_ALLOW_NON_TTY_FOR_TESTS: "1"}
  let status = process.run(process.command_argv(p"/bin/xshi", ["xshi"], home, environment, stdin: input, stdout: output, stderr: output))?
  let printed = output.read_text()?
  guard status.ok and "unrecognized directive" not in printed else { fail f"the user's shell failed: {printed}" }
  printed
}

proc step(name: Str, setup: Setup, argv: List[Str], search: Str = "/usr/bin:/bin") -> Result[Str, Error] {
  let started = time.monotonic()?
  let ran = cd (setup.checkout) {
    env ({SYNC_XSH_ASSET: f"{setup.inputs}/xsh", SYNC_XSH_LIBRARY_ASSET: f"{setup.inputs}/library", PATH: search}) { run.capture --text sh sync @argv }?
  }?
  for line in f"{ran.stdout}{ran.stderr}".lines() { print f"LAPUTA_USR_{name} {line}" }
  guard ran.status.ok else { fail f"usr {name} failed" }
  print f"LAPUTA_USR_STEP {name} ok elapsed_ms={(time.monotonic()? - started) / 1000000}"
  ran.stdout
}

# Every path below HOME with what it holds, so that two runs can be compared.
proc snapshot(home: Path) -> Result[Map[Str], Error] {
  var found: Map[Str] = {}
  for entry in fs.walk(home)? {
    let stat = fs.stat(entry.path, follow_symlinks: false)?
    let content = if stat.kind == "file" { hash.sha256(entry.path)?.hex() } else if stat.kind == "symlink" { entry.path.readlink()?.display() } else { "" }
    found[entry.path.display()] = f"{stat.kind} {stat.mode} {stat.uid}:{stat.gid} {content}"
  }
  found
}

pure differences(before: Map[Str], after: Map[Str]) -> List[Str] {
  [
    @[f"removed {item.key}" for item in before if item.key not in after],
    @[f"added {item.key}" for item in after if item.key not in before],
    @[f"changed {item.key}" for item in after if item.key in before and before.get(item.key)? != item.value],
  ]
}

proc main() {
  let home = env.path("HOME")?
  let setup = Setup(checkout: fp"{home}/usr", inputs: process.script_path()?.parent())
  run git clone "--quiet" fp"{setup.inputs}/usr.bundle" $setup.checkout
  let _ = step("APPLY", setup, ["apply"])?
  let _ = step("DOCTOR", setup, ["doctor"])?
  let shell = in_user_shell(home, ["git config user.name", "env"])?.lines()
  guard shell.len() > 1 and "=" not in shell[0] and f"EDITOR={home}/.local/bin/e" in shell else { fail f"the user's shell lacks usr's configuration: {shell.join("; ")}" }
  let search = [line.split("=")[1] for line in shell if line.starts_with("PATH=")][0]
  print f"LAPUTA_USR_SHELL PATH={search}"
  let first = snapshot(home)?
  let _ = step("AGAIN", setup, ["apply"], search:)?
  let changes = differences(first, snapshot(home)?)
  for change in changes { print f"LAPUTA_USR_CHANGE {change}" }
  guard changes.is_empty() else { fail f"the second run changed {changes.len()} paths" }
  let _ = step("CHECK", setup, ["doctor"], search:)?
  print f"LAPUTA_USR_OK uid={unix.id()?.euid} paths={first.len()}"
}
