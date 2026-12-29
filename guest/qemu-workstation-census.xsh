#!/bin/xsh
##! In-guest half of the execution census: what the Workstation runs from its first process on, what stays resident, and what is installed.
##! As the kernel's init it arms the trace and becomes the system's own init. Started again by the session's proof hook, it takes the desktop
##! through the scenarios with the guest's own keyboard, marks each one in the trace, and sends the host what it recorded. The host judges it.
use qemu-workstation-input as input
use qemu-workstation-proof as desk

# A directory of the root filesystem that nothing mounts over while the system starts.
const TRACE_MOUNT = p"/mnt"
const XSH = p"/usr/bin/xsh"
const PACKAGES = p"/var/lib/xsh-pm/packages"
# A copy of a program that ends at once, under a name no package owns.
const PROBE = p"/usr/bin/census-probe"
const FLAG_PROBE = "LAPUTA_CENSUS_PROBE"
const CHUNK = 3000
const SETTLE = 20s
const WATCH = 30s

const KEY_ESC = 1
const KEY_E = 18
const KEY_ENTER = 28
const KEY_A = 30
const KEY_S = 31
const KEY_L = 38
const KEY_LEFTSHIFT = 42
const KEY_B = 48
const KEY_3 = 4
const KEY_MUTE = 113
const KEY_VOLUMEDOWN = 114
const KEY_VOLUMEUP = 115
const KEY_LEFTMETA = 125
const PASSWORD = "aB3"

type Segment = {offset: Int, address: Int, bytes: Int}

type Resident = {pid: Int, parent: Int, uid: Int, program: Str, argv: Str, threads: Int, pss_kib: Int, private_kib: Int, rss_kib: Int}

type Measured = {program: Str, pss_kib: Int, private_kib: Int}

type Snapshot = {scenario: Str, kernel_threads: Int, processes: List[Resident]}

type Installed = {path: Str, kind: Str, package: Str, bytes: Int}

type PackageSize = {name: Str, files: Int, bytes: Int}

type Present = {files: List[Installed], packages: List[PackageSize]}

# The file offset of an x86_64 executable's first instruction, where the kernel has just put argc and argv on the stack.
proc entry_offset(program: Path) -> Result[Int, Error] {
  let fd = unix.open_fd(program)?
  defer unix.close_fd(fd)
  let head = unix.read_fd(fd, 4096)?
  let entry = bytes.unpack_le(head[24..32], 8)?
  let table = bytes.unpack_le(head[32..40], 8)?
  for index in range(bytes.unpack_le(head[56..58], 2)?) {
    let at = table + index * 56
    let segment = Segment(
      offset: bytes.unpack_le(head[at + 8..at + 16], 8)?,
      address: bytes.unpack_le(head[at + 16..at + 24], 8)?,
      bytes: bytes.unpack_le(head[at + 32..at + 40], 8)?,
    )
    if bytes.unpack_le(head[at..at + 4], 4)? == 1 and segment.address <= entry and entry < segment.address + segment.bytes {
      return entry - segment.address + segment.offset
    }
  }

  fail f"{program} has no segment that holds its entry point"
}

# The kernel command line already traces execs, forks and exits. An exec names only the interpreter, so a probe at XSH's first instruction adds the script.
proc arm() {
  linux.mount(b"tracefs", TRACE_MOUNT, fstype: "tracefs")
  let words = [f"arg{index}=+0(+{8 + index * 8}(%sp)):string" for index in [1, 2, 3]].join(" ")
  fp"{TRACE_MOUNT}/uprobe_events".write(f"p:census/xsh {XSH}:{entry_offset(XSH)?} {words}\n")
  fp"{TRACE_MOUNT}/events/census/xsh/enable".write("1")
  # Tracefs can retain the proof disk's mount and setup execs across an empty write.
  fp"{TRACE_MOUNT}/trace_marker".write("census-armed\n")
  linux.umount(TRACE_MOUNT)
}

