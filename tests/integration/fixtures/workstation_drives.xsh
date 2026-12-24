#!/usr/bin/xsh
##! The USB drill inside a Workstation guest, as root: tests/integration/workstation_drives.xsh starts it and plugs and pulls the drives it asks for.
##! What a person does runs as the desktop user, with the doas policy of an installed system.
use qemu-workstation-input as input
use qemu-workstation-proof as desk

const SCRIPT = "/usr/lib/laputa-drill/drill.xsh"
const DRIVES = "/usr/bin/drives"
const MEDIA = p"/run/media"
const PREPARATION = p"/run/laputa-drill-mount"
const KEY_A = 30
const KEY_B = 48
const KEY_3 = 4
const KEY_LEFTSHIFT = 42
const KEY_ENTER = 28

type Answer = {code: Int, said: Str}

type Mounted = {device: Str, place: Str, options: List[Str], kind: Str, source: Str, details: List[Str]}

proc require(name: Str, held: Bool, detail: Str) {
  let shown = detail.trim().replace("\n", with: " | ")
  desk.say(f"LAPUTA_DRIVES_CHECK {name} {if held { "ok" } else { "FAILED" }}: {shown}")
  guard held else { fail f"{name}: {shown}" }
}

proc host(request: Str) {
  desk.say(f"LAPUTA_DRIVES_HOST {time.monotonic()?} {request}")
}

proc disks() -> Result[List[Str], Error] {
  [entry.name for entry in fs.children(p"/sys/block")? if entry.name.starts_with("sd")] |> sort-by .
}

proc plug(name: Str) -> Result[Str, Error] {
  let before = disks()?
  host(f"plug {name}")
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
  host("unplug")
  for _ in range(150) {
    return time.sleep(500ms) when disk not in disks()?
    time.sleep(200ms)
  }
  fail f"{disk} stayed after it was unplugged"
}

proc as_user(argv: List[Str], input_text: Str = "", cwd: Path = p"/home/laputa") -> Result[Answer, Error] {
  let output = p"/run/laputa-drill-output"
  let environment = {HOME: "/home/laputa", USER: "laputa", LOGNAME: "laputa", SHELL: "/bin/xshi", PATH: "/usr/bin:/bin", LANG: "C.UTF-8", TERM: "linux", TINYLAND_CONTROL: f"{desk.session()?.socket}"}
  let status = process.run(process.command_argv(p"/usr/bin/su", ["su", "-p", "laputa", "-s", "/usr/bin/xsh", @argv], cwd, environment, stdin: bytes.from_text(input_text), stdout: output, stderr: output))?
  Answer(code: status.shell_code()?, said: output.read_bytes()?.decode_lossy())
}

proc notified(name: Str, text: Str) {
  let shown = desk.wait_notification(desk.session()?.socket, text)?
  require(f"{name}-notified", shown == text, shown)
}

