#!/usr/bin/xsh
##! The Wi-Fi drill inside a Workstation guest, as root: tests/integration/workstation_wifi.xsh starts it, and after a restart it goes on with the second part.
##! What a person does runs as the desktop user, with the doas policy of an installed system. The access point has the second simulated radio, in a network namespace of its own.
use drill-guest as guest
use qemu-workstation-input as input
use qemu-workstation-proof as desk
use wifi-guest as drill

const CONFIG = p"/etc/wpa_supplicant/wpa_supplicant.conf"
const RESTARTED = p"/var/lib/laputa-drill-restarted"
const OTHER_NET = [198, 51, 100]
const OTHER_ACCESS_POINT = "198.51.100.1"
const HOSTILE = "\"}$(id);'%s [x] ../../etc"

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
  let child = spawn process.command_argv(p"/usr/bin/su", ["su", "-p", "laputa", "-s", "/usr/bin/xsh", drill.WIFI, "join", drill.NAME], p"/home/laputa", {HOME: "/home/laputa", PATH: "/usr/bin:/bin"}, stdin: bytes.from_text(f"{drill.WRONG}\n"), stdout: output, stderr: output)?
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

proc wrong_and_right() {
  let nothing = drill.wifi(["list"])?
  guest.expect("nothing-in-range", nothing.code == 0 and "No network is in range" in nothing.said, nothing.said)
  drill.on_air(drill.hex(drill.NAME), drill.protected(drill.PASSWORD)?)
  let seen = drill.wifi([])?
  guest.expect("list", seen.code == 0 and rx"(strong|good|weak) +password +Café Laputa".matches(seen.said), seen.said)
  let before = CONFIG.read_bytes()?
  let absent = drill.wifi(["join", "Nowhere"], "12345678\n")?
  guest.expect("join-absent", absent.code == 1 and "Nowhere is not in range" in absent.said, absent.said)
  let short = drill.wifi(["join", drill.NAME], "short\n")?
  guest.expect("join-short-password", short.code == 1 and "8 to 63" in short.said, short.said)
  let refused = drill.wifi(["join", drill.NAME], f"{drill.WRONG}\n")?
  guest.expect("join-wrong-password", refused.code == 1 and "refused the password" in refused.said and CONFIG.read_bytes()? == before and ! drill.reaches()?, refused.said)
  interrupted(before)
  let joined = drill.join_watched(drill.NAME, drill.PASSWORD)?
  guest.expect("join", joined.code == 0 and f"Connected to {drill.NAME}." in joined.said, joined.said)
  guest.expect("ping", drill.reached_within(5)? != null, f"{drill.ACCESS_POINT} answers")
  let lines = drill.routes()?
  guest.expect("routes", "metric 600" in lines, lines)
  let held = CONFIG.metadata()?
  let text = CONFIG.read_text()?
  let key = key_of(drill.hex(drill.NAME))?
  guest.expect("key", held.uid == 0 and held.mode % 4096 == 0o600 and rx"^[0-9a-f]{64}$".matches(key) and drill.PASSWORD not in text, f"derived, mode {held.mode % 4096}, owner {held.uid}")
  let reading = guest.as_user(["/usr/lib/xsh/core/cat", f"{CONFIG}"])?
  guest.expect("key-unreadable", reading.code != 0 and "ermission denied" in reading.said and key not in reading.said, reading.said)
  let places = drill.found_in_files([@drill.stored_forms(drill.PASSWORD, drill.NAME)?, @drill.stored_forms(drill.WRONG, drill.NAME)?, bytes.from_text(key)], CONFIG)?
  guest.expect("secrets-not-in-files", places.is_empty(), if places.is_empty() { "no log, state or temporary file has a password or the key" } else { places.join(" ") })
  let listed = drill.wifi([])?
  guest.expect("list-connected", rx"connected +Café Laputa".matches(listed.said), listed.said)
}

proc comes_back() {
  drill.on_air("", [])
  guest.expect("off", drill.reached_within(20, false)? != null, "the access point is off")
  time.sleep(20s)
  let gone = drill.wifi([])?
  guest.expect("off-listed", rx"absent +saved +Café Laputa".matches(gone.said), gone.said)
  drill.on_air(drill.hex(drill.NAME), drill.protected(drill.PASSWORD)?)
  let took = drill.reached_within(90)?
  guest.expect("rejoin", took != null, f"without anyone acting, {took ?? -1} ms after the access point came back")

  let old = [entry.pid for entry in process.list()? if entry.command == "wpa_supplicant"]
  guest.expect("one-daemon", old.len() == 1, f"{old.len()} wpa_supplicant")
  process.kill(old[0], signal: "KILL")
  time.sleep(1s)
  let back = drill.reached_within(60)?
  let now = [entry.pid for entry in process.list()? if entry.command == "wpa_supplicant"]
  guest.expect("daemon-restarted", back != null and now.len() == 1 and now != old, f"{back ?? -1} ms after it was killed")
}

