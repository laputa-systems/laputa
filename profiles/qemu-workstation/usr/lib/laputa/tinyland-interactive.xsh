#!/bin/xsh
##! The desktop session: Tinyland managing windows, with one terminal to start from.
let account = user.lookup("laputa")?
let changes = p"/etc/tinyland/desktop.conf"
let settings = ["--desktop", "/usr/share/tinyland/desktop.conf", "--desktop", "/usr/share/laputa/tinyland/desktop.conf", @if changes.exists() { ["--desktop", f"{changes}"] } else { [] }]
unix.exec(process.command_argv(
  p"/usr/bin/tinyland",
  ["tinyland", "--seat", @settings, "--", "/usr/lib/laputa/terminal.xsh"],  cwd: account.home,
  # No login set these up. Without USER `ssh HOST` stops, and without LANG tmux shows `_` for every letter outside ASCII.
  env: {
    HOME: account.home,
    USER: account.name,
    LOGNAME: account.name,
    SHELL: account.shell,
    PATH: "/usr/lib/rust-nightly/bin:/usr/local/bin:/usr/bin:/bin",
    LANG: "C.UTF-8",
    PAGER: "less",
    # Crabc's allocator otherwise keeps freed memory until the program's next allocation (CRAB-75).
    MIMALLOC_PURGE_DELAY: "0",
    # view shows movie thumbnails and silent previews through this player.
    TINYLAND_PLAYER_PREVIEWS: "/usr/bin/player",
  },
))
