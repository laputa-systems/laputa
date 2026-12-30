##! Bind the kept folders over a scratch root inside a user namespace whose mounts are shared, mount a disk in one, and report what the state filesystem shows of it.
use system.installed_state

proc main(...argv: List[Str]) [fs, process, error] {
  let base = fp"{argv[0]}"
  base.mkdir()
  linux.mount(b"tmpfs", base, fstype: "tmpfs", options: ["size=1m"])
  linux.mount(b"none", base, options: ["shared"])
  let root = base / "root"
  let kept = base / "kept"
  for name in ["root", "opt", "mnt"] { (root / name).mkdir() }
  (root / "opt/own").write("the slot's\n")
  (root / "usr").mkdir()
  (base / "elsewhere").mkdir()
  (base / "elsewhere/data").write("behind a link\n")
  (root / "srv").symlink(to: base / "elsewhere")
  for name in ["root", "mnt/backup", "srv", "usr/local/bin"] { (kept / name).mkdir() }
  (kept / "root/notes").write("kept\n")

  let missing = installed_state.create_kept_places(root)?
  let notices = installed_state.bind_kept(kept, root)?
  linux.mount(b"tmpfs", root / "mnt/backup", fstype: "tmpfs", options: ["size=1m"])
  (root / "mnt/backup/repo").write("a backup\n")
  (root / "root/data").write("saved\n")
  let report = json.encode({
    notices: [@missing, @notices],
    notes: (root / "root/notes").read_text()?,
    own: (root / "opt/own").read_text()?,
    linked: (root / "srv/data").read_text()?,
    saved: (kept / "root/data").read_text()?,
    local: (root / "usr/local/bin").is_dir()?,
    disk: (root / "mnt/backup/repo").exists()?,
    backup_in_state: (kept / "mnt/backup/repo").exists()?,
  })?
  print $report
}
