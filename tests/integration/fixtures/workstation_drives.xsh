#!/usr/bin/xsh
##! The USB drill inside a Workstation guest, as root: tests/integration/workstation_drives.xsh starts it and plugs and pulls the drives it asks for.
##! What a person does runs as the desktop user, with the doas policy of an installed system.
use drill-guest as guest
use qemu-workstation-input as input
use qemu-workstation-proof as desk

const SCRIPT = "/usr/lib/laputa-drill/drill.xsh"
const DRIVES = "/usr/bin/drives"
const MEDIA = p"/run/media"
const PREPARATION = p"/run/laputa-drill-mount"

type Mounted = {device: Str, place: Str, options: List[Str], kind: Str, source: Str, details: List[Str]}

proc disks() -> Result[List[Str], Error] {
  [entry.name for entry in fs.children(p"/sys/block")? if entry.name.starts_with("sd")] |> sort-by .
}

proc plug(name: Str) -> Result[Str, Error] {
  let before = disks()?
  guest.host(f"plug {name}")
  for _ in range(150) {
    let added = [disk for disk in disks()? if disk not in before]
    if ! added.is_empty() and fp"/dev/{added[0]}".exists()? {
      time.sleep(1500ms)
      return added[0]
    }
    time.sleep(200ms)
  }
  fail f"the guest never saw the drive {name}"
}

proc unplug(disk: Str) {
  guest.host("unplug")
  for _ in range(150) {
    return time.sleep(500ms) when disk not in disks()?
    time.sleep(200ms)
  }
  fail f"{disk} stayed after it was unplugged"
}

proc notified(name: Str, text: Str) {
  let shown = desk.wait_notification(desk.session()?.socket, text)?
  guest.expect(f"{name}-notified", shown == text, shown)
}

proc drives(...words: List[Str]) -> Result[guest.Answer, Error] {
  guest.as_user([DRIVES, @words])
}

proc start_as_user(argv: List[Str], cwd: Path) -> Result[ProcessHandle, Error] {
  spawn process.command_argv(p"/usr/bin/su", ["su", "-p", "laputa", "-s", "/usr/bin/xsh", SCRIPT, @argv], cwd, {HOME: "/home/laputa", PATH: "/usr/bin:/bin"}, stdout: p"/dev/null", stderr: p"/dev/null")?
}

proc mounts() -> Result[List[Mounted], Error] {
  collect {
    for line in p"/proc/self/mountinfo".read_text()?.lines() {
      let words = line.split(" ")
      let after = [index for index in range(words.len()) if words[index] == "-"][0]
      yield Mounted(device: words[2], place: words[4], options: words[5].split(","), kind: words[after + 1], source: words[after + 2], details: words[after + 3].split(","))
    }
  }
}

proc mounted_from(disk: Str) -> Result[List[Mounted], Error] {
  [entry for entry in mounts()? if entry.source.starts_with(f"/dev/{disk}")]
}

proc prepare(volume: Str, kind: Str) {
  if kind == "xfs" { run p"/usr/bin/mkfs.xfs" "-q" "-f" f"/dev/{volume}" }
  PREPARATION.mkdir()
  linux.mount(bytes.from_text(f"/dev/{volume}"), PREPARATION, fstype: kind)
  p"/usr/bin/sh".resolve()?.copy(to: fp"{PREPARATION}/root-sh")
  fp"{PREPARATION}/root-sh".chmod(0o4755)
  fs.mknod(fp"{PREPARATION}/node", "char", mode: 0o666, major: 1, minor: 3)
  fp"{PREPARATION}/private".mkdir()
  fp"{PREPARATION}/private".chmod(0o700)
  fp"{PREPARATION}/mine".mkdir()
  let account = user.lookup("laputa")?
  fs.set_owner(fp"{PREPARATION}/mine", uid: account.uid, gid: account.gid)
  linux.umount(PREPARATION)
}

# What a drive that keeps owners shows of what root put there. Mounting and ejecting must not change it.
proc owners(place: Path) -> Result[Str, Error] {
  [f"{entry.name}:{entry.uid}:{entry.gid}:{entry.mode % 4096}" for entry in fs.children(place)? |> sort-by .name].join(" ")
}

