##! The DHCPv6 client of laputa-net-ipv6 without a network: the message codec, the
##! state machine, the record it keeps for a restart, the address and resolver
##! contribution a lease becomes, and the status line.
use lib.net_state
use lib.nettools
use packages.laputa-net-ipv6.dhcp6-eth0 as dhcp6_service
use packages.laputa-net-ipv6.dhcp6_client as client
use packages.laputa-net-ipv6.dhcp6_machine as machine
use packages.laputa-net-ipv6.dhcp6_wire as wire

const MAC = b"\x02\0\0\0\0\x01"
const SERVER = b"\0\x03\0\x01\x02\0\0\0\0\xfe"
const OTHER_SERVER = b"\0\x03\0\x01\x02\0\0\0\0\xfd"
const LEASED = "2001:db8:6::1000"
const REPLACED = "2001:db8:6::2000"
const DNS = "2001:db8:6::53"
const NOW = 1000000
const EVEN: machine.Dhcp6Dice = {xid: 77, jitter: 1000}
const SOLICIT_XID = 77

pure me() -> wire.Dhcp6Identity {
  {duid: b"\0\x03\0\x01\x02\0\0\0\0\x01", iaid: 1}
}

pure option(code: Int, body: Bytes) -> Result[Bytes, Error] {
  Ok(bytes.concat([bytes.pack_be(code, 2)?, bytes.pack_be(body.len(), 2)?, body]))
}

pure raw_address(text: Str) -> Bytes {
  nettools.ipv6_parse(text) ?? b""
}

pure address_option(text: Str, preferred: Int, valid: Int, inner: Bytes) -> Result[Bytes, Error] {
  option(5, bytes.concat([raw_address(text), bytes.pack_be(preferred, 4)?, bytes.pack_be(valid, 4)?, inner]))
}

pure association_option(iaid: Int, t1: Int, t2: Int, inner: Bytes) -> Result[Bytes, Error] {
  option(3, bytes.concat([bytes.pack_be(iaid, 4)?, bytes.pack_be(t1, 4)?, bytes.pack_be(t2, 4)?, inner]))
}

pure packet(code: Int, options: List[Bytes]) -> Bytes {
  bytes.concat([bytes.from_ints([code, 0, 0, SOLICIT_XID]) ?? b"", bytes.concat(options)])
}

pure envelope() -> Result[List[Bytes], Error] {
  Ok([option(1, me().duid)?, option(2, SERVER)?])
}

pure granting() -> Result[Bytes, Error] {
  association_option(1, 100, 160, address_option(LEASED, 200, 300, b"")?)
}

proc decoded(options: List[Bytes]) [error] -> Result[wire.Dhcp6Message, Error] {
  wire.dhcp6_decode(packet(7, [@envelope()?, @options]), me())
}

test test_identity_is_a_link_layer_duid_from_the_hardware_address [error] {
  let identity = wire.dhcp6_identity(MAC)?
  assert identity == me()
  assert wire.dhcp6_identity(b"\x02\0") is Err(_)
}

test test_requests_carry_what_the_message_type_requires [error] {
  let solicit = wire.dhcp6_encode(wire.Solicit, 77, me(), 0, null, null)?
  assert solicit == bytes.concat(
    [
      bytes.from_ints([1, 0, 0, 77])?,
      option(1, me().duid)?,
      option(8, bytes.zero(2)?)?,
      option(3, bytes.concat([bytes.pack_be(1, 4)?, bytes.zero(8)?]))?,
      option(6, bytes.from_ints([0, 23, 0, 24, 0, 82])?)?,
    ],
  )
  let request = wire.dhcp6_encode(wire.Request, 77, me(), 1230, SERVER, LEASED)?
  assert request == bytes.concat(
    [
      bytes.from_ints([3, 0, 0, 77])?,
      option(1, me().duid)?,
      option(2, SERVER)?,
      option(8, bytes.from_ints([0, 123])?)?,
      option(
        3,
        bytes.concat([bytes.pack_be(1, 4)?, bytes.zero(8)?, option(5, bytes.concat([raw_address(LEASED), bytes.zero(8)?]))?]),
      )?,
      option(6, bytes.from_ints([0, 23, 0, 24, 0, 82])?)?,
    ],
  )
  let decline = wire.dhcp6_encode(wire.Decline, 1, me(), 100000000, SERVER, LEASED)?
  assert decline.byte_at(0) == 9
  assert bytes.unpack_be(decline, 2, decline.len() - 46)? == 65535, "elapsed time saturates"
  assert wire.dhcp6_encode(wire.Confirm, 1, me(), 0, null, "not an address") is Err(_)
}

