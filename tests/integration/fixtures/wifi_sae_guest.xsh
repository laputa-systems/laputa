use drill-guest as guest
use lib.nl80211 as nl
use system.wifi_station as station
use system.wifi_sae as sae

const AIR = p"/run/laputa-station-air"
const NAME = "Laputa SAE"
const PASSWORD = "simulated network"

proc enable() {
  let security = ["wpa=2", "wpa_key_mgmt=SAE", "rsn_pairwise=CCMP", "ieee80211w=2", "sae_pwe=1", "sae_groups=19", f"sae_password={PASSWORD}"]
  let text = json.encode({ssid: bytes.from_text(NAME).hex(), security, subnet: [192, 0, 2]})?
  fp"{AIR}/wanted".write_atomic(text)
  for _ in range(200) {
    return when (fp"{AIR}/started".read_text() ?? "-") == text
    time.sleep(100ms)
  }
  fail "SAE reference AP did not start"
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

proc protected_port(client: nl.Client, interface: nl.Interface, ap: Bytes) [process, error] -> Result[Bool, Error] {
  let response = nl.request(client, nl.CMD.get_station, [nl.attr_u32(nl.ATTRS.ifindex, interface.index)?, nl.attr(nl.ATTRS.mac, ap)?])?
  guard response.len() == 1 and nl.pick(response[0].attrs, nl.ATTRS.mac) == ap else { fail "missing station record" }
  let info = nl.pick(response[0].attrs, 21)
  guard info != null else { fail "missing station info" }
  let flags = nl.pick(nl.parse_attrs(info, 0), 17)
  guard flags != null and flags.len() == 8 else { fail "missing station flags" }
  let authorized_mfp = 18
  nl.uint(flags[..4]).bit_and(authorized_mfp) == authorized_mfp and nl.uint(flags[4..]).bit_and(authorized_mfp) == authorized_mfp
}

proc exercise() [fs, process, net, time, env, error] {
  let stop = run.capture --text p"/usr/bin/xinit" "stop" "wpa_supplicant"
  guard stop.status.ok else { fail f"could not stop production supplicant: {stop.stderr}" }
  run p"/usr/bin/ip" "link" "set" "dev" "wlan0" "up"
  let air = start_air()?
  defer { air.cancel() }
  enable()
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
  let selected = sae.scan(client, events, interface, ssid)?
  guard selected != null else { fail "SAE AP missing" }
  guest.expect("sae-scan", true, "SAE-only with mandatory PMF and H2E")
  let owner = sae.join(client, interface, selected, bytes.from_text(PASSWORD))?
  defer { nl.disconnect(owner) }
  guest.expect("sae-pmf", protected_port(client, interface, selected.network.bssid)?, "kernel reports authorization and management frame protection")
  run p"/usr/bin/ip" "addr" "add" "192.0.2.2/24" "dev" "wlan0"
  guest.expect("sae-authorized", station.associated(client, interface, selected.network.bssid)? and reaches_ap()?, "reached the reference AP after SAE and key installation")
  station.leave(owner, events, interface, selected.network)
  guest.expect("sae-left", ! reaches_ap()?, "link closed")
}

guest.finish(exercise())
