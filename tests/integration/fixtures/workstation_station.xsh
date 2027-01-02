#!/usr/bin/xsh
##! The drill of the native Wi-Fi station inside a guest of the experimental profile, as root: tests/integration/workstation_wifi.xsh --hostapd starts it, and after a restart it goes on with the second part.
##! Two access points send the same network, each from a simulated radio of its own, and share one address range. The desktop user joins with the wifi command, loses either access point, the cable and the session's lock, and stays connected.
use drill-guest as guest
use lib.nl80211 as nl
use qemu-workstation-input as input
use qemu-workstation-proof as desk
use wifi-guest as drill

const DATABASE = p"/var/lib/laputa-station/networks"
const SERVICE = "/usr/lib/laputa-station/system/wifi_service.xsh"
const RESTARTED = p"/var/lib/laputa-drill-restarted"
const LINK = p"/sys/class/net/wlan0"
const HWSIM_NEW_RADIO = 4
const HWSIM_DEL_RADIO = 5
const HWSIM_RADIO_ID = 10
const HWSIM_PERM_ADDR = 22
const LEASE = "192.0.2.100"
const REPLACED = ["wpa_supplicant", "wpa_cli", "wpa_passphrase"]
const UNPROTECTED_DEAUTHENTICATE = 70
const REFUSED = "station unavailable or request refused"
const WPA3 = "Laputa WPA3"
const WPA2_PMF = "Laputa WPA2 PMF"
const WPA_MIXED = "Laputa mixed"
# The access point asks for a token in answer to every first commit.
let WPA3_SECURITY = ["wpa=2", "wpa_key_mgmt=SAE", "rsn_pairwise=CCMP", "ieee80211w=2", "sae_pwe=1", "sae_groups=19", "sae_anti_clogging_threshold=0", f"sae_password={drill.PASSWORD}"]
const FIRST = ["wlan1"]
const SECOND = ["wlan2"]
const BOTH = ["wlan1", "wlan2"]

proc station_processes() -> Result[List[Int], Error] {
  [entry.pid for entry in process.list()? if SERVICE in (fp"/proc/{entry.pid}/cmdline".read_bytes() ?? b"").decode_lossy().split("\0")]
}

proc nothing_replaced(name: Str) {
  let files = [f"{entry.path}" for place in [p"/usr", p"/etc", p"/var", p"/opt"] for entry in fs.walk(place, gitignore: false, hidden: true)? if entry.name in REPLACED or entry.name == "wpa_supplicant.conf"]
  let running = [entry.command for entry in process.list()? if entry.command.starts_with("wpa_")]
  guest.expect(name, files.is_empty() and running.is_empty(), f"no wpa_supplicant, wpa_cli or wpa_passphrase among the files and processes {[@files, @running].join(" ")}")
}

proc keeps_address() -> Result[Bool, Error] {
  drill.reaches()? and drill.source_to(drill.ACCESS_POINT)? == LEASE
}

# The fast hostapd rekey runs throughout repeated scans; its log must confirm an
# exchange during the drill, and the original association must remain usable.
proc renewal_during_scans() {
  let log = p"/run/laputa-drill/wlan1.log"
  let before = [line for line in (log.read_text() ?? "").lines() if "group key handshake completed" in line].len()
  for _ in range(8) {
    let listed = drill.wifi([])?
    guest.expect("renewal-scan", listed.code == 0 and keeps_address()?, listed.said)
  }
  let after = [line for line in (log.read_text() ?? "").lines() if "group key handshake completed" in line].len()
  guest.expect("renewal-while-scanning", after > before and keeps_address()?, f"{after - before} completed group key exchanges while issuing scans")
}

# Keep stdin open and empty: the client must say which protection was selected
# before it can receive the password, then terminate it without sending one.
proc choice_before_password(name: Str, protection: Str) {
  let command = process.command_argv(p"/usr/bin/su", ["su", "-p", "laputa", "-s", "/usr/bin/xsh", drill.WIFI, "join", name], p"/home/laputa", {HOME: "/home/laputa", PATH: "/usr/bin:/bin"})
  let child = process.spawn_duplex(command, 60s)?
  defer { child.cancel() }
  let looking = child.read_stdout_line(1024, timeout: 5s)?
  let shown = child.read_stdout_line(1024, timeout: 45s)?
  guest.expect("protection-before-password", looking == b"Looking for networks..." and shown == bytes.from_text(f"Protection: {protection}"), "the chosen protection was shown before a password was supplied")
}

