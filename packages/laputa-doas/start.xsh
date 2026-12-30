#!/bin/xsh
##! The last step before a command that doas starts: put its standard streams in place and become the user.
const SEARCHED = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
const STREAMS = 40
const DIRECTORY = 43
# What the process that started this one keeps for itself: its connection to the caller, and the log.
const PRIVATE = [30, 31]
const NOT_FOUND = 127
const NOT_STARTED = 126

# Only root writes the directories that are searched. Other names have to be whole, so that a rule means one program.
proc find(name: Str) -> Result[Path?, Error] {
  if "/" in name { return Ok(if name.starts_with("/") and fp"{name}".exists()? { fp"{name}" } else { null }) }
  for place in SEARCHED.split(":") {
    let candidate = fp"{place}/{name}"
    continue unless candidate.exists()?
    let program = fs.stat(candidate.resolve()?)?
    return Ok(candidate) when program.kind == "file" and program.mode.bit_and(0o111) != 0
  }
  Ok(null)
}

proc join(cgroup: Str) {
  guard cgroup.starts_with("/") and ".." not in cgroup.split("/") else { fail "invalid caller control group" }
  fp"/sys/fs/cgroup{cgroup}/cgroup.procs".write(f"{process.current_pid()?}\n")
  guard f"0::{cgroup}" in p"/proc/self/cgroup".read_text()?.lines() else { fail "the command is outside the caller's control group" }
}

# WORDS are the user who asks, the user to become, the terminal type, the caller's control group, and the command with its arguments. This program still runs as root, so nothing
# of the user's reaches it except as the command's own environment.
proc main(...words: List[Str]) [fs, process, env, io, error] {
  for fd in PRIVATE { unix.close_fd(fd) }
  for index in range(3) {
    unix.dup_fd(STREAMS + index, index)
    unix.close_fd(STREAMS + index)
  }
  # A client can lend a device that opening would set off. Only a directory has this entry.
  guard fp"/proc/self/fd/{DIRECTORY}/.".exists() ?? false else { fail "the client lent no directory" }
  # This one is closed as the command starts.
  let directory = fp"/proc/self/fd/{unix.open_fd(fp"/proc/self/fd/{DIRECTORY}")?}"
  unix.close_fd(DIRECTORY)
  let argv = words[4..]
  let program = find(argv[0])?
  if program == null {
    eprint f"doas: {argv[0]}: not found"
    exit NOT_FOUND
  }
  let account = user.lookup(words[1])?
  let command = process.with_credentials(process.command_argv(program, argv, cwd: directory), uid: account.uid, gid: account.gid, groups: user.groups(account.name)?)?
  let environment: Map[Str] = {
    PATH: SEARCHED, HOME: account.home.display(), USER: account.name, LOGNAME: account.name, SHELL: account.shell, TERM: words[2], DOAS_USER: words[0],
  }
  if let Err(problem) = join(words[3]) {
    eprint f"doas: cannot enter the caller's control group: {problem.message}"
    exit NOT_STARTED
  }
  # The runtime starts every program with this signal ignored.
  process.set_signal_action("HUP", "default")
  if let Err(problem) = unix.exec_env(command, environment) { eprint f"doas: {argv[0]}: {problem.message}" }
  exit NOT_STARTED
}
