##! Wi-Fi networks: which ones wlan0 hears, which ones are saved, and joining and forgetting them. wpa_supplicant does the work and rejoins saved networks by itself.
##! A network's name is chosen by whoever runs it. It is stored and compared as hex, and never becomes part of a command or a path.

## The interface that Wi-Fi uses.
export const INTERFACE = "wlan0"
## What wpa_supplicant reads. It holds the keys of the saved networks, so only root reads it.
export const CONFIG = p"/etc/wpa_supplicant/wpa_supplicant.conf"
const CONTROL = p"/run/wpa_supplicant/wlan0"
const OWN_ADDRESS = p"/run/laputa-wifi.sock"
const NAME_BYTES = 32
const HEX = "0123456789abcdef"
const SCAN_SECONDS = 15
const JOIN_SECONDS = 40
const HEARD_SECONDS = 10

## How a network is protected: not at all, by a password that `wifi` can use, or in another way.
export enum Protection { Open, Password, Other }

## A network in range. SSID is its name in hex and SIGNAL is in dBm.
export type Network = {ssid: Str, signal: Int, protection: Protection}

## A network as the configuration has it, with every line of its block.
export type Saved = {ssid: Str, priority: Int, lines: List[Str]}

## The configuration: what comes before and between the networks, and the networks.
export type Config = {head: List[Str], networks: List[Saved]}

type Control = {fd: Int}

## The text that HEX stands for, or null when it isn't a name that a person can type and read: UTF-8 without control or invisible characters.
export pure name_of(hex: Str) -> Str? {
  return null unless rx"^([0-9a-f]{2}){1,32}$".matches(hex)
  let digits = [HEX.find(hex[at..at + 1]) ?? 0 for at in range(hex.byte_len())]
  match bytes.from_ints([digits[at * 2] * 16 + digits[at * 2 + 1] for at in range(digits.len() / 2)]) {
    Ok(raw) => match raw.utf8() {
      Ok(text) => if is_name(text) { text } else { null }
      Err(_) => null
    }
    Err(_) => null
  }
}

pure is_name(text: Str) -> Bool {
  text.trim() == text and text != "" and text.byte_len() <= NAME_BYTES and ! rx"[\x00-\x1f\x7f]|\u{ad}|\u{61c}|[\u{80}-\u{9f}]|[\u{200b}-\u{200f}]|[\u{2028}-\u{202e}]|[\u{2060}-\u{206f}]|\u{feff}".matches(text)
}

## The hex of NAME, which has to be a name that `name_of` gives back.
export pure hex_of(name: Str) -> Result[Str, Error] {
  guard is_name(name) else { fail "a network's name has 1 to 32 bytes and no control characters" }
  bytes.from_text(name).hex()
}

## Parse the configuration. What the hand of an administrator added stays, in or outside a network's block.
export pure parse_config(text: Str) -> Config {
  var head: List[Str] = []
  var networks: List[Saved] = []
  var block: List[Str] = []
  for line in text.lines() {
    let plain = line.trim()
    if ! block.is_empty() {
      block += [line]
      if plain == "}" {
        let priority = value_of(block, "priority").parse_int() ?? 0
        networks += [Saved(ssid: ssid_hex(value_of(block, "ssid")), priority:, lines: block)]
        block = []
      }
    } else if rx"^network *= *\{$".matches(plain) {
      block = [line]
    } else {
      head += [line]
    }
  }
  Config(head: [@head, @block], networks:)
}

## The text of CONFIG.
export pure render_config(config: Config) -> Str {
  let blocks: List[Str] = collect { for network in config.networks { yield @network.lines } }
  f"{[@config.head, @blocks].join("\n")}\n"
}

pure value_of(lines: List[Str], key: Str) -> Str {
  for line in lines {
    let plain = line.trim()
    return plain[key.byte_len() + 1..] when plain.starts_with(f"{key}=")
  }
  ""
}

# wpa_supplicant writes a name as hex or, when all of it is printable, in quotes.
pure ssid_hex(value: Str) -> Str {
  if value.starts_with("\"") and value.ends_with("\"") and value.byte_len() > 1 {
    bytes.from_text(value.byte_slice(1, value.byte_len() - 2)).hex()
  } else {
    value.lower()
  }
}

