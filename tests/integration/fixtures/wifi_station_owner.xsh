use lib.nl80211 as nl
use wifi_station as station

cli main(ready: Path, joining: Path, finished: Path) [fs, process, net, time, error] {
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
  let candidate = station.scan(client, events, interface, bytes.from_text("Laputa Open"))?
  guard candidate != null else { fail "open access point not found" }
  unix.signal_setup(["USR1"])
  ready.write("ready")
  let _ = unix.poll_fds([], 20s)?
  guard "USR1" in unix.take_signals()? else { fail "owner was not released" }
  joining.write("joining")
  station.join(client, events, interface, candidate)
  finished.write("finished")
}
