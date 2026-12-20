#!/bin/xsh

type ServiceReady = {name: Str, boottime_ns: Int}
type BootTimings = {first_userspace_boottime_ns: Int, service_ready_boottime_ns: List[ServiceReady]}

proc ready() -> Result[Bool] {
  let status = p"/run/xinit/oxish.json"
  return false unless status.exists()
  json.get(json.read(status)?, ["state"], "").require(Str)? == "running"
}

## The failed generation the launcher reports on a fallback boot, or empty.
## The id charset is restricted by the activation record, so no quoting is needed.
proc boot_failed_id(words: List[Str]) -> Result[Str, Error] {
  var found = ""
  for word in words {
    let trimmed = word.trim()
    if trimmed.starts_with("LAPUTA_FAILED_GENERATION=") and found == "" {
      found = trimmed.replace("LAPUTA_FAILED_GENERATION=", with: "")
    }
  }
  found
}

## Render one boot marker line. Only generation identity, service states,
## and digests enter the marker; secrets never do because no secret file is
## read.
proc boot_marker_line(id: Str, serial: Int, failed: Str, root_digest: Str, profile: Str, services: List[Record]) -> Result[Str, Error] {
  json.encode({
    format: "laputa-boot-marker-1",
    generation_id: id,
    boot_serial: serial,
    failed_generation: failed,
    root_digest,
    profile,
    services,
  })?
}

## Keep only the newest markers so the log stays bounded across reboots.
proc cap_marker_lines(lines: List[Str], keep: Int) -> List[Str] {
  return lines when lines.len() <= keep
  lines[lines.len() - keep..]
}

proc append_boot_marker(path_value: Path, line: Str) {
  path_value.parent.mkdir()
  var lines = []
  if path_value.exists() {
    lines = path_value.read_lines()? |> where .trim() != "" |> collect
  }
  lines = cap_marker_lines([@lines, line], 20)
  path_value.write_atomic(lines.join("\n") + "\n")
  fs.fsync(path_value)
}

proc ready_failure() -> Result[Str] {
  let units = collect {
    for item in g"/run/xinit/*.json" {
      let value = json.read(item)?
      let name = json.get(value, ["name"], "").require(Str)?
      continue when name == ""
      let state = json.get(value, ["state"], "").require(Str)?
      let restarts = json.get(value, ["restarts"], 0).require(Int)?
      yield f"{name}={state}/{restarts}"
    }
  }
  let log = p"/var/log/oxish/current"
  let text = if log.exists() { log.read_text()?.trim() } else { "absent" }
  let unit_line = units.join(" ")
  f"units={unit_line} log={text}"
}

## The first userspace boottime the rc.d hook recorded, or this process's
## boottime for a guest built before the hook.
proc first_userspace_boottime_ns() -> Result[Int, Error] {
  let probe = p"/run/laputa-boot-probe.json"
  if probe.exists() {
    let value = json.read(probe)?
    let recorded = json.get(value, ["first_userspace_boottime_ns"], 0).require(Int)?
    return Ok(recorded) when recorded > 0
  }
  time.boottime()?
}

proc observe_ready_services(seen: List[ServiceReady]) -> Result[List[ServiceReady], Error] {
  var entries = seen
  for item in g"/run/xinit/*.json" {
    if let Ok(value) = json.read(item) {
      let name = json.get(value, ["name"], "").require(Str)?
      continue when name == ""
      let state = json.get(value, ["state"], "").require(Str)?
      let is_ready = json.get(value, ["ready"], false).require(Bool)?
      continue when state != "running" or ! is_ready
      var found = false
      for entry in entries {
        if entry.name == name { found = true }
      }
      if ! found {
        entries += [ServiceReady(name:, boottime_ns: time.boottime()?)]
      }
    }
  }
  entries
}

proc wait_ready() -> Result[List[ServiceReady], Error] {
  var seen: List[ServiceReady] = []
  var ticks = 0
  while ticks < 900 {
    seen = observe_ready_services(seen)?
    return seen when ready()
    time.sleep(100ms)
    ticks += 1
  }
  p"/dev/console".write(f"LAPUTA_MAINTAINED_READY_FAILED {ready_failure()?}\n")
  fail "oxish did not reach running"
}

