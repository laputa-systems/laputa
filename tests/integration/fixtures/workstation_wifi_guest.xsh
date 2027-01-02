##! What the Wi-Fi drills in a Workstation guest share: the access points on the other simulated radios, the wifi command, the cable, and the launcher entry.
use drill-guest as guest
use lib.nl80211 as nl
use qemu-workstation-input as input
use qemu-workstation-proof as desk

## Where the drill's setup puts its files.
export const DRILL = p"/usr/lib/laputa-drill"
## The command of the desktop user.
export const WIFI = "/usr/bin/wifi"
const AIR = p"/run/laputa-drill"
## The subnet of the home network.
export const HOME_NET = [192, 0, 2]
## The access point in the home network.
export const ACCESS_POINT = "192.0.2.1"
# What the access point's side resolves every name to. The cable leads nowhere but to its own gateway.
const FAR = "203.0.113.9"
const CABLE_GATEWAY = "10.0.2.2"
const CABLE_ADDRESS = "10.0.2.15"
const CABLE_CARRIER = p"/sys/class/net/eth0/carrier"
const SKIP_DEAD_LINKS = "net.ipv4.conf.all.ignore_routes_with_linkdown"
const SET_WIPHY_NETNS = 49
const ATTR_PID = 82
## The name of the home network.
export const NAME = "Café Laputa"
## Its password.
export const PASSWORD = "correct horse 7"
## Another password.
export const WRONG = "wrong horse 77"
## A password of keys that every keyboard has.
export const TYPED = "3b3b3b3b"
const KEY_B = 48
const KEY_1 = 2
const KEY_3 = 4
const KEY_ENTER = 28

## Run the command `wifi` with WORDS as the desktop user.
export proc wifi(words: List[Str], input_text: Str = "") -> Result[guest.Answer, Error] {
  guest.as_user([WIFI, @words], input_text)
}

## Hand RADIOS to the program with the access points, wlan1 last, because it starts with that one. The caller keeps the handle, because a program ends with the scope of its handle.
export proc start_air(radios: List[Str] = ["wlan1"]) -> Result[ProcessHandle, Error] {
  AIR.mkdir()
  AIR.chmod(0o700)
  let log = fp"{AIR}/air.log"
  let server = spawn process.command_argv(p"/usr/bin/unshare", ["unshare", "-n", "-m", "/usr/bin/xsh", f"{DRILL}/ap.xsh", f"{AIR}/wanted", f"{AIR}/started"], stdout: log, stderr: log)?
  let own = fp"{AIR}/pid"
  desk.wait_file(own, "the access point's program did not start", 20)
  let client = nl.connect()?
  for name in radios {
    let radio = nl.find_interface(client, name)?
    guard radio != null else { fail f"the kernel has no simulated radio {name}" }
    let _ = nl.request(client, SET_WIPHY_NETNS, [nl.attr_u32(nl.ATTRS.wiphy, radio.phy)?, nl.attr_u32(ATTR_PID, own.read_text()? as Int)?])?
  }
  nl.disconnect(client)
  server
}

## What gives a network the password PASSWORD, in the words of the access point that is there. The reference one offers management protection, which is optional with WPA2.
export proc protected(password: Str) -> Result[List[Str], Error] {
  if (DRILL / "hostapd").exists()? {
    ["wpa=2", "wpa_key_mgmt=WPA-PSK", "rsn_pairwise=CCMP", "ieee80211w=1", f"wpa_passphrase={password}"]
  } else {
    ["key_mgmt=WPA-PSK", "proto=RSN", "pairwise=CCMP", f"psk=\"{password}\""]
  }
}

## Send the network with the name SSID in hex from every one of RADIOS, or nothing.
export proc on_air(ssid: Str, security: List[Str], subnet: List[Int] = HOME_NET, radios: List[Str] = ["wlan1"]) {
  let text = if ssid == "" { "" } else { json.encode({ssid, security, subnet, radios})? }
  let wanted = fp"{AIR}/wanted"
  let next = fp"{AIR}/next"
  next.write(text)
  next.rename(to: wanted, overwrite: true)
  for _ in range(200) {
    return when (fp"{AIR}/started".read_text() ?? "-") == text
    time.sleep(100ms)
  }
  fail f"the access point did not follow: {fp"{AIR}/air.log".read_text() ?? ""} {fp"{AIR}/wlan1.log".read_text() ?? ""}"
}

## The name NAME as the hex that the wifi command and the access point use.
export pure hex(name: Str) -> Str {
  bytes.from_text(name).hex()
}

## Whether ADDRESS answers a ping.
export proc reaches(address: Str = ACCESS_POINT) -> Result[Bool, Error] {
  process.run(process.command_argv(p"/usr/lib/xsh/core/ping", ["ping", "-c", "1", "-W", "1", address], stdout: p"/dev/null", stderr: p"/dev/null"))?.ok
}

