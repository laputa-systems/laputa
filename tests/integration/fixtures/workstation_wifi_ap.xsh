#!/usr/bin/xsh
##! The access point of the Wi-Fi drill, with a DHCP and a DNS server and a machine behind it, in a network namespace of its own, so that what the desktop reaches there went through the radio.
##! With a third radio there are two access points, on a bridge, so that one network can come from both and a desktop can move between them.
##!   ap.xsh NETWORK STARTED
##! NETWORK holds what to send as JSON, or doesn't exist while the access point is off. STARTED gets a copy of it once the network is up.
use lib.nl80211 as nl

const INTERFACE = "wlan1"
const SECOND = "wlan2"
const BRIDGE = "br0"
const RTM_NEWLINK = 16
const NLM_F_CREATE_NEW = 1536
const IFLA_IFNAME = 3
const IFLA_LINKINFO = 18
const IFLA_INFO_KIND = 1
const PROGRAM = "/usr/lib/laputa-drill/wpa_supplicant-ap"
const HOSTAPD = "/usr/lib/laputa-drill/hostapd"
# What every name resolves to: a machine that only this side reaches. It takes connections on port 80.
const FAR = [203, 0, 113, 9]
const FAR_ADDRESS = "203.0.113.9"

# SUBNET is the first three bytes of its addresses: the access point is .1 and its one lease .100.
type Network = {ssid: Str, security: List[Str], subnet: List[Int]}
# The configuration that PROGRAM runs with.
type AccessPoint = {config: Str, program: ProcessHandle}

proc broadcast_socket(face: Str, port: Int) -> Result[Int, Error] {
  let numbers = linux.net_constants()
  let fd = linux.socket(numbers.AF_INET, numbers.SOCK_DGRAM)?
  linux.setsockopt_int(fd, numbers.SOL_SOCKET, numbers.SO_REUSEADDR, 1)
  linux.setsockopt_int(fd, numbers.SOL_SOCKET, numbers.SO_BROADCAST, 1)
  linux.setsockopt_bytes(fd, numbers.SOL_SOCKET, numbers.SO_BINDTODEVICE, bytes.from_text(f"{face}\0"))
  linux.bind(fd, {family: "inet", address: "0.0.0.0", port, scope_id: 0})
  fd
}

# The value of the option KIND in the DHCP message DATA, or nothing.
pure option_of(data: Bytes, kind: Int) -> Bytes {
  var at = 240
  while at + 2 < data.len() and data.byte_at(at) != 255 {
    let size = data.byte_at(at + 1) ?? 0
    return data.slice(at + 2, size) when data.byte_at(at) == kind
    at += if data.byte_at(at) == 0 { 1 } else { 2 + size }
  }
  b""
}

# The answer to the request DATA: an offer or a lease of the one address for a minute, or a refusal of any other address.
pure reply_to(data: Bytes, discovers: Bool, subnet: List[Int]) -> Result[Bytes, Error] {
  let own = [@subnet, 1]
  let lease = [@subnet, 100]
  let asked = option_of(data, 50)
  let fits = asked.is_empty() or asked == bytes.from_ints(lease)?
  let kind = if discovers { 2 } else if fits { 5 } else { 6 }
  let given = if kind == 6 { [0, 0, 0, 0] } else { lease }
  let terms = if kind == 6 { [] } else { [51, 4, 0, 0, 0, 60, 1, 4, 255, 255, 255, 0, 3, 4, @own, 6, 4, @own] }
  bytes.concat([bytes.from_ints([2, 1, 6, 0])?, data.slice(4, 4), bytes.from_ints([0, 0, 128, 0, 0, 0, 0, 0, @given, @own, 0, 0, 0, 0])?, data.slice(28, 16), bytes.zero(192)?, b"c\x82Sc", bytes.from_ints([53, 1, kind, 54, 4, @own, @terms, 255])?])
}

proc serve_dhcp(fd: Int, subnet: List[Int]) {
  let data = linux.recvfrom(fd, 4096)?.data
  let kind = option_of(data, 53).byte_at(0) ?? 0
  return unless kind in [1, 3] and ! subnet.is_empty()
  # Nobody is there to answer when the access point has just been switched off.
  let _ = linux.sendto(fd, reply_to(data, kind == 1, subnet)?, {family: "inet", address: "255.255.255.255", port: 68, scope_id: 0})
}

# The answer to the DNS question in DATA: the one address for any name, and no other kind of record.
pure answer_to(data: Bytes) -> Result[Bytes, Error] {
  var end = 12
  while (data.byte_at(end) ?? 0) != 0 { end += 1 + (data.byte_at(end) ?? 0) }
  let question = data[12..end + 5]
  let wants_address = data.byte_at(end + 2) == 1
  let record = if wants_address { [192, 12, 0, 1, 0, 1, 0, 0, 0, 0, 0, 4, @FAR] } else { [] }
  bytes.concat([data[0..2], bytes.from_ints([129, 128, 0, 1, 0, if wants_address { 1 } else { 0 }, 0, 0, 0, 0])?, question, bytes.from_ints(record)?])
}

proc serve_dns(fd: Int) {
  let asked = linux.recvfrom(fd, 512)?
  # The one who asked may be gone, as in serve_dhcp.
  let _ = linux.sendto(fd, answer_to(asked.data)?, asked.address)
}

proc dns_socket() -> Result[Int, Error] {
  let numbers = linux.net_constants()
  let fd = linux.socket(numbers.AF_INET, numbers.SOCK_DGRAM)?
  linux.bind(fd, {family: "inet", address: "0.0.0.0", port: 53, scope_id: 0})
  fd
}

