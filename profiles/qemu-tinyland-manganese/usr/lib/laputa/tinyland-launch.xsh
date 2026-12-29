#!/bin/xsh
##! Keep the desktop service inside xinit's tree. Only the browser owns per-page memory groups.

proc main() [fs, process, env, error] {
  guard json.get(json.read(p"/run/xinit/seatd.json")?, ["ready"], false).require(Bool) else { fail "seatd is not ready" }
  guard p"/proc/self/cgroup".read_text()?.trim() == "0::/xinit/tinyland" else { fail "expected the Tinyland service cgroup" }
  let account = user.lookup("laputa")?
  let root = p"/sys/fs/cgroup/xinit/tinyland"
  let browser = fp"{root}/browser"
  let pool = fp"{browser}/renderers"
  p"/sys/fs/cgroup/cgroup.subtree_control".write("+memory")
  p"/sys/fs/cgroup/xinit/cgroup.subtree_control".write("+memory")
  fp"{root}/desktop".mkdir()
  fp"{root}/desktop/cgroup.procs".write("0")
  fp"{root}/cgroup.subtree_control".write("+memory")
  browser.mkdir()
  fp"{browser}/memory.max".write("402653184")
  fp"{browser}/memory.swap.max".write("0")
  fp"{browser}/cgroup.subtree_control".write("+memory")
  fp"{browser}/manager".mkdir()
  pool.mkdir()
  fp"{pool}/memory.max".write("268435456")
  fp"{pool}/memory.swap.max".write("0")
  fp"{pool}/cgroup.subtree_control".write("+memory")
  # A migration checks cgroup.procs at the common ancestor. The limits stay owned by root.
  for path in [fp"{root}/cgroup.procs", fp"{browser}/cgroup.procs", fp"{browser}/manager/cgroup.procs", pool] {
    fs.set_owner(path, uid: account.uid, gid: account.gid, follow_symlinks: false)
  }
  unix.exec(process.command_argv(
    p"/usr/bin/su",
    ["su", "-p", "laputa", "-s", "/usr/bin/xsh", "/usr/lib/laputa/tinyland-session.xsh"],
    env: {PATH: "/usr/local/bin:/usr/bin:/bin", XDG_RUNTIME_DIR: fp"/run/user/{account.uid}", LIBSEAT_BACKEND: "seatd", SEATD_SOCK: "/run/seatd.sock"},
  ))
}
main()
