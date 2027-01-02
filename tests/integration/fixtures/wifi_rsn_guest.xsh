use drill-guest as guest
use lib.nl80211 as nl
use system.wifi_rsn as rsn
use system.wifi_station as station
use system.wifi_wpa_keys as keys

const AIR = p"/run/laputa-station-air"
const NAME = "Laputa Protected"

const PASSPHRASE = "simulated network"

proc on_air(enabled: Bool) {
  let wanted = fp"{AIR}/wanted"
  let security = if p"/usr/lib/laputa-drill/hostapd".exists() {
    ["wpa=2", "wpa_key_mgmt=WPA-PSK", "rsn_pairwise=CCMP", f"wpa_passphrase={PASSPHRASE}", "wpa_group_rekey=7", "wpa_ptk_rekey=11"]
  } else {
    ["key_mgmt=WPA-PSK", "proto=RSN", "pairwise=CCMP", f"psk=\"{PASSPHRASE}\""]
  }
  let text = if enabled { json.encode({ssid: bytes.from_text(NAME).hex(), security, subnet: [192, 0, 2]})? } else { "" }
  wanted.write_atomic(text)
  for _ in range(200) {
    return when (fp"{AIR}/started".read_text() ?? "-") == text
    time.sleep(100ms)
  }
  fail f"access point did not follow: {fp"{AIR}/air.log".read_text() ?? ""}"
}

proc start_air() -> Result[ProcessHandle, Error] {
  AIR.mkdir()
  let log = fp"{AIR}/air.log"
  let program = spawn process.command_argv(p"/usr/bin/unshare", ["unshare", "-n", "-m", "/usr/bin/xsh", "/usr/lib/laputa-drill/ap.xsh", f"{AIR}/wanted", f"{AIR}/started"], stdout: log, stderr: log)?
  var handed_off = false
  defer { if ! handed_off { program.cancel() } }
  for _ in range(200) {
    break when fp"{AIR}/pid".exists()
    time.sleep(100ms)
  }
  guard fp"{AIR}/pid".exists() else { fail "access point namespace did not start" }
  let control = nl.connect()?
  defer { nl.disconnect(control) }
  let radio = nl.find_interface(control, "wlan1")?
  guard radio != null else { fail "second simulated radio missing" }
  let _ = nl.request(control, 49, [nl.attr_u32(nl.ATTRS.wiphy, radio.phy)?, nl.attr_u32(82, fp"{AIR}/pid".read_text()? as Int)?])?
  handed_off = true
  program
}

proc reaches_ap() -> Result[Bool, Error] {
  process.run(process.command_argv(p"/usr/lib/xsh/core/ping", ["ping", "-c", "1", "-W", "1", "192.0.2.1"], stdout: p"/dev/null", stderr: p"/dev/null"))?.ok
}

proc find_ap(client: nl.Client, events: nl.Client, interface: nl.Interface, wanted: Bytes) -> Result[rsn.ProtectedCandidate?, Error] {
  for message in station.scan_results(client, events, interface)? {
    let selected = rsn.candidate(message, wanted)
    return selected when selected != null
  }
  null
}

proc exercise() [fs, process, net, time, env, error] {
  let stop = run.capture --text p"/usr/bin/xinit" "stop" "wpa_supplicant"
  guard stop.status.ok else { fail f"could not stop production supplicant: {stop.stderr}" }
  run p"/usr/bin/ip" "link" "set" "dev" "wlan0" "up"
  let air = start_air()?
  defer { air.cancel() }
  on_air(true)
  let client = nl.connect()?
  defer { nl.disconnect(client) }
  let events = nl.connect()?
  defer { nl.disconnect(events) }
  let groups = nl.multicast_groups(events)?
  guard let scan_group = groups.get("scan") else { fail "scan multicast group missing" }
  nl.subscribe(events, scan_group)
  guard let mlme_group = groups.get("mlme") else { fail "mlme multicast group missing" }
  nl.subscribe(events, mlme_group)
  let interface = nl.find_interface(client, "wlan0")?
  guard interface != null else { fail "station radio missing" }
  let ssid = bytes.from_text(NAME)
  let pmk = keys.passphrase_pmk(bytes.from_text(PASSPHRASE), ssid)?
  let selected = find_ap(client, events, interface, ssid)?
  guard selected != null else { fail "protected access point not found" }
  let candidate = selected.network
  guest.expect("rsn-scan", true, f"{nl.mac_text(candidate.bssid)} on {candidate.frequency} MHz")
  let link = rsn.join(client, interface, selected, pmk)?
  defer { nl.disconnect(link.owner) }
  run p"/usr/bin/ip" "addr" "add" "192.0.2.2/24" "dev" "wlan0"
  guest.expect("rsn-associated", station.associated(client, interface, candidate.bssid)? and reaches_ap()?, "authorized and reached the access point")
  if p"/usr/lib/laputa-drill/hostapd".exists() {
    exercise_renewal(client, events, link)
  }
  station.leave(link.owner, events, interface, candidate)
  guest.expect("rsn-disconnected", ! station.associated(client, interface, candidate.bssid)? and ! reaches_ap()?, "association and reachability ended")
  let missing = find_ap(client, events, interface, ssid)?
  guard missing != null else { fail "protected access point not found before shutdown" }
  on_air(false)
  match rsn.join(client, interface, missing, pmk) {
    Err(rsn.RsnError.HandshakeTimeout {..}) => {
      guest.expect("rsn-timeout", ! station.associated(client, interface, missing.network.bssid)? and ! reaches_ap()?, "no link or data after owner cleanup")
    }
    Err(problem) => { return Err(problem) }
    Ok(unexpected) => {
      nl.disconnect(unexpected.owner)
      fail "joined an unavailable access point"
    }
  }
  on_air(true)
  let returned = find_ap(client, events, interface, ssid)?
  guard returned != null else { fail "protected access point not found after restart" }
  confirm_rejoin(client, interface, returned, pmk)
  station.wait_disconnected(client, events, interface, returned.network.bssid)
  guest.expect("rsn-owner-close", ! reaches_ap()?, "closing the new owner ended data access")
  if p"/usr/lib/laputa-drill/hostapd".exists() {
    let ready = find_ap(client, events, interface, ssid)?
    guard ready != null else { fail "protected access point not found before loss test" }
    confirm_loss(client, events, interface, ready, pmk)
    on_air(true)
    let recovered = find_ap(client, events, interface, ssid)?
    guard recovered != null else { fail "protected access point not found after loss" }
    confirm_rejoin(client, interface, recovered, pmk)
  }
}

