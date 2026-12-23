##! The DHCPv6 messages of a stateful client (RFC 8415): the requests it sends
##! and a bounded decoder for the replies it accepts. The module is pure. A
##! message that is truncated, repeats a singleton option or exceeds a bound is
##! an error naming why, so the caller drops it.
use lib.icmp
use lib.nettools
use ra_resolver as ra

## The UDP port a client receives on.
export const DHCP6_CLIENT_PORT = 546

## The UDP port servers and relays receive on.
export const DHCP6_SERVER_PORT = 547

## The link-scoped group every request is sent to (All_DHCP_Relay_Agents_and_Servers).
export const DHCP6_SERVERS_GROUP = "ff02::1:2"

## The longest message the decoder accepts, in bytes.
export const DHCP6_MAX_MESSAGE = 4096

## The most options the decoder accepts at one level of a message.
export const DHCP6_MAX_OPTIONS = 64

## The largest transaction identifier (24 bits).
export const DHCP6_MAX_XID = 16777215

## The status of a request that succeeded, which a message may also leave out.
export const DHCP6_SUCCESS = 0

## The status of a server with no address to assign.
export const DHCP6_NO_ADDRESSES = 2

## The status of a server that holds no record of the client's lease.
export const DHCP6_NO_BINDING = 3

## The status of an address that does not belong to the client's link.
export const DHCP6_NOT_ON_LINK = 4

const OPTION_CLIENT = 1
const OPTION_SERVER = 2
const OPTION_IA_NA = 3
const OPTION_IA_ADDRESS = 5
const OPTION_REQUEST = 6
const OPTION_PREFERENCE = 7
const OPTION_ELAPSED = 8
const OPTION_STATUS = 13
const OPTION_DNS_SERVERS = 23
const OPTION_DOMAIN_SEARCH = 24
const OPTION_SOL_MAX_RT = 82
const SINGLETONS = [1, 2, 7, 13, 23, 24, 82]
const MAX_DUID = 130
const MAX_ELAPSED = 65535
const INFINITY = 4294967295

## A message a client sends.
export enum Dhcp6Request { Solicit, Request, Confirm, Renew, Rebind, Decline }

## A message a client accepts.
export enum Dhcp6Answer { Advertise, Reply }

## Who the client is: its DUID and the identifier of its one address
## association (IAID).
export type Dhcp6Identity = {duid: Bytes, iaid: Int}

## One granted address. Lifetimes are in seconds; null never ends.
export type Dhcp6Granted = {address: Str, preferred: Int?, valid: Int?}

## What a server said about the client's address association. `t1` and `t2`
## are in seconds, zero when the server leaves them to the client and null when
## they never come.
export type Dhcp6Association = {status: Int, t1: Int?, t2: Int?, addresses: List[Dhcp6Granted]}

## One accepted message for this client and association.
export type Dhcp6Message = {
  kind: Dhcp6Answer,
  xid: Int,
  server: Bytes,
  status: Int,
  preference: Int,
  sol_max_rt: Int?,
  association: Dhcp6Association?,
  servers: List[Str],
  search: List[Str],
}

type RawOption = {code: Int, body: Bytes}

## The identity of an Ethernet interface: a link-layer DUID (RFC 8415 section
## 11.4) and the last four bytes of the address as IAID. Both follow from the
## hardware address alone, so a server recognises the client after a reboot
## that kept no state.
export pure dhcp6_identity(mac: Bytes) -> Result[Dhcp6Identity, Error] {
  fail f"hardware address of {mac.len()} bytes is not Ethernet" when mac.len() != 6
  Ok({duid: bytes.concat([b"\0\x03\0\x01", mac]), iaid: bytes.unpack_be(mac, 4, 2)?})
}

pure option(code: Int, body: Bytes) -> Result[Bytes, Error] {
  Ok(bytes.concat([bytes.pack_be(code, 2)?, bytes.pack_be(body.len(), 2)?, body]))
}