test test_a_reply_decodes_into_the_lease_it_grants [error] {
  let message = decoded(
    [
      granting()?,
      option(23, bytes.concat([raw_address(DNS), raw_address("fe80::1"), raw_address("2001:db8:6::54")]))?,
      option(24, b"\x04test\x06laputa\0")?,
      option(82, bytes.pack_be(120, 4)?)?,
      option(999, b"unknown")?,
    ],
  )?
  let addresses: List[wire.Dhcp6Granted] = [{address: LEASED, preferred: 200, valid: 300}]
  let association: wire.Dhcp6Association? = {
    status: 0,
    t1: 100,
    t2: 160,
    addresses,
  }
  let expected: wire.Dhcp6Message = {
    kind: wire.Reply,
    xid: 77,
    server: SERVER,
    status: wire.DHCP6_SUCCESS,
    preference: 0,
    sol_max_rt: 120,
    association,
    servers: [DNS, "2001:db8:6::54"],
    search: ["test.laputa"],
  }
  assert message == expected
  let advertise = wire.dhcp6_decode(packet(2, [@envelope()?, option(7, b"\xff")?]), me())?
  assert advertise.kind == wire.Advertise and advertise.preference == 255 and advertise.association == null
}

test test_every_truncation_is_an_error_or_a_shorter_message [error] {
  let whole = packet(7, [@envelope()?, granting()?, option(23, raw_address(DNS))?])
  let envelope_end = 4 + bytes.concat(envelope()?).len()
  for length in range(whole.len()) {
    let outcome = wire.dhcp6_decode(whole[0..length], me())
    let boundary = length == envelope_end or length == whole.len() - 20
    assert outcome is Ok(_) == boundary, f"{length} bytes"
  }
}

test test_malformed_messages_are_errors [error] {
  let client_id = option(1, me().duid)?
  let server_id = option(2, SERVER)?
  let cases: List[List[Bytes]] = [
    [server_id],
    [client_id],
    [option(1, OTHER_SERVER)?, server_id],
    [client_id, option(2, b"\0")?],
    [client_id, option(2, bytes.zero(131)?)?],
    [client_id, client_id, server_id],
    [client_id, server_id, server_id],
    [client_id, server_id, option(13, b"\0")?],
    [client_id, server_id, option(7, b"\0\0")?],
    [client_id, server_id, option(82, b"\0")?],
    [client_id, server_id, option(3, bytes.zero(11)?)?],
    [client_id, server_id, granting()?, granting()?],
    [client_id, server_id, association_option(1, 0, 0, option(5, bytes.zero(23)?)?)?],
    [client_id, server_id, association_option(1, 0, 0, b"\0\x05\0\xff")?],
    [client_id, server_id, association_option(1, 0, 0, address_option(LEASED, 1, 2, b"\0\x0d\0")?)?],
    [client_id, server_id, option(23, b"")?, option(23, b"")?],
    [client_id, server_id, @[option(999, b"")? for _ in range(wire.DHCP6_MAX_OPTIONS)]],
  ]
  for index in range(cases.len()) {
    assert wire.dhcp6_decode(packet(7, cases[index]), me()) is Err(_), f"case {index}"
  }

  for code in [0, 1, 3, 10, 12, 13, 255] {
    assert wire.dhcp6_decode(packet(code, envelope()?), me()) is Err(_), f"type {code}"
  }

  assert wire.dhcp6_decode(b"", me()) is Err(_)
  let oversized = option(999, bytes.zero(wire.DHCP6_MAX_MESSAGE)?)?
  assert wire.dhcp6_decode(packet(7, [@envelope()?, oversized]), me()) is Err(_)
}