## CONFIG without the network SSID.
export pure without(config: Config, ssid: Str) -> Config {
  {...config, networks: [network for network in config.networks if network.ssid != ssid]}
}

## CONFIG with the network SSID ahead of all others, so that it is taken when several are in range. KEY is the key derived from its password, or null for a network without one.
export pure with_network(config: Config, ssid: Str, key: Str?) -> Config {
  let others = without(config, ssid)
  let security = if let derived = key { ["key_mgmt=WPA-PSK WPA-PSK-SHA256", "proto=RSN", "pairwise=CCMP", "ieee80211w=1", f"psk={derived}"] } else { ["key_mgmt=NONE"] }
  add(others, ssid, security)
}

## CONFIG with the saved network SSID ahead of all others.
export pure preferred(config: Config, ssid: Str) -> Config {
  let kept: List[Str] = collect {
    for network in config.networks {
      yield @[line.trim() for line in network.lines[1..network.lines.len() - 1] if ! rx"^ *\t*(ssid|priority)=".matches(line)] when network.ssid == ssid
    }
  }
  add(without(config, ssid), ssid, kept)
}

pure add(others: Config, ssid: Str, fields: List[Str]) -> Config {
  var priority = 1
  for network in others.networks { priority = network.priority + 1 when network.priority >= priority }
  let lines = ["network={", f"\tssid={ssid}", @[f"\t{field}" for field in fields], f"\tpriority={priority}", "}"]
  {...others, networks: [@others.networks, Saved(ssid:, priority:, lines:)]}
}

## CONFIG for joining FOUND with KEY, which is null when no password was given.
export pure joined(config: Config, found: Network, key: Str?) -> Result[Config, Error] {
  let name = name_of(found.ssid) ?? found.ssid
  let saved = [network for network in config.networks if network.ssid == found.ssid]
  match found.protection {
    Open => {
      guard key == null else { fail f"{name} takes no password" }
      guard saved.is_empty() or value_of(saved[0].lines, "key_mgmt") == "NONE" else { fail f"{name} is saved with a password, but the one in range has none; if that is right, forget it first" }
      with_network(config, found.ssid, null)
    }
    Password => {
      if key != null { return with_network(config, found.ssid, key) }
      guard ! saved.is_empty() else { fail f"{name} needs a password" }
      preferred(config, found.ssid)
    }
    Other => { fail f"{name} uses a protection that isn't supported, such as WPA3 without WPA2, WEP or a user name" }
  }
}

# The name in the information elements that an access point sends, in hex. Each has a byte for its kind and one for its length, and the name has kind 0.
pure element_ssid(elements: Str) -> Str {
  var at = 0
  while at + 4 <= elements.byte_len() {
    let end = at + 4 + ((HEX.find(elements[at + 2..at + 3]) ?? 0) * 16 + (HEX.find(elements[at + 3..at + 4]) ?? 0)) * 2
    return "" when end > elements.byte_len()
    return elements[at + 4..end] when elements[at..at + 2] == "00"
    at = end
  }
  ""
}

# What FLAGS such as [WPA2-PSK-CCMP][ESS] say about the protection.
pure protection_of(flags: Str) -> Protection {
  if rx"\[(WPA2|RSN)-[^\]]*PSK[^\]]*CCMP".matches(flags) {
    Password
  } else if rx"WPA|RSN|WEP|OWE|OSEN".matches(flags) {
    Other
  } else {
    Open
  }
}

## One network from an answer to BSS, or null when its name is hidden or it was not heard lately. wpa_supplicant remembers a network for minutes after it is gone.
## CURRENT is the id of the one that wlan0 is connected to, which counts as heard, or "".
export pure parse_network(answer: Str, current: Str = "") -> Network? {
  let lines = answer.lines() |> collect
  let ssid = element_ssid(value_of(lines, "ie"))
  return null when rx"^(00)*$".matches(ssid)
  return null when (value_of(lines, "age").parse_int() ?? 0) > HEARD_SECONDS and (current == "" or value_of(lines, "id") != current)
  Network(ssid:, signal: value_of(lines, "level").parse_int() ?? -100, protection: protection_of(value_of(lines, "flags")))
}

