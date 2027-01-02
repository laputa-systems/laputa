##! Single-owner experimental station. Only current() and scan() return public data.
use lib.nl80211 as nl
use system.wifi_name as names
use system.wifi_rsn as rsn
use system.wifi_sae as sae
use system.wifi_saved as saved
use system.wifi_station as station

const REMEMBERED_FAILURES = 64
# Events are the primary signal; this bounds recovery from a lost notification.
const ASSOCIATION_CHECK_NS = 10000000000

## An exact protected offer with signal in dBm.
export type Offer = {network: saved.Network, candidate: rsn.ProtectedCandidate, signal: Int}

## Private session state. Never log the controller or a command result.
export enum Session { Psk(rsn.Session), Sae(sae.Session) }
## A session is bound to the selected BSSID until teardown.
export type Link = {offer: Offer, session: Session, next_check: Int}
## One service owns all sockets and serializes commands and ticks. AVOID holds the access points which failed since the last join.
export type Controller = {client: nl.Client, events: nl.Client, interface: nl.Interface, directory: Path, link: Link?, avoid: List[Bytes], retry: Int}
## Replace the previous controller even on a rejected operation.
export type Outcome = {controller: Controller, ok: Bool}

## A scan can fail after advancing the link's replay state. Always retain the controller.
export type Scan = {controller: Controller, offers: List[Offer]?}

## Open the station on an already enabled interface.
export proc open(interface: Str, directory: Path) [process, net, error] -> Result[Controller, Error] {
  var ready = false
  let client = nl.connect()?
  defer { if ! ready { nl.disconnect(client) } }
  let events = nl.connect()?
  defer { if ! ready { nl.disconnect(events) } }
  let groups = nl.multicast_groups(events)?
  for name in ["scan", "mlme"] {
    guard let group = groups.get(name) else { fail "missing station events" }
    nl.subscribe(events, group)
  }
  let device = nl.find_interface(client, interface)?
  guard device != null else { fail "missing station interface" }
  ready = true
  Controller(client:, events:, interface: device, directory:, link: null, avoid: [], retry: 0)
}

## Keep the interface up while there is no link. The kernel takes it down for a radio switch or a driver reset and leaves it down.
## Fails when the interface is gone or has been replaced, as after a replug. The service then ends, and its supervisor starts it for the new one.
export proc attend(controller: Controller) [fs, net, process, error] {
  return when controller.link != null
  let interface = controller.interface
  guard fp"/sys/class/net/{interface.name}/ifindex".read_text()?.trim() as Int == interface.index else { fail "the station interface was replaced" }
  # A radio switch that is off refuses this until a later turn.
  let _ = linux.link_up(interface.name)
}

pure owner(session: Session) -> nl.Client {
  match session {
    Psk(link) => link.owner
    Sae(link) => link.owner
  }
}

## Release the last returned controller once, including on shutdown.
export proc close(controller: Controller) [process, error] {
  let link = controller.link
  if link != null { nl.disconnect(owner(link.session)) }
  nl.disconnect(controller.events)
  nl.disconnect(controller.client)
}

## Last authenticated association, or none while reconnecting.
export pure current(controller: Controller) -> Offer? {
  let link = controller.link
  if link != null { link.offer } else { null }
}

## Extract a name first, then require full candidate validation including suite and freshness.
export pure offer(message: nl.Message) -> Offer? {
  let named = station.element(message, 0)
  return null when named == null or names.name_of(named[2..].hex()) == null
  let ssid = named[2..]
  let mbm = nl.pick(nl.parse_attrs(nl.pick(message.attrs, 47) ?? b"", 0), 7)
  var signal = -128
  if mbm != null and mbm.len() == 4 {
    let value = nl.uint(mbm)
    if value >= 4294954496 { signal = (value - 4294967296) / 100 }
  }
  let secure = sae.candidate(message, ssid)
  if secure != null { return Offer(network: saved.Network(ssid, .Sae), candidate: secure, signal:) }
  let shared = rsn.candidate(message, ssid)
  return null when shared == null
  Offer(network: saved.Network(ssid, .Psk), candidate: shared, signal:)
}