pure request_code(kind: Dhcp6Request) -> Int {
  match kind {
    Solicit => 1
    Request => 3
    Confirm => 4
    Renew => 5
    Rebind => 6
    Decline => 9
  }
}

## Encodes one request. `elapsed_ms` counts from the first transmission of the
## exchange. `server` names the one server addressed, and `address` the address
## asked for, confirmed or declined.
export pure dhcp6_encode(
  kind: Dhcp6Request,
  xid: Int,
  identity: Dhcp6Identity,
  elapsed_ms: Int,
  server: Bytes?,
  address: Str?,
) -> Result[Bytes, Error] {
  let head = bytes.pack_be(request_code(kind) * (DHCP6_MAX_XID + 1) + xid, 4)?
  let hundredths = if elapsed_ms / 10 > MAX_ELAPSED { MAX_ELAPSED } else { elapsed_ms / 10 }
  var parts = [head, option(OPTION_CLIENT, identity.duid)?]
  if let duid = server {
    parts += [option(OPTION_SERVER, duid)?]
  }

  parts += [option(OPTION_ELAPSED, bytes.pack_be(hundredths, 2)?)?]
  var association = bytes.concat([bytes.pack_be(identity.iaid, 4)?, bytes.zero(8)?])
  if let text = address {
    guard let raw = nettools.ipv6_parse(text) else {
      fail f"{text} is not an IPv6 address"
    }

    association = bytes.concat([association, option(OPTION_IA_ADDRESS, bytes.concat([raw, bytes.zero(8)?]))?])
  }

  parts += [option(OPTION_IA_NA, association)?]
  if kind != Confirm and kind != Decline {
    let wanted = [bytes.pack_be(code, 2)? for code in [OPTION_DNS_SERVERS, OPTION_DOMAIN_SEARCH, OPTION_SOL_MAX_RT]]
    parts += [option(OPTION_REQUEST, bytes.concat(wanted))?]
  }

  Ok(bytes.concat(parts))
}

pure options_of(data: Bytes) -> Result[List[RawOption], Error] {
  var offset = 0
  var found: List[RawOption] = []
  while offset < data.len() {
    fail "option header is truncated" when data.len() - offset < 4
    let code = bytes.unpack_be(data, 2, offset)?
    let length = bytes.unpack_be(data, 2, offset + 2)?
    offset += 4
    fail f"option {code} overruns the message" when length > data.len() - offset
    fail f"more than {DHCP6_MAX_OPTIONS} options" when found.len() == DHCP6_MAX_OPTIONS
    fail f"option {code} is repeated" when code in SINGLETONS and find_option(found, code) != null
    found += [{code, body: data[offset..offset + length]}]
    offset += length
  }

  Ok(found)
}

pure find_option(options: List[RawOption], code: Int) -> Bytes? {
  for item in options {
    return item.body when item.code == code
  }

  null
}

pure number_option(options: List[RawOption], code: Int, width: Int) -> Result[Int?, Error] {
  guard let body = find_option(options, code) else {
    return Ok(null)
  }

  fail f"option {code} holds {body.len()} bytes, not {width}" when body.len() != width
  return Ok(body.byte_at(0) ?? 0) when width == 1
  Ok(bytes.unpack_be(body, width)?)
}

pure status_of(options: List[RawOption]) -> Result[Int, Error] {
  guard let body = find_option(options, OPTION_STATUS) else {
    return Ok(DHCP6_SUCCESS)
  }

  fail "status option is shorter than its code" when body.len() < 2
  Ok(bytes.unpack_be(body, 2)?)
}

pure duid_option(options: List[RawOption], code: Int) -> Result[Bytes, Error] {
  let body = find_option(options, code) ?? b""
  fail f"message carries no valid identifier in option {code}" when body.len() < 3 or body.len() > MAX_DUID
  Ok(body)
}

pure seconds(data: Bytes, offset: Int) -> Result[Int?, Error] {
  let value = bytes.unpack_be(data, 4, offset)?
  Ok(if value == INFINITY { null } else { value })
}