proc drives(...words: List[Str]) -> Result[Answer, Error] {
  as_user([DRIVES, @words])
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
  require(f"{kind}-not-automatic", mounted_from(disk)?.is_empty(), "nothing was mounted when it was plugged in")
  let listed = drives("list")?
  require(f"{kind}-list", listed.code == 0 and volume in listed.said and kind in listed.said, listed.said)
  let mounted = drives("mount", volume)?
  let entries = mounted_from(disk)?
  require(f"{kind}-mount", mounted.code == 0 and entries.len() == 1 and entries[0].place == f"{place}" and entries[0].kind == kind, mounted.said)
  notified(f"{kind}-mount", f"{volume} is mounted at {place}")
  let options = entries[0].options
  require(f"{kind}-options", "nosuid" in options and "nodev" in options and "noexec" in options, options.join(","))
  require(f"{kind}-ext4-errors", "errors=remount-ro" in entries[0].details or "errors=panic" not in entries[0].details, entries[0].details.join(",")) when kind == "ext4"
  let root_of_media = MEDIA.metadata()?
  require(f"{kind}-parent", root_of_media.uid == 0 and root_of_media.mode % 4096 == 0o755, "only root writes in /run/media")
  let folder = if keeps_owners { fp"{place}/mine" } else { place }
  let before = if keeps_owners { owners(place)? } else { "" }
  let used = as_user([SCRIPT, "use", f"{folder}"])?
  require(f"{kind}-use", used.code == 0, used.said)
  if keeps_owners {
    let refused = as_user([SCRIPT, "abuse", f"{place}"])?
    require(f"{kind}-abuse", refused.code == 0, refused.said)
  }

  let holder = start_as_user(["hold", f"{folder}"], folder)?
  time.sleep(2s)
  let busy = drives("eject", disk)?
  require(f"{kind}-busy", busy.code == 1 and "is used by" in busy.said and "xsh (" in busy.said and mounted_from(disk)?.len() == 1, busy.said)
  for entry in process.list()? { process.kill(entry.pid, signal: "KILL") when f"{SCRIPT} hold" in entry.argv }
  let _ = process.wait_timeout([holder], 10s)?
  time.sleep(500ms)
  let ejected = drives("eject", volume)?
  require(f"{kind}-eject", ejected.code == 0 and mounted_from(disk)?.is_empty() and ! place.exists()? and disk not in disks()?, ejected.said)
  notified(f"{kind}-eject", f"{disk} can be unplugged")
  unplug(disk)

  let again = plug(image)?
  let second = if partitioned { f"{again}1" } else { again }
  let remounted = drives("mount")?
  let kept = as_user([SCRIPT, "check", if keeps_owners { f"{MEDIA}/{second}/mine" } else { f"{MEDIA}/{second}" }])?
  require(f"{kind}-kept", remounted.code == 0 and kept.code == 0, kept.said)
  require(f"{kind}-owners", owners(fp"{MEDIA}/{second}")? == before, before) when keeps_owners
  let all = drives("eject")?
  require(f"{kind}-eject-all", all.code == 0 and again not in disks()?, all.said)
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
  require("planted-parent", parent.code == 1 and mounted_from(disk)?.is_empty() and names_in(p"/etc")? == before[1], parent.said)
  MEDIA.remove()

  MEDIA.mkdir()
  for target in ["/etc", "../../etc", "nowhere"] {
    point.symlink(to: Path(target))
    let linked = drives("mount", volume)?
    require("planted-link", linked.code == 1 and mounted_from(disk)?.is_empty() and point.readlink()? == Path(target), f"{target}: {linked.said}")
    point.remove()
  }
  point.write("in the way")
  let filed = drives("mount", volume)?
  require("planted-file", filed.code == 1 and mounted_from(disk)?.is_empty() and point.read_text()? == "in the way", filed.said)
  point.remove()

  let raw = fact_text(fp"/sys/class/block/{disk}/device/model")
  let label = fact_text(fp"/sys/class/block/{volume}/uevent")
  let listed = drives("list")?
  require("hostile-list", listed.code == 0 and plain(listed.said) and "../" in raw and "../" in label, listed.said)
  let mounted = drives("mount")?
  let entries = mounted_from(disk)?
  require("hostile-mount", mounted.code == 0 and plain(mounted.said) and [entry.place for entry in entries] == [point.display()], mounted.said)
  notified("hostile-mount", f"{volume} is mounted at {point}")
  let ejected = drives("eject")?
  require("hostile-eject", ejected.code == 0 and plain(ejected.said) and names_in(MEDIA)? == "", ejected.said)
  MEDIA.remove()
  let after = [names_in(place)? for place in places]
  require("hostile-nothing-else", after == before, "no name from the drive appears in /, /etc, /run or the home directory")
  unplug(disk)
}

proc fact_text(file: Path) -> Str {
  (file.read_bytes() ?? b"").decode_lossy()
}

proc refused(name: Str, disk: Str, volume: Str, reason: Str) {
  let kept = mounted_from(disk)?.len()
  for words in [["mount", volume], ["mount", disk], ["eject", disk], ["eject", volume]] {
    let answer = drives(@words)?
    require(f"{name}-{words[0]}", answer.code == 1 and mounted_from(disk)?.len() == kept and disk in disks()?, answer.said)
    guard reason in answer.said or "there is no such" in answer.said else { fail f"{name}: {answer.said}" }
  }
  let listed = drives("list")?
  require(f"{name}-list", "kept back" in listed.said and reason in listed.said, listed.said)
}