proc start_system() {
  arm()
  if env.get_or(FLAG_PROBE, "")? == "1" {
    p"/usr/bin/xsh".copy(to: PROBE)
    PROBE.chmod(0o755)
    let _ = process.run(process.command_argv(PROBE, [PROBE.name, "--version"]))?
  }
  unix.exec(process.command_argv(p"/init", ["/init"]))
}

proc mark(scenario: Str) {
  fp"{TRACE_MOUNT}/trace_marker".write(f"census-scenario {scenario}\n")
  desk.say(f"LAPUTA_CENSUS_SCENARIO {scenario}")
}

proc is_locked(socket: Path) -> Result[Bool, Error] {
  json.get(desk.request(socket, {request: "state"})?, ["state", "locked"])?.require()?
}

proc wait_locked(socket: Path, locked: Bool) {
  for _ in range(200) {
    return when is_locked(socket)? == locked
    time.sleep(50ms)
  }

  fail f"the session did not become {if locked { "locked" } else { "unlocked" }}"
}

proc wait_usb_card(present: Bool) {
  for _ in range(200) {
    return when present == ! [card for card in g"/proc/asound/card[0-9]*/usbid"].is_empty()
    time.sleep(100ms)
  }

  fail f"the USB sound card was not {if present { "added" } else { "removed" }}"
}

proc set_password(name: Str) {
  let shadow = p"/etc/shadow"
  let lines: List[Str] = collect {
    for line in shadow.lines()? {
      let fields = line.split(":")
      yield if fields[0] == name { [name, applet.hash_password(PASSWORD, "sha512")?, @fields[2..]].join(":") } else { line }
    }
  }
  shadow.write(f"{lines.join("\n")}\n")
}

proc measure(pid: Int) -> Result[Measured, Error] {
  var kib: Map[Int] = {}
  for line in fp"/proc/{pid}/smaps_rollup".lines()? {
    let words = line.words()
    kib[words[0]] = words[1] as Int when words[0] in ["Pss:", "Private_Clean:", "Private_Dirty:"]
  }
  {program: fp"/proc/{pid}/exe".readlink()?.display(), pss_kib: kib.get("Pss:")?, private_kib: kib.get("Private_Clean:")? + kib.get("Private_Dirty:")?}
}

proc snapshot(scenario: Str) -> Result[Snapshot, Error] {
  var kernel_threads = 0
  let processes: List[Resident] = collect {
    for entry in process.list()? {
      if entry.pid == 2 or entry.parent_pid == 2 {
        kernel_threads += 1
        continue
      }
      continue when entry.status == "Z"
      let measured = measure(entry.pid)
      # The browser ends processes while this reads them.
      continue when measured is Err(_) and ! fp"/proc/{entry.pid}".exists()
      yield {
        pid: entry.pid,
        parent: entry.parent_pid,
        uid: entry.uid,
        program: measured?.program,
        argv: entry.argv,
        threads: entry.thread_count ?? 1,
        pss_kib: measured?.pss_kib,
        private_kib: measured?.private_kib,
        rss_kib: (entry.rss_bytes ?? 0) / 1024,
      }
    }
  }
  {scenario, kernel_threads, processes}
}

proc press(keyboard: Int, codes: List[Int]) {
  input.chord(keyboard, codes)
  time.sleep(100ms)
}

proc wait_client(socket: Path, count: Int, app: Str) {
  let desktop = desk.wait_windows(socket, count, f"{app} did not open", 30)?
  guard [w.app_id for w in desktop.windows if w.focused and w.visible] == [app] else {
    fail f"expected focused {app}: {json.encode(desktop.windows)?}"
  }
}

