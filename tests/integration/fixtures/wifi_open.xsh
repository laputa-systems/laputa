##! Association with an open access point. The station that ships joins protected networks only, so this belongs to the drill.
use lib.nl80211 as nl
use wifi_station as station

const CMD_CONNECT = 46
const BSS = 47
const BSS_BSSID = 1
const BSS_FREQUENCY = 2
const BSS_CAPABILITY = 5

## The association did not complete in time.
export error OpenError = AssociationTimeout(message: Str)

pure open_candidate(message: nl.Message, wanted: Bytes) -> station.Candidate? {
  let attrs = nl.parse_attrs(nl.pick(message.attrs, BSS) ?? b"", 0)
  let ssid = station.element(message, 0)
  let bssid = nl.pick(attrs, BSS_BSSID)
  let frequency = nl.pick_uint(attrs, BSS_FREQUENCY)
  return null when ssid == null or ssid[2..] != wanted or station.element(message, 48) != null
  return null when bssid == null or frequency == null or (nl.pick_uint(attrs, BSS_CAPABILITY) ?? 16).bit_and(16) != 0
  station.Candidate(ssid: wanted, bssid:, frequency:)
}

## Scans until completion and returns an open access point with the name WANTED, or null if absent.
export proc scan(client: nl.Client, events: nl.Client, interface: nl.Interface, wanted: Bytes) [process, net, time, error] -> Result[station.Candidate?, Error] {
  for message in station.scan_results(client, events, interface)? {
    let candidate = open_candidate(message, wanted)
    return candidate when candidate != null
  }
  null
}

## Associates with the selected access point. The caller owns the client socket and must close it on failure or cancellation. The separate event socket must already subscribe to the mlme multicast group.
export proc join(client: nl.Client, events: nl.Client, interface: nl.Interface, candidate: station.Candidate) [process, net, time, error] -> Result[Unit, Error] {
  let _ = nl.request(client, CMD_CONNECT, station.connect_attrs(interface.index, candidate)?)?
  let deadline = time.monotonic()? + 30000000000
  while time.monotonic()? < deadline {
    return when station.associated(client, interface, candidate.bssid)
    let ready = unix.poll_fds([{fd: events.fd, events: ["readable"]}], 500ms)?
    if ! ready.is_empty() {
      let _ = nl.receive_event(events)?
    }
  }
  return when station.associated(client, interface, candidate.bssid)
  Err(OpenError.AssociationTimeout("wireless association timed out"))
}
