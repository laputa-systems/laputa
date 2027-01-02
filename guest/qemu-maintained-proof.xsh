#!/bin/xsh

const DISK_GROUP = 9

# The disk that holds "/": a partition's parent, or the whole device of an image without partitions.
proc root_disk() -> Result[Path] {
  for line in p"/proc/self/mountinfo".read_lines()? {
    let fields = line.split(" ")
    if fields[4] == "/" {
      let device = fp"/sys/dev/block/{fields[2]}".resolve()?
      let disk = if fp"{device}/partition".exists() { device.parent() } else { device }
      return Ok(fp"/dev/{disk.name()}")
    }
  }
  fail "no mounted root filesystem"
}

proc listener_ready() -> Result[Bool] {
  let status = p"/run/xinit/oxish.json"
  return false unless status.exists()
  json.get(json.read(status)?, ["state"], "down").require(Str)? == "running"
}

proc service_state(name: Str) -> Result[Str] {
  let status = fp"/run/xinit/{name}.json"
  wait until status.exists() within 90s every 100ms
  json.get(json.read(status)?, ["state"], "").require()?
}

proc unit_summary() -> Result[Str] {
  let parts = collect {
    for item in g"/run/xinit/*.json" {
      let value = json.read(item)?
      let name = json.get(value, ["name"], "").require(Str)?
      if name != "" {
        let state = json.get(value, ["state"], "").require(Str)?
        let restarts = json.get(value, ["restarts"], 0).require(Int)?
        yield f"{name}={state}/{restarts}"
      }
    }
  }
  parts.join(" ")
}

proc path_summary() -> Result[Str] {
  let marks = collect {
    for item in [
      p"/var/lib/dhcpc",
      p"/run/dhcpc",
      p"/run/dhcpc/eth0.status",
      p"/etc/resolv.conf",
      p"/usr/bin/dhcpc",
      p"/usr/bin/syslogd",
    ] {
      let present = item.exists()?
      yield f"{item}={present}"
    }
  }
  marks.join(" ")
}

proc lease_summary() -> Result[Str] {
  let status = p"/run/dhcpc/eth0.status"
  return "absent" unless status.exists()
  let text = status.read_text()?.trim()
  return "empty" when text == ""
  return text[..500] when text.byte_len() > 500
  text
}

proc listener_failure() -> Result[Str] {
  let units = unit_summary()?
  let state = p"/run/xinit/oxish.json"
  let state_text = if state.exists() { state.read_text()?.trim() } else { "absent" }
  let log = p"/var/log/oxish/current"
  let log_text = if log.exists() {
    let text = log.read_text()?.trim()
    if text.byte_len() > 4000 { text[..4000] } else { text }
  } else {
    "absent"
  }
  let tcp = p"/proc/net/tcp".read_text()?.trim()
  f"units={units} state={state_text} log={log_text} tcp={tcp}"
}

proc wait_state(name: Str, want: Str) {
  var waited = 0
  while waited < 30 {
    return when service_state(name)? == want
    time.sleep(1s)
    waited += 1
  }
  p"/dev/console".write(f"LAPUTA_MAINTAINED_STATUS units: {unit_summary()?}\n")
  p"/dev/console".write(f"LAPUTA_MAINTAINED_STATUS paths: {path_summary()?}\n")
  p"/dev/console".write(f"LAPUTA_MAINTAINED_STATUS lease: {lease_summary()?}\n")
  fail f"{name} never reached {want}"
}

proc supervised_network() -> Result[Str] {
  wait_state("logger", "running")
  wait_state("dhcp-eth0", "running")
  let lease = p"/run/dhcpc/eth0.status"
  wait until lease.exists() within 90s every 100ms
  var leased = ""
  var waited = 0
  while waited < 60 {
    leased = json.get(json.read(lease)?, ["state"], "").require(Str)?
    break when leased == "bound"
    time.sleep(1s)
    waited += 1
  }
  guard leased == "bound" else { fail f"dhcp lease is {leased}, not bound" }
  let resolv = p"/etc/resolv.conf".read_text()?
  guard "# Managed by dhcpc" in resolv else { fail "resolv.conf is not owned by dhcpc" }
  guard "nameserver" in resolv else { fail "resolv.conf names no server" }
  let route = p"/proc/net/route".read_text()?.trim().replace("\n", with: ";")
  p"/dev/console".write(f"LAPUTA_MAINTAINED_NETWORK route={route} lease={lease_summary()?}\n")
  p"/dev/console".write("LAPUTA_MAINTAINED_LOGGER_OK supervised syslog is running\n")
  p"/dev/console".write(f"LAPUTA_MAINTAINED_DHCP_OK lease is {leased} with a managed resolver\n")
  f"logger=running dhcp-eth0=running lease={leased}\n"
}

type ServiceEvent = {boot_id: Str, event: Str, service: Str, state: Str, monotonic_ms: Int}

