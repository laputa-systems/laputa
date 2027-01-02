use drill-guest as guest
use lib.nl80211 as nl
use system.wifi_controller as ctl
use system.wifi_saved as saved

const AIR = p"/run/laputa-station-air"
const STORE = p"/run/laputa-fixture-store"
const PASSWORD = "simulated network"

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

proc first_join(network: saved.Network) {
  var c = ctl.open("wlan0", STORE)?
  defer { ctl.close(c) }
  let result = ctl.command(c, .Join(network, bytes.from_text(PASSWORD)))?
  c = result.controller
  guest.expect("controller-join", result.ok and reaches_ap()?, "explicit protected join reached AP")
}

type Installed = {pairwise: Bytes, group: Bytes}

pure installed(c: ctl.Controller) -> Result[Installed, Error] {
  let link = c.link
  guard link != null else { fail "missing live session" }
  match link.session {
    ctl.Psk(session) => {
      let {state: {installed_tk: pairwise, installed_gtk: group, ..}, ..} = session
      guard pairwise != null and group != null else { fail "missing confirmed PSK keys" }
      Installed(pairwise:, group:)
    }
    ctl.Sae(session) => {
      let keys = session.state.installed
      guard keys != null else { fail "missing confirmed SAE keys" }
      Installed(pairwise: keys.ptk.tk, group: keys.gtk)
    }
  }
}

proc rejoin(network: saved.Network) {
  var c = ctl.open("wlan0", STORE)?
  defer { ctl.close(c) }
  let resumed = ctl.tick(c, time.monotonic()?)?
  c = resumed.controller
  let active = ctl.current(c)
  guard active != null and active.network == network else { fail "missing saved association" }
  guest.expect("controller-restart", resumed.ok and reaches_ap()?, "fresh controller restored saved link")
  let original = installed(c)?
  let end = time.monotonic()? + 20000000000
  while time.monotonic()? < end {
    let result = ctl.tick(c, end)?
    c = result.controller
    guard result.ok else { fail "session lost during renewal" }
    let keys = installed(c)?
    break when ! crypto.constant_time_equal(original.pairwise, keys.pairwise) and ! crypto.constant_time_equal(original.group, keys.group)
  }
  let fresh = installed(c)?
  let renewed = ! crypto.constant_time_equal(original.pairwise, fresh.pairwise) and ! crypto.constant_time_equal(original.group, fresh.group)
  guest.expect("controller-live", renewed and reaches_ap()?, "pairwise and group keys changed and data reached the AP")
  on_air(network, false)
  let loss = time.monotonic()? + 15000000000
  while ctl.current(c) != null and time.monotonic()? < loss {
    c = ctl.tick(c, loss)?.controller
  }
  guest.expect("controller-loss", ctl.current(c) == null and ! reaches_ap()?, "loss retired the active link")
  on_air(network, true, alternate: network.security == .Sae)
  let recovered = ctl.tick(c, time.monotonic()?)?
  c = recovered.controller
  let next = ctl.current(c)
  guard next != null and next.network == network and recovered.ok else { fail "reconnect failed" }
  if network.security == .Sae {
    guest.expect("controller-roam", next.candidate.network.bssid != active.candidate.network.bssid, "changed BSSID under the same protected profile")
  }
  guest.expect("controller-reconnected", reaches_ap()?, "saved link recovered after AP loss")
  let forgotten = ctl.command(c, .Forget(network))?
  c = forgotten.controller
  c = ctl.tick(c, time.monotonic()?)?.controller
  guest.expect("controller-forget", forgotten.ok and ctl.current(c) == null and ! reaches_ap()? and saved.networks(STORE)?.is_empty() and saved.prepare(STORE, .Restart, [network]) is Err(saved.SavedError.Unavailable), "no saved key or active link after forget")
  on_air(network, false)
}

proc exercise() {
  run p"/usr/bin/xinit" "stop" "wpa_supplicant"
  run p"/usr/bin/ip" "link" "set" "dev" "wlan0" "up"
  run p"/usr/bin/ip" "addr" "add" "192.0.2.2/24" "dev" "wlan0"
  STORE.mkdir()
  STORE.chmod(0o700)
  let air = start_air()?
  defer { air.cancel() }
  for network in [saved.Network(b"Laputa PSK", .Psk), saved.Network(b"Laputa SAE", .Sae)] {
    on_air(network, true)
    first_join(network)
    time.sleep(500ms)
    rejoin(network)
  }
}

guest.finish(exercise())
