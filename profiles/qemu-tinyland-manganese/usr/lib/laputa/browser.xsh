#!/bin/xsh
##! Move into the bounded browser session before starting any browser processes.
proc main(options: List[Str]) [fs, process, env, error] {
  guard options.is_empty() or options == ["manganese-secondary"] else { fail "unknown browser profile" }
  let profile: RelPath = if options.is_empty() { p"manganese" } else { p"manganese-secondary" }
  let account = user.lookup("laputa")?
  guard unix.id()?.euid == account.uid else { fail "expected the unprivileged desktop user" }
  p"/sys/fs/cgroup/xinit/tinyland/browser/manager/cgroup.procs".write("0")
  let home = fs.open_root(account.home)?
  home.mkdir(p".config", mode: 0o700) unless home.exists(p".config", follow_symlinks: false)
  let config = home.open_root(p".config")?
  config.mkdir(profile, mode: 0o700) unless config.exists(profile, follow_symlinks: false)
  config.close()
  home.close()
  let directory = fp"{account.home}/.config/{profile}"
  let cards = [line for line in p"/proc/asound/cards".read_lines()? if "VirtIO SoundCard" in line and "[" in line]
  guard cards.len() == 1 else { fail "expected one VirtIO playback card" }
  let card = cards[0].split("[")[0].trim().parse_int_decimal()?
  unix.exec(process.command_argv(
    p"/usr/bin/manganese",
    ["manganese", "--wayland", "--restore-last-session", f"--alsa-device=hw:{card},0", f"--user-data-dir={directory}"],
    cwd: account.home,
    env: {HOME: account.home, USER: account.name, LOGNAME: account.name, LANG: "C.UTF-8"},
  ))
}
main(args)