proc web_socket() -> Result[Int, Error] {
  let numbers = linux.net_constants()
  let fd = linux.socket(numbers.AF_INET, numbers.SOCK_STREAM)?
  linux.bind(fd, {family: "inet", address: FAR_ADDRESS, port: 80, scope_id: 0})
  linux.listen(fd)
  fd
}

pure address_of(subnet: List[Int]) -> Str {
  f"{[f"{part}" for part in subnet].join(".")}.1/24"
}

proc add_bridge() {
  let body = bytes.concat([bytes.zero(16)?, nl.attr_str(IFLA_IFNAME, BRIDGE)?, nl.attr_nested(IFLA_LINKINFO, [nl.attr_str(IFLA_INFO_KIND, "bridge")?])?])
  let answer = linux.netlink_route_request(RTM_NEWLINK, NLM_F_CREATE_NEW, body, 5000)?
  guard answer.errno == 0 else { fail f"cannot add {BRIDGE}: error {answer.errno}" }
}

proc config_of(network: Network, radio: Str, face: Str, work: Path) -> Result[Str, Error] {
  let lines = if fp"{HOSTAPD}".exists()? {
    [f"interface={radio}", @if face != radio { [f"bridge={face}"] } else { [] }, "driver=nl80211", "hw_mode=g", "channel=1", f"ssid2={network.ssid}", @network.security, ""]
  } else {
    [f"ctrl_interface={work}/ap-control", "network={", f"ssid={network.ssid}", "mode=2", "frequency=2412", @network.security, "}", ""]
  }
  lines.join("\n")
}

proc start(radio: Str, text: Str, work: Path) -> Result[ProcessHandle, Error] {
  let config = fp"{work}/{radio}.conf"
  config.write(text)
  let log = fp"{work}/{radio}.log"
  log.remove()
  let reference = fp"{HOSTAPD}".exists()?
  let argv = if reference { [HOSTAPD, f"{config}"] } else { [PROGRAM, "-i", radio, "-D", "nl80211", "-c", f"{config}"] }
  let program = spawn process.command_argv(fp"{argv[0]}", argv, stdout: log, stderr: log)?
  for _ in range(100) {
    return program when "AP-ENABLED" in (log.read_text() ?? "")
    time.sleep(100ms)
  }
  program.cancel()
  fail "the reference access point did not start" when reference
  fail f"the access point did not start: {log.read_text()?}"
}

proc main(wanted: Path, started: Path) [fs, process, net, env, time, error] {
  linux.mount(b"sysfs", p"/sys", fstype: "sysfs")
  let own = fp"{wanted.parent()}/pid"
  own.write_atomic(f"{process.current_pid()?}")
  while ! fp"/sys/class/net/{INTERFACE}".exists()? { time.sleep(50ms) }
  run p"/usr/bin/ip" "link" "set" "dev" "lo" "up"
  let face = if fp"/sys/class/net/{SECOND}".exists()? { BRIDGE } else { INTERFACE }
  add_bridge() when face == BRIDGE
  run p"/usr/bin/ip" "link" "set" "dev" $face "up"
  run p"/usr/bin/ip" "addr" "add" f"{FAR_ADDRESS}/32" "dev" "lo"
  let dhcp = broadcast_socket(face, 67)?
  let names = dns_socket()?
  let web = web_socket()?
  let probe = if fp"{HOSTAPD}".exists() { broadcast_socket(face, 46567)? } else { null }
  defer { if probe != null { unix.close_fd(probe) } }
  var listeners = [dhcp, names, web]
  if probe != null { listeners += [probe] }
  var sent = ""
  var subnet: List[Int] = []
  var running: Map[AccessPoint] = {}
  while true {
    let text = if wanted.exists()? { wanted.read_text()? } else { "" }
    if text != sent {
      var configs: Map[Str] = {}
      var next = subnet
      if text != "" {
        let asked = json.decode(text)?
        let network = asked.require(Network)?
        next = network.subnet
        for radio in json.get(asked, ["radios"], [INTERFACE]).require(List[Str])? {
          configs[radio] = config_of(network, radio, face, wanted.parent())?
        }
      }
      for radio in [INTERFACE, SECOND] {
        let config = configs.get(radio) ?? null
        let held = running.get(radio) ?? null
        continue when held != null and held.config == config
        if held != null {
          process.kill(held.program.pid, signal: "TERM")
          let _ = process.wait_timeout([held.program], 10s)?
          running = running.remove(radio)
        }
        if config != null { running[radio] = AccessPoint(config:, program: start(radio, config, wanted.parent())?) }
      }
      if next != subnet {
        let old = address_of(subnet)
        let new = address_of(next)
        if ! subnet.is_empty() { run p"/usr/bin/ip" "addr" "del" $old "dev" $face }
        run p"/usr/bin/ip" "addr" "add" $new "dev" $face
        subnet = next
      }
      sent = text
      started.write(text)
    }
    let ready = [one.fd for one in unix.poll_fds([{fd, events: ["readable"]} for fd in listeners], 200ms)?]
    if probe != null and probe in ready {
      let request = linux.recvfrom(probe, 32)?
      if request.address.address == "192.0.2.2" and request.address.port == 46568 and request.size == 16 {
        let _ = linux.sendto(probe, request.data, {family: "inet", address: "255.255.255.255", port: 46568, scope_id: 0})?
      }
    }
    if dhcp in ready { serve_dhcp(dhcp, subnet) }
    if names in ready { serve_dns(names) }
    if web in ready { unix.close_fd(linux.accept(web)?.fd) }
  }
}
main(@args)