## Only report networks the driver can authenticate. Keep the link alive during the scan.
## A separate subscription lets renewal consume MLME events without stealing scan completion.
export proc scan(controller: Controller) [fs, process, env, net, time, error] -> Result[Scan, Error] {
  var c = controller
  var messages: List[nl.Message] = []
  if c.link == null {
    guard let results = station.scan_results(c.client, c.events, c.interface) else { return Scan(c, null) }
    messages = results
  } else {
    guard let events = nl.connect() else { return Scan(c, null) }
    defer { nl.disconnect(events) }
    guard let groups = nl.multicast_groups(events) else { return Scan(c, null) }
    guard let group = groups.get("scan") else { return Scan(c, null) }
    if nl.subscribe(events, group) is Err(_) { return Scan(c, null) }
    let request = nl.ScanRequest(ssids: [], freqs: [], elements: b"", duration: null, mandatory: false, flags: nl.SCAN_FLAGS.flush, passive: false)
    if nl.request(c.client, nl.CMD.trigger_scan, nl.scan_attrs(c.interface.index, request)?) is Err(_) { return Scan(c, null) }
    let deadline = time.monotonic()? + 30000000000
    var complete = false
    while time.monotonic()? < deadline {
      if c.link != null { c = tick(c, time.monotonic()? + 100000000)?.controller }
      let pause = if c.link == null { 100ms } else { 0ms }
      continue when unix.poll_fds([{fd: events.fd, events: ["readable"]}], pause)?.is_empty()
      guard let event = nl.receive_event(events) else { return Scan(c, null) }
      continue when event == null or nl.pick_uint(event.attrs, nl.ATTRS.ifindex) != c.interface.index
      return Scan(c, null) when event.cmd == nl.CMD.scan_aborted
      if event.cmd == nl.CMD.new_scan_results {
        complete = true
        break
      }
    }
    return Scan(c, null) unless complete
    guard let results = nl.request(c.client, nl.CMD.get_scan, [nl.attr_u32(nl.ATTRS.ifindex, c.interface.index)?], dump: true) else { return Scan(c, null) }
    messages = results
  }
  let offers: List[Offer] = collect {
    for message in messages {
      let found = offer(message)
      yield found when found != null
    }
  }
  Scan(c, offers)
}

## Prefer an AP which has not failed yet. Never relax the saved suite.
export pure select(offers: List[Offer], network: saved.Network, avoid: List[Bytes]) -> Offer? {
  var best: Offer? = null
  for item in offers {
    continue unless item.network == network
    if best == null { best = item } else {
      let prior = best.candidate.network.bssid in avoid
      let failed = item.candidate.network.bssid in avoid
      if (prior and ! failed) or (prior == failed and item.signal > best.signal) { best = item }
    }
  }
  best
}

# A retry goes to the networks of which no access point failed, then to those with one left to try, then starts over.
proc plan_for(c: Controller, request: saved.Request, offers: List[Offer]) -> Result[saved.Plan, Error] {
  if request == .Restart and c.retry != 0 {
    let failed = [item.network for item in offers if item.candidate.network.bssid in c.avoid]
    let waiting = [item.network for item in offers if item.candidate.network.bssid not in c.avoid]
    for turn in [[network for network in waiting if network not in failed], waiting] {
      if let Ok(plan) = saved.prepare(c.directory, request, turn) { return plan }
    }
  }
  saved.prepare(c.directory, request, [item.network for item in offers])
}

pure with_failure(avoid: List[Bytes], bssid: Bytes) -> List[Bytes] {
  if bssid in avoid or avoid.len() >= REMEMBERED_FAILURES { [bssid] } else { [@avoid, bssid] }
}

proc authenticate(c: Controller, target: Offer, secret: Bytes) -> Result[Session, Error] {
  match target.network.security {
    saved.Psk => .Psk(rsn.join(c.client, c.interface, target.candidate, secret)?)
    saved.Sae => .Sae(sae.join(c.client, c.interface, target.candidate, secret)?)
  }
}