proc use_drive(image: Str, kind: Str, partitioned: Bool) {
  let disk = plug(image)?
  let volume = if partitioned { f"{disk}1" } else { disk }
  let place = fp"{MEDIA}/{volume}"
  let keeps_owners = kind in ["ext4", "xfs"]
  prepare(volume, kind) when keeps_owners
  guest.expect(f"{kind}-not-automatic", mounted_from(disk)?.is_empty(), "nothing was mounted when it was plugged in")
  let listed = drives("list")?
  guest.expect(f"{kind}-list", listed.code == 0 and volume in listed.said and kind in listed.said, listed.said)
  let mounted = drives("mount", volume)?
  let entries = mounted_from(disk)?
  guest.expect(f"{kind}-mount", mounted.code == 0 and entries.len() == 1 and entries[0].place == f"{place}" and entries[0].kind == kind, mounted.said)
  notified(f"{kind}-mount", f"{volume} is mounted at {place}")
  let options = entries[0].options
  guest.expect(f"{kind}-options", "nosuid" in options and "nodev" in options and "noexec" in options, options.join(","))
  guest.expect(f"{kind}-ext4-errors", "errors=remount-ro" in entries[0].details or "errors=panic" not in entries[0].details, entries[0].details.join(",")) when kind == "ext4"
  let root_of_media = MEDIA.metadata()?
  guest.expect(f"{kind}-parent", root_of_media.uid == 0 and root_of_media.mode % 4096 == 0o755, "only root writes in /run/media")
  let folder = if keeps_owners { fp"{place}/mine" } else { place }
  let before = if keeps_owners { owners(place)? } else { "" }
  let used = guest.as_user([SCRIPT, "use", f"{folder}"])?
  guest.expect(f"{kind}-use", used.code == 0, used.said)
  if keeps_owners {
    let refused = guest.as_user([SCRIPT, "abuse", f"{place}"])?
    guest.expect(f"{kind}-abuse", refused.code == 0, refused.said)
  }

  let holder = start_as_user(["hold", f"{folder}"], folder)?
  time.sleep(2s)
  let busy = drives("eject", disk)?
  guest.expect(f"{kind}-busy", busy.code == 1 and "is used by" in busy.said and "xsh (" in busy.said and mounted_from(disk)?.len() == 1, busy.said)
  for entry in process.list()? { process.kill(entry.pid, signal: "KILL") when f"{SCRIPT} hold" in entry.argv }
  let _ = process.wait_timeout([holder], 10s)?
  time.sleep(500ms)
  let ejected = drives("eject", volume)?
  guest.expect(f"{kind}-eject", ejected.code == 0 and mounted_from(disk)?.is_empty() and ! place.exists()? and disk not in disks()?, ejected.said)
  notified(f"{kind}-eject", f"{disk} can be unplugged")
  unplug(disk)

  let again = plug(image)?
  let second = if partitioned { f"{again}1" } else { again }
  let remounted = drives("mount")?
  let kept = guest.as_user([SCRIPT, "check", if keeps_owners { f"{MEDIA}/{second}/mine" } else { f"{MEDIA}/{second}" }])?
  guest.expect(f"{kind}-kept", remounted.code == 0 and kept.code == 0, kept.said)
  guest.expect(f"{kind}-owners", owners(fp"{MEDIA}/{second}")? == before, before) when keeps_owners
  let all = drives("eject")?
  guest.expect(f"{kind}-eject-all", all.code == 0 and again not in disks()?, all.said)
  unplug(again)
}

proc plain(text: Str) -> Bool {
  ! rx"[^ -~\n]".matches(text)
}

proc names_in(directory: Path) -> Result[Str, Error] {
  ([entry.name for entry in fs.children(directory)?] |> sort-by .).join(" ")
}

