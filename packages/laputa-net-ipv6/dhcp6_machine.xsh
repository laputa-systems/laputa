##! The stateful DHCPv6 client as a pure state machine (RFC 8415 section 18.2).
##! `dhcp6_step` maps a client, one event, the current time and fresh random
##! numbers to the next client and the effects to carry out. The module holds no
##! clock, socket or file: time is integer milliseconds of a clock that keeps
##! counting through suspend, and null as an instant means never.
use dhcp6_wire as wire

## How long the client waits before it asks again after a conflict, a refusal or
## a server with nothing to give, in milliseconds.
export const DHCP6_PAUSE_MS = 10000

## The shortest time between a grant and its first renewal, in milliseconds.
## It bounds the traffic a server can ask for with tiny lifetimes.
export const DHCP6_MIN_RENEW_MS = 5000

## The largest `jitter`; half of it is no jitter at all.
export const DHCP6_JITTER_MAX = 2000

const CONFIRM_WINDOW_MS = 10000
const MAX_DELAY_MS = 1000
const TOP_PREFERENCE = 255
const DEFAULT_SOL_MAX_RT = 3600

## The lease a server granted. Instants are absolute.
export type Dhcp6Lease = {
  server: Bytes,
  address: Str,
  preferred_until: Int?,
  valid_until: Int?,
  renew_at: Int?,
  rebind_at: Int?,
  servers: List[Str],
  search: List[Str],
}

## A server and the address it offered or leased.
export type Dhcp6Offer = {server: Bytes, address: Str, preference: Int}

## One message exchange and its retransmission state. `offer` is the best one so
## far while soliciting, and what the exchange is about otherwise.
export type Dhcp6Exchange = {
  kind: wire.Dhcp6Request,
  xid: Int,
  offer: Dhcp6Offer?,
  started: Int?,
  sent: Int,
  timeout_ms: Int,
  next_at: Int,
}

## Where the client is: without a usable link, waiting before it asks again,
## in a message exchange, waiting for duplicate address detection, or holding
## an address it need not act on yet.
export enum Dhcp6Phase { Offline, Paused(Int), Exchanging(Dhcp6Exchange), Checking, Bound }

## The whole client. The lease outlives a lost link and an exchange that
## replaces it, and ends when its valid lifetime does. `sol_max_rt` is in seconds.
export type Dhcp6Client = {identity: wire.Dhcp6Identity?, phase: Dhcp6Phase, lease: Dhcp6Lease?, sol_max_rt: Int}

## What the interface shows for the leased address. `Foreign` means another owner
## already holds it, and `Refused` that the kernel did not take it.
export enum Dhcp6Sighting { Ready, Tentative, Duplicate, Missing, Foreign, Refused }

## What happened. `LinkUp` means the interface can send, and comes again when the
## interface is replaced.
export enum Dhcp6Event {
  LinkUp(wire.Dhcp6Identity),
  LinkDown,
  Tick,
  Received(wire.Dhcp6Message),
  Sighted(Dhcp6Sighting),
}

## One message to encode and send to all servers.
export type Dhcp6Outgoing = {kind: wire.Dhcp6Request, xid: Int, elapsed_ms: Int, server: Bytes?, address: Str?}

## What the caller must do, in order. `Install` adds the leased address or renews
## its lifetimes; `fresh` means the client did not hold that address before, so one
## already on the interface belongs to someone else.
export enum Dhcp6Effect { Transmit(Dhcp6Outgoing), Install(Dhcp6Lease, Bool), Withdraw(Str) }

## Random numbers for one step: a transaction identifier and a jitter from 0 to
## DHCP6_JITTER_MAX.
export type Dhcp6Dice = {xid: Int, jitter: Int}

## One transition.
export type Dhcp6Step = {client: Dhcp6Client, effects: List[Dhcp6Effect]}

type Backoff = {initial_ms: Int, max_ms: Int, attempts: Int?}

