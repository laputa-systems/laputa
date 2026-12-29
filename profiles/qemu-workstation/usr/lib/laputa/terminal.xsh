#!/bin/xsh
##! The desktop's terminal, running the user's own shell. Changing the terminal changes the package root and this command, nothing else in the session.
##! With `--plain` first it takes neither that shell nor the user's settings, so that a mistake in them can be repaired from it.
const USER = "laputa"
# The shell that every generation has.
const SHELL = p"/bin/xshi"

proc open(command: List[Str], options: List[Str]) [process, error] {
  unix.exec(process.command_argv(p"/usr/bin/ghostty-custom", ["ghostty-custom", @options, "-e", @command]))
}

proc main(...argv: List[Str]) [fs, process, io, error] {
  if argv[..1] == ["--plain"] { open([SHELL.display(), "--no-config"], argv[1..]) }
  let account = user.lookup(USER)?
  # What the terminal runs when the user's shell can't start.
  if argv == ["--instead-of-shell"] {
    eprint f"The shell of {USER} in /etc/passwd, '{account.shell}', is not a program here, so this is {SHELL}."
    unix.exec(process.command_argv(SHELL, [SHELL.display()]))
  }
  # /etc outlives a generation, so it can name a shell that this one doesn't have.
  let command = if fp"{account.shell}".executable() ?? false { [account.shell] } else { ["/usr/lib/laputa/terminal.xsh", "--instead-of-shell"] }
  open(command, argv)
}