proc strangers() {
  let mine = CONFIG.read_bytes()?
  drill.on_air(drill.hex(drill.NAME), ["key_mgmt=NONE"])
  time.sleep(5s)
  let twin = drill.wifi(["join", drill.NAME])?
  guest.expect("open-twin", twin.code == 1 and "forget it first" in twin.said and CONFIG.read_bytes()? == mine and ! drill.reaches()?, twin.said)

  for case in [{name: "escape", ssid: drill.hex("a\u{1b}[2J\nb")}, {name: "bytes", ssid: "ff00fe0a"}, {name: "reversed", ssid: drill.hex("a\u{202e}b")}] {
    drill.on_air(case.ssid, drill.protected(drill.PASSWORD)?)
    let seen = drill.wifi([])?
    guest.expect(f"name-{case.name}", f"(a name in bytes: {case.ssid})" in seen.said and "\u{1b}" not in seen.said and "\u{202e}" not in seen.said, seen.said)
  }

  drill.on_air(drill.hex(HOSTILE), drill.protected(drill.PASSWORD)?)
  let seen = drill.wifi([])?
  guest.expect("name-quoted", ! [line for line in seen.said.lines() if line.ends_with(HOSTILE)].is_empty(), seen.said)
  let joined = drill.wifi(["join", HOSTILE], f"{drill.PASSWORD}\n")?
  let both = CONFIG.read_text()?
  guest.expect("name-quoted-join", joined.code == 0 and "Connected to" in joined.said and f"ssid={drill.hex(HOSTILE)}" in both and f"ssid={drill.hex(drill.NAME)}" in both and drill.reached_within(5)? != null, joined.said)
  let left = drill.wifi(["forget", HOSTILE])?
  let after = drill.reached_within(3, false)?
  guest.expect("forget", left.code == 0 and after != null and f"ssid={drill.hex(HOSTILE)}" not in CONFIG.read_text()? and key_of(drill.hex(drill.NAME))? != "", f"{left.said.trim()} The access point was out of reach {after ?? -1} ms later, and the other network stays saved.")
  let again = drill.wifi(["forget", HOSTILE])?
  guest.expect("forget-twice", again.code == 1 and "no such network is saved" in again.said, again.said)

  drill.on_air(drill.hex("Alt"), ["key_mgmt=WPA-PSK", "proto=WPA", "pairwise=CCMP", f"psk=\"{drill.PASSWORD}\""])
  let old = drill.wifi([])?
  let refused = drill.wifi(["join", "Alt"], f"{drill.PASSWORD}\n")?
  guest.expect("old-protection", "not supported" in old.said and refused.code == 1 and "isn't supported" in refused.said, f"{old.said.trim()} {refused.said}")

  drill.on_air(drill.hex("Plaza"), ["key_mgmt=NONE"], OTHER_NET)
  let open = drill.wifi(["join", "Plaza"])?
  guest.expect("open", open.code == 0 and "has no password" in open.said and "Connected to Plaza." in open.said and drill.reaches(OTHER_ACCESS_POINT)?, f"{open.said.trim()} It has other addresses, and {OTHER_ACCESS_POINT} answers.")
  let _ = drill.wifi(["forget", "Plaza"])?
}

proc first(session: desk.Session) {
  let compositor = desk.compositor()?
  let keyboard = input.open_device("QEMU Virtio Keyboard")?
  let air = drill.start_air()?
  guest.unlock(session, keyboard)
  wrong_and_right()
  comes_back()
  strangers()
  drill.from_launcher(session, keyboard)
  drill.changes_over()
  guest.expect("session", desk.compositor()? == compositor and ! guest.is_locked(session)?, "the compositor never restarted")
  air.cancel()
  RESTARTED.write("")
  fs.sync()
}

proc second(session: desk.Session) {
  let compositor = desk.compositor()?
  let air = drill.start_air()?
  drill.on_air(drill.hex(drill.NAME), drill.protected(drill.TYPED)?)
  let took = drill.reached_within(90)?
  guest.expect("restart-rejoin", took != null, f"without anyone acting, {took ?? -1} ms after the access point was there")
  let left = drill.wifi(["forget", drill.NAME])?
  let after = drill.reached_within(3, false)?
  guest.expect("restart-forget", left.code == 0 and after != null and "psk=" not in CONFIG.read_text()?, f"{left.said.trim()} Out of reach after {after ?? -1} ms, and no key is left.")
  guest.unlock(session, input.open_device("QEMU Virtio Keyboard")?)
  # The privilege drill changes the policy and password on this disk.
  drill.attacked()
  guest.expect("restart-session", desk.compositor()? == compositor and ! guest.is_locked(session)?, "the compositor never restarted")
  air.cancel()
}

proc main() [fs, process, env, net, time, io, error] {
  let session = desk.session()?
  desk.wait_file(session.socket, "the desktop did not start", 90)
  if "LAPUTA_DRILL_START=1" in p"/proc/cmdline".read_text()?.words() {
    guest.finish(drill.desktop_start(session))
    return
  }
  time.sleep(5s)
  guest.finish(if RESTARTED.exists()? { second(session) } else { first(session) })
}
main()