proc joins(name: Str, security: List[Str], protection = "WPA2") {
  drill.on_air(drill.hex(name), security)
  let seen = drill.wifi([])?
  guest.expect("list", seen.code == 0 and protection in seen.said and name in seen.said, seen.said)
  let before = DATABASE.read_bytes() ?? b""
  choice_before_password(name, protection)
  let refused = drill.wifi(["join", name], f"{drill.WRONG}\n")?
  guest.expect("join-wrong-password", refused.code == 1 and REFUSED in refused.said and (DATABASE.read_bytes() ?? b"") == before and ! drill.reaches()?, refused.said)
  let joined = drill.join_watched(name, drill.PASSWORD)?
  guest.expect("join", joined.code == 0 and f"Connected to {name}." in joined.said and "no address yet" not in joined.said and f"Protection: {protection}" in joined.said, joined.said)
  guest.expect("dhcp", drill.reached_within(5)? != null and keeps_address()?, f"the lease {LEASE}, and {drill.ACCESS_POINT} answers")
  let lines = drill.routes()?
  guest.expect("routes", "metric 600" in lines, lines)
  let listed = drill.wifi([])?
  guest.expect("list-connected", [line for line in listed.said.lines() if "connected" in line and line.ends_with(name)].len() == 1, listed.said)
}

# Forget NAME, whose password must be in the store before and nowhere after. The same search finds it before, so it can fail.
proc forgets(check: Str, name: Str, password: Str) {
  let secrets = drill.stored_forms(password, name)?
  let before = drill.found_in_files(secrets)?
  let left = drill.wifi(["forget", name])?
  let after = drill.reached_within(5, false)?
  let places = drill.found_in_files(secrets)?
  guest.expect(check, left.code == 0 and after != null and before == [f"{DATABASE}"] and places.is_empty(), f"{left.said.trim()} Out of reach after {after ?? -1} ms. The key was in {before.join(" ")} and is now in {if places.is_empty() { "no file" } else { places.join(" ") }}.")
}

proc keeps_secrets() {
  let held = DATABASE.metadata()?
  let folder = DATABASE.parent().metadata()?
  guest.expect("key", held.uid == 0 and held.mode % 4096 == 0o600 and folder.uid == 0 and folder.mode % 4096 == 0o700, f"mode {held.mode % 4096} in {folder.mode % 4096}, owner {held.uid}")
  let reading = guest.as_user(["/usr/lib/xsh/core/cat", f"{DATABASE}"])?
  guest.expect("key-unreadable", reading.code != 0 and "ermission denied" in reading.said, reading.said)
  let secrets = [@drill.stored_forms(drill.PASSWORD, drill.NAME)?, @drill.stored_forms(drill.WRONG, drill.NAME)?]
  let places = drill.found_in_files(secrets)?
  guest.expect("secrets-not-in-files", places == [f"{DATABASE}"], f"a password or its key is in {places.join(" ")} only")
}

# The network of NAME comes from the first access point.
proc roams(label: Str, name: Str, security: List[Str]) {
  for step in [{alone: SECOND, to: "second"}, {alone: FIRST, to: "first"}] {
    drill.on_air(drill.hex(name), security, radios: BOTH)
    time.sleep(1s)
    guest.expect(f"{label}-both", keeps_address()?, "another access point with the name of the network changes nothing")
    let started = time.monotonic()?
    drill.on_air(drill.hex(name), security, radios: step.alone)
    let took = drill.reached_within(60)?
    guest.expect(f"{label}-roam-{step.to}", took != null and keeps_address()?, f"with the address it had, {(time.monotonic()? - started) / 1000000} ms after the other access point was told to stop")
  }
}