proc open_control() -> Result[Control, Error] {
  guard fp"/sys/class/net/{INTERFACE}".exists()? else { fail "this machine has no Wi-Fi adapter" }
  guard CONTROL.exists()? else { fail "Wi-Fi isn't ready yet; try again in a moment" }
  let numbers = linux.net_constants()
  let fd = linux.socket(numbers.AF_UNIX, numbers.SOCK_DGRAM)?
  OWN_ADDRESS.remove()
  linux.bind(fd, {family: "unix", address: OWN_ADDRESS.display(), port: 0, scope_id: 0})
  linux.connect(fd, {family: "unix", address: CONTROL.display(), port: 0, scope_id: 0})
  let control = Control(fd:)
  guard ask(control, "ATTACH")? == "OK" else { fail "wpa_supplicant sends no events" }
  control
}

proc close_control(control: Control) {
  unix.close_fd(control.fd)
  OWN_ADDRESS.remove()
}

proc receive(control: Control, wait_ms: Int) -> Result[Str?, Error] {
  return null when unix.poll_fd(control.fd, ["readable"], timeout_ms: wait_ms)?.is_empty()
  linux.recvfrom(control.fd, 65536)?.data.decode_lossy()
}

# Send COMMAND and return the answer. An event that comes before the answer starts with its level, such as <3>.
proc ask(control: Control, command: Str) -> Result[Str, Error] {
  let _ = linux.sendto(control.fd, bytes.from_text(command))?
  for _ in range(100) {
    guard let answer = receive(control, 10000)? else { fail "wpa_supplicant did not answer" }
    return answer.trim() when ! rx"^<[0-9]>".matches(answer)
  }
  fail "wpa_supplicant did not answer"
}

# The next event that has one of WORDS in it, or null when none came until DEADLINE.
proc await_event(control: Control, words: List[Str], deadline: Int) -> Result[Str?, Error] {
  while true {
    let left = (deadline - time.monotonic()?) / 1000000
    return null when left <= 0
    if let event = receive(control, left)? {
      return event when rx"^<[0-9]>".matches(event) and ! [word for word in words if word in event].is_empty()
    }
  }
  null
}

# Of two networks with one name, the one with protection, so that an open one can't take the place of the network a person means, and then the nearer one.
pure stronger(known: Network, found: Network) -> Network {
  let known_open = known.protection == .Open
  if known_open != (found.protection == .Open) {
    if known_open { found } else { known }
  } else if known.signal < found.signal {
    found
  } else {
    known
  }
}

# Look for networks, and once more when WANTED was not heard, or nothing was without a WANTED: an access point's answer can get lost.
proc scan(control: Control, wanted: Str = "") -> Result[List[Network], Error] {
  let heard = sweep(control)?
  return Ok(heard) when if wanted == "" { ! heard.is_empty() } else { wanted in [network.ssid for network in heard] }
  sweep(control)
}

proc sweep(control: Control) -> Result[List[Network], Error] {
  let deadline = time.monotonic()? + SCAN_SECONDS * 1000000000
  while true {
    let answer = ask(control, "SCAN")?
    break when answer == "OK"
    guard answer == "FAIL-BUSY" and time.monotonic()? < deadline else { fail "the Wi-Fi adapter can't look for networks" }
    time.sleep(500ms)
  }
  let _ = await_event(control, ["CTRL-EVENT-SCAN-RESULTS", "CTRL-EVENT-SCAN-FAILED"], deadline)?
  let current = if is_connected(control)? { value_of(ask(control, "BSS CURRENT")?.lines() |> collect, "id") } else { "" }
  var best: Map[Network] = {}
  var answer = ask(control, "BSS FIRST")?
  while answer != "" {
    if let found = parse_network(answer, current) {
      let known = best.get(found.ssid) ?? {...found, signal: -1000}
      best[found.ssid] = stronger(known, found)
    }
    answer = ask(control, f"BSS NEXT-{value_of(answer.lines() |> collect, "id")}")?
  }
  let weakest_first = best.values() |> sort-by .signal |> collect
  [weakest_first[weakest_first.len() - 1 - index] for index in range(weakest_first.len())]
}

