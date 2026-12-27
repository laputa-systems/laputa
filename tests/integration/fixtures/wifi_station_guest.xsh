use drill-guest as guest
use lib.nl80211 as nl
use wifi_station as station

const AIR = p"/run/laputa-station-air"
const NAME = "Laputa Open"

proc on_air(enabled: Bool) {
  let wanted = fp"{AIR}/wanted"
  let text = if enabled { json.encode({ssid: bytes.from_text(NAME).hex(), security: ["key_mgmt=NONE"], subnet: [192, 0, 2]})? } else { "" }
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
    break when fp"{AIR}/pid".exists()?
    time.sleep(100ms)
  }
  guard fp"{AIR}/pid".exists()? else { fail "access point namespace did not start" }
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

proc join_with_owned_socket(events: nl.Client, interface: nl.Interface, candidate: station.Candidate) [process, net, time, error] -> Result[Unit, Error] {
  let owner = nl.connect()?
  defer { nl.disconnect(owner) }
  station.join(owner, events, interface, candidate)
}

proc wait_for_owner(child: ProcessHandle, marker: Path) [fs, process, time, error] -> Result[Unit, Error] {
  let deadline = time.monotonic()? + 20000000000
  while time.monotonic()? < deadline {
    return when marker.exists()?
    guard process.wait_timeout([child], 10ms)? == null else { fail f"station owner exited before {marker}" }
  }
  fail f"station owner did not reach {marker}"
}

proc cancel_pending(client: nl.Client, interface: nl.Interface, candidate: station.Candidate) [fs, process, net, time, error] -> Result[Unit, Error] {
  let ready = fp"{AIR}/owner-ready"
  let joining = fp"{AIR}/owner-joining"
  let finished = fp"{AIR}/owner-finished"
  let log = fp"{AIR}/owner.log"
  let child = spawn process.command_argv(p"/usr/bin/xsh", ["xsh", "/usr/lib/laputa-drill/station-owner.xsh", f"{ready}", f"{joining}", f"{finished}"], stdout: log, stderr: log)?
  defer { child.cancel(signal: "KILL", kill_after: 0ms) }
  wait_for_owner(child, ready)
  on_air(false)
  process.kill(child.pid, signal: "USR1")
  wait_for_owner(child, joining)
  guard process.wait_timeout([child], 20ms)? == null else { fail "station owner exited before cancellation" }
  guest.expect("open-cancel-pending", ! finished.exists()?, "sending TERM to the unfinished association")
  let cancelled_at = time.monotonic()?
  process.kill(child.pid, signal: "TERM")
  guard let done = process.wait_timeout([child], 10s)? else { fail "station owner did not stop after cancellation" }
  guard ! done.status.ok else { fail "cancelled station owner exited successfully" }
  let elapsed_ms = (time.monotonic()? - cancelled_at) / 1000000
  guest.expect("open-cancel-cleanup", ! station.associated(client, interface, candidate.bssid)?, f"owner stopped {elapsed_ms} ms after TERM while its association call was unfinished")
}

proc exercise() [fs, process, net, time, error] {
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
  let candidate = station.scan(client, events, interface, bytes.from_text(NAME))?
  guard candidate != null else { fail "open access point not found" }
  guest.expect("open-scan", true, f"{nl.mac_text(candidate.bssid)} on {candidate.frequency} MHz")
  station.join(client, events, interface, candidate)
  run p"/usr/bin/ip" "addr" "add" "192.0.2.2/24" "dev" "wlan0"
  guest.expect("open-associated", station.associated(client, interface, candidate.bssid)? and reaches_ap()?, "associated and reached the access point")
  station.leave(client, events, interface, candidate)
  guest.expect("open-disconnected", ! station.associated(client, interface, candidate.bssid)? and ! reaches_ap()?, "association and reachability ended")
  let again = station.scan(client, events, interface, bytes.from_text(NAME))?
  guard again != null else { fail "open access point not found after disconnect" }
  station.join(client, events, interface, again)
  guest.expect("open-rejoined", station.associated(client, interface, again.bssid)? and reaches_ap()?, "associated again and reached the access point")
  on_air(false)
  station.wait_disconnected(client, events, interface, again.bssid)
  guest.expect("open-lost", ! station.associated(client, interface, again.bssid)?, "association ended after the access point stopped")
  on_air(true)
  let returned = station.scan(client, events, interface, bytes.from_text(NAME))?
  guard returned != null else { fail "open access point not found after restart" }
  station.join(client, events, interface, returned)
  guest.expect("open-returned", station.associated(client, interface, returned.bssid)? and reaches_ap()?, "rejoined the restarted access point and reached it")
  station.leave(client, events, interface, returned)
  let unavailable = station.scan(client, events, interface, bytes.from_text(NAME))?
  guard unavailable != null else { fail "open access point not found before timeout test" }
  on_air(false)
  let timed_out = try { join_with_owned_socket(events, interface, unavailable)? }
  match timed_out {
    Err(station.StationError.AssociationTimeout {..}) => { guest.expect("open-timeout-cleanup", ! station.associated(client, interface, unavailable.bssid)?, "association ended when the timed-out owner closed") }
    Err(failure) => { return Err(failure) }
    Ok(_) => { fail "association unexpectedly succeeded after the access point stopped" }
  }
  on_air(true)
  let after_timeout = station.scan(client, events, interface, bytes.from_text(NAME))?
  guard after_timeout != null else { fail "open access point not found after timeout" }
  station.join(client, events, interface, after_timeout)
  guest.expect("open-after-timeout", reaches_ap()?, "associated and reached the access point after owner socket cleanup")
  station.leave(client, events, interface, after_timeout)
  let closing = station.scan(client, events, interface, bytes.from_text(NAME))?
  guard closing != null else { fail "open access point not found before owner close test" }
  join_with_owned_socket(events, interface, closing)
  station.wait_disconnected(client, events, interface, closing.bssid)
  guest.expect("open-owner-close", ! station.associated(client, interface, closing.bssid)?, "association ended when its owner socket closed")
  cancel_pending(client, interface, closing)
  on_air(true)
  let retry_events = nl.connect()?
  defer { nl.disconnect(retry_events) }
  nl.subscribe(retry_events, scan_group)
  nl.subscribe(retry_events, mlme_group)
  let after_cancel = station.scan(client, retry_events, interface, bytes.from_text(NAME))?
  guard after_cancel != null else { fail "open access point not found after cancellation" }
  station.join(client, retry_events, interface, after_cancel)
  guest.expect("open-after-cancel", reaches_ap()?, "a fresh owner associated after cancellation")
  station.leave(client, retry_events, interface, after_cancel)
}

guest.finish(exercise())