# A drive whose every text is hostile, and links where the drive would be mounted.
proc hostile() {
  let places = [p"/", p"/etc", p"/run", p"/home/laputa"]
  MEDIA.remove() when MEDIA.exists()?
  let before = [names_in(place)? for place in places]
  let disk = plug("hostile")?
  let volume = f"{disk}1"
  let point = fp"{MEDIA}/{volume}"

  MEDIA.symlink(to: p"/etc")
  let parent = drives("mount", volume)?
  guest.expect("planted-parent", parent.code == 1 and mounted_from(disk)?.is_empty() and names_in(p"/etc")? == before[1], parent.said)
  MEDIA.remove()

  MEDIA.mkdir()
  for target in ["/etc", "../../etc", "nowhere"] {
    point.symlink(to: Path(target))
    let linked = drives("mount", volume)?
    guest.expect("planted-link", linked.code == 1 and mounted_from(disk)?.is_empty() and point.readlink()? == Path(target), f"{target}: {linked.said}")
    point.remove()
  }
  point.write("in the way")
  let filed = drives("mount", volume)?
  guest.expect("planted-file", filed.code == 1 and mounted_from(disk)?.is_empty() and point.read_text()? == "in the way", filed.said)
  point.remove()

  let raw = fact_text(fp"/sys/class/block/{disk}/device/model")
  let label = fact_text(fp"/sys/class/block/{volume}/uevent")
  let listed = drives("list")?
  guest.expect("hostile-list", listed.code == 0 and plain(listed.said) and "../" in raw and "../" in label, listed.said)
  let mounted = drives("mount")?
  let entries = mounted_from(disk)?
  guest.expect("hostile-mount", mounted.code == 0 and plain(mounted.said) and [entry.place for entry in entries] == [point.display()], mounted.said)
  notified("hostile-mount", f"{volume} is mounted at {point}")
  let ejected = drives("eject")?
  guest.expect("hostile-eject", ejected.code == 0 and plain(ejected.said) and names_in(MEDIA)? == "", ejected.said)
  MEDIA.remove()
  let after = [names_in(place)? for place in places]
  guest.expect("hostile-nothing-else", after == before, "no name from the drive appears in /, /etc, /run or the home directory")
  unplug(disk)
}

proc fact_text(file: Path) -> Str {
  (file.read_bytes() ?? b"").decode_lossy()
}

proc refused(name: Str, disk: Str, volume: Str, reason: Str) {
  let kept = mounted_from(disk)?.len()
  for words in [["mount", volume], ["mount", disk], ["eject", disk], ["eject", volume]] {
    let answer = drives(@words)?
    guest.expect(f"{name}-{words[0]}", answer.code == 1 and mounted_from(disk)?.len() == kept and disk in disks()?, answer.said)
    guard reason in answer.said or "there is no such" in answer.said else { fail f"{name}: {answer.said}" }
  }
  let listed = drives("list")?
  guest.expect(f"{name}-list", "kept back" in listed.said and reason in listed.said, listed.said)
}

# Drives that the system itself uses, and volumes that can't be mounted.
proc kept_back() {
  let disk = plug("spare")?
  let blank = drives("mount", f"{disk}1")?
  guest.expect("no-file-system", blank.code == 1 and "no file system" in blank.said, blank.said)
  let foreign = drives("mount", f"{disk}3")?
  guest.expect("ntfs", foreign.code == 1 and "ntfs" in foreign.said, foreign.said)
  run p"/usr/bin/xsh" p"/usr/lib/xsh/core/mkswap" f"/dev/{disk}2"
  run p"/usr/bin/xsh" p"/usr/lib/xsh/core/swapon" f"/dev/{disk}2"
  refused("swap", disk, f"{disk}1", "is swap space")
  run p"/usr/bin/xsh" p"/usr/lib/xsh/core/swapoff" f"/dev/{disk}2"
  linux.mount(bytes.from_text(f"/dev/{disk}4"), PREPARATION, fstype: "ext4")
  refused("root-mount", disk, f"{disk}3", "is in use at")
  linux.umount(PREPARATION)
  let free = drives("eject")?
  guest.expect("free-again", free.code == 0, free.said)
  unplug(disk)

  let loader = plug("loader")?
  refused("next-boot", loader, f"{loader}1", "starts a Laputa system")
  unplug(loader)
}

# What still can't be interrupted after 10 seconds. A kernel worker sleeps like that for a moment whenever it waits.
proc stuck() -> Result[Str, Error] {
  var waiting: List[Str] = []
  for attempt in range(11) {
    let now = [f"{entry.command} ({entry.pid})" for entry in process.list()? if entry.status.starts_with("D")]
    waiting = if attempt == 0 { now } else { [entry for entry in waiting if entry in now] }
    return "" when waiting.is_empty()
    time.sleep(1s)
  }
  waiting.join(" ")
}

