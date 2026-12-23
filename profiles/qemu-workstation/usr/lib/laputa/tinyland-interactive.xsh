#!/bin/xsh
##! The desktop session: Tinyland managing windows, with one terminal to start from.
let account = user.lookup("laputa")?
unix.exec(process.command_argv(
  p"/usr/bin/tinyland",
  ["tinyland", "--seat", "--desktop", "/etc/tinyland/desktop.conf", "--", "/usr/bin/ghostty-custom"],
  cwd: account.home,
  env: {HOME: account.home, PATH: "/usr/lib/rust-nightly/bin:/usr/local/bin:/usr/bin:/bin"},
))
