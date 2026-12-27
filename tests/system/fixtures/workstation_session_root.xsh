##! Start the Workstation's session script in a small root at ROOT, where Tinyland is a program that shows its environment. The script gets what `tinyland-launch.xsh` gives it. Prints the environment.
const SESSION = "/usr/lib/laputa/tinyland-interactive.xsh"

cli main(root: Path) [fs, process, io, error] {
  let checkout = fs.cwd()?
  for name in ["etc", "usr/bin", "usr/lib/laputa", "home/laputa"] { fp"{root}/{name}".mkdir() }
  fp"{root}/bin".symlink(to: p"usr/bin")
  p"/proc/self/exe".readlink()?.copy(to: fp"{root}/usr/bin/xsh")
  fp"{checkout}/profiles/qemu-workstation{SESSION}".copy(to: fp"{root}{SESSION}")
  fp"{root}/etc/passwd".write("laputa:x:1000:1000:Laputa User:/home/laputa:/bin/xshi\n")
  fp"{root}/usr/bin/tinyland".write("""#!/usr/bin/xsh
for entry in env.entries()? { print f"{entry.name.utf8()?}={entry.value.utf8()?}" }
""", mode: 0o755)
  linux.chroot(root)
  cd (p"/") {
    unix.exec(process.command_argv(p"/usr/bin/xsh", ["xsh", SESSION], cwd: p"/", env: {PATH: "/usr/local/bin:/usr/bin:/bin", XDG_RUNTIME_DIR: "/run/user/1000", LIBSEAT_BACKEND: "seatd"}, env_clear: true))
  }
}