proc comes_back() {
  drill.on_air("", [])
  guest.expect("off", drill.reached_within(20, false)? != null, "both access points are off")
  time.sleep(20s)
  let gone = drill.wifi([])?
  guest.expect("off-listed", rx"absent +saved +Café Laputa".matches(gone.said), gone.said)
  drill.on_air(drill.hex(drill.NAME), drill.protected(drill.PASSWORD)?)
  let took = drill.reached_within(90)?
  guest.expect("rejoin", took != null, f"without anyone acting, {took ?? -1} ms after an access point came back")

  let old = station_processes()?
  guest.expect("one-daemon", old.len() == 1, f"{old.len()} station")
  process.kill(old[0], signal: "KILL")
  time.sleep(1s)
  let back = drill.reached_within(60)?
  let now = station_processes()?
  guest.expect("daemon-restarted", back != null and now.len() == 1 and now != old, f"{back ?? -1} ms after it was killed")
}

proc interface_index() -> Result[Int, Error] {
  (LINK / "ifindex").read_text()?.trim() as Int
}

proc simulator(command: Int, attrs: List[Bytes]) {
  let family = linux.genl_family_id("MAC80211_HWSIM")?
  let client = {...nl.connect()?, family: family}
  # A new radio is acknowledged with its number, which reads as an error. The caller looks for the interface.
  let _ = nl.request(client, command, attrs)
  nl.disconnect(client)
}

proc associated_with(client: nl.Client, interface: nl.Interface) -> Result[Bytes, Error] {
  for message in nl.request(client, nl.CMD.get_scan, [nl.attr_u32(nl.ATTRS.ifindex, interface.index)?], dump: true)? {
    let attrs = nl.parse_attrs(nl.pick(message.attrs, 47) ?? b"", 0)
    if nl.pick_uint(attrs, 9) == 1 { return nl.pick(attrs, 1) ?? b"" }
  }
  Ok(b"")
}

# A separate simulated monitor radio sends clear deauthentication frames. The kernel reports each one that it drops, so
# a frame that never arrived can't pass. The BSSID shows that the station didn't leave and join again.
proc forged_deauthentication() {
  let client = nl.connect()?
  defer nl.disconnect(client)
  guard let interface = nl.find_interface(client, "wlan0")? else { fail "no station interface" }
  let selected_peer = associated_with(client, interface)?
  guard selected_peer.len() == 6 else { fail "no associated access point" }
  let dropped = nl.connect()?
  defer nl.disconnect(dropped)
  guard let group = nl.multicast_groups(dropped)?.get("mlme") else { fail "no station events" }
  nl.subscribe(dropped, group)
  guard let local = nl.parse_mac((LINK / "address").read_text()?.trim()) else { fail "no station address" }
  let address = b"\x02\x00\x00\x00\x05\x00"
  simulator(HWSIM_NEW_RADIO, [nl.attr(HWSIM_PERM_ADDR, address)?])
  let names = [entry.name for entry in fs.children(p"/sys/class/net")? if nl.parse_mac(((entry.path / "address").read_text() ?? "").trim()) == address]
  guard names.len() == 1 else { fail "no separate monitor radio" }
  let name = names[0]
  guard let monitor = nl.find_interface(client, name)? else { fail "no monitor interface" }
  let _ = nl.request(client, nl.CMD.set_interface, [nl.attr_u32(nl.ATTRS.ifindex, monitor.index)?, nl.attr_u32(nl.ATTRS.iftype, 6)?])?
  linux.link_up(name)?
  defer { let _ = process.run(process.command_argv(p"/usr/bin/ip", ["ip", "link", "set", name, "down"], stdout: p"/dev/null", stderr: p"/dev/null")) }
  let _ = nl.request(client, nl.CMD.set_wiphy, [nl.attr_u32(nl.ATTRS.ifindex, monitor.index)?, nl.attr_u32(nl.ATTRS.freq, 2412)?, nl.attr_u32(nl.ATTRS.width, nl.WIDTHS.noht)?, nl.attr_u32(nl.ATTRS.center1, 2412)?])?
  let c = linux.net_constants()
  let fd = linux.socket(c.AF_PACKET, c.SOCK_RAW, 768)?
  defer unix.close_fd(fd)
  let socket_address = bytes.concat([bytes.pack_le(c.AF_PACKET, 2)?, b"\x00\x03", bytes.pack_le(monitor.index, 4)?, bytes.zero(12)?])
  linux.bind(fd, socket_address)
  let packet = bytes.concat([b"\x00\x00\x08\x00\x00\x00\x00\x00", b"\xc0\x00\x00\x00", local, selected_peer, selected_peer, b"\x00\x00\x07\x00"])
  for _ in range(10) {
    guard linux.sendto(fd, packet)? == packet.len() else { fail "monitor did not transmit" }
    time.sleep(100ms)
    var reported = false
    while ! unix.poll_fds([{fd: dropped.fd, events: ["readable"]}], 0ms)?.is_empty() {
      let event = nl.receive_event(dropped)?
      if event != null and event.cmd == UNPROTECTED_DEAUTHENTICATE { reported = true }
    }
    guest.expect("wpa2-pmf-forged-deauth", reported and associated_with(client, interface)? == selected_peer and keeps_address()?, f"the kernel {if reported { "dropped" } else { "did not report" }} a clear deauthentication, and the link stayed")
  }
}

