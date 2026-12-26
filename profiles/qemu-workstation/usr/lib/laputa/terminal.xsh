#!/bin/xsh
##! The desktop's terminal, running the user's own shell. Changing the terminal changes the package root and this command, nothing else in the session.

# Ghostty starts the shell it finds by itself through /bin/sh. A command with `direct:` starts without one.
# Files named here are read after the command line, so a `command` in the user's own configuration still wins.
proc main(...argv: List[Str]) [fs, process, error] {
  let account = user.lookup("laputa")?
  let settings = fp"{account.home}/.config/ghostty"
  unix.exec(process.command_argv(
    p"/usr/bin/ghostty-custom",
    [
      "ghostty-custom",
      "--config-default-files=false",
      f"--command=direct:{account.shell}",
      f"--config-file=?{settings}/config",
      f"--config-file=?{settings}/config.ghostty",
      @argv,
    ],
  ))
}
