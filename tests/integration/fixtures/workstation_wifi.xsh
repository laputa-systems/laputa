#!/usr/bin/xsh
##! The Wi-Fi drill inside a Workstation guest, as root: tests/integration/workstation_wifi.xsh starts it, and after a restart it goes on with the second part.
##! What a person does runs as the desktop user, with the doas policy of an installed system. The access point has the second simulated radio, in a network namespace of its own.
use drill-guest as guest
use lib.nl80211 as nl
use qemu-workstation-input as input
use qemu-workstation-proof as desk

const DRILL = p"/usr/lib/laputa-drill"
const WIFI = "/usr/bin/wifi"
const CONFIG = p"/etc/wpa_supplicant/wpa_supplicant.conf"
const AIR = p"/run/laputa-drill"
const RESTARTED = p"/var/lib/laputa-drill-restarted"
const HOME_NET = [192, 0, 2]
const OTHER_NET = [198, 51, 100]
const ACCESS_POINT = "192.0.2.1"
const OTHER_ACCESS_POINT = "198.51.100.1"
# What the access point's side resolves every name to. The cable leads nowhere but to its own gateway.
const FAR = "203.0.113.9"
const CABLE_GATEWAY = "10.0.2.2"
const CABLE_ADDRESS = "10.0.2.15"
const CABLE_CARRIER = p"/sys/class/net/eth0/carrier"
const SKIP_DEAD_LINKS = "net.ipv4.conf.all.ignore_routes_with_linkdown"
const SET_WIPHY_NETNS = 49
const ATTR_PID = 82
const NAME = "Café Laputa"
const PASSWORD = "correct horse 7"
const WRONG = "wrong horse 77"
const HOSTILE = "\"}$(id);'%s [x] ../../etc"
const TYPED = "3b3b3b3b"
const KEY_B = 48
const KEY_1 = 2
const KEY_3 = 4
const KEY_ENTER = 28

proc wifi(words: List[Str], input_text: Str = "") -> Result[guest.Answer, Error] {
  guest.as_user([WIFI, @words], input_text)
}

# The caller keeps the handle, because a program ends with the scope of its handle.
proc start_air() -> Result[ProcessHandle, Error] {
  AIR.mkdir()
  AIR.chmod(0o700)
  let log = fp"{AIR}/air.log"
  let server = spawn process.command_argv(p"/usr/bin/unshare", ["unshare", "-n", "-m", "/usr/bin/xsh", f"{DRILL}/ap.xsh", f"{AIR}/wanted", f"{AIR}/started"], stdout: log, stderr: log)?
  let own = fp"{AIR}/pid"
  desk.wait_file(own, "the access point's program did not start", 20)
  let client = nl.connect()?
  let radio = nl.find_interface(client, "wlan1")?
  guard radio != null else { fail "the kernel has no second simulated radio" }
  let _ = nl.request(client, SET_WIPHY_NETNS, [nl.attr_u32(nl.ATTRS.wiphy, radio.phy)?, nl.attr_u32(ATTR_PID, own.read_text()? as Int)?])?
  nl.disconnect(client)
  server
}

pure protected(password: Str) -> List[Str] {
  ["key_mgmt=WPA-PSK", "proto=RSN", "pairwise=CCMP", f"psk=\"{password}\""]
}

# Send the network with the name SSID in hex, or nothing.
proc on_air(ssid: Str, security: List[Str], subnet: List[Int] = HOME_NET) {
  let text = if ssid == "" { "" } else { json.encode({ssid, security, subnet})? }
  let wanted = fp"{AIR}/wanted"
  let next = fp"{AIR}/next"
  next.write(text)
  next.rename(to: wanted, overwrite: true)
  for _ in range(200) {
    return when (fp"{AIR}/started".read_text() ?? "-") == text
    time.sleep(100ms)
  }
  fail f"the access point did not follow: {fp"{AIR}/air.log".read_text() ?? ""} {fp"{AIR}/ap.log".read_text() ?? ""}"
}

pure hex(name: Str) -> Str {
  bytes.from_text(name).hex()
}

proc reaches(address: Str = ACCESS_POINT) -> Result[Bool, Error] {
  process.run(process.command_argv(p"/usr/lib/xsh/core/ping", ["ping", "-c", "1", "-W", "1", address], stdout: p"/dev/null", stderr: p"/dev/null"))?.ok
}

# The milliseconds until the access point answers, or null after SECONDS.
proc reached_within(seconds: Int, wanted: Bool = true) -> Result[Int?, Error] {
  let started = time.monotonic()?
  while time.monotonic()? - started < seconds * 1000000000 {
    return (time.monotonic()? - started) / 1000000 when reaches()? == wanted
    time.sleep(300ms)
  }
  null
}

