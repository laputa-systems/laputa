#!/usr/bin/xsh
##! The device drill inside a Workstation guest, as root: tests/integration/workstation_devices.xsh starts it and plugs and pulls what it asks for.
use drill-guest as guest
use qemu-workstation-proof as desk

const LAPUTA = 1000
const DISK = 9
const SERVICE = "/usr/lib/laputa-devices/devices.xsh"
const LOG = p"/var/log/devices/current"

type Node = {kind: Str, rdev: Int, uid: Int, gid: Int, mode: Int, ino: Int}

proc node(name: Str) -> Result[Node, Error] {
  let found = fs.stat(fp"/dev/{name}")?
  Node(kind: found.kind, rdev: found.rdev, uid: found.uid, gid: found.gid, mode: found.mode.bit_and(0o7777), ino: found.ino)
}

pure shown(found: Node) -> Str {
  f"{found.kind} {found.uid}:{found.gid} {found.mode / 64}{found.mode / 8 % 8}{found.mode % 8}"
}

# Every device node below /dev, without the terminals and shared memory that other file systems hold.
proc nodes() -> Result[Map[Str], Error] {
  var found: Map[Str] = {}
  for entry in fs.walk(p"/dev", hidden: true) {
    let name = f"{entry.path.relative_to(p"/dev")}"
    let seen = node(name)?
    continue when name.starts_with("pts/") or name.starts_with("shm/") or seen.kind == "dir"
    found[name] = if seen.kind == "symlink" { f"link to {entry.path.readlink()?}" } else { shown(seen) }
  }
  found
}

proc misset(name: Str) {
  fs.set_owner(fp"/dev/{name}", uid: LAPUTA, gid: LAPUTA)
  fp"/dev/{name}".chmod(0o606)
}

proc has(name: Str, gid: Int, mode: Int) -> Result[Bool, Error] {
  for _ in range(50) {
    if let Ok(found) = node(name) { return true when found.uid == 0 and found.gid == gid and found.mode == mode }
    time.sleep(100ms)
  }
  false
}

proc is_gone(name: Str) -> Result[Bool, Error] {
  for _ in range(100) {
    return true when fs.stat(fp"/dev/{name}") is Err(_)
    time.sleep(100ms)
  }
  false
}

proc announce(number: Str) {
  fp"/sys/dev/char/{number}/uevent".write("add")
}

proc service_pid() -> Result[Int, Error] {
  let found = [entry.pid for entry in process.list()? if SERVICE in entry.argv and entry.status != "Z"]
  guard found.len() == 1 else { fail f"{found.len()} device services" }
  found[0]
}

proc service_after(previous: Int) -> Result[Int, Error] {
  for _ in range(100) {
    if let Ok(state) = json.read(p"/run/xinit/devices.json") {
      let pid = json.get(state, ["pid"], 0).require(Int)?
      return pid when pid not in [0, previous] and json.get(state, ["ready"], false).require(Bool)?
    }
    time.sleep(200ms)
  }
  fail "the device service did not come back"
}

proc settled_at_boot() {
  let before = nodes()?
  let scan = run.status /usr/bin/xsh $SERVICE "--" scan desktop
  guest.expect("scan-again", scan.exited_with(0) and nodes()? == before, f"{before.len()} nodes stay as they were")
  let disks = [entry.name for entry in fs.children(p"/sys/class/block")?]
  for name in disks { guest.expect("disk", has(name, DISK, 0o660)?, f"{name} {shown(node(name)?)}") }
  for rule in [{name: "null", gid: 0, mode: 0o666}, {name: "tty", gid: 5, mode: 0o666}, {name: "console", gid: 5, mode: 0o620}, {name: "dri/card0", gid: 13, mode: 0o660}, {name: "dri/renderD128", gid: 0, mode: 0o666}, {name: "input/event0", gid: 25, mode: 0o660}, {name: "snd/controlC0", gid: LAPUTA, mode: 0o660}, {name: "kmsg", gid: 0, mode: 0o660}] {
    guest.expect("node", has(rule.name, rule.gid, rule.mode)?, f"{rule.name} {shown(node(rule.name)?)}")
  }
}

proc plugged(round: Str) {
  let before = nodes()?
  guest.host("plug drive")
  for name in ["sda", "sda1"] { guest.expect(f"drive-{round}", has(name, DISK, 0o660)? and node(name)?.kind == "block", f"{name} {shown(node(name)?)}") }
  guest.host("plug sound")
  let cards = p"/sys/class/sound"
  var card = ""
  for _ in range(100) {
    for entry in fs.children(cards)? { card = entry.name when entry.name.starts_with("controlC") and f"snd/{entry.name}" not in before }
    break when card != ""
    time.sleep(100ms)
  }
  guest.expect(f"sound-{round}", card != "" and has(f"snd/{card}", LAPUTA, 0o660)?, f"snd/{card} {shown(node(f"snd/{card}")?)}")
  guest.host("pull drive")
  guest.host("pull sound")
  guest.expect(f"pulled-{round}", is_gone("sda1")? and is_gone("sda")? and is_gone(f"snd/{card}")?, "the kernel removed the nodes")
  time.sleep(1s)
  let after = nodes()?
  guest.expect(f"nothing-left-{round}", after == before, f"{after.len()} nodes, {before.len()} before")
}