# Pull the drive while the user writes to it.
proc pull(image: Str, kind: Str, partitioned: Bool) {
  let disk = plug(image)?
  let volume = if partitioned { f"{disk}1" } else { disk }
  prepare(volume, kind) when kind in ["ext4", "xfs"]
  let mounted = drives("mount", volume)?
  guest.expect(f"pull-{kind}-mount", mounted.code == 0, mounted.said)
  let place = fp"{MEDIA}/{volume}"
  let folder = if kind in ["ext4", "xfs"] { fp"{place}/mine" } else { place }
  let writer = start_as_user(["fill", f"{folder}"], folder)?
  let progress = p"/home/laputa/drill-progress"
  for _ in range(150) {
    break when (progress.read_text() ?? "").starts_with("writing 3")
    time.sleep(200ms)
  }
  guest.expect(f"pull-{kind}-writing", (progress.read_text() ?? "").starts_with("writing"), progress.read_text() ?? "nothing")
  let pulled = time.monotonic()?
  unplug(disk)
  let ended = process.wait_timeout([writer], 60s)?
  guest.expect(f"pull-{kind}-writer-ends", ended != null and (progress.read_text() ?? "").starts_with("stopped"), f"{progress.read_text() ?? ""} after {(time.monotonic()? - pulled) / 1000000} ms")
  progress.remove()
  let listed = drives("list")?
  guest.expect(f"pull-{kind}-cleared", listed.code == 0 and f"{volume} was pulled out" in listed.said and mounted_from(disk)?.is_empty() and ! place.exists()?, listed.said)
  notified(f"pull-{kind}", f"{volume} was pulled out before it was ejected. What was written last may be missing.")
  time.sleep(2s)
  let hung = stuck()?
  guest.expect(f"pull-{kind}-nothing-hangs", hung == "", hung)
}

# With the setting, a drive is mounted once when it comes, and never against what the user did since.
proc automount() {
  let setting = p"/etc/laputa/automount"
  let earlier = plug("vfat")?
  setting.write("")
  fp"/sys/block/{earlier}/uevent".write("add")
  time.sleep(3s)
  guest.expect("automount-from-now-on", mounted_from(earlier)?.is_empty(), "a drive that was there before the setting is not mounted")
  guest.expect("automount-eject-earlier", drives("eject")?.code == 0, "ejected")
  unplug(earlier)
  let disk = plug("vfat")?
  let place = f"{MEDIA}/{disk}1"
  notified("automount", f"{disk}1 is mounted at {place}")
  let entries = mounted_from(disk)?
  guest.expect("automount", entries.len() == 1 and entries[0].place == place and "noexec" in entries[0].options, f"{entries.len()} mounts")
  linux.umount(Path(place))
  fp"/sys/block/{disk}/uevent".write("add")
  time.sleep(3s)
  guest.expect("automount-once", mounted_from(disk)?.is_empty(), "what was unmounted stays unmounted")
  guest.expect("automount-eject", drives("eject")?.code == 0 and disk not in disks()?, "ejected")
  unplug(disk)
  setting.remove()
}

proc from_launcher(session: desk.Session, keyboard: Int, entry: Str, said: Str) {
  let count = guest.start_entry(session, entry)?
  # A notification lasts five seconds, and the window can take longer on a slow machine.
  notified(entry, said)
  guest.wait_entry(session, entry, count)
  time.sleep(1s)
  desk.say(f"LAPUTA_PROOF_SCREENSHOT {entry}")
  time.sleep(3s)
  guest.close_entry(session, keyboard, entry, count)
}

proc desktop_steps(session: desk.Session) {
  let keyboard = input.open_device("QEMU Virtio Keyboard")?
  guest.expect("locked", guest.is_locked(session)?, "the session starts locked")
  let disk = plug("vfat")?
  time.sleep(3s)
  guest.expect("locked-plug", guest.is_locked(session)? and mounted_from(disk)?.is_empty(), "a drive plugged into a locked session is not mounted")
  guest.unlock(session, keyboard)
  from_launcher(session, keyboard, "mount-drive", f"{disk}1 is mounted at {MEDIA}/{disk}1")
  guest.expect("launcher-mount", mounted_from(disk)?.len() == 1, "the entry mounted it")
  from_launcher(session, keyboard, "eject-drive", f"{disk} can be unplugged")
  guest.expect("launcher-eject", disk not in disks()?, "the entry ejected it")
  unplug(disk)
}