## A client that has seen no link yet, with the lease an earlier run left.
export pure dhcp6_client(identity: wire.Dhcp6Identity?, lease: Dhcp6Lease?) -> Dhcp6Client {
  {identity, phase: Offline, lease, sol_max_rt: DEFAULT_SOL_MAX_RT}
}

## The name of the client's phase, as status and log show it.
export pure dhcp6_phase_name(phase: Dhcp6Phase) -> Str {
  match phase {
    Offline => "offline"
    Paused(_) => "paused"
    Checking => "checking"
    Bound => "bound"
    Exchanging(exchange) => match exchange.kind {
      wire.Solicit => "soliciting"
      wire.Request => "requesting"
      wire.Confirm => "confirming"
      wire.Renew => "renewing"
      wire.Rebind => "rebinding"
      wire.Decline => "declining"
    }
  }
}

pure retransmission(client: Dhcp6Client, kind: wire.Dhcp6Request) -> Backoff {
  match kind {
    wire.Solicit => {initial_ms: 1000, max_ms: client.sol_max_rt * 1000, attempts: null}
    wire.Request => {initial_ms: 1000, max_ms: 30000, attempts: 10}
    wire.Confirm => {initial_ms: 1000, max_ms: 4000, attempts: null}
    wire.Renew => {initial_ms: 10000, max_ms: 600000, attempts: null}
    wire.Rebind => {initial_ms: 10000, max_ms: 600000, attempts: null}
    wire.Decline => {initial_ms: 1000, max_ms: 3600000, attempts: 4}
  }
}

pure passed(instant: Int?, now: Int) -> Bool {
  if let at = instant { now >= at } else { false }
}

pure earlier(left: Int?, right: Int?) -> Int? {
  guard let first = left else {
    return right
  }

  guard let second = right else {
    return left
  }

  if first < second { first } else { second }
}

pure quiet(client: Dhcp6Client) -> Dhcp6Step {
  {client, effects: []}
}

pure after(effect: Dhcp6Effect, step: Dhcp6Step) -> Dhcp6Step {
  {...step, effects: [effect, @step.effects]}
}

pure paused(client: Dhcp6Client, now: Int) -> Dhcp6Step {
  quiet({...client, phase: Paused(now + DHCP6_PAUSE_MS)})
}

pure held_offer(client: Dhcp6Client) -> Dhcp6Offer? {
  if let lease = client.lease { {server: lease.server, address: lease.address, preference: 0} } else { null }
}

pure start(
  client: Dhcp6Client,
  kind: wire.Dhcp6Request,
  offer: Dhcp6Offer?,
  now: Int,
  dice: Dhcp6Dice,
) -> Dhcp6Step {
  let delay = if kind == wire.Solicit or kind == wire.Confirm { MAX_DELAY_MS * dice.jitter / DHCP6_JITTER_MAX } else { 0 }
  advance(client, {kind, xid: dice.xid, offer, started: null, sent: 0, timeout_ms: 0, next_at: now + delay}, now, dice)
}

pure solicit(client: Dhcp6Client, now: Int, dice: Dhcp6Dice) -> Dhcp6Step {
  start(client, wire.Solicit, null, now, dice)
}

pure begin(client: Dhcp6Client, now: Int, dice: Dhcp6Dice) -> Dhcp6Step {
  return solicit(client, now, dice) when client.lease == null
  start(client, wire.Confirm, held_offer(client), now, dice)
}

pure install(client: Dhcp6Client, lease: Dhcp6Lease, fresh: Bool) -> Dhcp6Step {
  {client: {...client, phase: Checking, lease}, effects: [Install(lease, fresh)]}
}

pure exchange_end(client: Dhcp6Client, exchange: Dhcp6Exchange) -> Int? {
  if exchange.kind == wire.Renew {
    if let lease = client.lease { return lease.rebind_at }
  }

  if exchange.kind == wire.Confirm {
    if let started = exchange.started { return started + CONFIRM_WINDOW_MS }
  }

  null
}