proc key_of(ssid: Str) -> Result[Str, Error] {
  let lines = CONFIG.read_text()?.lines() |> collect
  for index in range(lines.len()) {
    if lines[index].trim() == f"ssid={ssid}" {
      for line in lines[index..] {
        return line.trim()[4..] when line.trim().starts_with("psk=")
        break when line.trim() == "}"
      }
    }
  }
  ""
}

# What Ctrl-C does to the root step after it has written the network that it tries.
proc interrupted(before: Bytes) {
  let output = p"/run/laputa-drill-join"
  let child = spawn process.command_argv(p"/usr/bin/su", ["su", "-p", "laputa", "-s", "/usr/bin/xsh", WIFI, "join", NAME], p"/home/laputa", {HOME: "/home/laputa", PATH: "/usr/bin:/bin"}, stdin: bytes.from_text(f"{WRONG}\n"), stdout: output, stderr: output)?
  for _ in range(600) {
    break when CONFIG.read_bytes()? != before
    time.sleep(20ms)
  }
  let tried = CONFIG.read_bytes()? != before
  for entry in process.list()? {
    let words = (fp"/proc/{entry.pid}/cmdline".read_bytes() ?? b"").decode_lossy().split("\0")
    if "/usr/lib/laputa/wifi-root.xsh" in words and entry.command != "doas" { process.kill(entry.pid, signal: "INT") }
  }
  let _ = process.wait_timeout([child], 20s)?
  guest.expect("join-interrupted", tried and CONFIG.read_bytes()? == before, f"the network it tried is gone again: {output.read_text()?}")
}

# Join NAME while looking at the arguments of every process, which any user can read.
proc join_watched(name: Str, password: Str) -> Result[guest.Answer, Error] {
  let output = p"/run/laputa-drill-join"
  let child = spawn process.command_argv(p"/usr/bin/su", ["su", "-p", "laputa", "-s", "/usr/bin/xsh", WIFI, "join", name], p"/home/laputa", {HOME: "/home/laputa", PATH: "/usr/bin:/bin"}, stdin: bytes.from_text(f"{password}\n"), stdout: output, stderr: output)?
  var looks = 0
  var shown = ""
  var ended = process.wait_timeout([child], 1ms)?
  while ended == null {
    for entry in process.list()? {
      let arguments = (fp"/proc/{entry.pid}/cmdline".read_bytes() ?? b"").decode_lossy()
      shown = arguments when password in arguments or "psk=" in arguments
    }
    looks += 1
    ended = process.wait_timeout([child], 20ms)?
  }
  guest.expect("password-not-in-arguments", shown == "" and looks > 20, f"{looks} looks at all processes")
  let said = output.read_text()?
  guest.Answer(code: if "Connected to" in said { 0 } else { 1 }, said:)
}

# Whether one of SECRETS is in a file that the system wrote outside the configuration.
proc found_in_files(secrets: List[Str]) -> Result[List[Str], Error] {
  collect {
    for place in [p"/run", p"/var", p"/tmp", p"/home", p"/etc"] {
      for entry in fs.walk(place, gitignore: false, hidden: true)? {
        continue when entry.kind != "file" or entry.path == CONFIG or entry.path.starts_with(AIR) or entry.size > 32MiB
        let text = (entry.path.read_bytes() ?? b"").decode_lossy()
        yield f"{entry.path}" when ! [secret for secret in secrets if secret in text].is_empty()
      }
    }
  }
}

proc routes() -> Result[Str, Error] {
  [line for line in (run.text p"/usr/bin/ip" "route").lines() if "default" in line].join("; ")
}

