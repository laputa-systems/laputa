#!/bin/xsh
##! The desktop's browser. Changing the browser changes the package root and this command, nothing else in the session.
let account = user.lookup("laputa")?
unix.exec(process.command_argv(
  p"/usr/bin/helium",
  ["helium", "--ozone-platform=wayland", f"--user-data-dir={account.home}/.config/browser", "--no-first-run", "--no-default-browser-check", @args],
))