# The radio switch goes off and on, and then the adapter is unplugged and plugged in again: a new interface with the same hardware address.
proc adapter_returns() {
  let switches = [entry.path / "soft" for entry in fs.children(LINK / "phy80211")? if entry.name.starts_with("rfkill")]
  guest.expect("one-radio-switch", switches.len() == 1, f"{switches.len()} radio switches")
  switches[0].write("1")
  let off = drill.reached_within(20, false)?
  time.sleep(3s)
  switches[0].write("0")
  let on = drill.reached_within(60)?
  guest.expect("radio-switch", off != null and on != null and keeps_address()?, f"connected {on ?? -1} ms after the switch was on again")

  let old = interface_index()?
  guard let address = nl.parse_mac((LINK / "address").read_text()?.trim()) else { fail "no address" }
  simulator(HWSIM_DEL_RADIO, [nl.attr_u32(HWSIM_RADIO_ID, 0)?])
  time.sleep(3s)
  let gone = ! LINK.exists()?
  simulator(HWSIM_NEW_RADIO, [nl.attr(HWSIM_PERM_ADDR, address)?])
  let back = drill.reached_within(90)?
  guest.expect("adapter-replugged", gone and back != null and interface_index()? != old and keeps_address()?, f"connected {back ?? -1} ms after the adapter was there again")
}

# The network was chosen from a list that said WPA3. Only a WPA2 access point with its name and password is left,
# and nothing is saved: the station must not start a handshake that would let the twin test guesses.
proc wpa2_twin_for_wpa3() {
  let before = DATABASE.read_bytes() ?? b""
  drill.on_air(drill.hex(WPA3), drill.protected(drill.PASSWORD)?)
  let request = bytes.from_text(json.encode({request: "join", ssid: drill.hex(WPA3), protection: "wpa3", password: drill.PASSWORD})?)
  let result = run.capture --text /usr/bin/xsh /usr/lib/laputa/wifi-root.xsh < $request
  let heard = p"/run/laputa-drill/wlan1.log".read_text() ?? ""
  guest.expect("wpa3-refuses-wpa2-twin", ! result.status.ok and result.stdout == "" and result.stderr.trim() == f"wifi: {REFUSED}" and (DATABASE.read_bytes() ?? b"") == before and ! drill.reaches()? and ": associated" not in heard, result.stderr)
  # The same request with the protection that is on the air joins, so the refusal above is about the protection.
  let honest = bytes.from_text(json.encode({request: "join", ssid: drill.hex(WPA3), protection: "wpa2", password: drill.PASSWORD})?)
  let joined = run.capture --text /usr/bin/xsh /usr/lib/laputa/wifi-root.xsh < $honest
  guest.expect("wpa2-twin-by-choice", joined.status.ok and ": associated" in (p"/run/laputa-drill/wlan1.log".read_text() ?? ""), joined.stderr)
  forgets("twin-forget", WPA3, drill.PASSWORD)
}

