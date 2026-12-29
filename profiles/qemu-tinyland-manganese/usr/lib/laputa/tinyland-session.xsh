#!/bin/xsh
##! The proof and the interactive boot both start the desktop with one terminal.
proc main() [fs, process, env, error] {
  let account = user.lookup("laputa")?
  guard unix.id()?.euid == account.uid else { fail "expected the unprivileged desktop user" }
  unix.exec(process.command_argv(
    p"/usr/bin/tinyland",
    ["tinyland", "--seat", "--desktop", "/usr/share/laputa/tinyland/desktop.conf", "--", "/usr/lib/laputa/terminal.xsh"],
    cwd: account.home,
    env: {HOME: account.home, USER: account.name, LOGNAME: account.name, SHELL: account.shell, PATH: "/usr/bin:/bin", LANG: "C.UTF-8"},
  ))
}
main()