pure ended(client: Dhcp6Client, exchange: Dhcp6Exchange, now: Int, dice: Dhcp6Dice) -> Dhcp6Step {
  return start(client, wire.Rebind, exchange.offer, now, dice) when exchange.kind == wire.Renew
  if let lease = client.lease { install(client, lease, false) } else { solicit(client, now, dice) }
}

pure next_timeout(exchange: Dhcp6Exchange, rule: Backoff, dice: Dhcp6Dice) -> Int {
  let signed = dice.jitter - DHCP6_JITTER_MAX / 2
  let first_solicit = exchange.kind == wire.Solicit and exchange.sent == 0
  let jitter = if first_solicit { (if signed < 0 { 0 - signed } else { signed }) + 1 } else { signed }
  let wanted = if exchange.sent == 0 {
    rule.initial_ms + rule.initial_ms * jitter / 10000
  } else {
    2 * exchange.timeout_ms + exchange.timeout_ms * jitter / 10000
  }
  if wanted > rule.max_ms { rule.max_ms + rule.max_ms * jitter / 10000 } else { wanted }
}

pure outgoing(client: Dhcp6Client, exchange: Dhcp6Exchange, elapsed_ms: Int) -> Dhcp6Outgoing {
  let message: Dhcp6Outgoing = {kind: exchange.kind, xid: exchange.xid, elapsed_ms, server: null, address: null}
  if exchange.kind == wire.Solicit {
    return if let lease = client.lease { {...message, address: lease.address} } else { message }
  }

  guard let offer = exchange.offer else {
    return message
  }

  return {...message, address: offer.address} when exchange.kind == wire.Confirm or exchange.kind == wire.Rebind
  {...message, server: offer.server, address: offer.address}
}

pure advance(client: Dhcp6Client, exchange: Dhcp6Exchange, now: Int, dice: Dhcp6Dice) -> Dhcp6Step {
  return ended(client, exchange, now, dice) when passed(exchange_end(client, exchange), now)
  return quiet({...client, phase: Exchanging(exchange)}) when now < exchange.next_at
  if exchange.kind == wire.Solicit and exchange.offer != null {
    return start(client, wire.Request, exchange.offer, now, dice)
  }

  let rule = retransmission(client, exchange.kind)
  if let attempts = rule.attempts {
    if exchange.sent >= attempts {
      return paused(client, now) when exchange.kind == wire.Decline
      return solicit(client, now, dice)
    }
  }

  let started = exchange.started ?? now
  let timeout_ms = next_timeout(exchange, rule, dice)
  let sent: Dhcp6Exchange = {
    ...exchange,
    started,
    sent: exchange.sent + 1,
    timeout_ms,
    next_at: now + timeout_ms,
  }
  {
    client: {...client, phase: Exchanging(sent)},
    effects: [Transmit(outgoing(client, exchange, now - started))],
  }
}

pure keeps_asking(phase: Dhcp6Phase) -> Bool {
  match phase {
    Offline => true
    Paused(_) => true
    Exchanging(exchange) => exchange.kind == wire.Solicit or exchange.kind == wire.Request or exchange.kind == wire.Decline
    else => false
  }
}

pure tick(client: Dhcp6Client, now: Int, dice: Dhcp6Dice) -> Dhcp6Step {
  if let lease = client.lease {
    if passed(lease.valid_until, now) {
      let without = {...client, lease: null}
      return after(Withdraw(lease.address), tick(without, now, dice)) when keeps_asking(client.phase)
      return after(Withdraw(lease.address), solicit(without, now, dice))
    }
  }

  match client.phase {
    Offline => quiet(client)
    Checking => quiet(client)
    Paused(resume_at) => if now >= resume_at { begin(client, now, dice) } else { quiet(client) }
    Exchanging(exchange) => advance(client, exchange, now, dice)
    Bound => {
      guard let lease = client.lease else {
        return solicit(client, now, dice)
      }

      return start(client, wire.Rebind, held_offer(client), now, dice) when passed(lease.rebind_at, now)
      return start(client, wire.Renew, held_offer(client), now, dice) when passed(lease.renew_at, now)
      quiet(client)
    }
  }
}