proc open_twin() {
  let mine = DATABASE.read_bytes()?
  drill.on_air(drill.hex(drill.NAME), [])
  time.sleep(10s)
  let twin = drill.wifi(["join", drill.NAME])?
  guest.expect("open-twin", twin.code == 1 and DATABASE.read_bytes()? == mine and ! drill.reaches()?, twin.said)
}

# The access points change while the session is locked, and nobody is there to act.
proc locks(session: desk.Session, keyboard: Int) {
  let security = drill.protected(drill.TYPED)?
  drill.on_air(drill.hex(drill.NAME), security)
  guest.expect("lock-before", drill.reached_within(60)? != null, "connected before the lock")
  desk.act(session.socket, ["lock"])
  time.sleep(20s)
  guest.expect("lock-keeps", guest.is_locked(session)? and keeps_address()?, "connected 20 s after the session was locked")
  drill.on_air(drill.hex(drill.NAME), security, radios: SECOND)
  let took = drill.reached_within(60)?
  guest.expect("lock-recovers", guest.is_locked(session)? and took != null and keeps_address()?, f"the other access point took over {took ?? -1} ms after it was alone, with the session still locked")
  guest.unlock(session, keyboard)
  let listed = drill.wifi([])?
  guest.expect("unlock-keeps", keeps_address()? and rx"connected +Café Laputa".matches(listed.said), listed.said)
}

proc first(session: desk.Session) {
  let compositor = desk.compositor()?
  let keyboard = input.open_device("QEMU Virtio Keyboard")?
  let air = drill.start_air(["wlan2", "wlan1"])?
  nothing_replaced("nothing-replaced")
  guest.unlock(session, keyboard)
  let nothing = drill.wifi(["list"])?
  guest.expect("nothing-in-range", nothing.code == 0 and "No network is in range" in nothing.said, nothing.said)

  joins(WPA3, WPA3_SECURITY, "WPA3")
  roams("wpa3", WPA3, WPA3_SECURITY)
  forgets("forget", WPA3, drill.PASSWORD)
  wpa2_twin_for_wpa3()

  let protected_wpa2 = ["wpa=2", "wpa_key_mgmt=WPA-PSK-SHA256", "rsn_pairwise=CCMP", "ieee80211w=2", f"wpa_passphrase={drill.PASSWORD}"]
  joins(WPA2_PMF, protected_wpa2)
  forged_deauthentication()
  roams("wpa2-pmf", WPA2_PMF, protected_wpa2)
  forgets("wpa2-pmf-forget", WPA2_PMF, drill.PASSWORD)
  let mixed = ["wpa=2", "wpa_key_mgmt=WPA-PSK SAE", "rsn_pairwise=CCMP", "ieee80211w=1", "sae_pwe=1", "sae_groups=19", f"wpa_passphrase={drill.PASSWORD}", f"sae_password={drill.PASSWORD}"]
  joins(WPA_MIXED, mixed, "WPA3")
  roams("mixed", WPA_MIXED, mixed)
  forgets("mixed-forget", WPA_MIXED, drill.PASSWORD)

  let security = [@drill.protected(drill.PASSWORD)?, "wpa_group_rekey=2", "logger_stdout=-1", "logger_stdout_level=2"]
  joins(drill.NAME, security)
  keeps_secrets()
  renewal_during_scans()
  roams("wpa2", drill.NAME, security)
  comes_back()
  adapter_returns()
  open_twin()
  drill.from_launcher(session, keyboard)
  locks(session, keyboard)
  drill.changes_over()
  nothing_replaced("still-nothing-replaced")
  guest.expect("session", desk.compositor()? == compositor and ! guest.is_locked(session)?, "the compositor never restarted")
  air.cancel()
  RESTARTED.write("")
  fs.sync()
}

proc second(session: desk.Session) {
  let compositor = desk.compositor()?
  let air = drill.start_air(["wlan2", "wlan1"])?
  drill.on_air(drill.hex(drill.NAME), drill.protected(drill.TYPED)?, radios: BOTH)
  let took = drill.reached_within(90)?
  guest.expect("restart-rejoin", took != null, f"without anyone acting, {took ?? -1} ms after the access points were there")
  forgets("restart-forget", drill.NAME, drill.TYPED)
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