test test_unusable_grants_are_left_out_and_the_rest_stands [error] {
  let infinite = 4294967295
  let refused = option(13, bytes.from_ints([0, 2])?)?
  let inner = bytes.concat(
    [
      address_option("fe80::1", 200, 300, b"")?,
      address_option("ff02::1", 200, 300, b"")?,
      address_option("::1", 200, 300, b"")?,
      address_option("::", 200, 300, b"")?,
      address_option("::ffff:192.0.2.1", 200, 300, b"")?,
      address_option("2001:db8:6::3", 301, 300, b"")?,
      address_option("2001:db8:6::4", infinite, 300, b"")?,
      address_option("2001:db8:6::5", 200, 300, refused)?,
      address_option("fd00::6", 0, 300, b"")?,
      address_option(LEASED, infinite, infinite, b"")?,
    ],
  )
  let message = decoded([association_option(2, 1, 2, b"")?, association_option(1, 0, infinite, inner)?])?
  let left: List[wire.Dhcp6Granted] = [
    {address: "fd00::6", preferred: 0, valid: 300},
    {address: LEASED, preferred: null, valid: null},
  ]
  let expected: wire.Dhcp6Association? = {
    status: 0,
    t1: 0,
    t2: null,
    addresses: left,
  }
  assert message.association == expected
  assert decoded([association_option(1, 161, 160, address_option(LEASED, 200, 300, b"")?)?])?.association == null
  let odd = decoded([option(23, bytes.zero(17)?)?, option(24, b"\x05ab")?, option(82, bytes.pack_be(59, 4)?)?])?
  assert odd.servers.is_empty() and odd.search.is_empty() and odd.sol_max_rt == null
}

pure grant(address: Str, t1: Int?, t2: Int?, preferred: Int?, valid: Int?) -> wire.Dhcp6Message {
  {
    kind: wire.Reply,
    xid: SOLICIT_XID,
    server: SERVER,
    status: 0,
    preference: 0,
    sol_max_rt: null,
    association: {status: 0, t1, t2, addresses: [{address, preferred, valid}]},
    servers: [DNS],
    search: ["test.laputa"],
  }
}

pure usual() -> wire.Dhcp6Message {
  grant(LEASED, 100, 160, 200, 300)
}

pure answered(status: Int, association_status: Int?) -> wire.Dhcp6Message {
  let association: wire.Dhcp6Association? = if let code = association_status {
    {status: code, t1: 0, t2: 0, addresses: []}
  } else {
    null
  }
  {...usual(), status, association}
}

pure step(known: machine.Dhcp6Client, event: machine.Dhcp6Event, now: Int) -> machine.Dhcp6Step {
  machine.dhcp6_step(known, event, now, EVEN)
}

pure phase(done: machine.Dhcp6Step) -> Str {
  machine.dhcp6_phase_name(done.client.phase)
}

pure sent_message(done: machine.Dhcp6Step) -> machine.Dhcp6Outgoing? {
  for effect in done.effects {
    if let machine.Transmit(message) = effect { return message }
  }

  null
}

pure installed_lease(done: machine.Dhcp6Step) -> machine.Dhcp6Lease? {
  for effect in done.effects {
    if let machine.Install(lease, _) = effect { return lease }
  }

  null
}

pure withdrawn(done: machine.Dhcp6Step) -> List[Str] {
  collect {
    for effect in done.effects {
      if let machine.Withdraw(address) = effect { yield address }
    }
  }
}

pure soliciting() -> machine.Dhcp6Client {
  let linked = step(machine.dhcp6_client(null, null), machine.LinkUp(me()), NOW)
  step(linked.client, machine.Tick, NOW + 500).client
}

pure requesting() -> machine.Dhcp6Client {
  let offer = {...usual(), kind: wire.Advertise, preference: 255}
  step(soliciting(), machine.Received(offer), NOW + 600).client
}

pure bound() -> machine.Dhcp6Client {
  let checking = step(requesting(), machine.Received(usual()), NOW).client
  step(checking, machine.Sighted(machine.Ready), NOW).client
}

pure renewing() -> machine.Dhcp6Client {
  step(bound(), machine.Tick, NOW + 100000).client
}

pure rebinding() -> machine.Dhcp6Client {
  step(renewing(), machine.Tick, NOW + 160000).client
}

pure confirming() -> machine.Dhcp6Client {
  let linked = step(step(bound(), machine.LinkDown, NOW).client, machine.LinkUp(me()), NOW)
  step(linked.client, machine.Tick, NOW + 500).client
}