# The kernel's queue for the service holds two megabytes, and a stopped service empties nothing.
proc lost_messages(pid: Int) {
  let said = LOG.read_text()?.byte_len()
  process.kill(pid, signal: "STOP")
  for _ in range(6000) { announce("1:3") }
  misset("kmsg")
  misset("null")
  process.kill(pid, signal: "CONT")
  let repaired = has("kmsg", 0, 0o660)? and has("null", 0, 0o666)?
  let added = LOG.read_text()?.byte_slice(said)
  guest.expect("lost-messages", repaired and "dropped device messages" in added, f"{shown(node("kmsg")?)}, {shown(node("null")?)}, said: {added}")
}

proc forged() {
  misset("kmsg")
  let numbers = linux.net_constants()
  let socket = linux.netlink_open(numbers.NETLINK_KOBJECT_UEVENT)?
  let message = bytes.concat([@[bytes.concat([bytes.from_text(field), b"\0"]) for field in ["add@/devices/virtual/mem/kmsg", "ACTION=add", "DEVPATH=/devices/virtual/mem/kmsg", "SUBSYSTEM=mem", "MAJOR=1", "MINOR=11", "DEVNAME=kmsg"]]])
  let _ = linux.sendto(socket, message, {family: "netlink", port: 0, scope_id: 1})?
  unix.close_fd(socket)
  time.sleep(1s)
  guest.expect("forged", node("kmsg")?.mode == 0o606, "a program's message changes nothing")
  announce("1:11")
  guest.expect("genuine", has("kmsg", 0, 0o660)?, "the kernel's message does")
}

proc planted_link() {
  let victim = p"/run/laputa-drill-victim"
  victim.write("private")
  victim.chmod(0o600)
  let real = p"/dev/laputa-drill-full"
  p"/dev/full".rename(to: real)
  p"/dev/full".symlink(to: victim)
  announce("1:7")
  time.sleep(1s)
  let kept = fs.stat(victim)?
  guest.expect("planted-link", kept.mode.bit_and(0o7777) == 0o600 and kept.uid == 0, "the file behind the link is untouched")
  guest.expect("planted-link-reported", "device 1:7" in LOG.read_text()?, LOG.read_text()?.lines()[-1])
  p"/dev/full".remove()
  real.rename(to: p"/dev/full")
  misset("full")
  announce("1:7")
  guest.expect("link-removed", has("full", 0, 0o666)?, shown(node("full")?))
}

proc restarts() -> Result[Int, Error] {
  let first = service_pid()?
  misset("kmsg")
  run /usr/bin/xinit restart devices
  let second = service_after(first)?
  guest.expect("restarted", has("kmsg", 0, 0o660)?, f"{first} became {second}")
  misset("kmsg")
  process.kill(second, signal: "KILL")
  let third = service_after(second)?
  guest.expect("killed", has("kmsg", 0, 0o660)?, f"{second} became {third}")
  third
}

proc plugged_during_a_start() -> Result[Int, Error] {
  var pid = service_pid()?
  for round in range(3) {
    guest.host("plug drive")
    run /usr/bin/xinit restart devices
    pid = service_after(pid)?
    for name in ["sda", "sda1"] { guest.expect(f"plugged-during-start-{round}", has(name, DISK, 0o660)?, f"{name} {shown(node(name)?)}") }
    guest.host("pull drive")
    guest.expect(f"pulled-during-start-{round}", is_gone("sda")? and is_gone("sda1")?, "gone")
  }
  pid
}

proc drill() {
  desk.wait_file(desk.session()?.socket, "the desktop did not start", 90)
  time.sleep(5s)
  let compositor = desk.compositor()?
  let seat = [entry.pid for entry in process.list()? if "/usr/lib/laputa-seat/seat.xsh" in entry.argv]
  settled_at_boot()
  plugged("first")
  let _ = restarts()?
  let pid = plugged_during_a_start()?
  lost_messages(pid)
  forged()
  planted_link()
  plugged("last")
  guest.expect("same-service", service_pid()? == pid, f"{pid} survived the hostile steps")
  guest.expect("same-session", desk.compositor()? == compositor and [entry.pid for entry in process.list()? if "/usr/lib/laputa-seat/seat.xsh" in entry.argv] == seat, "the desktop never restarted")
}

guest.finish(drill())
