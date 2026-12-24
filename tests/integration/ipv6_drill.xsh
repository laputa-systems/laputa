##! The IPv6-only network of the guest drills: one tap with a scripted router
##! and resolver (fixtures/ipv6-router.xsh) and no DHCPv4 server, and the
##! control agent's view of the guest's IPv6 state.
use guest_drill

## The tap the guest and the scripted router share.
export const ROUTER_TAP = "ltap6"
## The router address on the advertised prefix.
export const ROUTER = "2001:db8:6::1"
## The advertised /64 prefix.
export const PREFIX = "2001:db8:6::"
## The first scripted resolver.
export const DNS_A = "2001:db8:6::53"
## The second scripted resolver.
export const DNS_B = "2001:db8:6::54"
## The advertised search name.
export const SEARCH = "ipv6-test.laputa"
## The name the scripted resolvers answer.
export const DNS_NAME = "slaac-test.laputa"
## The AAAA answer for that name.
export const DNS_ANSWER = "2001:db8:6::71"
## The advertised MTU.
export const MTU = 1460
## The route protocol of a route the kernel installs from an advertisement.
export const RTPROT_RA = 9

## What the scripted router advertises; fixtures/ipv6-router.xsh reads it.
## `managed` sets the RA's M and O flags, and `autonomous` lets hosts form SLAAC
## addresses from the prefix.
export type RouterMode = {
  seq: Int,
  router_lifetime: Int,
  mtu: Int,
  prefix: Str,
  managed: Bool,
  autonomous: Bool,
  servers: List[Str],
  server_lifetime: Int,
  withdrawn: List[Str],
  search: List[Str],
  search_lifetime: Int,
}

## The scripted router process.
export type Router = {child: ProcessHandle, log: Path, control: Path}

## One global address on the guest's eth0; lifetimes are seconds.
export type Global = {local: Str, prefix: Int, flags: Int, preferred: Int?, valid: Int?}

## One IPv6 default route in the guest's main table.
export type Default = {gateway: Str?, protocol: Int, ifindex: Int?, priority: Int?}

## The control agent's view of the guest's IPv6 state.
export type Ipv6State = {
  policy: Bool,
  all_switch: Str,
  default_switch: Str,
  eth0: Map[Str],
  default: Map[Str],
  ifindex: Int,
  mtu: Int?,
  mtu6: Str,
  global: List[Global],
  link_local: Int,
  defaults: List[Default],
  host_routes: Int,
  resolv: Str,
  ra_status: Str,
  ra_service: Any,
  ra_log: Str,
  enumeration: Bool,
}

## One lookup the guest ran.
export type Resolution = {exit: Int, stdout: Str, stderr: Str}

## Create the tap with the router and resolver addresses.
export proc create_router_tap() [process, env, error] {
  let ip = guest_drill.host_ip()?
  run $ip tuntap add dev $ROUTER_TAP mode tap
  for address in [ROUTER, DNS_A, DNS_B] {
    run $ip -6 addr add f"{address}/64" dev $ROUTER_TAP nodad
  }

  run $ip link set dev $ROUTER_TAP up
}

## Change what the router advertises.
export proc set_router_mode(router: Router, value: RouterMode) [fs, error] {
  router.control.write_atomic(json.encode(value)?)
}

## Start the scripted router and its resolvers as their own process. A
## resolver given as `address=answer` answers every AAAA query with `answer`.
export proc start_router(
  drill: guest_drill.Drill,
  scratch: Path,
  first: RouterMode,
  resolvers: List[Str] = [DNS_A, DNS_B],
) [fs, process, env, time, error] -> Result[Router, Error] {
  let control = fp"{scratch}/router-mode.json"
  let log_path = fp"{scratch}/router.log"
  let error_path = fp"{scratch}/router.err"
  control.write_atomic(json.encode(first)?)
  log_path.write("")
  let interpreter = p"/proc/self/exe".readlink()?
  let program = fp"{drill.root}/tests/integration/fixtures/ipv6-router.xsh"
  let argv = [f"{interpreter}", f"{program}", "--", ROUTER_TAP, f"{control}", @resolvers]
  let child = spawn process.command_argv(interpreter, argv, stdout: log_path, stderr: error_path, same_group: true)?
  let router: Router = Router(child:, log: log_path, control:)
  let deadline = guest_drill.deadline_after(20)?
  while "\"ready\"" not in log_path.read_text()? {
    if time.monotonic()? >= deadline {
      child.cancel(signal: "KILL")
      fail f"the IPv6 router did not start: {error_path.read_text()?}"
    }

    time.sleep(50ms)
  }

  Ok(router)
}