test test_the_first_solicit_waits_up_to_a_second_after_link_up [error] {
  let offline = machine.dhcp6_client(null, null)
  assert step(offline, machine.Tick, NOW).effects.is_empty()
  assert machine.dhcp6_deadline(offline) == null
  let linked = step(offline, machine.LinkUp(me()), NOW)
  assert phase(linked) == "soliciting" and linked.effects.is_empty()
  assert machine.dhcp6_deadline(linked.client) == NOW + 500
  assert step(linked.client, machine.Tick, NOW + 499).effects.is_empty()
  let sent = step(linked.client, machine.Tick, NOW + 500)
  assert sent_message(sent) == {kind: wire.Solicit, xid: 77, elapsed_ms: 0, server: null, address: null}
}

test test_solicit_retransmits_with_doubling_jittered_timeouts_up_to_the_cap [error] {
  var known = soliciting()
  var now = NOW + 500
  let low: machine.Dhcp6Dice = {xid: 1, jitter: 0}
  let high: machine.Dhcp6Dice = {xid: 1, jitter: machine.DHCP6_JITTER_MAX}
  assert machine.dhcp6_deadline(known) == now + 1000
  now += 1000
  let slow = machine.dhcp6_step(known, machine.Tick, now, high)
  let fast = machine.dhcp6_step(known, machine.Tick, now, low)
  assert machine.dhcp6_deadline(slow.client) == now + 2100
  assert machine.dhcp6_deadline(fast.client) == now + 1900
  assert sent_message(slow)?.xid == 77, "a retransmission keeps its transaction identifier"
  assert sent_message(slow)?.elapsed_ms == 1000
  let first = machine.dhcp6_step(machine.dhcp6_client(null, null), machine.LinkUp(me()), NOW, low).client
  let begun = machine.dhcp6_step(first, machine.Tick, NOW, low).client
  assert (machine.dhcp6_deadline(begun) ?? 0) > NOW + 1000, "the first solicit timeout only lengthens"
  known = {...known, sol_max_rt: 60}
  for _ in range(12) {
    now = machine.dhcp6_deadline(known) ?? 0
    known = step(known, machine.Tick, now).client
  }

  assert machine.dhcp6_deadline(known) == now + 60000
}

test test_an_advertisement_is_taken_by_preference_after_the_first_timeout [error] {
  let offer: wire.Dhcp6Message = {...usual(), kind: wire.Advertise}
  let better = {...offer, server: OTHER_SERVER, preference: 9}
  let one = step(soliciting(), machine.Received(offer), NOW + 600)
  assert phase(one) == "soliciting" and one.effects.is_empty()
  let two = step(one.client, machine.Received(better), NOW + 700)
  let three = step(two.client, machine.Received(offer), NOW + 800)
  let requested = step(three.client, machine.Tick, NOW + 1500)
  assert sent_message(requested) == {kind: wire.Request, xid: 77, elapsed_ms: 0, server: OTHER_SERVER, address: LEASED}
  let retried = step(soliciting(), machine.Tick, NOW + 1500).client
  assert phase(step(retried, machine.Received(offer), NOW + 1600)) == "requesting"
  let capped = step(soliciting(), machine.Received({...answered(0, 2), kind: wire.Advertise, sol_max_rt: 90}), NOW + 600)
  assert phase(capped) == "soliciting" and capped.client.sol_max_rt == 90
  for useless in [{...usual(), xid: 78, kind: wire.Advertise}, usual(), {...answered(2, null), kind: wire.Advertise}, {...grant(LEASED, 0, 0, 0, 0), kind: wire.Advertise}] {
    let ignored = step(step(soliciting(), machine.Received(useless), NOW + 600).client, machine.Tick, NOW + 1500)
    assert sent_message(ignored)?.kind == wire.Solicit
  }
}

test test_a_reply_becomes_a_lease_once_the_address_is_usable [error] {
  let granted = step(requesting(), machine.Received(usual()), NOW)
  assert phase(granted) == "checking"
  let lease = installed_lease(granted)
  assert lease == {
    server: SERVER,
    address: LEASED,
    preferred_until: NOW + 200000,
    valid_until: NOW + 300000,
    renew_at: NOW + 100000,
    rebind_at: NOW + 160000,
    servers: [DNS],
    search: ["test.laputa"],
  }
  assert granted.effects[0] is machine.Install(_, true)
  assert phase(step(granted.client, machine.Sighted(machine.Tentative), NOW)) == "checking"
  assert phase(step(granted.client, machine.Sighted(machine.Ready), NOW)) == "bound"
  assert machine.dhcp6_deadline(bound()) == NOW + 100000
}

