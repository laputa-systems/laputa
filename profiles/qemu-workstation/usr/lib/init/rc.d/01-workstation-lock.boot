#!/bin/xsh
##! Keep the rule that the screen lock needs in a file of its own, so that a change to /etc/doas.conf can't take it away. doas reads this directory after that file, and the last rule that matches wins.
##! /etc belongs to the machine, not to the generation, so an update can only bring the file here.
const RULES = p"/etc/doas.d"
const NAME = "zz-laputa-lock.conf"
const POLICY = """# Written by /usr/lib/init/rc.d/01-workstation-lock.boot, which puts it back at each boot.
# The screen lock asks this program whether a password is right, without a terminal and without arguments.
permit nopass laputa as root cmd /usr/lib/laputa/check-password.xsh args
"""

proc current(file: Path) -> Result[Bool, Error] {
  return Ok(false) unless file.exists(follow_symlinks: false)
  let about = file.metadata()?
  about.kind == "file" and about.uid == 0 and about.mode % 4096 == 0o644 and file.read_text()? == POLICY
}

proc place(directory: Path) {
  let file = fp"{directory}/{NAME}"
  file.write_atomic(POLICY)
  file.chmod(0o644)
  fs.set_owner(file, uid: 0, gid: 0)
  fs.fsync(directory)
}

proc main() {
  guard RULES.exists(follow_symlinks: false) else {
    # doas refuses everything while the directory is there without a rule file, so both appear at once.
    let staged = p"/etc/.doas.d.laputa"
    staged.remove()
    defer staged.remove()
    staged.mkdir()
    staged.chmod(0o755)
    place(staged)
    staged.rename(to: RULES)
    fs.fsync(p"/etc")
    return
  }
  guard RULES.metadata()?.kind == "dir" else { fail f"{RULES} is not a directory, so the screen lock has only the rules of /etc/doas.conf" }
  place(RULES) unless current(fp"{RULES}/{NAME}")
}
main()