proc confirm_loss(client: nl.Client, events: nl.Client, interface: nl.Interface, selected: rsn.ProtectedCandidate, pmk: Bytes) {
  let link = rsn.join(client, interface, selected, pmk)?
  defer { nl.disconnect(link.owner) }
  let idle = rsn.renew(client, events, link, time.monotonic()?)?
  guest.expect("rsn-idle", idle.change == .Idle and reaches_ap()?, "an idle deadline preserved the link")
  on_air(false)
  match rsn.renew(client, events, idle.session, time.monotonic()? + 15000000000) {
    Err(rsn.RsnError.AssociationLost {..}) => {
      guest.expect("rsn-loss", ! station.associated(client, interface, selected.network.bssid)? and ! reaches_ap()?, "lost link ended renewal and data access")
    }
    Err(problem) => { return Err(problem) }
    Ok(_) => { fail "link survived loss of the access point" }
  }
}

proc confirm_rejoin(client: nl.Client, interface: nl.Interface, selected: rsn.ProtectedCandidate, pmk: Bytes) {
  let next = rsn.join(client, interface, selected, pmk)?
  defer { nl.disconnect(next.owner) }
  guest.expect("rsn-rejoined", reaches_ap()?, "a fresh owner reached the restarted access point")
}

proc broadcast_reply() -> Result[Bool, Error] {
  let numbers = linux.net_constants()
  let fd = linux.socket(numbers.AF_INET, numbers.SOCK_DGRAM)?
  defer { unix.close_fd(fd) }
  linux.setsockopt_bytes(fd, numbers.SOL_SOCKET, numbers.SO_BINDTODEVICE, b"wlan0\x00")
  linux.bind(fd, {family: "inet", address: "0.0.0.0", port: 46568, scope_id: 0})
  let challenge = random.secure_bytes(16)?
  let _ = linux.sendto(fd, challenge, {family: "inet", address: "192.0.2.1", port: 46567, scope_id: 0})?
  let ready = unix.poll_fds([{fd, events: ["readable"]}], 2s)?
  return false when ready.is_empty()
  let reply = linux.recvfrom(fd, 32)?
  reply.address.address == "192.0.2.1" and reply.address.port == 46567 and reply.data == challenge
}

proc exercise_renewal(client: nl.Client, events: nl.Client, initial: rsn.Session) {
  var link = initial
  var pairwise = false
  var multicast = false
  let deadline = time.monotonic()? + 30000000000
  while time.monotonic()? < deadline and (! pairwise or ! multicast) {
    let renewal = rsn.renew(client, events, link, deadline)?
    link = renewal.session
    match renewal.change {
      rsn.Pairwise => {
        guest.expect("rsn-pairwise", reaches_ap()?, "data reached the AP after pairwise key renewal")
        pairwise = true
      }
      rsn.GroupKey => {
        guest.expect("rsn-group", broadcast_reply()? and reaches_ap()?, "received the AP's broadcast and ping reply after group key renewal")
        multicast = true
      }
      rsn.Idle => { break }
    }
  }
  guard multicast and pairwise else { fail "incomplete WPA2 renewal" }
}

guest.finish(exercise())
