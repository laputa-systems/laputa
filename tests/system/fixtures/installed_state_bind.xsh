##! Bind a state filesystem over a scratch root inside a user namespace, and report what is mounted afterwards.
use system.installed_state

proc mounts_below(root: Path) -> Result[List[Str], Error] {
  [
    fields[4].replace(f"{root}/", with: "")
    for fields in [line.split(" ") for line in p"/proc/self/mountinfo".read_text()?.lines()]
    if fields[4].starts_with(f"{root}/")
  ]
}

# Use up every block or every inode as an unprivileged user could.
proc fill(home: Path, resource: Str) {
  if resource == "blocks" {
    let _ = (home / "big").write(bytes.zero(1MiB)?)
  } else if resource == "inodes" {
    for index in range(1000) {
      if (home / f"{index}").write(b"") is Err(_) { return }
    }
    fail "the state filesystem never ran out of inodes"
  }
}

proc main(...argv: List[Str]) [fs, process, error] {
  let root = fp"{argv[0]}"
  let resource = argv[1]
  let state = root / "run/laputa-state"
  for name in ["run", "etc", "home", "var/lib/laputa", "var/lib/xsh-pm"] { (root / name).mkdir() }
  (root / "var/lib/laputa/generation.json").write("running\n")
  (root / "var/lib/laputa/root.json").write("running root\n")
  (root / "var/lib/xsh-pm/installed").write("running packages\n")

  state.mkdir()
  linux.mount(b"tmpfs", state, fstype: "tmpfs", options: ["size=256k", "nr_inodes=40"])
  for name in ["etc", "home", "var/lib/laputa", "var/lib/xsh-pm"] { (state / name).mkdir() }
  if resource == "record-directory" {
    (state / "var/lib/laputa/generation.json").mkdir()
  } else {
    (state / "var/lib/laputa/generation.json").write("seeded\n")
  }
  if resource != "missing-records" { (state / "var/lib/laputa/root.json").write("seeded root\n") }
  fill(state / "home", if resource == "missing-records" { "inodes" } else { resource })

  let outcome = installed_state.bind_state(state, root)
  let report = json.encode({
    outcome: outcome_text(outcome),
    mounted: mounts_below(root)?,
    generation: (root / "var/lib/laputa/generation.json").read_text() ?? "absent",
    root: (root / "var/lib/laputa/root.json").read_text() ?? "absent",
    packages: (root / "var/lib/xsh-pm/installed").read_text() ?? "absent",
    kept: (state / "var/lib/laputa/generation.json").read_text() ?? "absent",
  })?
  print $report
}

pure outcome_text(outcome: Result[List[Str], Error]) -> Str {
  match outcome {
    Ok(notices) => f"bound {notices.join("; ")}"
    Err(problem) => f"failed {problem.message}"
  }
}
