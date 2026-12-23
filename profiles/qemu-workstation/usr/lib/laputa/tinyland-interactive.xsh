#!/bin/xsh
##! The desktop session: Tinyland managing windows, with one terminal to start from.
let account = user.lookup("laputa")?
let changes = p"/etc/tinyland/desktop.conf"
let settings = ["--desktop", "/usr/share/tinyland/desktop.conf", @if changes.exists() { ["--desktop", f"{changes}"] } else { [] }]
unix.exec(process.command_argv(
  p"/usr/bin/tinyland",
  ["tinyland", "--seat", @settings, "--", "/usr/bin/ghostty-custom"],
  cwd: account.home,
  env: {HOME: account.home, PATH: "/usr/lib/rust-nightly/bin:/usr/local/bin:/usr/bin:/bin"},
))
