#!/usr/bin/xsh
##! The Wi-Fi drill inside a Workstation guest, as root: tests/integration/workstation_wifi.xsh starts it, and after a restart it goes on with the second part.
##! What a person does runs as the desktop user, with the doas policy of an installed system. The access point has the second simulated radio, in a network namespace of its own.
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
const SET_WIPHY_NETNS = 49
const ATTR_PID = 82
const NAME = "Café Laputa"
const PASSWORD = "correct horse 7"
const WRONG = "wrong horse 77"
const HOSTILE = "\"}$(id);'%s [x] ../../etc"
const TYPED = "3b3b3b3b"
const KEY_A = 30
const KEY_B = 48
const KEY_1 = 2
const KEY_3 = 4
const KEY_LEFTSHIFT = 42
const KEY_ENTER = 28

type Answer = {code: Int, said: Str}

proc require(name: Str, held: Bool, detail: Str) {
  let shown = detail.trim().replace("\n", with: " | ")
  desk.say(f"LAPUTA_WIFI_CHECK {name} {if held { "ok" } else { "FAILED" }}: {shown}")
  guard held else { fail f"{name}: {shown}" }
}

proc as_user(argv: List[Str], input_text: Str = "") -> Result[Answer, Error] {
  let output = p"/run/laputa-drill-output"
  let environment = {HOME: "/home/laputa", USER: "laputa", LOGNAME: "laputa", SHELL: "/bin/xshi", PATH: "/usr/bin:/bin", LANG: "C.UTF-8", TERM: "linux", TINYLAND_CONTROL: f"{desk.session()?.socket}"}
  let status = process.run(process.command_argv(p"/usr/bin/su", ["su", "-p", "laputa", "-s", "/usr/bin/xsh", @argv], p"/home/laputa", environment, stdin: bytes.from_text(input_text), stdout: output, stderr: output))?
  Answer(code: status.shell_code()?, said: output.read_bytes()?.decode_lossy())
}

proc wifi(words: List[Str], input_text: Str = "") -> Result[Answer, Error] {
  as_user([WIFI, @words], input_text)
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
  require("join-interrupted", tried and CONFIG.read_bytes()? == before, f"the network it tried is gone again: {output.read_text()?}")
}