proc run_health() {
  let cmdline = p"/proc/cmdline".read_text()?.split(" ")
  let ids = cmdline |> where .starts_with("LAPUTA_GENERATION_ID=") |> collect
  let serials = cmdline |> where .starts_with("LAPUTA_BOOT_SERIAL=") |> collect
  return when ids.is_empty() and serials.is_empty()
  let cmdline_text = cmdline.join(" ")
  guard ids.len() == 1 and serials.len() == 1 else { fail f"ambiguous boot selection cmdline={cmdline_text}" }
  let id = ids[0].replace("LAPUTA_GENERATION_ID=", with: "")
  let serial = serials[0].replace("LAPUTA_BOOT_SERIAL=", with: "").trim() as Int

  let first_userspace_boottime_ns = first_userspace_boottime_ns()?
  let service_ready_boottime_ns = wait_ready()?
  let timings = BootTimings(first_userspace_boottime_ns:, service_ready_boottime_ns:)
  let sysctl_keys = [
    "net.ipv4.conf.all.rp_filter",
    "net.ipv4.conf.eth0.rp_filter",
    "net.ipv4.conf.all.accept_local",
    "net.ipv4.conf.eth0.accept_local",
    "net.ipv4.conf.all.route_localnet",
    "net.ipv4.conf.eth0.route_localnet",
    "net.ipv4.icmp_msgs_per_sec",
    "net.ipv4.icmp_msgs_burst",
    "net.ipv4.ip_local_port_range",
  ]
  let sysctls = collect {
    for key in sysctl_keys {
      yield f"{key}={linux.sysctl_get(key)?.trim()}"
    }
  }
  let sysctl_line = sysctls.join(" ")
  p"/dev/console".write(f"LAPUTA_MAINTAINED_SYSCTLS {sysctl_line}\n")
  let receipt = json.read(p"/run/laputa-running-generation.json")?
  let services: List[Record] = collect {
    for item in g"/run/xinit/*.json" {
      let value = json.read(item)?
      let name = json.get(value, ["name"], "").require(Str)?
      yield {name: name, state: json.get(value, ["state"], "").require(Str)?} when name != ""
    }
  }
  let report = {
    format: "laputa-guest-health-1",
    generation_id: id,
    boot_serial: serial,
    root_digest: json.get(receipt, ["generation_sha256"], "").require(Str)?,
    profile: json.get(receipt, ["profile"], "").require(Str)?,
    services,
    timings,
  }
  let encoded = json.encode(report)?
  p"/run/laputa-health.json".write_atomic(encoded + "\n")
  p"/dev/console".write(f"LAPUTA_ACTIVATION_HEALTH {encoded}\n")
  let marker = boot_failed_id(cmdline)? |> boot_marker_line(id, serial, _, report.root_digest, report.profile, services)?
  var pre_lines = []
  if p"/var/log/boot-markers.log".exists() {
    pre_lines = p"/var/log/boot-markers.log".read_lines()? |> where .trim() != "" |> collect
  }
  let laputa_files = collect {
    if p"/var/lib/laputa".exists() {
      for entry in fs.children(p"/var/lib/laputa")? {
        yield entry.name
      }
    }
  }
  p"/dev/console".write(f"LAPUTA_BOOT_STATE markers_before={pre_lines.len()} laputa_dir={laputa_files.join(",")}\n")
  p"/dev/console".write(f"LAPUTA_BOOT_MARKER {marker}\n")
  let _ = try {
    append_boot_marker(p"/var/log/boot-markers.log", marker)
  }
  if p"/var/log/boot-markers.log".exists() {
    let marker_lines = p"/var/log/boot-markers.log".read_lines()? |> where .trim() != "" |> collect
    p"/dev/console".write(f"LAPUTA_BOOT_MARKER_COUNT {marker_lines.len()}\n")
  }
}

proc main() {
  p"/dev/console".write("LAPUTA_MAINTAINED_HEALTH_START\n")
  match run_health() {
    Ok(_) => {}
    Err(problem) => {
      p"/dev/console".write(f"LAPUTA_MAINTAINED_HEALTH_FAILED {problem.message}\n")
    }
  }
}