# Drives that the system itself uses, and volumes that can't be mounted.
proc kept_back() {
  let disk = plug("spare")?
  let blank = drives("mount", f"{disk}1")?
  require("no-file-system", blank.code == 1 and "no file system" in blank.said, blank.said)
  let foreign = drives("mount", f"{disk}3")?
  require("ntfs", foreign.code == 1 and "ntfs" in foreign.said, foreign.said)
  run p"/usr/bin/xsh" p"/usr/lib/xsh/core/mkswap" f"/dev/{disk}2"
  run p"/usr/bin/xsh" p"/usr/lib/xsh/core/swapon" f"/dev/{disk}2"
  refused("swap", disk, f"{disk}1", "is swap space")
  run p"/usr/bin/xsh" p"/usr/lib/xsh/core/swapoff" f"/dev/{disk}2"
  linux.mount(bytes.from_text(f"/dev/{disk}4"), PREPARATION, fstype: "ext4")
  refused("root-mount", disk, f"{disk}3", "is in use at")
  linux.umount(PREPARATION)
  let free = drives("eject")?
  require("free-again", free.code == 0, free.said)
  unplug(disk)

  let loader = plug("loader")?
  refused("next-boot", loader, f"{loader}1", "starts a Laputa system")
  unplug(loader)
}

proc stuck() -> Result[Str, Error] {
  [f"{entry.command} ({entry.pid})" for entry in process.list()? if entry.status.starts_with("D")].join(" ")
}

# Pull the drive while the user writes to it.
proc pull(image: Str, kind: Str, partitioned: Bool) {
  let disk = plug(image)?
  let volume = if partitioned { f"{disk}1" } else { disk }
  prepare(volume, kind) when kind in ["ext4", "xfs"]
  let mounted = drives("mount", volume)?
  require(f"pull-{kind}-mount", mounted.code == 0, mounted.said)
  let place = fp"{MEDIA}/{volume}"
  let folder = if kind in ["ext4", "xfs"] { fp"{place}/mine" } else { place }
  let writer = start_as_user(["fill", f"{folder}"], folder)?
  let progress = p"/home/laputa/drill-progress"
  for _ in range(150) {
    break when (progress.read_text() ?? "").starts_with("writing 3")
    time.sleep(200ms)
  }
  require(f"pull-{kind}-writing", (progress.read_text() ?? "").starts_with("writing"), progress.read_text() ?? "nothing")
  let pulled = time.monotonic()?
  unplug(disk)
  let ended = process.wait_timeout([writer], 60s)?
  require(f"pull-{kind}-writer-ends", ended != null and (progress.read_text() ?? "").starts_with("stopped"), f"{progress.read_text() ?? ""} after {(time.monotonic()? - pulled) / 1000000} ms")
  progress.remove()
  let listed = drives("list")?
  require(f"pull-{kind}-cleared", listed.code == 0 and f"{volume} was pulled out" in listed.said and mounted_from(disk)?.is_empty() and ! place.exists()?, listed.said)
  notified(f"pull-{kind}", f"{volume} was pulled out before it was ejected. What was written last may be missing.")
  time.sleep(2s)
  require(f"pull-{kind}-nothing-hangs", stuck()? == "", stuck()?)
}

proc unlock(keyboard: Int) {
  input.chord(keyboard, [KEY_A])
  input.chord(keyboard, [KEY_LEFTSHIFT, KEY_B])
  input.chord(keyboard, [KEY_3])
  input.chord(keyboard, [KEY_ENTER])
}

proc is_locked(socket: Path) -> Result[Bool, Error] {
  json.get(desk.request(socket, {request: "state"})?, ["state", "locked"])?.require(Bool)?
}