# Join NAME while looking at the arguments of every process, which any user can read.
proc join_watched(name: Str, password: Str) -> Result[Answer, Error] {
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
  require("password-not-in-arguments", shown == "" and looks > 20, f"{looks} looks at all processes")
  let said = output.read_text()?
  Answer(code: if "Connected to" in said { 0 } else { 1 }, said:)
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

proc is_locked(socket: Path) -> Result[Bool, Error] {
  json.get(desk.request(socket, {request: "state"})?, ["state", "locked"])?.require(Bool)?
}

proc wrong_and_right() {
  let nothing = wifi(["list"])?
  require("nothing-in-range", nothing.code == 0 and "No network is in range" in nothing.said, nothing.said)
  on_air(hex(NAME), protected(PASSWORD))
  let seen = wifi([])?
  require("list", seen.code == 0 and rx"(strong|good|weak) +password +Café Laputa".matches(seen.said), seen.said)
  let before = CONFIG.read_bytes()?
  let absent = wifi(["join", "Nowhere"], "12345678\n")?
  require("join-absent", absent.code == 1 and "Nowhere is not in range" in absent.said, absent.said)
  let short = wifi(["join", NAME], "short\n")?
  require("join-short-password", short.code == 1 and "8 to 63" in short.said, short.said)
  let refused = wifi(["join", NAME], f"{WRONG}\n")?
  require("join-wrong-password", refused.code == 1 and "refused the password" in refused.said and CONFIG.read_bytes()? == before and ! reaches()?, refused.said)
  interrupted(before)
  let joined = join_watched(NAME, PASSWORD)?
  require("join", joined.code == 0 and f"Connected to {NAME}." in joined.said, joined.said)
  require("ping", reached_within(5)? != null, f"{ACCESS_POINT} answers")
  let lines = routes()?
  require("routes", "metric 600" in lines, lines)
  let held = CONFIG.metadata()?
  let text = CONFIG.read_text()?
  let key = key_of(hex(NAME))?
  require("key", held.uid == 0 and held.mode % 4096 == 0o600 and rx"^[0-9a-f]{64}$".matches(key) and PASSWORD not in text, f"derived, mode {held.mode % 4096}, owner {held.uid}")
  let reading = as_user(["/usr/lib/xsh/core/cat", f"{CONFIG}"])?
  require("key-unreadable", reading.code != 0 and "ermission denied" in reading.said and key not in reading.said, reading.said)
  let places = found_in_files([PASSWORD, WRONG, key])?
  require("secrets-not-in-files", places.is_empty(), if places.is_empty() { "no log, state or temporary file has a password or the key" } else { places.join(" ") })
  let listed = wifi([])?
  require("list-connected", rx"connected +Café Laputa".matches(listed.said), listed.said)
}

proc comes_back() {
  on_air("", [])
  require("off", reached_within(20, false)? != null, "the access point is off")
  time.sleep(20s)
  let gone = wifi([])?
  require("off-listed", rx"absent +saved +Café Laputa".matches(gone.said), gone.said)
  on_air(hex(NAME), protected(PASSWORD))
  let took = reached_within(90)?
  require("rejoin", took != null, f"without anyone acting, {took ?? -1} ms after the access point came back")

  let old = [entry.pid for entry in process.list()? if entry.command == "wpa_supplicant"]
  require("one-daemon", old.len() == 1, f"{old.len()} wpa_supplicant")
  process.kill(old[0], signal: "KILL")
  time.sleep(1s)
  let back = reached_within(60)?
  let now = [entry.pid for entry in process.list()? if entry.command == "wpa_supplicant"]
  require("daemon-restarted", back != null and now.len() == 1 and now != old, f"{back ?? -1} ms after it was killed")
}

proc strangers() {
  let mine = CONFIG.read_bytes()?
  on_air(hex(NAME), ["key_mgmt=NONE"])
  time.sleep(5s)
  let twin = wifi(["join", NAME])?
  require("open-twin", twin.code == 1 and "forget it first" in twin.said and CONFIG.read_bytes()? == mine and ! reaches()?, twin.said)

  for case in [{name: "escape", ssid: hex("a\u{1b}[2J\nb")}, {name: "bytes", ssid: "ff00fe0a"}, {name: "reversed", ssid: hex("a\u{202e}b")}] {
    on_air(case.ssid, protected(PASSWORD))
    let seen = wifi([])?
    require(f"name-{case.name}", f"(a name in bytes: {case.ssid})" in seen.said and "\u{1b}" not in seen.said and "\u{202e}" not in seen.said, seen.said)
  }

  on_air(hex(HOSTILE), protected(PASSWORD))
  let seen = wifi([])?
  require("name-quoted", ! [line for line in seen.said.lines() if line.ends_with(HOSTILE)].is_empty(), seen.said)
  let joined = wifi(["join", HOSTILE], f"{PASSWORD}\n")?
  let both = CONFIG.read_text()?
  require("name-quoted-join", joined.code == 0 and "Connected to" in joined.said and f"ssid={hex(HOSTILE)}" in both and f"ssid={hex(NAME)}" in both and reached_within(5)? != null, joined.said)
  let left = wifi(["forget", HOSTILE])?
  let after = reached_within(3, false)?
  require("forget", left.code == 0 and after != null and f"ssid={hex(HOSTILE)}" not in CONFIG.read_text()? and key_of(hex(NAME))? != "", f"{left.said.trim()} The access point was out of reach {after ?? -1} ms later, and the other network stays saved.")
  let again = wifi(["forget", HOSTILE])?
  require("forget-twice", again.code == 1 and "no such network is saved" in again.said, again.said)

  on_air(hex("Alt"), ["key_mgmt=WPA-PSK", "proto=WPA", "pairwise=CCMP", f"psk=\"{PASSWORD}\""])
  let old = wifi([])?
  let refused = wifi(["join", "Alt"], f"{PASSWORD}\n")?
  require("old-protection", "not supported" in old.said and refused.code == 1 and "isn't supported" in refused.said, f"{old.said.trim()} {refused.said}")

  on_air(hex("Plaza"), ["key_mgmt=NONE"], OTHER_NET)
  let open = wifi(["join", "Plaza"])?
  require("open", open.code == 0 and "has no password" in open.said and "Connected to Plaza." in open.said and reaches(OTHER_ACCESS_POINT)?, f"{open.said.trim()} It has other addresses, and {OTHER_ACCESS_POINT} answers.")
  let _ = wifi(["forget", "Plaza"])?
}

# What the launcher starts: the command of its entry, in a terminal.
proc from_launcher(session: desk.Session, keyboard: Int) {
  let _ = wifi(["forget", NAME])?
  on_air(hex(NAME), protected(TYPED))
  time.sleep(15s)
  let command = [line for line in p"/usr/share/applications/wifi.desktop".read_text()?.lines() if line.starts_with("Exec=")][0][5..]
  let count = desk.desktop(session.socket)?.windows.len()
  desk.act(session.socket, ["spawn", "/usr/bin/ghostty-custom", "-e", @command.words()])
  let _ = desk.wait_windows(session.socket, count + 1, "the entry opened no window", 30)?
  time.sleep(12s)
  input.chord(keyboard, [KEY_1])
  input.chord(keyboard, [KEY_ENTER])
  time.sleep(2s)
  for _ in range(4) {
    input.chord(keyboard, [KEY_3])
    input.chord(keyboard, [KEY_B])
  }
  time.sleep(1s)
  desk.say("LAPUTA_PROOF_SCREENSHOT wifi-password")
  time.sleep(3s)
  input.chord(keyboard, [KEY_ENTER])
  let took = reached_within(60)?
  require("launcher-join", took != null, f"picked by number, with the password typed, {took ?? -1} ms after Enter")
  time.sleep(2s)
  desk.say("LAPUTA_PROOF_SCREENSHOT wifi-joined")
  time.sleep(3s)
  input.chord(keyboard, [KEY_ENTER])
  let _ = desk.wait_windows(session.socket, count, "the window stayed after Enter", 20)?
}

proc unlock(keyboard: Int, socket: Path) {
  input.chord(keyboard, [KEY_A])
  input.chord(keyboard, [KEY_LEFTSHIFT, KEY_B])
  input.chord(keyboard, [KEY_3])
  input.chord(keyboard, [KEY_ENTER])
  time.sleep(3s)
  require("unlocked", ! is_locked(socket)?, "with the password")
}

proc first(session: desk.Session) {
  let compositor = desk.compositor()?
  let keyboard = input.open_device("QEMU Virtio Keyboard")?
  let air = start_air()?
  unlock(keyboard, session.socket)
  wrong_and_right()
  comes_back()
  strangers()
  from_launcher(session, keyboard)
  let attacks = as_user(["/usr/bin/xsh", f"{DRILL}/doas.xsh"])?
  require("doas", attacks.code == 0, attacks.said)
  require("session", desk.compositor()? == compositor and ! is_locked(session.socket)?, "the compositor never restarted")
  air.cancel()
  RESTARTED.write("")
  fs.sync()
}

proc second() {
  let air = start_air()?
  on_air(hex(NAME), protected(TYPED))
  let took = reached_within(90)?
  require("restart-rejoin", took != null, f"without anyone acting, {took ?? -1} ms after the access point was there")
  let left = wifi(["forget", NAME])?
  let after = reached_within(3, false)?
  require("restart-forget", left.code == 0 and after != null and "psk=" not in CONFIG.read_text()?, f"{left.said.trim()} Out of reach after {after ?? -1} ms, and no key is left.")
  air.cancel()
}

proc main() [fs, process, env, net, time, io, error] {
  let session = desk.session()?
  desk.wait_file(session.socket, "the desktop did not start", 90)
  time.sleep(5s)
  match if RESTARTED.exists()? { second() } else { first(session) } {
    Ok(_) => desk.say("LAPUTA_WIFI_OK")
    Err(problem) => desk.say(f"LAPUTA_WIFI_FAILED {problem.message.replace("\n", with: " | ")}")
  }
}
main()
