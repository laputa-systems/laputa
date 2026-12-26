##! Mount what `/etc/fstab` lists as the boot does, inside a user namespace with an `/etc` of its own. Print the milliseconds that each case took.
use packages.baselayout.files.rootfs.usr.lib.init.fstab

proc took(name: Str, lines: Str?) [fs, process, time, error] {
  let file = p"/etc/fstab"
  if lines == null { file.remove(missing_ok: true) } else { file.write(lines) }
  eprint --flush f"case {name}"
  let started = time.monotonic()?
  fstab.mount_fstab(1)
  print f"{name} {(time.monotonic()? - started) / 1000000}"
}

proc main(...argv: List[Str]) [fs, process, time, error] {
  linux.mount(b"tmpfs", p"/etc", fstype: "tmpfs", options: ["size=64k"])
  took("none", null)
  took("empty", "")
  took("gone", f"{argv[0]}/gone /etc none bind 0 0\n")
}