proc stop(c: Controller) {
  let link = c.link
  return when link == null
  let socket = owner(link.session)
  defer { nl.disconnect(socket) }
  return unless station.associated(c.client, c.interface, link.offer.candidate.network.bssid)
  station.leave(socket, c.events, c.interface, link.offer.candidate.network)
}

## Resolve before disturbing the old session. Never commit an unconfirmed credential.
export proc command(controller: Controller, request: saved.Request) [fs, process, env, net, time, error] -> Result[Outcome, Error] {
  var c = controller
  var offers: List[Offer] = []
  if ! (request is saved.Forget(_)) {
    let scanned = scan(c)?
    c = scanned.controller
    guard scanned.offers != null else { return Outcome(c, false) }
    offers = scanned.offers
  }
  let unchanged = Outcome(c, false)
  guard let plan = plan_for(c, request, offers) else { return unchanged }
  let idle = {...c, link: null, retry: 0}
  match plan.action {
    saved.Remove(network) => {
      let active = current(c)
      if active != null and active.network == network {
        return Outcome(idle, false) when stop(c) is Err(_)
        return Outcome(idle, saved.commit(c.directory, plan) is Ok(_))
      }
      Outcome(c, saved.commit(c.directory, plan) is Ok(_))
    }
    saved.Connect(network, secret) => {
      let target = select(offers, network, c.avoid)
      guard target != null else { return unchanged }
      return Outcome(idle, false) when stop(c) is Err(_)
      let failed = Outcome({...idle, avoid: with_failure(c.avoid, target.candidate.network.bssid)}, false)
      guard let session = authenticate(c, target, secret) else { return failed }
      if saved.commit(c.directory, plan) is Err(_) {
        nl.disconnect(owner(session))
        return failed
      }
      Outcome({...idle, link: Link(target, session, time.monotonic()? + ASSOCIATION_CHECK_NS), avoid: []}, true)
    }
  }
}

proc renew(c: Controller, session: Session, deadline: Int) -> Result[Session, Error] {
  match session {
    Psk(link) => .Psk(rsn.renew(c.client, c.events, link, deadline)?.session)
    Sae(link) => .Sae(sae.renew(c.client, c.events, link, deadline)?.session)
  }
}

## Wait until an absolute monotonic deadline while idle. A started exchange has its own bound.
## A lost owner is retired before the next tick attempts one fresh selection.
export proc tick(controller: Controller, deadline: Int) [fs, process, env, net, time, error] -> Result[Outcome, Error] {
  let c = controller
  let link = c.link
  let now = time.monotonic()?
  if link != null {
    var next_check = link.next_check
    if now >= next_check {
      guard station.associated(c.client, c.interface, link.offer.candidate.network.bssid) else {
        nl.disconnect(owner(link.session))
        return Outcome({...c, link: null, avoid: [link.offer.candidate.network.bssid], retry: 0}, false)
      }
      next_check = now + ASSOCIATION_CHECK_NS
    }
    let wake = if deadline < next_check { deadline } else { next_check }
    guard let session = renew(c, link.session, wake) else {
      nl.disconnect(owner(link.session))
      return Outcome({...c, link: null, avoid: [link.offer.candidate.network.bssid], retry: 0}, false)
    }
    return Outcome({...c, link: Link(link.offer, session, next_check)}, true)
  }
  if now < c.retry {
    let wake = if deadline < c.retry { deadline } else { c.retry }
    if wake > now { time.sleep(time.millis((wake - now + 999999) / 1000000)) }
    return Outcome(c, true)
  }
  guard let known = saved.networks(c.directory) else { return Outcome({...c, retry: now + 5000000000}, false) }
  return Outcome({...c, retry: now + 5000000000}, true) when known.is_empty()
  let result = command(c, .Restart)?
  return result when result.ok
  Outcome({...result.controller, retry: time.monotonic()? + 5000000000}, false)
}
