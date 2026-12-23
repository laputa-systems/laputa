#!/bin/xsh
##! Write or check a token in each installed state tree when the kernel command line asks for one.

pure token(cmdline: Str, name: Str) -> Str? {
  for word in cmdline.split(" ") {
    return word.replace(f"{name}=", with: "") when word.starts_with(f"{name}=")
  }

  null
}

proc proof_files() -> Result[List[Path], Error] {
  let homes = [entry.path for entry in fs.children(p"/home")? if entry.kind == "dir"]
  let home = if homes.is_empty() { p"/home" } else { homes[0] }
  [p"/etc/laputa-state-proof", fp"{home}/laputa-state-proof", p"/var/lib/laputa/state-proof"]
}

proc require_state_file(file: Path) {
  guard fs.stat(file)?.dev == fs.stat(p"/run/laputa-state")?.dev else {
    fail f"{file} is not on the state partition"
  }
}

# Leave a process in a session of its own with a file open for writing in a home directory, as a user who is logged in at shutdown does.
proc hold_home() {
  let file = fp"{proof_files()?[1].parent()}/laputa-state-held"
  let _ = process.spawn(process.command_argv(p"/usr/bin/sleep", ["sleep", "86400"], file.parent(), stdout: file, detach: true, new_session: true))?
}

proc prove() {
  let cmdline = p"/proc/cmdline".read_text()?.trim()
  if let written = token(cmdline, "LAPUTA_STATE_PROOF_WRITE") {
    for file in proof_files()? {
      file.write(f"{written}\n")
      require_state_file(file)
      fs.fsync(file)
      fs.fsync(file.parent())
    }
    hold_home()
    p"/dev/console".write(f"LAPUTA_STATE_PROOF_WRITTEN {written}\n")
  }

  if let expected = token(cmdline, "LAPUTA_STATE_PROOF_CHECK") {
    for file in proof_files()? {
      require_state_file(file)
      guard file.read_text()?.trim() == expected else { fail f"{file} does not hold {expected}" }
      p"/dev/console".write(f"LAPUTA_STATE_PROOF_FILE {file}\n")
    }
    p"/dev/console".write(f"LAPUTA_STATE_PROOF_FOUND {expected}\n")
  }
}

proc main() {
  if let Err(problem) = prove() {
    p"/dev/console".write(f"LAPUTA_STATE_PROOF_FAILED {problem.message}\n")
  }
}