pure instant(now: Int, seconds: Int?) -> Int? {
  if let value = seconds { now + value * 1000 } else { null }
}

pure lease_of(message: wire.Dhcp6Message, association: wire.Dhcp6Association, granted: wire.Dhcp6Granted, now: Int) -> Dhcp6Lease {
  let base = if granted.preferred == 0 { granted.valid } else { granted.preferred }
  let rebind = if association.t2 == 0 {
    if let value = base { now + value * 800 } else { null }
  } else {
    instant(now, association.t2)
  }
  let asked = if association.t1 == 0 {
    if let value = base { now + value * 500 } else { null }
  } else {
    instant(now, association.t1)
  }
  let renew = if passed(asked, now + DHCP6_MIN_RENEW_MS) { now + DHCP6_MIN_RENEW_MS } else { earlier(asked, rebind) }
  {
    server: message.server,
    address: granted.address,
    preferred_until: instant(now, granted.preferred),
    valid_until: instant(now, granted.valid),
    renew_at: renew,
    rebind_at: rebind,
    servers: message.servers,
    search: message.search,
  }
}

pure usable(association: wire.Dhcp6Association, preferred_address: Str?) -> wire.Dhcp6Granted? {
  let live = [granted for granted in association.addresses if granted.valid != 0]
  for granted in live {
    return granted when granted.address == preferred_address
  }

  if let Ok(first) = live.get(0) { first } else { null }
}

pure advertised(client: Dhcp6Client, exchange: Dhcp6Exchange, message: wire.Dhcp6Message, now: Int, dice: Dhcp6Dice) -> Dhcp6Step {
  return quiet(client) when message.kind != wire.Advertise or message.status != wire.DHCP6_SUCCESS
  guard let association = message.association else {
    return quiet(client)
  }

  return quiet(client) when association.status != wire.DHCP6_SUCCESS
  guard let granted = usable(association, null) else {
    return quiet(client)
  }

  let offered: Dhcp6Offer = {server: message.server, address: granted.address, preference: message.preference}
  let best = if let current = exchange.offer {
    if offered.preference > current.preference { offered } else { current }
  } else {
    offered
  }
  return start(client, wire.Request, best, now, dice) when best.preference == TOP_PREFERENCE or exchange.sent > 1
  quiet({...client, phase: Exchanging({...exchange, offer: best})})
}

pure abandon(client: Dhcp6Client, now: Int, dice: Dhcp6Dice) -> Dhcp6Step {
  guard let lease = client.lease else {
    return paused(client, now)
  }

  after(Withdraw(lease.address), solicit({...client, lease: null}, now, dice))
}

pure granted_reply(client: Dhcp6Client, exchange: Dhcp6Exchange, message: wire.Dhcp6Message, now: Int, dice: Dhcp6Dice) -> Dhcp6Step {
  return abandon(client, now, dice) when message.status == wire.DHCP6_NOT_ON_LINK
  return quiet(client) when message.status != wire.DHCP6_SUCCESS and message.status != wire.DHCP6_NO_ADDRESSES
  let requesting = exchange.kind == wire.Request
  guard let association = message.association else {
    return if requesting and message.status == wire.DHCP6_NO_ADDRESSES { paused(client, now) } else { quiet(client) }
  }

  return abandon(client, now, dice) when association.status == wire.DHCP6_NOT_ON_LINK
  if association.status == wire.DHCP6_NO_BINDING and ! requesting {
    guard let held = held_offer(client) else {
      return solicit(client, now, dice)
    }

    return start(client, wire.Request, {...held, server: message.server}, now, dice)
  }

  if association.status != wire.DHCP6_SUCCESS {
    return if requesting { paused(client, now) } else { quiet(client) }
  }

  let held = client.lease
  let held_address = if let lease = held { lease.address } else { null }
  let revoked = ! [granted for granted in association.addresses if granted.address == held_address and granted.valid == 0].is_empty()
  guard let granted = usable(association, held_address) else {
    return abandon(client, now, dice) when revoked
    return if requesting { paused(client, now) } else { quiet(client) }
  }

  let accepted = install(client, lease_of(message, association, granted, now), granted.address != held_address)
  if let lease = held {
    if lease.address != granted.address and (revoked or lease.valid_until == null) {
      return after(Withdraw(lease.address), accepted)
    }
  }

  accepted
}

