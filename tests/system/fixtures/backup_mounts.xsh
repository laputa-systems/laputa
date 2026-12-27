##! Run backups inside a user namespace while the disks that `/etc/fstab` lists come and go, and report how each backup ended.
use system.backup

type Outcome = {name: Str, failure: Str}

type Bench = {config: Path, leaving: Path, next: Path}

proc attempt(on: Bench, number: Int, name: Str, source: Path, fstab: Bytes?) [fs, process, time, io, env, error] -> Outcome {
  var config = json.read(on.config)?.require(Map[Any])?
  config["sources"] = [source.display()]
  on.config.write(json.encode(config)?)
  p"/etc/fstab".write(fstab) when fstab != null
  on.next.write(f"{["ab" for _ in range(31)].join("")}{number / 10}{number % 10}\n")
  let ran = backup.backup_main("run", "--config", on.config.display())
  Outcome(name:, failure: if let Err(problem) = ran { problem.message } else { "" })
}

proc disk(place: Path) [fs, process, error] {
  linux.mount(b"tmpfs", place, fstype: "tmpfs", options: ["size=64k"])
}

proc main(...argv: List[Str]) [fs, process, time, io, env, error] {
  let work = fp"{argv[0]}"
  let on = Bench(config: fp"{argv[1]}", leaving: fp"{work}/leaving", next: fp"{argv[2]}")
  let tree = fp"{work}/tree"
  let home = fp"{tree}/home"
  let spaced = fp"{work}/my home"
  let data = fp"{work}/data"
  for directory in [home, spaced, data] { directory.mkdir() }
  disk(p"/run")
  disk(p"/etc")

  let listed = bytes.from_text(f"# disks\nUUID=0b2a /mnt/other ext4 defaults 0 2\nLABEL=home {home} ext4 defaults,nofail 0 2 # photos\nLABEL=swap none swap sw 0 0\n")
  var outcomes: List[Outcome] = []
  disk(home)
  outcomes += [attempt(on, 0, "ok: mounted, and empty", home, listed)]
  on.leaving.write(home.display())
  outcomes += [attempt(on, 1, f"{home}: gone during the backup", home, listed)]
  on.leaving.write("")
  outcomes += [attempt(on, 2, f"{home}: not mounted", home, listed)]
  outcomes += [attempt(on, 3, f"{home}: not mounted, inside the source", tree, listed)]
  let request = bytes.from_text(listed.utf8()?.replace("nofail", with: "noauto"))
  outcomes += [attempt(on, 4, "ok: mounted only on request", home, request)]
  outcomes += [attempt(on, 5, "ok: not listed", home, b"")]

  # A source below a mount point, and one that has a disk of its own there.
  fp"{home}/ada".mkdir()
  outcomes += [attempt(on, 6, f"{home}: not mounted, above the source", fp"{home}/ada", listed)]
  disk(fp"{home}/ada")
  outcomes += [attempt(on, 7, "ok: the source has a disk of its own", fp"{home}/ada", listed)]
  linux.umount(fp"{home}/ada")

  # A marker leaves out what is below it.
  fp"{home}/.no-backup".write("")
  outcomes += [attempt(on, 8, "ok: left out by a marker", tree, listed)]
  outcomes += [attempt(on, 9, f"{home}: a marker in the source itself leaves out nothing", home, listed)]
  fp"{home}/.no-backup".remove()

  # Names as fstab and the kernel write them, and links on the way.
  let escaped = bytes.from_text(f"LABEL=home {work}/my\\040home/ ext4 defaults 0 2\n")
  outcomes += [attempt(on, 10, f"{spaced}: a space in the name", spaced, escaped)]
  disk(spaced)
  outcomes += [attempt(on, 11, "ok: a space in the name, mounted", spaced, escaped)]
  linux.umount(spaced)
  fp"{work}/link".symlink(to: home)
  outcomes += [attempt(on, 12, f"{home}: the source is a link", fp"{work}/link", listed)]
  let linked = bytes.from_text(f"LABEL=home {work}/link/new ext4 defaults 0 2\n")
  outcomes += [attempt(on, 13, f"{home}/new: the mount point is behind a link and does not exist", home, linked)]

  # A bind mount works without the disk that it shows.
  fp"{data}/home".mkdir()
  let bound = bytes.from_text(f"LABEL=data {data} ext4 defaults,nofail 0 2\n{data}/home {home} none bind 0 0\n")
  let shown = bytes.from_text(f"{data}/home")
  linux.mount(shown, home, options: ["bind"])
  outcomes += [attempt(on, 14, f"{data}: the disk behind the bind mount is missing", home, bound)]
  linux.umount(home)
  disk(data)
  fp"{data}/home".mkdir()
  outcomes += [attempt(on, 15, f"{home}: the bind mount is missing", home, bound)]
  linux.mount(shown, home, options: ["bind"])
  outcomes += [attempt(on, 16, "ok: the bind mount and its disk are there", home, bound)]

  outcomes += [attempt(on, 17, "/etc/fstab: cannot be read", home, bytes.from_ints([255, 10])?)]
  p"/etc/fstab".remove()
  outcomes += [attempt(on, 18, "ok: there is no fstab", home, null)]
  print (json.encode(outcomes)?)
}