proc is_connected(control: Control) -> Result[Bool, Error] {
  "wpa_state=COMPLETED" in ask(control, "STATUS")?.lines()
}

# The network that wlan0 is connected to, or "".
proc connected(control: Control) -> Result[Str, Error] {
  return "" unless is_connected(control)?
  element_ssid(value_of(ask(control, "BSS CURRENT")?.lines() |> collect, "ie"))
}

proc read_config() -> Result[Config, Error] {
  parse_config(CONFIG.read_text()?)
}

proc write_config(config: Config) {
  let directory = fs.open_root(CONFIG.parent())?
  defer directory.close()
  directory.write_atomic(fp"{CONFIG.name()}".require(RelPath)?, render_config(config), mode: 0o600, replace: "regular_or_absent")
}

proc derive_key(name: Str, password: Str) -> Result[Str, Error] {
  guard rx"^[ -~]{8,63}$".matches(password) else { fail "a Wi-Fi password has 8 to 63 characters without accents" }
  let secret = bytes.from_text(f"{password}\n")
  let answer = run.capture --text /usr/bin/wpa_passphrase $name < $secret
  for line in answer.stdout.lines() {
    let plain = line.trim()
    return plain[4..] when rx"^psk=[0-9a-f]{64}$".matches(plain)
  }
  fail "no key could be derived from the password"
}

## What wlan0 hears, what is saved and what it is connected to.
export type Overview = {networks: List[Network], saved: List[Str], connected: Str}

## Look for networks.
export proc look() [fs, net, process, time, error] -> Result[Overview, Error] {
  let control = open_control()?
  defer close_control(control)
  let networks = scan(control)?
  Overview(networks:, saved: [network.ssid for network in read_config()?.networks], connected: connected(control)?)
}

## Join the network SSID and save it. PASSWORD is null for a network without one, and for one that is saved. When joining fails or is interrupted, the configuration is as it was.
export proc join(ssid: Str, password: Str?) [fs, net, process, time, error] -> Result[Unit, Error] {
  guard let name = name_of(ssid) else { fail "this network's name isn't text that can be typed" }
  let control = open_control()?
  defer close_control(control)
  let found = [network for network in scan(control, ssid)? if network.ssid == ssid]
  guard ! found.is_empty() else { fail f"{name} is not in range" }
  let before = read_config()?
  let key = if let given = password { derive_key(name, given)? } else { null }
  let after = joined(before, found[0], key)?
  let refusal = if password == null { f"{name} refused the saved password; forget it and join it again" } else { f"{name} refused the password" }
  errdefer {
    write_config(before)
    let _ = ask(control, "RECONFIGURE")?
  }
  write_config(after)
  connect(control, ssid, name, refusal)
}

proc connect(control: Control, ssid: Str, name: Str, refusal: Str) -> Result[Unit, Error] {
  guard ask(control, "RECONFIGURE")? == "OK" else { fail "wpa_supplicant did not take the network" }
  let deadline = time.monotonic()? + JOIN_SECONDS * 1000000000
  while true {
    guard let event = await_event(control, ["CTRL-EVENT-CONNECTED", "reason=WRONG_KEY"], deadline)? else { fail f"{name} did not answer in time" }
    guard "reason=WRONG_KEY" not in event else { fail refusal }
    return Ok(()) when connected(control)? == ssid
  }
}

## Leave the network SSID if wlan0 is connected to it, and remove it with its key. Returns whether it was saved.
export proc forget(ssid: Str) [fs, net, process, time, error] -> Result[Bool, Error] {
  let before = read_config()?
  return false unless ssid in [network.ssid for network in before.networks]
  write_config(without(before, ssid))
  let control = match open_control() {
    Ok(opened) => opened
    Err(_) => { return true }
  }
  defer close_control(control)
  for line in ask(control, "LIST_NETWORKS")?.lines() |> drop(1) {
    let id = line.split("\t")[0]
    if ssid_hex(ask(control, f"GET_NETWORK {id} ssid")?) == ssid {
      guard ask(control, f"REMOVE_NETWORK {id}")? == "OK" else { fail "wpa_supplicant kept the network" }
    }
  }
  true
}