proc router_records(router: Router, record: Str) [fs, error] -> Result[List[Any], Error] {
  let lines = router.log.read_lines()?
  Ok([json.decode(line)? for line in lines if f"\"record\":\"{record}\"" in line])
}

## Whether `client` asked the resolver at `server` for DNS_NAME.
export proc router_queried(router: Router, server: Str, client: Str) [fs, error] -> Result[Bool, Error] {
  for item in router_records(router, "dns")? {
    if json.get(item, ["server"], "") == server and json.get(item, ["client"], "") == client and json.get(
      item,
      ["name"],
      "",
    ) == DNS_NAME {
      return Ok(true)
    }
  }

  Ok(false)
}

## Read the guest's IPv6 state.
export proc ipv6_state(agent: Int) [net, process, error] -> Result[Ipv6State, Error] {
  guest_drill.agent_request(agent, {op: "ipv6"})?.require()
}

## The default routes the kernel installed from an advertisement on eth0.
export pure advertised_defaults(state: Ipv6State) -> List[Default] {
  [item for item in state.defaults if item.protocol == RTPROT_RA and item.ifindex == state.ifindex and (item.gateway ?? "").starts_with(
    "fe80:",
  )]
}

## The servers in the guest's resolv.conf.
export pure ipv6_nameservers(state: Ipv6State) -> List[Str] {
  [line.words()[1] for line in state.resolv.lines() if line.trim().starts_with("nameserver ")]
}

## Whether a TCP connection opens: `connected`, `refused`, `timeout` or an errno.
## `scope_id` names the interface of a link-local address.
export proc tcp_probe(address: Str, port: Int, limit_ms: Int, scope_id: Int = 0) [net, process, error] -> Result[Str, Error] {
  let c = linux.net_constants()
  let fd = linux.socket(c.AF_INET6, c.SOCK_STREAM.bit_or(c.SOCK_NONBLOCK))?
  defer unix.close_fd(fd)
  match linux.connect(fd, {family: "inet6", address, port, scope_id}) {
    Ok(_) => return Ok("connected")
    Err(problem) => return Ok(f"errno {problem.errno ?? -1}") unless (problem.errno ?? 0) == 115
  }

  return Ok("timeout") when unix.poll_fd(fd, ["writable"], limit_ms)?.is_empty()
  let code = linux.getsockopt_int(fd, c.SOL_SOCKET, c.SO_ERROR)?
  return Ok("connected") when code == 0
  return Ok("refused") when code == 111
  Ok(f"errno {code}")
}

## Resolve DNS_NAME in the guest.
export proc resolve_name(agent: Int) [net, process, error] -> Result[Resolution, Error] {
  guest_drill.agent_request(agent, {op: "resolve6", name: DNS_NAME})?.require()
}

## Require that IPv4 is armed and unconfigured on a network without DHCPv4.
export proc ipv4_checks(agent: Int) [net, process, error] {
  let observation = guest_drill.observe(agent)?
  let ifindex = guest_drill.ifindex_of(observation)
  assert guest_drill.service_field(observation, "state") == "running", f"dhcp-eth0 is {json.encode(observation.service)?}"
  assert guest_drill.service_field(observation, "ready") == true, f"dhcp-eth0 is not armed: {json.encode(observation.service)?}"
  assert guest_drill.state_of(observation) != "bound", "the IPv6-only guest reports an IPv4 lease"
  assert guest_drill.addresses(observation, ifindex).is_empty(), "the IPv6-only guest holds an IPv4 address on eth0"
  assert guest_drill.default_count(observation, ifindex) == 0, "the IPv6-only guest holds an IPv4 default route"
  guest_drill.log(
    f"PASS IPv4 on the IPv6-only network: dhcp-eth0 running and armed, state {guest_drill.state_of(observation)}, no address or default route",
  )
}