proc exercise_file_clients(socket: Path, keyboard: Int) {
  mark("files")
  press(keyboard, [KEY_LEFTMETA, KEY_LEFTSHIFT, KEY_E])
  wait_client(socket, 2, "view")
  press(keyboard, [KEY_ESC])
  let _ = desk.wait_windows(socket, 1, "Files did not close", 30)?

  with scratch = fs.tempdir_in(p"/run")? {
    let folder = scratch.host_path()?
    let image = folder / "sample image.png"
    image.write("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4AWL6YMQJAAAA//8OLguYAAAABklEQVQDAANJAS4eUU5BAAAAAElFTkSuQmCC".base64_decode()?, mode: 0o644)
    folder.chmod(0o755)
    mark("image")
    desk.act(socket, ["spawn", "/usr/bin/view", folder.display()])
    wait_client(socket, 2, "view")
    press(keyboard, [KEY_ENTER])
    wait_client(socket, 3, "see")
    press(keyboard, [KEY_ESC])
    wait_client(socket, 2, "view")
    press(keyboard, [KEY_ESC])
    let _ = desk.wait_windows(socket, 1, "the image folder did not close", 30)?

    mark("picker")
    desk.act(socket, ["spawn", "/usr/bin/view", "--pick", folder.display()])
    wait_client(socket, 2, "view")
    press(keyboard, [KEY_ESC])
    let _ = desk.wait_windows(socket, 1, "the picker did not close", 30)?
  }
}

proc scenarios() -> Result[List[Snapshot], Error] {
  let current = desk.session()?
  desk.wait_file(current.socket, "the desktop did not start", 90)
  let _ = desk.wait_windows(current.socket, 1, "the session did not start with one terminal", 60)?
  let keyboard = input.open_device("QEMU Virtio Keyboard")?
  defer unix.close_fd(keyboard)
  time.sleep(SETTLE)

  mark("idle")
  time.sleep(WATCH)
  let idle = snapshot("idle")?
  let lease = json.get(json.read(p"/run/dhcpc/eth0.status")?, ["state"], "").require(Str)?
  guard lease == "bound" else { fail f"idle wired DHCP lease is {lease}" }

  mark("lock")
  set_password("laputa")
  press(keyboard, [KEY_LEFTMETA, KEY_LEFTSHIFT, KEY_ESC])
  wait_locked(current.socket, true)
  time.sleep(2s)

  mark("locked")
  time.sleep(WATCH)
  let locked = snapshot("locked")?

  mark("unlock")
  press(keyboard, [KEY_A])
  press(keyboard, [KEY_LEFTSHIFT, KEY_B])
  press(keyboard, [KEY_3])
  press(keyboard, [KEY_ENTER])
  wait_locked(current.socket, false)
  time.sleep(2s)

  mark("terminal")
  press(keyboard, [KEY_LEFTMETA, KEY_ENTER])
  let _ = desk.wait_windows(current.socket, 2, "no second terminal opened", 30)?
  time.sleep(3s)
  for command in [[KEY_L, KEY_S], [KEY_L, KEY_E, KEY_S, KEY_S]] {
    for key in command { press(keyboard, [key]) }
    press(keyboard, [KEY_ENTER])
    time.sleep(2s)
  }
  desk.act(current.socket, ["close"])
  let _ = desk.wait_windows(current.socket, 1, "the second terminal did not close", 30)?
  time.sleep(2s)

  exercise_file_clients(current.socket, keyboard)
  mark("files-closed")
  time.sleep(2s)
  let closed = snapshot("files-closed")?

  mark("volume")
  for key in [KEY_VOLUMEUP, KEY_VOLUMEDOWN, KEY_MUTE, KEY_MUTE] {
    press(keyboard, [key])
    time.sleep(1s)
  }

  mark("browser")
  desk.act(current.socket, ["spawn", desk.BROWSER, "--new-window", "about:blank"])
  let _ = desk.wait_windows(current.socket, 2, "no browser window opened", 120)?
  time.sleep(SETTLE)
  let browsing = snapshot("browser")?

  mark("browser-close")
  desk.act(current.socket, ["close"])
  let _ = desk.wait_windows(current.socket, 1, "the browser window did not close", 30)?
  time.sleep(5s)

  mark("usb-insert")
  wait_usb_card(true)
  time.sleep(5s)

  mark("usb-remove")
  wait_usb_card(false)
  time.sleep(5s)
  [idle, locked, closed, browsing]
}

# The kernel's own count of what each processor's buffer lost.
proc losses() -> Result[Int, Error] {
  var lost = 0
  for cpu in fs.children(fp"{TRACE_MOUNT}/per_cpu")? {
    for line in fp"{cpu.path}/stats".lines()? {
      let fields = line.split(":")
      lost += fields[1].trim() as Int when fields[0] in ["overrun", "commit overrun", "dropped events"]
    }
  }
  lost
}

