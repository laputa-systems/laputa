##! Translate the Workstation wifi root protocol without exposing private diagnostics.
use system.wifi_controller as ctl
use system.wifi_name as names
use system.wifi_saved as store

type Wire = {request: Str, ssid: Str?, password: Str?, protection: Str?}

## Only a join carries a credential. Never render this request.
export enum Request { Look, Join(store.Network, Bytes?), Forget(Bytes) }
## Public access point summary in the original wifi command format.
export type Network = {ssid: Str, signal: Int, protection: Str}
## Public response to a look request.
export type Overview = {networks: List[Network], saved: List[Str], connected: Str}
## Only these categories cross the private command boundary.
export error ControlError = Invalid | Ambiguous | Unavailable | Timeout | Oversize

pure parse(raw: Bytes) -> Result[Request, Error] {
  let wire = json.decode(raw as Str)?.require_exact(Wire)?
  return .Look when wire.request == "look" and wire.ssid == null and wire.password == null and wire.protection == null
  guard let name = names.name_of(wire.ssid ?? "") else { return Err(ControlError.Invalid()) }
  let ssid = bytes.from_text(name)
  return .Forget(ssid) when wire.request == "forget" and wire.password == null and wire.protection == null
  guard wire.request == "join" else { return Err(ControlError.Invalid()) }
  let protection: store.Security = match wire.protection {
    "wpa2" => store.Psk
    "wpa3" => store.Sae
    else => { return Err(ControlError.Invalid()) }
  }
  (.Join(store.Network(ssid, protection), if wire.password == null { null } else { bytes.from_text(wire.password) }))
}

## Replace decoder errors which can contain the input.
export pure decode(raw: Bytes) -> Result[Request, Error] {
  guard raw.len() <= 512 else { return Err(ControlError.Oversize()) }
  guard let result = parse(raw) else { return Err(ControlError.Invalid()) }
  result
}

## Several BSSs can share one suite. A legacy request cannot choose between suites.
export pure resolve(ssid: Bytes, options: List[store.Network]) -> Result[store.Network, Error] {
  var chosen: store.Network? = null
  for option in options {
    continue unless option.ssid == ssid
    guard chosen == null or chosen == option else { return Err(ControlError.Ambiguous()) }
    chosen = option
  }
  guard chosen != null else { return Err(ControlError.Unavailable()) }
  chosen
}

## Resolve again before a join, without replacing the protection the user chose.
export pure confirm(requested: store.Network, options: List[store.Network]) -> Result[store.Network, Error] {
  let observed = resolve(requested.ssid, options)?
  guard observed == requested else { return Err(ControlError.Unavailable()) }
  requested
}

## Collapse BSSs and exclude ambiguous or mismatched security from joinable rows.
export pure overview(offers: List[ctl.Offer], known: List[store.Network], current: ctl.Offer?) -> Overview {
  var seen: Set[Str] = set.empty()
  let networks: List[Network] = collect {
    for item in offers {
      let raw = item.network.ssid
      let ssid = raw.hex()
      continue when ssid in seen
      seen = seen.add(ssid)
      var strength = item.signal
      var supported = true
      for other in offers {
        continue unless other.network.ssid == raw
        if other.network != item.network { supported = false }
        if other.signal > strength { strength = other.signal }
      }
      if known |> any { .ssid == raw and .security != item.network.security } { supported = false }
      let protection = if ! supported { "other" } else if item.network.security == .Psk { "wpa2" } else { "wpa3" }
      yield Network(ssid:, signal: strength, protection:)
    }
  }
  Overview(networks:, saved: [item.ssid.hex() for item in known], connected: if current == null { "" } else { current.network.ssid.hex() })
}

## A client must finish the request with a write half-close before the deadline.
export proc receive(fd: Int, deadline: Int) [process, net, time, error] -> Result[Request, Error] {
  var data = b""
  while data.len() <= 512 {
    let left = deadline - time.monotonic()?
    guard left > 0 and ! unix.poll_fds([{fd, events: ["readable"]}], time.millis((left + 999999) / 1000000))?.is_empty() else { return Err(ControlError.Timeout()) }
    let part = unix.read_fd(fd, 513 - data.len())?
    return decode(data) when part.is_empty()
    data = bytes.concat([data, part])
  }
  Err(ControlError.Oversize())
}
