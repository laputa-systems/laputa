use drill-guest as guest
use lib.nl80211 as nl
use system.wifi_saved as saved

const AIR = p"/run/laputa-station-air"
const PASSWORD = "simulated network"
const XSH = p"/usr/lib/laputa-drill/xsh"
const SERVICE = p"/usr/lib/laputa-drill/system/wifi_service.xsh"
const CONTROL = p"/usr/lib/laputa-drill/system/wifi_control.xsh"
const SOCKET = p"/run/laputa-station/control"
const DATABASE = p"/var/lib/laputa-station/networks"
const LOG = p"/run/service.log"

proc on_air(network: saved.Network, enabled: Bool, alternate = false) {
  let suite = match network.security {
    saved.Psk => ["wpa_key_mgmt=WPA-PSK", f"wpa_passphrase={PASSWORD}"]
    saved.Sae => ["wpa_key_mgmt=SAE", "ieee80211w=2", "sae_pwe=1", "sae_groups=19", f"sae_password={PASSWORD}"]
  }
  var security = ["wpa=2", "rsn_pairwise=CCMP", "wpa_group_rekey=4", "wpa_ptk_rekey=7", @suite]
  if alternate { security += ["bssid=02:00:00:00:01:22"] }
  let text = if enabled { json.encode({ssid: network.ssid.hex(), security, subnet: [192, 0, 2]})? } else { "" }
  fp"{AIR}/wanted".write_atomic(text)
  for _ in range(200) {
    return when (fp"{AIR}/started".read_text() ?? "-") == text
    time.sleep(100ms)
  }
  fail "reference AP did not change state"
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

type Row = {ssid: Str, signal: Int, protection: Str}
type Overview = {networks: List[Row], saved: List[Str], connected: Str}

proc ask(request: Str, ssid: Str?, password: Str?, protection: Str? = null) -> Result[Str, Error] {
  let raw = bytes.from_text(json.encode({request, ssid, password, protection})?)
  let result = run.capture --text $XSH $CONTROL < $raw
  guard PASSWORD not in result.stdout and PASSWORD not in result.stderr else { fail "credential appeared in control output" }
  guard result.status.ok else { fail "station rejected control request" }
  result.stdout
}

proc look() -> Result[Overview, Error] {
  json.decode(ask("look", null, null)?)?.require_exact()?
}

proc start() -> Result[ProcessHandle, Error] {
  let child = spawn process.command_argv(XSH, ["xsh", "/usr/lib/laputa-drill/system/wifi_service.xsh"], stdout: LOG, stderr: LOG)?
  var ready = false
  defer { if ! ready { child.cancel() } }
  for _ in range(200) {
    guard process.wait_timeout([child], 50ms)? == null else { fail "station service exited on startup" }
    if let Ok(fd) = unix.connect_stream(SOCKET, 100ms) {
      unix.close_fd(fd)
      ready = true
      return child
    }
  }
  fail "station did not listen"
}

proc stop(child: ProcessHandle, signal: Str) {
  process.kill(child.pid, signal:)
  guard let result = process.wait_timeout([child], 15s)? else { fail "station did not exit" }
  guard result.status.ok == (signal == "TERM") else { fail "unexpected station exit" }
  guard PASSWORD not in LOG.read_text()? else { fail "credential in station log" }
}

proc require_data() {
  for _ in range(25) {
    return when reaches_ap()
    time.sleep(200ms)
  }
  fail "no data after association"
}

proc exercise() {
  run p"/usr/bin/xinit" "stop" "wpa_supplicant"
  run p"/usr/bin/ip" "addr" "add" "192.0.2.2/24" "dev" "wlan0"
  let air = start_air()?
  defer { air.cancel() }
  guard ! DATABASE.exists() else { fail "expected fresh isolated store" }
  for network in [saved.Network(b"Laputa PSK", .Psk), saved.Network(b"Laputa SAE", .Sae)] {
    let ssid = network.ssid.hex()
    on_air(network, true)
    let child = start()?
    defer { child.cancel() }
    let duplicate = run.capture --text $XSH $SERVICE
    guard ! duplicate.status.ok else { fail "second daemon acquired the station" }
    let seen = look()?
    let protection = if network.security == .Psk { "wpa2" } else { "wpa3" }
    guest.expect("service-look", seen.networks |> any { .ssid == ssid and .protection == protection }, "overview identifies the protected network")
    let malformed = bytes.from_text(json.encode({request: "invalid", ssid, password: PASSWORD})?)
    let refused = run.capture --text $XSH $CONTROL < $malformed
    guest.expect("service-refusal", ! refused.status.ok and refused.stdout == "" and refused.stderr.trim() == "wifi: station unavailable or request refused", "malformed request failed without private input")
    guard ask("join", ssid, PASSWORD, protection)? == "" else { fail "join reply was not empty" }
    require_data()
    let active = look()?
    guest.expect("service-join", active.connected == ssid and active.saved == [ssid], "joined and saved with the root client")
    guest.expect("service-private", fs.stat(SOCKET.parent())?.mode % 4096 == 0o700 and fs.stat(SOCKET)?.mode % 4096 == 0o600 and fs.stat(DATABASE.parent())?.mode % 4096 == 0o700 and fs.stat(DATABASE)?.mode % 4096 == 0o600, "private runtime and persistent state")
    stop(child, "KILL")
    let fresh = start()?
    defer { fresh.cancel() }
    require_data()
    guest.expect("service-restart", look()?.connected == ssid, "stale socket replaced and saved profile restored")
    time.sleep(9s)
    guest.expect("service-live", reaches_ap()?, "service maintained data during key renewal")
    on_air(network, false)
    guest.expect("service-loss", ! reaches_ap()?, "AP loss ended data")
    on_air(network, true, alternate: network.security == .Sae)
    require_data()
    guest.expect("service-reconnect", look()?.connected == ssid, "reconnected after AP loss")
    guard ask("forget", ssid, null)? == "" else { fail "forget reply was not empty" }
    let after = look()?
    guest.expect("service-forget", after.saved.is_empty() and after.connected == "" and ! reaches_ap()?, "removed key and retired link")
    stop(fresh, "TERM")
    guard ! SOCKET.exists() else { fail "socket survived orderly shutdown" }
    let before = DATABASE.read_bytes()?
    DATABASE.parent().chmod(0o755)
    let unsafe = run.capture --text $XSH $SERVICE
    DATABASE.parent().chmod(0o700)
    guest.expect("service-directory", ! unsafe.status.ok and before == DATABASE.read_bytes()?, "unsafe store refused without modification")
    on_air(network, false)
  }
}

guest.finish(exercise())