pure current_exchange(phase: Dhcp6Phase) -> Dhcp6Exchange? {
  match phase {
    Exchanging(exchange) => exchange
    else => null
  }
}

pure received(client: Dhcp6Client, message: wire.Dhcp6Message, now: Int, dice: Dhcp6Dice) -> Dhcp6Step {
  guard let exchange = current_exchange(client.phase) else {
    return quiet(client)
  }

  return quiet(client) when exchange.sent == 0 or message.xid != exchange.xid
  let known = {...client, sol_max_rt: message.sol_max_rt ?? client.sol_max_rt}
  return advertised(known, exchange, message, now, dice) when exchange.kind == wire.Solicit
  return quiet(client) when message.kind != wire.Reply
  let addressed = exchange.kind == wire.Request or exchange.kind == wire.Renew or exchange.kind == wire.Decline
  if let offer = exchange.offer {
    return quiet(client) when addressed and offer.server != message.server
  }

  return paused(known, now) when exchange.kind == wire.Decline
  return granted_reply(known, exchange, message, now, dice) when exchange.kind != wire.Confirm
  return abandon(known, now, dice) when message.status == wire.DHCP6_NOT_ON_LINK
  return ended(known, exchange, now, dice) when message.status == wire.DHCP6_SUCCESS
  quiet(known)
}

pure sighted(client: Dhcp6Client, sighting: Dhcp6Sighting, now: Int, dice: Dhcp6Dice) -> Dhcp6Step {
  guard let lease = client.lease else {
    return quiet(client)
  }

  let lost = sighting == Missing or sighting == Duplicate
  return begin(client, now, dice) when client.phase == Bound and lost
  return quiet(client) when client.phase != Checking or sighting == Tentative
  return quiet({...client, phase: Bound}) when sighting == Ready
  return paused({...client, lease: null}, now) when sighting == Foreign
  return paused(client, now) when sighting == Refused
  after(Withdraw(lease.address), start({...client, lease: null}, wire.Decline, held_offer(client), now, dice))
}

## One transition of the client at `now`. The caller sends `Tick` at least at
## `dhcp6_deadline`.
export pure dhcp6_step(client: Dhcp6Client, event: Dhcp6Event, now: Int, dice: Dhcp6Dice) -> Dhcp6Step {
  match event {
    LinkDown => quiet({...client, phase: Offline})
    Tick => tick(client, now, dice)
    Received(message) => received(client, message, now, dice)
    Sighted(sighting) => sighted(client, sighting, now, dice)
    LinkUp(identity) => {
      let changed = client.identity != null and client.identity != identity
      if changed {
        if let lease = client.lease {
          return after(Withdraw(lease.address), solicit({...client, identity, lease: null}, now, dice))
        }
      }

      begin({...client, identity}, now, dice)
    }
  }
}

## When the client next has something to do without being told, or null.
export pure dhcp6_deadline(client: Dhcp6Client) -> Int? {
  let expiry = if let lease = client.lease { lease.valid_until } else { null }
  match client.phase {
    Offline => expiry
    Checking => expiry
    Paused(resume_at) => earlier(resume_at, expiry)
    Exchanging(exchange) => earlier(earlier(exchange.next_at, exchange_end(client, exchange)), expiry)
    Bound => {
      let action = if let lease = client.lease { earlier(lease.renew_at, lease.rebind_at) } else { null }
      earlier(action, expiry)
    }
  }
}