# What the launcher starts: the command of its entry, in a terminal that waits for Enter.
proc from_launcher(session: desk.Session, keyboard: Int, entry: Str, said: Str) {
  let command = [line for line in fp"/usr/share/applications/{entry}.desktop".read_text()?.lines() if line.starts_with("Exec=")][0][5..]
  let count = desk.desktop(session.socket)?.windows.len()
  desk.act(session.socket, ["spawn", "/usr/bin/ghostty-custom", "-e", @command.words()])
  let _ = desk.wait_windows(session.socket, count + 1, f"{entry} opened no window", 30)?
  notified(entry, said)
  time.sleep(1s)
  desk.say(f"LAPUTA_PROOF_SCREENSHOT {entry}")
  time.sleep(3s)
  input.chord(keyboard, [KEY_ENTER])
  let _ = desk.wait_windows(session.socket, count, f"{entry} stayed after Enter", 20)?
}

proc desktop_steps(session: desk.Session) {
  let keyboard = input.open_device("QEMU Virtio Keyboard")?
  require("locked", is_locked(session.socket)?, "the session starts locked")
  let disk = plug("vfat")?
  time.sleep(3s)
  require("locked-plug", is_locked(session.socket)? and mounted_from(disk)?.is_empty(), "a drive plugged into a locked session is not mounted")
  unlock(keyboard)
  time.sleep(3s)
  require("unlocked", ! is_locked(session.socket)?, "with the password")
  from_launcher(session, keyboard, "mount-drive", f"{disk}1 is mounted at {MEDIA}/{disk}1")
  require("launcher-mount", mounted_from(disk)?.len() == 1, "the entry mounted it")
  from_launcher(session, keyboard, "eject-drive", f"{disk} can be unplugged")
  require("launcher-eject", disk not in disks()?, "the entry ejected it")
  unplug(disk)
}

proc drill() {
  let session = desk.session()?
  desk.wait_file(session.socket, "the desktop did not start", 90)
  time.sleep(5s)
  let compositor = desk.compositor()?
  let none = drives()?
  require("none", none.code == 0 and "No USB drive" in none.said, none.said)
  require("none-mount", drives("mount")?.code == 1, "nothing to mount")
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
  use_drive("vfat", "vfat", true)
  let attacks = as_user(["/usr/bin/xsh", "/usr/lib/laputa-drill/doas.xsh"])?
  require("doas", attacks.code == 0, attacks.said)
  require("session", desk.compositor()? == compositor and ! is_locked(session.socket)?, "the compositor never restarted")
}

# The system runs from a USB drive itself.
proc live() {
  time.sleep(5s)
  let root = [entry for entry in mounts()? if entry.place == "/"][0]
  let number = [disk for disk in disks()? if ! [name for name in fs.children(fp"/sys/block/{disk}")? if fact_text(fp"{name.path}/dev").trim() == root.device].is_empty()]
  require("live-root", number.len() == 1, f"/ is {root.device} on {number.join(" ")}")
  let disk = number[0]
  let count = mounts()?.len()
  for words in [["mount"], ["mount", f"{disk}1"], ["mount", f"{disk}2"], ["eject"], ["eject", disk], ["eject", f"{disk}1"]] {
    let answer = drives(@words)?
    require("live-refused", answer.code == 1 and disk in disks()? and mounts()?.len() == count, f"{words.join(" ")}: {answer.said}")
  }
  let listed = drives("list")?
  require("live-list", "kept back" in listed.said, listed.said)
  let stick = plug("vfat")?
  let mounted = drives("mount")?
  require("live-other-drive", mounted.code == 0 and mounted_from(stick)?.len() == 1, mounted.said)
  require("live-eject", drives("eject")?.code == 0 and disk in disks()?, "only the other drive")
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
      fs.fsync(file)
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
      let outcome = if "LAPUTA_DRIVES_LIVE" in words { live() } else { drill() }
      match outcome {
        Ok(_) => desk.say("LAPUTA_DRIVES_OK")
        Err(problem) => desk.say(f"LAPUTA_DRIVES_FAILED {problem.message}")
      }
    }
    else => { fail "usage: drill [use|check|abuse|fill|hold DIRECTORY]" }
  }
}
main(@args)