## The milliseconds until the access point answers, or null after SECONDS.
export proc reached_within(seconds: Int, wanted: Bool = true) -> Result[Int?, Error] {
  let started = time.monotonic()?
  while time.monotonic()? - started < seconds * 1000000000 {
    return (time.monotonic()? - started) / 1000000 when reaches()? == wanted
    time.sleep(300ms)
  }
  null
}

## Join NAME while looking at the arguments of every process, which any user can read.
export proc join_watched(name: Str, password: Str) -> Result[guest.Answer, Error] {
  let output = p"/run/laputa-drill-join"
  let child = spawn process.command_argv(p"/usr/bin/su", ["su", "-p", "laputa", "-s", "/usr/bin/xsh", WIFI, "join", name], p"/home/laputa", {HOME: "/home/laputa", PATH: "/usr/bin:/bin"}, stdin: bytes.from_text(f"{password}\n"), stdout: output, stderr: output)?
  var looks = 0
  var shown = ""
  var ended = process.wait_timeout([child], 1ms)?
  while ended == null {
    for entry in process.list()? {
      let arguments = (fp"/proc/{entry.pid}/cmdline".read_bytes() ?? b"").decode_lossy()
      shown = arguments when password in arguments or "psk=" in arguments
    }
    looks += 1
    ended = process.wait_timeout([child], 20ms)?
  }
  guest.expect("password-not-in-arguments", shown == "" and looks > 20, f"{looks} looks at all processes")
  let said = output.read_text()?
  guest.Answer(code: if "Connected to" in said { 0 } else { 1 }, said:)
}

## Every form in which a program could keep PASSWORD for the network NAME: as it is, in base64, and the WPA2 key made of both as bytes, in hex and in base64.
export proc stored_forms(password: Str, name: Str) -> Result[List[Bytes], Error] {
  let plain = bytes.from_text(password)
  let key = crypto.pbkdf2_hmac_sha1(plain, bytes.from_text(name), 4096, 32)?
  [plain, bytes.from_text(plain.base64()), key, bytes.from_text(key.hex()), bytes.from_text(key.base64())]
}

## The files that the system wrote and that hold one of SECRETS, without OWN, where the keys belong.
export proc found_in_files(secrets: List[Bytes], own: Path? = null) -> Result[List[Str], Error] {
  collect {
    for place in [p"/run", p"/var", p"/tmp", p"/home", p"/etc"] {
      for entry in fs.walk(place, gitignore: false, hidden: true)? {
        continue when entry.kind != "file" or entry.path == own or entry.path.starts_with(AIR) or entry.size > 32MiB
        let held = entry.path.read_bytes() ?? b""
        yield f"{entry.path}" when ! [secret for secret in secrets if secret in held].is_empty()
      }
    }
  }
}

## The default routes.
export proc routes() -> Result[Str, Error] {
  [line for line in (run.text p"/usr/bin/ip" "route").lines() if "default" in line].join("; ")
}

## What the launcher starts: the command of its entry, in a terminal.
export proc from_launcher(session: desk.Session, keyboard: Int) {
  let _ = wifi(["forget", NAME])?
  on_air(hex(NAME), protected(TYPED)?)
  var listed = ""
  for _ in range(20) {
    listed = wifi([])?.said
    break when NAME in listed
    time.sleep(1s)
  }
  guest.expect("launcher-listed", NAME in listed, listed)
  let count = guest.start_entry(session, "wifi")?
  guest.wait_entry(session, "wifi", count)
  time.sleep(12s)
  input.chord(keyboard, [KEY_1])
  input.chord(keyboard, [KEY_ENTER])
  time.sleep(2s)
  guest.expect("launcher-asks", desk.desktop(session.socket)?.windows.len() == count + 1, "its window waits for the password")
  for _ in range(4) {
    input.chord(keyboard, [KEY_3])
    input.chord(keyboard, [KEY_B])
  }
  time.sleep(1s)
  desk.say("LAPUTA_PROOF_SCREENSHOT wifi-password")
  time.sleep(3s)
  input.chord(keyboard, [KEY_ENTER])
  let took = reached_within(60)?
  guest.expect("launcher-join", took != null, f"picked by number, with the password typed, {took ?? -1} ms after Enter")
  time.sleep(2s)
  desk.say("LAPUTA_PROOF_SCREENSHOT wifi-joined")
  time.sleep(3s)
  guest.close_entry(session, keyboard, "wifi", count)
}

## The address a new connection to ADDRESS would come from, which tells the link it takes. Nothing is sent.
export proc source_to(address: Str) -> Result[Str, Error] {
  let numbers = linux.net_constants()
  let fd = linux.socket(numbers.AF_INET, numbers.SOCK_DGRAM)?
  defer unix.close_fd(fd)
  if linux.connect(fd, {family: "inet", address, port: 9, scope_id: 0}) is Err(_) { return Ok("no route") }
  linux.getsockname(fd)?.address
}

