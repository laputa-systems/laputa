#!/bin/xsh
##! The desktop's terminal, running the user's own shell. Changing the terminal changes the package root and this command, nothing else in the session.
##! With `--plain` first it takes neither that shell nor the user's settings, so that a mistake in them can be repaired from it.
const USER = "laputa"
# The shell that every generation has.
const SHELL = p"/bin/xshi"

# Ghostty starts the shell it finds by itself through /bin/sh. A command with `direct:` starts without one.
proc open(command: Str, options: List[Str]) [process, error] {
  unix.exec(process.command_argv(p"/usr/bin/ghostty-custom", ["ghostty-custom", "--config-default-files=false", f"--command=direct:{command}", @options]))
}

proc main(...argv: List[Str]) [fs, process, io, error] {
  if argv[..1] == ["--plain"] { open(f"{SHELL} --no-config", argv[1..]) }
  let account = user.lookup(USER)?
  # What the terminal runs when the user's shell can't start.
  if argv == ["--instead-of-shell"] {
    eprint f"The shell of {USER} in /etc/passwd, '{account.shell}', is not a program here, so this is {SHELL}."
    unix.exec(process.command_argv(SHELL, [SHELL.display()]))
  }
  # /etc outlives a generation, so it can name a shell that this one doesn't have.
  let command = if fp"{account.shell}".executable() ?? false { account.shell } else { "/usr/lib/laputa/terminal.xsh --instead-of-shell" }
  let settings = fp"{account.home}/.config/ghostty"
  # Files named here are read after the command line, so a `command` in the user's own configuration still wins.
  open(command, [f"--config-file=?{settings}/config", f"--config-file=?{settings}/config.ghostty", @argv])
}