proc owners() -> Result[Map[Str], Error] {
  let owner = {
    [f"/{file}"]: package.name
    for package in fs.children(PACKAGES)?
    for file in json.read(fp"{package.path}/manifest.json")?.require(List[Str])?
  }
  owner
}

# What a file is to the census: a program, a script, a shared library, or null for everything else.
proc kind_of(file: Path, executable: Bool) -> Result[Str?, Error] {
  let fd = unix.open_fd(file)?
  defer unix.close_fd(fd)
  let head = unix.read_fd(fd, 4)?
  return if ".so" in file.name { "library" } else if executable { "executable" } else { null } when head == b"\x7fELF"
  return "script" when head.starts_with(b"#!") or file.name.ends_with(".xsh")
  null
}

# A command link counts for the package whose program it starts.
proc link(file: Path, owner: Map[Str]) -> Result[Installed, Error] {
  {path: file.display(), kind: "link", package: owner.get(file.resolve()?.display()) ?? "", bytes: 0}
}

proc installed() -> Result[Present, Error] {
  let owner = owners()?
  var files: List[Installed] = [link(p"/init", owner)?]
  var counts: Map[Int] = {}
  var sizes: Map[Int] = {}
  for top in ["usr", "etc", "boot", "var"] {
    for entry in fs.walk(fp"/{top}", gitignore: false, hidden: true)? {
      continue when entry.kind == "dir"
      let path = entry.path.display()
      let package = owner.get(path) ?? ""
      if entry.kind == "symlink" {
        files += [link(entry.path, owner)?] when path.starts_with("/usr/bin/")
        continue
      }
      continue unless entry.kind == "file"
      counts[package] = (counts.get(package) ?? 0) + 1
      sizes[package] = (sizes.get(package) ?? 0) + entry.size
      if let kind = kind_of(entry.path, entry.executable)? { files += [{path, kind, package, bytes: entry.size}] }
    }
  }
  {files, packages: [{name, files: counts.get(name)?, bytes: sizes.get(name)?} for name in counts.keys()]}
}

# The console carries kernel messages too, so the record goes out in numbered pieces with a digest of the whole.
proc send(record: Record) {
  let plain = p"/run/census.json"
  let packed = p"/run/census.json.gz"
  plain.write(json.encode(record)?)
  compression.transform(source: plain, destination: packed, format: "gzip")
  let data = packed.read_bytes()?
  let text = data.base64()
  let count = (text.byte_len() + CHUNK - 1) / CHUNK
  for index in range(count) {
    let end = if index + 1 == count { text.byte_len() } else { (index + 1) * CHUNK }
    desk.say(f"LAPUTA_CENSUS_DATA {index} {text[index * CHUNK..end]}")
  }
  desk.say(f"LAPUTA_CENSUS_END {count} {data.sha256().hex()}")
}

proc census() {
  linux.mount(b"tracefs", TRACE_MOUNT, fstype: "tracefs")
  let snapshots = scenarios()?
  mark("end")
  fp"{TRACE_MOUNT}/tracing_on".write("0")
  let trace = fp"{TRACE_MOUNT}/trace".read_text()?
  let present = installed()?
  let lost = losses()?
  let installed_sha256_by_path = {[file.path]: hash.sha256(fp"{file.path}")?.hex() for file in present.files if file.kind != "link"}
  send({
    receipt_sha256: hash.sha256(p"/var/lib/laputa/generation.json")?.hex(),
    trace, lost, snapshots, files: present.files, packages: present.packages, installed_sha256_by_path,
  })
}

proc main() [fs, process, env, net, time, io, error] {
  if process.current_pid()? == 1 {
    start_system()
    return
  }
  match census() {
    Ok(_) => desk.say("LAPUTA_CENSUS_OK")
    Err(problem) => desk.say(f"LAPUTA_CENSUS_FAILED {problem.message}")
  }
}

main()