proc drill() {
  let session = desk.session()?
  desk.wait_file(session.socket, "the desktop did not start", 90)
  time.sleep(5s)
  let compositor = desk.compositor()?
  let none = drives()?
  guest.expect("none", none.code == 0 and "No USB drive" in none.said, none.said)
  guest.expect("none-mount", drives("mount")?.code == 1, "nothing to mount")
  desktop_steps(session)
  hostile()
  use_drive("vfat", "vfat", true)
  use_drive("exfat", "exfat", false)
  use_drive("ext4", "ext4", true)
  use_drive("xfs", "xfs", true)
  kept_back()
  pull("pull-vfat", "vfat", true)
  pull("pull-exfat", "exfat", false)
  pull("pull-ext4", "ext4", true)
  pull("pull-xfs", "xfs", true)
  automount()
  use_drive("vfat", "vfat", true)
  let attacks = guest.as_user(["/usr/bin/xsh", "/usr/lib/laputa-drill/doas.xsh"])?
  guest.expect("doas", attacks.code == 0, attacks.said)
  guest.expect("session", desk.compositor()? == compositor and ! guest.is_locked(session)?, "the compositor never restarted")
}

# The system runs from a USB drive itself.
proc live() {
  time.sleep(5s)
  let root = [entry for entry in mounts()? if entry.place == "/"][0]
  let number = [disk for disk in disks()? if ! [name for name in fs.children(fp"/sys/block/{disk}")? if fact_text(fp"{name.path}/dev").trim() == root.device].is_empty()]
  guest.expect("live-root", number.len() == 1, f"/ is {root.device} on {number.join(" ")}")
  let disk = number[0]
  let count = mounts()?.len()
  for words in [["mount"], ["mount", f"{disk}1"], ["mount", f"{disk}2"], ["eject"], ["eject", disk], ["eject", f"{disk}1"]] {
    let answer = drives(@words)?
    guest.expect("live-refused", answer.code == 1 and disk in disks()? and mounts()?.len() == count, f"{words.join(" ")}: {answer.said}")
  }
  let listed = drives("list")?
  guest.expect("live-list", "kept back" in listed.said, listed.said)
  let stick = plug("vfat")?
  let mounted = drives("mount")?
  guest.expect("live-other-drive", mounted.code == 0 and mounted_from(stick)?.len() == 1, mounted.said)
  guest.expect("live-eject", drives("eject")?.code == 0 and disk in disks()?, "only the other drive")
}

proc use_folder(folder: Path) {
  let data = random.bytes(3MiB)?
  let file = fp"{folder}/Grüße.bin"
  file.write(data)
  fp"{folder}/sum".write(hash.sha256(file)?.hex())
  print f"wrote {data.len()} bytes as uid {unix.id()?.uid}"
}

proc check_folder(folder: Path) {
  let sum = hash.sha256(fp"{folder}/Grüße.bin")?.hex()
  guard fp"{folder}/sum".read_text()? == sum else { fail "the file changed" }
  print f"{sum} is as it was written"
}

proc abuse(place: Path) {
  let ran = match process.run(process.command_argv(fp"{place}/root-sh", ["sh", "-c", "exit 0"])) {
    Ok(status) => (status.shell_code() ?? 126) == 0
    Err(_) => false
  }
  guard ! ran else { fail "a program on the drive ran" }
  guard fp"{place}/node".write("x") is Err(_) else { fail "a device node on the drive opened" }
  guard fp"{place}/stray".write("x") is Err(_) else { fail "the user wrote where only root may" }
  print "no program, no device node, and no write to root's directory"
}

proc fill(folder: Path) {
  let progress = p"/home/laputa/drill-progress"
  let block = random.bytes(1MiB)?
  for index in range(100000) {
    let file = fp"{folder}/fill-{index / 16 % 2}"
    let wrote = try {
      let _ = bytes.write_at(file, index % 16 * 1MiB, block, create: true)?
      fs.fsync(file)?
    }
    if let Err(problem) = wrote {
      progress.write(f"stopped at {index} MiB: {problem.message}")
      return
    }
    progress.write(f"writing {index}")
  }
}

proc main(...argv: List[Str]) [fs, process, env, net, time, io, error] {
  match argv {
    ["use", folder] => use_folder(Path(folder))
    ["check", folder] => check_folder(Path(folder))
    ["abuse", folder] => abuse(Path(folder))
    ["fill", folder] => fill(Path(folder))
    ["hold", _] => time.sleep(600s)
    [] => {
      let words = p"/proc/cmdline".read_text()?.words()
      guest.finish(if "LAPUTA_DRIVES_LIVE" in words { live() } else { drill() })
    }
    else => { fail "usage: drill [use|check|abuse|fill|hold DIRECTORY]" }
  }
}
main(@args)