pure longer(left: Int?, right: Int?) -> Bool {
  guard let bound = right else {
    return false
  }

  if let value = left { value > bound } else { true }
}

# IANA assigns global unicast from 2000::/3, and unique local addresses are fc00::/7.
pure leasable(raw: Bytes) -> Bool {
  let first = raw.byte_at(0) ?? 0
  first / 32 == 1 or first / 2 == 126
}

pure granted_address(body: Bytes) -> Result[Dhcp6Granted?, Error] {
  fail "address option is shorter than its fields" when body.len() < 24
  let raw = body[0..16]
  let preferred = seconds(body, 16)?
  let valid = seconds(body, 20)?
  let status = status_of(options_of(body[24..body.len()])?)?
  return Ok(null) when status != DHCP6_SUCCESS or longer(preferred, valid) or ! leasable(raw)
  Ok({address: icmp.ipv6_text(raw), preferred, valid})
}

pure association_of(options: List[RawOption], iaid: Int) -> Result[Dhcp6Association?, Error] {
  var found: Dhcp6Association? = null
  for item in options {
    continue when item.code != OPTION_IA_NA
    fail "address association is shorter than its fields" when item.body.len() < 12
    continue when bytes.unpack_be(item.body, 4)? != iaid
    fail "address association is repeated" when found != null
    let t1 = seconds(item.body, 4)?
    let t2 = seconds(item.body, 8)?
    let inner = options_of(item.body[12..item.body.len()])?
    var addresses: List[Dhcp6Granted] = []
    for entry in inner {
      continue when entry.code != OPTION_IA_ADDRESS
      if let granted = granted_address(entry.body)? {
        addresses += [granted]
      }
    }

    found = {status: status_of(inner)?, t1, t2, addresses}
  }

  guard let association = found else {
    return Ok(null)
  }

  return Ok(null) when association.t2 != 0 and longer(association.t1, association.t2)
  Ok(association)
}

pure server_addresses(body: Bytes) -> List[Str] {
  return [] when body.len() % 16 != 0
  let listed = [icmp.ipv6_text(body[index * 16..index * 16 + 16]) for index in range(body.len() / 16)]
  [text for text in listed if ra.usable_server(text)]
}

## Decodes one datagram sent to the client. An error is a message to drop:
## malformed, not an Advertise or Reply, for another client, or from a server
## that does not identify itself. An unusable address, lifetime pair or
## resolver option is left out and the rest of the message stands. Other
## associations and unknown options are skipped.
export pure dhcp6_decode(data: Bytes, identity: Dhcp6Identity) -> Result[Dhcp6Message, Error] {
  fail f"message of {data.len()} bytes is out of bounds" when data.len() < 4 or data.len() > DHCP6_MAX_MESSAGE
  let head = bytes.unpack_be(data, 4)?
  let code = head / (DHCP6_MAX_XID + 1)
  fail f"message type {code} is not one a client accepts" when code != 2 and code != 7
  let options = options_of(data[4..data.len()])?
  fail "message is for another client" when duid_option(options, OPTION_CLIENT)? != identity.duid
  let max_rt = number_option(options, OPTION_SOL_MAX_RT, 4)?
  Ok(
    {
      kind: if code == 2 { Advertise } else { Reply },
      xid: head % (DHCP6_MAX_XID + 1),
      server: duid_option(options, OPTION_SERVER)?,
      status: status_of(options)?,
      preference: number_option(options, OPTION_PREFERENCE, 1)? ?? 0,
      sol_max_rt: if let value = max_rt { if value >= 60 and value <= 86400 { value } else { null } } else { null },
      association: association_of(options, identity.iaid)?,
      servers: server_addresses(find_option(options, OPTION_DNS_SERVERS) ?? b""),
      search: ra.dns_names(find_option(options, OPTION_DOMAIN_SEARCH) ?? b"") ?? [],
    },
  )
}