proc wrong_and_right() {
  let nothing = wifi(["list"])?
  guest.expect("nothing-in-range", nothing.code == 0 and "No network is in range" in nothing.said, nothing.said)
  on_air(hex(NAME), protected(PASSWORD))
  let seen = wifi([])?
  guest.expect("list", seen.code == 0 and rx"(strong|good|weak) +password +Café Laputa".matches(seen.said), seen.said)
  let before = CONFIG.read_bytes()?
  let absent = wifi(["join", "Nowhere"], "12345678\n")?
  guest.expect("join-absent", absent.code == 1 and "Nowhere is not in range" in absent.said, absent.said)
  let short = wifi(["join", NAME], "short\n")?
  guest.expect("join-short-password", short.code == 1 and "8 to 63" in short.said, short.said)
  let refused = wifi(["join", NAME], f"{WRONG}\n")?
  guest.expect("join-wrong-password", refused.code == 1 and "refused the password" in refused.said and CONFIG.read_bytes()? == before and ! reaches()?, refused.said)
  interrupted(before)
  let joined = join_watched(NAME, PASSWORD)?
  guest.expect("join", joined.code == 0 and f"Connected to {NAME}." in joined.said, joined.said)
  guest.expect("ping", reached_within(5)? != null, f"{ACCESS_POINT} answers")
  let lines = routes()?
  guest.expect("routes", "metric 600" in lines, lines)
  let held = CONFIG.metadata()?
  let text = CONFIG.read_text()?
  let key = key_of(hex(NAME))?
  guest.expect("key", held.uid == 0 and held.mode % 4096 == 0o600 and rx"^[0-9a-f]{64}$".matches(key) and PASSWORD not in text, f"derived, mode {held.mode % 4096}, owner {held.uid}")
  let reading = guest.as_user(["/usr/lib/xsh/core/cat", f"{CONFIG}"])?
  guest.expect("key-unreadable", reading.code != 0 and "ermission denied" in reading.said and key not in reading.said, reading.said)
  let places = found_in_files([PASSWORD, WRONG, key])?
  guest.expect("secrets-not-in-files", places.is_empty(), if places.is_empty() { "no log, state or temporary file has a password or the key" } else { places.join(" ") })
  let listed = wifi([])?
  guest.expect("list-connected", rx"connected +Café Laputa".matches(listed.said), listed.said)
}

proc comes_back() {
  on_air("", [])
  guest.expect("off", reached_within(20, false)? != null, "the access point is off")
  time.sleep(20s)
  let gone = wifi([])?
  guest.expect("off-listed", rx"absent +saved +Café Laputa".matches(gone.said), gone.said)
  on_air(hex(NAME), protected(PASSWORD))
  let took = reached_within(90)?
  guest.expect("rejoin", took != null, f"without anyone acting, {took ?? -1} ms after the access point came back")

  let old = [entry.pid for entry in process.list()? if entry.command == "wpa_supplicant"]
  guest.expect("one-daemon", old.len() == 1, f"{old.len()} wpa_supplicant")
  process.kill(old[0], signal: "KILL")
  time.sleep(1s)
  let back = reached_within(60)?
  let now = [entry.pid for entry in process.list()? if entry.command == "wpa_supplicant"]
  guest.expect("daemon-restarted", back != null and now.len() == 1 and now != old, f"{back ?? -1} ms after it was killed")
}

proc strangers() {
  let mine = CONFIG.read_bytes()?
  on_air(hex(NAME), ["key_mgmt=NONE"])
  time.sleep(5s)
  let twin = wifi(["join", NAME])?
  guest.expect("open-twin", twin.code == 1 and "forget it first" in twin.said and CONFIG.read_bytes()? == mine and ! reaches()?, twin.said)

  for case in [{name: "escape", ssid: hex("a\u{1b}[2J\nb")}, {name: "bytes", ssid: "ff00fe0a"}, {name: "reversed", ssid: hex("a\u{202e}b")}] {
    on_air(case.ssid, protected(PASSWORD))
    let seen = wifi([])?
    guest.expect(f"name-{case.name}", f"(a name in bytes: {case.ssid})" in seen.said and "\u{1b}" not in seen.said and "\u{202e}" not in seen.said, seen.said)
  }

  on_air(hex(HOSTILE), protected(PASSWORD))
  let seen = wifi([])?
  guest.expect("name-quoted", ! [line for line in seen.said.lines() if line.ends_with(HOSTILE)].is_empty(), seen.said)
  let joined = wifi(["join", HOSTILE], f"{PASSWORD}\n")?
  let both = CONFIG.read_text()?
  guest.expect("name-quoted-join", joined.code == 0 and "Connected to" in joined.said and f"ssid={hex(HOSTILE)}" in both and f"ssid={hex(NAME)}" in both and reached_within(5)? != null, joined.said)
  let left = wifi(["forget", HOSTILE])?
  let after = reached_within(3, false)?
  guest.expect("forget", left.code == 0 and after != null and f"ssid={hex(HOSTILE)}" not in CONFIG.read_text()? and key_of(hex(NAME))? != "", f"{left.said.trim()} The access point was out of reach {after ?? -1} ms later, and the other network stays saved.")
  let again = wifi(["forget", HOSTILE])?
  guest.expect("forget-twice", again.code == 1 and "no such network is saved" in again.said, again.said)

  on_air(hex("Alt"), ["key_mgmt=WPA-PSK", "proto=WPA", "pairwise=CCMP", f"psk=\"{PASSWORD}\""])
  let old = wifi([])?
  let refused = wifi(["join", "Alt"], f"{PASSWORD}\n")?
  guest.expect("old-protection", "not supported" in old.said and refused.code == 1 and "isn't supported" in refused.said, f"{old.said.trim()} {refused.said}")

  on_air(hex("Plaza"), ["key_mgmt=NONE"], OTHER_NET)
  let open = wifi(["join", "Plaza"])?
  guest.expect("open", open.code == 0 and "has no password" in open.said and "Connected to Plaza." in open.said and reaches(OTHER_ACCESS_POINT)?, f"{open.said.trim()} It has other addresses, and {OTHER_ACCESS_POINT} answers.")
  let _ = wifi(["forget", "Plaza"])?
}

