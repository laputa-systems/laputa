##! Put the programs of a Workstation proof into the root file system. They are on the proof's disk beside this file, which unmounts that disk when it is done.
##! The arguments, if there are any, name the program of that disk that init starts once.
const PROGRAMS = "/usr/lib/laputa"
const START = "::once:/usr/bin/xsh /usr/lib/laputa/"

let disk = process.script_path()?.parent()
for entry in fs.children(disk)? {
  continue unless entry.name.starts_with("qemu-workstation-")
  let program = fp"{PROGRAMS}/{entry.name}"
  entry.path.copy(to: program, overwrite: true)
  program.chmod(0o755)
}
if ! args.is_empty() {
  let table = p"/etc/inittab"
  # A disk that is set up again keeps the line of the last time.
  let kept = [line for line in table.lines()? if ! line.starts_with(START)]
  table.write_lines([@kept, f"{START}{args.join(" ")}"])
}
linux.umount(disk, lazy: true)