## Whether a TCP connection to ADDRESS opens at once.
export proc connects(address: Str) -> Result[Bool, Error] {
  let numbers = linux.net_constants()
  let fd = linux.socket(numbers.AF_INET, numbers.SOCK_STREAM.bit_or(numbers.SOCK_NONBLOCK))?
  defer unix.close_fd(fd)
  let _ = linux.connect(fd, {family: "inet", address, port: 80, scope_id: 0})
  # A refused connection is writable too, but has no peer.
  let _ = unix.poll_fds([{fd, events: ["writable"]}], 300ms)?
  linux.getpeername(fd) is Ok(_)
}

proc since(started: Int) -> Result[Int, Error] {
  (time.monotonic()? - started) / 1000000
}

## Pull or plug the cable, and return when the guest noticed.
export proc cable(plugged: Bool) -> Result[Int, Error] {
  guest.host(if plugged { "cable in" } else { "cable out" })
  for _ in range(2000) {
    return time.monotonic() when CABLE_CARRIER.read_text()?.trim() == (if plugged { "1" } else { "0" })
    time.sleep(5ms)
  }
  fail "the cable did not change"
}

## Plug the cable, and wait until new connections take it.
export proc back_on_cable() {
  let plugged = cable(true)?
  while since(plugged)? < 30000 {
    break when source_to(FAR)? == CABLE_ADDRESS and reaches(CABLE_GATEWAY)?
    time.sleep(20ms)
  }
  let took = since(plugged)?
  guest.expect("cable-back", took < 30000, f"new connections took the cable again after {took} ms")
}

## Wi-Fi is joined and the cable is in.
export proc changes_over() {
  let source = source_to(FAR)?
  let gateway = reaches(CABLE_GATEWAY)?
  let leaves = connects(FAR)?
  guest.expect("cable-first", source == CABLE_ADDRESS and gateway and ! leaves, f"with both links up, new connections come from {source}, the cable's gateway {if gateway { "answers" } else { "is silent" }}, and what only Wi-Fi reaches is {if leaves { "reached" } else { "not reached" }}")
  let pulled = cable(false)?
  while since(pulled)? < 30000 {
    break when connects(FAR)?
    time.sleep(20ms)
  }
  let connected = since(pulled)?
  let asking = time.monotonic()?
  let found = [entry.addr for entry in dns.resolve_host("changeover.test")?]
  let answered = since(asking)?
  let servers = [line.words()[1] for line in p"/etc/resolv.conf".read_text()?.lines() if line.starts_with("nameserver")]
  guest.expect("cable-out", connected < 30000 and FAR in found, f"a new connection through Wi-Fi after {connected} ms, and a name in {answered} ms from {servers.join(" or ")}")
  desk.say("LAPUTA_PROOF_SCREENSHOT wifi-only")
  time.sleep(3s)
  back_on_cable()

  linux.sysctl_set(SKIP_DEAD_LINKS, "0")
  let again = cable(false)?
  time.sleep(5s)
  let stuck = source_to(FAR)? == CABLE_ADDRESS and ! connects(FAR)?
  linux.sysctl_set(SKIP_DEAD_LINKS, "1")
  guest.expect("cable-out-control", stuck and connects(FAR)?, f"without {SKIP_DEAD_LINKS}, connections still took the dead cable {since(again)? / 1000} s later")
  back_on_cable()

  on_air("", [])
  guest.expect("wifi-lost", reached_within(20, false)? != null and source_to(FAR)? == CABLE_ADDRESS and reaches(CABLE_GATEWAY)?, "the cable goes on when the access point is off")
}

## The attacks on the doas policy. They leave it asking for a password, so nothing can use the wifi command after them.
export proc attacked() {
  let attacks = guest.as_user(["/usr/bin/xsh", f"{DRILL}/doas.xsh"])?
  guest.expect("doas", attacks.code == 0, attacks.said)
}

proc service_processes() -> Result[List[Str], Error] {
  [f"{entry.command} {entry.pid}" for entry in process.list()? if entry.parent_pid == 1] |> sort-by .
}

## The host compares when the desktop is there on machines whose network differs.
export proc desktop_start(session: desk.Session) {
  let _ = desk.wait_windows(session.socket, 1, "the session did not start with one terminal", 60)?
  let ticks = p"/proc/uptime".read_text()?.words()[0].split(".")
  let links = [entry.name for entry in fs.children(p"/sys/class/net")? if entry.name != "lo"] |> sort-by .
  guest.expect("desktop", true, f"{ticks[0] as Int * 1000 + ticks[1] as Int * 10} ms after the kernel started, with the links {links.join(" ")}")
  time.sleep(20s)
  let before = service_processes()?
  time.sleep(40s)
  let after = service_processes()?
  guest.expect("quiet", before == after, f"new since a minute ago: {[one for one in after if one not in before].join(", ")}")
}