# What the launcher starts: the command of its entry, in a terminal.
proc from_launcher(session: desk.Session, keyboard: Int) {
  let _ = wifi(["forget", NAME])?
  on_air(hex(NAME), protected(TYPED))
  var listed = ""
  for _ in range(20) {
    listed = wifi([])?.said
    break when NAME in listed
    time.sleep(1s)
  }
  guest.expect("launcher-listed", NAME in listed, listed)
  let count = guest.start_entry(session, "wifi")?
  guest.wait_entry(session, "wifi", count)
  time.sleep(12s)
  input.chord(keyboard, [KEY_1])
  input.chord(keyboard, [KEY_ENTER])
  time.sleep(2s)
  guest.expect("launcher-asks", desk.desktop(session.socket)?.windows.len() == count + 1, "its window waits for the password")
  for _ in range(4) {
    input.chord(keyboard, [KEY_3])
    input.chord(keyboard, [KEY_B])
  }
  time.sleep(1s)
  desk.say("LAPUTA_PROOF_SCREENSHOT wifi-password")
  time.sleep(3s)
  input.chord(keyboard, [KEY_ENTER])
  let took = reached_within(60)?
  guest.expect("launcher-join", took != null, f"picked by number, with the password typed, {took ?? -1} ms after Enter")
  time.sleep(2s)
  desk.say("LAPUTA_PROOF_SCREENSHOT wifi-joined")
  time.sleep(3s)
  guest.close_entry(session, keyboard, "wifi", count)
}

# The address a new connection to ADDRESS would come from, which tells the link it takes. Nothing is sent.
proc source_to(address: Str) -> Result[Str, Error] {
  let numbers = linux.net_constants()
  let fd = linux.socket(numbers.AF_INET, numbers.SOCK_DGRAM)?
  defer unix.close_fd(fd)
  if linux.connect(fd, {family: "inet", address, port: 9, scope_id: 0}) is Err(_) { return Ok("no route") }
  linux.getsockname(fd)?.address
}

proc connects(address: Str) -> Result[Bool, Error] {
  let numbers = linux.net_constants()
  let fd = linux.socket(numbers.AF_INET, numbers.SOCK_STREAM.bit_or(numbers.SOCK_NONBLOCK))?
  defer unix.close_fd(fd)
  let _ = linux.connect(fd, {family: "inet", address, port: 80, scope_id: 0})
  # A refused connection is writable too, but has no peer.
  let _ = unix.poll_fds([{fd, events: ["writable"]}], 300ms)?
  linux.getpeername(fd) is Ok(_)
}

proc since(started: Int) -> Result[Int, Error] {
  (time.monotonic()? - started) / 1000000
}

# Pull or plug the cable, and return when the guest noticed.
proc cable(plugged: Bool) -> Result[Int, Error] {
  guest.host(if plugged { "cable in" } else { "cable out" })
  for _ in range(2000) {
    return time.monotonic() when CABLE_CARRIER.read_text()?.trim() == (if plugged { "1" } else { "0" })
    time.sleep(5ms)
  }
  fail "the cable did not change"
}

proc back_on_cable() {
  let plugged = cable(true)?
  while since(plugged)? < 30000 {
    break when source_to(FAR)? == CABLE_ADDRESS and reaches(CABLE_GATEWAY)?
    time.sleep(20ms)
  }
  let took = since(plugged)?
  guest.expect("cable-back", took < 30000, f"new connections took the cable again after {took} ms")
}

