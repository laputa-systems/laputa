#!/bin/xsh
##! Write or check a token in each installed state tree, or run a program from an attached disk as the unprivileged user, when the kernel command line asks for it.

const clone_mib = 32
const drill_root = p"/run/laputa-drill"

pure token(cmdline: Str, name: Str) -> Str? {
  for word in cmdline.split(" ") {
    return word.replace(f"{name}=", with: "") when word.starts_with(f"{name}=")
  }

  null
}

proc first_home() -> Result[Path, Error] {
  let homes = [entry.path for entry in fs.children(p"/home")? if entry.kind == "dir"]
  guard ! homes.is_empty() else { fail "no user has a home directory" }
  homes[0]
}

proc proof_files() -> Result[List[Path], Error] {
  [p"/etc/laputa-state-proof", fp"{first_home()?}/laputa-state-proof", p"/var/lib/laputa/state-proof"]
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

# Run ARGV as the owner of the first home directory, there and with the environment of a login.
proc run_as_user(argv: List[Str]) {
  let home = first_home()?
  let account = user.lookup(home.name())?
  let environment = {HOME: home.display(), USER: account.name, LOGNAME: account.name, SHELL: "/bin/xshi", PATH: "/usr/bin:/bin", LANG: "C.UTF-8", TERM: "linux"}
  let command = process.command_argv(argv[0], argv, home, environment, stdout: p"/dev/console", stderr: p"/dev/console")
  let status = linux.run_in_namespaces(command, uid: account.uid, gid: account.gid, drop_groups: true)?
  guard status.ok else { fail f"{argv.join(" ")} failed for {account.name}" }
}

proc available_bytes(directory: Path) -> Result[Int, Error] {
  fs.sync_path(directory, mode: "filesystem")
  let space = fs.statvfs(directory)?
  space.blocks_available * space.fragment_size
}

# Copy a file with the installed cp, as the user who calls this, and require that the copy takes no space until it changes.
proc prove_clone(directory: Path) {
  let source = fp"{directory}/laputa-clone-source"
  let copy = fp"{directory}/laputa-clone-copy"
  defer {
    source.remove()
    copy.remove()
  }
  for index in range(clone_mib) {
    let _ = bytes.write_at(source, index * 1MiB, random.bytes(1MiB)?, create: true)?
  }
  let before = available_bytes(directory)?
  run /usr/bin/cp "--reflink=always" $source $copy
  let used = before - available_bytes(directory)?
  guard used < clone_mib * 1MiB / 4 else { fail f"a clone of {clone_mib} MiB took {used} bytes" }
  let original = hash.sha256(source)?.hex()
  guard hash.sha256(copy)?.hex() == original else { fail "the clone differs from its source" }
  let _ = bytes.zero_at(copy, 0, 1MiB)?
  fs.fsync(copy)
  guard hash.sha256(source)?.hex() == original else { fail "a write to the clone changed its source" }
  print f"LAPUTA_STATE_PROOF_CLONED uid={unix.id()?.euid} mib={clone_mib} used_bytes={used}"
}

proc run_drill(device: Str) {
  drill_root.mkdir()
  linux.mount(bytes.from_text(device), drill_root, fstype: "ext4", options: ["ro", "noload", "nosuid", "nodev"])
  run_as_user(["/usr/bin/xsh", f"{drill_root}/drill.xsh"])
  linux.umount(drill_root)
  p"/dev/console".write("LAPUTA_USER_DRILL_OK\n")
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
    run_as_user(["/usr/bin/xsh", process.script_path()?.display(), "clone", first_home()?.display()])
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

  if let device = token(cmdline, "LAPUTA_USER_DRILL") { run_drill(device) }
}

proc main(...argv: List[Str]) {
  if argv.len() == 2 and argv[0] == "clone" {
    prove_clone(Path(argv[1]))
    return
  }

  if let Err(problem) = prove() {
    p"/dev/console".write(f"LAPUTA_STATE_PROOF_FAILED {problem.message}\n")
  }
}