test test_replies_from_elsewhere_are_ignored [error] {
  for stray in [{...usual(), xid: 78}, {...usual(), server: OTHER_SERVER}, {...usual(), kind: wire.Advertise}, {...usual(), association: null}, answered(1, 0), answered(5, 0)] {
    assert phase(step(requesting(), machine.Received(stray), NOW + 700)) == "requesting"
    assert phase(step(renewing(), machine.Received(stray), NOW + 100100)) == "renewing"
  }

  assert step(bound(), machine.Received(usual()), NOW + 1).effects.is_empty()
}

test test_request_gives_up_after_ten_tries_and_solicits_again [error] {
  var done = step(requesting(), machine.Tick, NOW + 600)
  var requests = 1
  while phase(done) == "requesting" and requests < 50 {
    done = step(done.client, machine.Tick, machine.dhcp6_deadline(done.client) ?? 0)
    if phase(done) == "requesting" { requests += 1 }
  }

  assert requests == 10 and phase(done) == "soliciting"
  assert phase(step(requesting(), machine.Received(answered(0, 2)), NOW + 700)) == "paused"
  assert phase(step(requesting(), machine.Received(answered(2, null)), NOW + 700)) == "paused"
}

test test_missing_and_tiny_renewal_times_are_bounded [error] {
  let defaulted = installed_lease(step(requesting(), machine.Received(grant(LEASED, 0, 0, 200, 300)), NOW))
  assert defaulted?.renew_at == NOW + 100000 and defaulted?.rebind_at == NOW + 160000
  let tiny = installed_lease(step(requesting(), machine.Received(grant(LEASED, 1, 2, 3, 300)), NOW))
  assert tiny?.renew_at == NOW + machine.DHCP6_MIN_RENEW_MS
  let forever = step(requesting(), machine.Received(grant(LEASED, 0, 0, null, null)), NOW)
  let held = step(forever.client, machine.Sighted(machine.Ready), NOW).client
  assert installed_lease(forever)?.valid_until == null and machine.dhcp6_deadline(held) == null
}

test test_renewal_asks_the_leasing_server_and_refreshes_in_place [error] {
  let asked = step(bound(), machine.Tick, NOW + 100000)
  assert sent_message(asked) == {kind: wire.Renew, xid: 77, elapsed_ms: 0, server: SERVER, address: LEASED}
  assert machine.dhcp6_deadline(asked.client) == NOW + 110000
  let renewed = step(asked.client, machine.Received(usual()), NOW + 100100)
  assert renewed.effects[0] is machine.Install(_, false)
  assert installed_lease(renewed)?.valid_until == NOW + 400100
  assert withdrawn(renewed).is_empty()
}

test test_a_silent_server_leads_to_rebind_then_expiry_then_solicit [error] {
  let asked = step(renewing(), machine.Tick, NOW + 160000)
  assert sent_message(asked) == {kind: wire.Rebind, xid: 77, elapsed_ms: 0, server: null, address: LEASED}
  let answered_by_another = step(rebinding(), machine.Received({...usual(), server: OTHER_SERVER}), NOW + 160100)
  assert installed_lease(answered_by_another)?.server == OTHER_SERVER
  let expired = step(rebinding(), machine.Tick, NOW + 300000)
  assert withdrawn(expired) == [LEASED]
  assert phase(expired) == "soliciting" and expired.client.lease == null
  let resumed = step(expired.client, machine.Tick, NOW + 300500)
  assert sent_message(resumed)?.kind == wire.Solicit
}

test test_no_binding_requests_the_held_address_again [error] {
  let again = step(renewing(), machine.Received(answered(0, 3)), NOW + 100100)
  assert sent_message(again) == {kind: wire.Request, xid: 77, elapsed_ms: 0, server: SERVER, address: LEASED}
  assert again.client.lease?.address == LEASED
  let restored = step(again.client, machine.Received(usual()), NOW + 100200)
  assert restored.effects[0] is machine.Install(_, false)
}

