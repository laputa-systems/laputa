##! Put a Workstation proof into the root file system before its init starts. The proof's disk is mounted at /run, and the arguments name the program of that disk that init starts once.
const PROGRAMS = "/usr/lib/laputa"
const START = "::once:/usr/bin/xsh /usr/lib/laputa/"

for entry in fs.children(p"/run")? {
  continue unless entry.name.starts_with("qemu-workstation-")
  let program = fp"{PROGRAMS}/{entry.name}"
  entry.path.copy(to: program, overwrite: true)
  program.chmod(0o755)
}
# An installed disk keeps the line of its last boot.
let table = p"/etc/inittab"
let kept = [line for line in table.lines()? if ! line.starts_with(START)]
table.write_lines([@kept, f"{START}{args.join(" ")}"])
linux.umount(p"/run", lazy: true)