# Wi-Fi is joined and the cable is in.
proc changes_over() {
  let source = source_to(FAR)?
  let gateway = reaches(CABLE_GATEWAY)?
  let leaves = connects(FAR)?
  guest.expect("cable-first", source == CABLE_ADDRESS and gateway and ! leaves, f"with both links up, new connections come from {source}, the cable's gateway {if gateway { "answers" } else { "is silent" }}, and what only Wi-Fi reaches is {if leaves { "reached" } else { "not reached" }}")
  let pulled = cable(false)?
  while since(pulled)? < 30000 {
    break when connects(FAR)?
    time.sleep(20ms)
  }
  let connected = since(pulled)?
  let asking = time.monotonic()?
  let found = [entry.addr for entry in dns.resolve_host("changeover.test")?]
  let answered = since(asking)?
  let servers = [line.words()[1] for line in p"/etc/resolv.conf".read_text()?.lines() if line.starts_with("nameserver")]
  guest.expect("cable-out", connected < 30000 and FAR in found, f"a new connection through Wi-Fi after {connected} ms, and a name in {answered} ms from {servers.join(" or ")}")
  desk.say("LAPUTA_PROOF_SCREENSHOT wifi-only")
  time.sleep(3s)
  back_on_cable()

  linux.sysctl_set(SKIP_DEAD_LINKS, "0")
  let again = cable(false)?
  time.sleep(5s)
  let stuck = source_to(FAR)? == CABLE_ADDRESS and ! connects(FAR)?
  linux.sysctl_set(SKIP_DEAD_LINKS, "1")
  guest.expect("cable-out-control", stuck and connects(FAR)?, f"without {SKIP_DEAD_LINKS}, connections still took the dead cable {since(again)? / 1000} s later")
  back_on_cable()

  on_air("", [])
  guest.expect("wifi-lost", reached_within(20, false)? != null and source_to(FAR)? == CABLE_ADDRESS and reaches(CABLE_GATEWAY)?, "the cable goes on when the access point is off")
}

proc first(session: desk.Session) {
  let compositor = desk.compositor()?
  let keyboard = input.open_device("QEMU Virtio Keyboard")?
  let air = start_air()?
  guest.unlock(session, keyboard)
  wrong_and_right()
  comes_back()
  strangers()
  from_launcher(session, keyboard)
  changes_over()
  guest.expect("session", desk.compositor()? == compositor and ! guest.is_locked(session)?, "the compositor never restarted")
  air.cancel()
  RESTARTED.write("")
  fs.sync()
}

proc second(session: desk.Session) {
  let compositor = desk.compositor()?
  let air = start_air()?
  on_air(hex(NAME), protected(TYPED))
  let took = reached_within(90)?
  guest.expect("restart-rejoin", took != null, f"without anyone acting, {took ?? -1} ms after the access point was there")
  guest.expect("restart-locked", guest.is_locked(session)?, "the desktop is still locked after rejoining")
  let keyboard = input.open_device("QEMU Virtio Keyboard")?
  defer unix.close_fd(keyboard)
  guest.unlock(session, keyboard)
  let left = wifi(["forget", NAME])?
  let after = reached_within(3, false)?
  guest.expect("restart-forget", left.code == 0 and after != null and "psk=" not in CONFIG.read_text()?, f"{left.said.trim()} Out of reach after {after ?? -1} ms, and no key is left.")
  let attacks = guest.as_user(["/usr/bin/xsh", f"{DRILL}/doas.xsh"])?
  guest.expect("doas", attacks.code == 0, attacks.said)
  guest.expect("restart-session", desk.compositor()? == compositor and ! guest.is_locked(session)?, "the compositor never restarted")
  air.cancel()
}

proc service_processes() -> Result[List[Str], Error] {
  [f"{entry.command} {entry.pid}" for entry in process.list()? if entry.parent_pid == 1] |> sort-by .
}

# The host compares when the desktop is there on machines whose network differs.
proc desktop_start(session: desk.Session) {
  let _ = desk.wait_windows(session.socket, 1, "the session did not start with one terminal", 60)?
  let ticks = p"/proc/uptime".read_text()?.words()[0].split(".")
  let links = [entry.name for entry in fs.children(p"/sys/class/net")? if entry.name != "lo"] |> sort-by .
  guest.expect("desktop", true, f"{ticks[0] as Int * 1000 + ticks[1] as Int * 10} ms after the kernel started, with the links {links.join(" ")}")
  time.sleep(20s)
  let before = service_processes()?
  time.sleep(40s)
  let after = service_processes()?
  guest.expect("quiet", before == after, f"new since a minute ago: {[one for one in after if one not in before].join(", ")}")
}

proc main() [fs, process, env, net, time, io, error] {
  let session = desk.session()?
  desk.wait_file(session.socket, "the desktop did not start", 90)
  if "LAPUTA_DRILL_START=1" in p"/proc/cmdline".read_text()?.words() {
    guest.finish(desktop_start(session))
    return
  }
  time.sleep(5s)
  guest.finish(if RESTARTED.exists()? { second(session) } else { first(session) })
}
main()