test test_a_revoked_or_replaced_address_leaves [error] {
  let revoked = step(renewing(), machine.Received(grant(LEASED, 0, 0, 0, 0)), NOW + 100100)
  assert withdrawn(revoked) == [LEASED] and phase(revoked) == "soliciting"
  let addresses: List[wire.Dhcp6Granted] = [{address: LEASED, preferred: 0, valid: 0}, {address: REPLACED, preferred: 200, valid: 300}]
  let association: wire.Dhcp6Association? = {
    status: 0,
    t1: 100,
    t2: 160,
    addresses,
  }
  let two: wire.Dhcp6Message = {...usual(), association}
  let replaced = step(renewing(), machine.Received(two), NOW + 100100)
  assert withdrawn(replaced) == [LEASED] and installed_lease(replaced)?.address == REPLACED
  assert replaced.effects[1] is machine.Install(_, true)
  let moved = step(renewing(), machine.Received(grant(REPLACED, 100, 160, 200, 300)), NOW + 100100)
  assert withdrawn(moved).is_empty(), "the old address keeps its remaining lifetime"
}

test test_failed_duplicate_detection_declines_and_waits [error] {
  let checking = step(requesting(), machine.Received(usual()), NOW).client
  for sighting in [machine.Duplicate, machine.Missing] {
    let declined = step(checking, machine.Sighted(sighting), NOW + 1000)
    assert withdrawn(declined) == [LEASED] and declined.client.lease == null
    assert sent_message(declined) == {kind: wire.Decline, xid: 77, elapsed_ms: 0, server: SERVER, address: LEASED}
    let settled = step(declined.client, machine.Received(answered(0, null)), NOW + 1100)
    assert phase(settled) == "paused"
    assert machine.dhcp6_deadline(settled.client) == NOW + 1100 + machine.DHCP6_PAUSE_MS
    var done = declined
    var tries = 1
    while phase(done) == "declining" and tries < 20 {
      done = step(done.client, machine.Tick, machine.dhcp6_deadline(done.client) ?? 0)
      if phase(done) == "declining" { tries += 1 }
    }

    assert tries == 4 and phase(done) == "paused"
  }
}

test test_an_address_with_another_owner_is_never_withdrawn [error] {
  let checking = step(requesting(), machine.Received(usual()), NOW).client
  let foreign = step(checking, machine.Sighted(machine.Foreign), NOW)
  assert foreign.effects.is_empty() and foreign.client.lease == null and phase(foreign) == "paused"
  let refused = step(checking, machine.Sighted(machine.Refused), NOW)
  assert phase(refused) == "paused" and refused.client.lease != null
}

test test_a_link_change_confirms_the_lease [error] {
  let down = step(bound(), machine.LinkDown, NOW + 1000)
  assert down.effects.is_empty() and down.client.lease != null and phase(down) == "offline"
  let up = step(down.client, machine.LinkUp(me()), NOW + 2000)
  let asked = step(up.client, machine.Tick, NOW + 2500)
  assert sent_message(asked) == {kind: wire.Confirm, xid: 77, elapsed_ms: 0, server: null, address: LEASED}
  let good = step(confirming(), machine.Received({...answered(0, null), server: OTHER_SERVER}), NOW + 600)
  assert good.effects[0] is machine.Install(_, false)
  let moved = step(confirming(), machine.Received(answered(4, null)), NOW + 600)
  assert withdrawn(moved) == [LEASED] and phase(moved) == "soliciting"
  var silent = step(confirming(), machine.Tick, NOW + 1500)
  while phase(silent) == "confirming" {
    silent = step(silent.client, machine.Tick, machine.dhcp6_deadline(silent.client) ?? 0)
  }

  assert silent.effects[0] is machine.Install(_, false), "an unanswered confirm keeps the lease"
  let lost = step(bound(), machine.Sighted(machine.Missing), NOW + 10)
  assert phase(lost) == "confirming"
}

test test_a_new_hardware_address_starts_over [error] {
  let other: wire.Dhcp6Identity = {duid: OTHER_SERVER, iaid: 9}
  let swapped = step(step(bound(), machine.LinkDown, NOW).client, machine.LinkUp(other), NOW)
  assert withdrawn(swapped) == [LEASED] and phase(swapped) == "soliciting" and swapped.client.identity == other
}