# The event log tells the end of the boot before and where each service of this one stands now.
proc service_history() -> Result[Str] {
  let boot = p"/proc/sys/kernel/random/boot_id".read_text()?.trim()
  let events = [json.decode(line)?.require(ServiceEvent)? for line in p"/var/log/xinit/current".lines()?]
  let earlier = [one for one in events if one.boot_id != boot]
  let now = [one for one in events if one.boot_id == boot]
  guard "shutdown" in [one.event for one in earlier] and earlier[-1].event == "stopped" else { fail "the event log does not tell how the last boot ended" }
  guard now[0].event == "scan" else { fail f"this boot's events start with {now[0].event}" }
  var latest: Map[ServiceEvent] = {}
  for one in now { latest[one.service] = one }
  for name in ["logger", "oxish", "dhcp-eth0"] {
    let last = latest.get(name)?
    guard last.state == service_state(name)? else { fail f"the last event of {name} is {last.event} {last.state}" }
  }
  let ready = latest.get("oxish")?
  f"earlier={earlier.len()} now={now.len()} oxish={ready.event}@{ready.monotonic_ms}ms"
}

proc run_proof() {
  return unless "LAPUTA_MAINTAINED_PROOF_FLAG=1" in p"/proc/cmdline".read_text()?

  let cmdline = p"/proc/cmdline".read_text()?
  if "LAPUTA_BOOT_POLICY_PROOF=1" in cmdline {
    guard linux.sysctl_get("vm.swappiness")?.trim() == "17" else {
      fail "persistent sysctl configuration was not applied"
    }
    p"/dev/console".write("LAPUTA_BOOT_POLICY_PROOF_OK persistent sysctl applied\n")
  }
  if "LAPUTA_FIREWALL_FAILURE_PROOF=1" in cmdline {
    let firewall = p"/run/xinit/firewall.json"
    time.sleep(3s)
    if firewall.exists() {
      guard json.get(json.read(firewall)?, ["state"], "missing").require(Str)? != "running" else {
        fail "invalid firewall unexpectedly started"
      }
    }
    guard ! listener_ready() else { fail "oxish started after firewall failure" }
    let listener = p"/run/xinit/oxish.json"
    if listener.exists() {
      guard json.get(json.read(listener)?, ["pid"], 0).require(Int)? == 0 else {
        fail "oxish process started after firewall failure"
      }
    }
    p"/dev/console".write("LAPUTA_FIREWALL_FAILURE_PROOF_OK listener stayed down\n")
    process.kill(1, signal: "USR2")
    return
  }

  let device = root_disk()?
  let disk = fs.stat(device)?
  guard disk.kind == "block" and disk.uid == 0 and disk.gid == DISK_GROUP and disk.mode.bit_and(0o7777) == 0o660 else {
    fail f"the boot scan left {device} as {disk.uid}:{disk.gid} with mode {disk.mode}"
  }

  let applied = p"/etc/laputa/first-boot/applied".read_text()?
  let operator = applied.lines() |> where .starts_with("operator ") |> collect
  guard operator.len() == 1 else { fail "one provisioned operator required" }
  let name = operator[0].split(" ")[1]
  let keys = p"/etc/oxish/accounts"
  guard f"{name} ssh-ed25519 " in keys.read_text()? else { fail "operator account keys required" }
  let host_key = p"/etc/oxish/host_ed25519_key"
  wait until host_key.exists() within 90s every 100ms
  guard host_key.read_bytes()?.len() > 0 else { fail "persistent host key required" }
  var listening = listener_ready()?
  var waited = 0
  while ! listening and waited < 90 {
    time.sleep(1s)
    waited += 1
    listening = listener_ready()?
  }
  if ! listening {
    p"/dev/console".write(f"OXISH_DEBUG {listener_failure()?}\n")
    fail "oxish did not listen"
  }
  wait until p"/run/laputa-health.json".exists() within 90s every 100ms
  let files = [host_key, keys, p"/etc/passwd", p"/etc/group", p"/etc/shadow", p"/etc/hostname", p"/etc/laputa/first-boot/applied"]
  let hashes = [hash.sha256(item)?.hex() for item in files].join("\n") + "\n" + supervised_network()?
  let baseline = p"/var/lib/laputa/maintained-proof-before-reboot"
  if baseline.exists() {
    let prior = baseline.read_text()?
    if prior == hashes {
      p"/dev/console".write(f"LAPUTA_MAINTAINED_EVENTS_OK {service_history()?}\n")
      p"/dev/console".write("LAPUTA_MAINTAINED_PROOF_OK identity survived guest reboot\n")
    } else {
      p"/dev/console".write(f"LAPUTA_MAINTAINED_BASELINE_MISMATCH prior={prior} current={hashes}\n")
      fail "identity changed across reboot"
    }
  } else {
    baseline.write(hashes)
    fs.fsync(baseline)
    fs.fsync(baseline.parent)
    p"/dev/console".write("LAPUTA_MAINTAINED_PROOF_READY rebooting through pid 1\n")
    process.kill(1, signal: "TERM")?
  }
}

proc main() -> Result[Unit, Error] {
  match run_proof() {
    Ok(_) => {}
    Err(problem) => {
      p"/dev/console".write(f"LAPUTA_MAINTAINED_PROOF_FAILED {problem.message}\n")
      return Err(problem)
    }
  }
}