test test_an_expired_lease_is_dropped_while_offline [error] {
  let down = step(bound(), machine.LinkDown, NOW).client
  assert machine.dhcp6_deadline(down) == NOW + 300000
  let expired = step(down, machine.Tick, NOW + 300000)
  assert withdrawn(expired) == [LEASED] and phase(expired) == "offline"
}

test test_the_record_brings_the_lease_back_after_a_restart [error] {
  let record = client.dhcp6_record(bound(), "stopped")
  let text = json.encode(record)?
  let restored = client.dhcp6_restored(text)?
  assert restored == {...machine.dhcp6_client(me(), bound().lease)}
  let resumed = step(step(restored, machine.LinkUp(me()), NOW).client, machine.Tick, NOW + 500)
  assert sent_message(resumed)?.kind == wire.Confirm
  let empty = client.dhcp6_record(machine.dhcp6_client(me(), null), "soliciting")
  assert client.dhcp6_restored(json.encode(empty)?)? == machine.dhcp6_client(null, null)
}

test test_an_unusable_record_is_an_error_not_a_lease [error] {
  let record = client.dhcp6_record(bound(), "bound")
  assert client.dhcp6_restored(json.encode({...record, version: 2})?) is Err(_)
  assert client.dhcp6_restored(json.encode({...record, duid: [300]})?) is Err(_)
  assert client.dhcp6_restored(json.encode({...record, lease: {address: LEASED}})?) is Err(_)
  assert client.dhcp6_restored(json.encode(record)?.replace(LEASED, with: "nonsense")) is Err(_)
  assert client.dhcp6_restored("{\"version\":1") is Err(_)
  assert client.dhcp6_restored("") is Err(_)
}

test test_the_lease_becomes_a_host_address_with_its_remaining_lifetimes [error] {
  guard let lease = bound().lease else {
    assert false, "no lease"
    return
  }
  let entry = client.dhcp6_leased_address(3, lease, NOW + 50000)
  assert entry.prefix == 128 and entry.local == LEASED and entry.ifindex == 3
  assert entry.flags == net_state.IFA_F_NOPREFIXROUTE
  assert entry.lifetimes == {preferred: net_state.Seconds(150), valid: net_state.Seconds(250)}
  let late = client.dhcp6_leased_address(3, lease, NOW + 299999)
  assert late.lifetimes == {preferred: net_state.Seconds(0), valid: net_state.Seconds(1)}
  let forever = client.dhcp6_leased_address(3, {...lease, preferred_until: null, valid_until: null}, NOW)
  assert forever.lifetimes == {preferred: net_state.Forever, valid: net_state.Forever}
}

test test_the_contribution_is_the_clients_own [error] {
  assert client.dhcp6_contribution("eth0", bound().lease) == {interface: "eth0.dhcp6", servers: [DNS], search: ["test.laputa"]}
  assert client.dhcp6_contribution("eth0", null) == null
}

pure seen(held: dhcp6_service.Dhcp6Held) -> dhcp6_service.Dhcp6Observation {
  {
    phase: "bound",
    lease: {address: LEASED, valid_until: NOW + 300000, renew_at: NOW + 100000, servers: 1, search: 1},
    held,
    published: true,
    now: NOW,
  }
}

test test_status_reports_a_lease_only_when_the_interface_holds_it [error] {
  let leased = seen(dhcp6_service.Usable)
  assert dhcp6_service.dhcp6_verdict(leased) == "leased"
  assert dhcp6_service.dhcp6_verdict(seen(dhcp6_service.Unsettled)) == "checking"
  assert dhcp6_service.dhcp6_verdict(seen(dhcp6_service.Absent)) == "missing"
  assert dhcp6_service.dhcp6_verdict({...leased, now: NOW + 300000}) == "waiting"
  let none = {...seen(dhcp6_service.Absent), phase: "soliciting", lease: null, published: false}
  assert dhcp6_service.dhcp6_report(none) == "dhcp6=waiting phase=soliciting resolver=none source=dhcp6"
  let text = dhcp6_service.dhcp6_report(leased)
  assert text == f"dhcp6=leased phase=bound address={LEASED}/128 valid=300 renew=100 servers=1 search=1 resolver=published source=dhcp6", text
}
