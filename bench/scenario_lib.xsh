##! Benchmark scenario oracles and process-group handling.

## Status facts the service oracle reads; absent fields read as false or zero.
export type ServiceState = {pid: Int, wanted_down: Bool, running: Bool, ready: Bool}

## One guest service ready transition on CLOCK_BOOTTIME.
export type ServiceReadyTiming = {name: Str, boottime_ns: Int}

## Guest boot clock readings parsed from the profile proof's timing lines.
export type BootTimings = {
  first_userspace_boottime_ns: Int,
  profile_marker_boottime_ns: Int,
  service_ready_boottime_ns: List[ServiceReadyTiming],
}

type PlanNode = {artifact_key: Str, proof_key: Str}

type Plan = {nodes: List[PlanNode]}

type IndexRow = {
  artifact_key: Str,
  proof_key: Str,
  tarball: Str,
  metadata: Str,
  proof: Str,
  sha256: Str,
  metadata_sha256: Str,
  proof_receipt_sha256: Str,
}

type Receipt = {proof_key: Str}

# regex rejects NUL input, and a serial log may hold any byte.
pure printed(console: Bytes, marker: Str) -> Bool {
  ! [text for text in console.strings(min_len: marker.byte_len()) if marker in text].is_empty()
}

## The proof-failed marker appears on the serial console.
export pure boot_failed(console: Bytes) -> Bool {
  printed(console, "LAPUTA_TINYLAND_GHOSTTY_PROOF_FAILED")
}

## The serial console shows the proof succeeded and did not fail.
export pure boot_oracle(console: Bytes) -> Bool {
  printed(console, "LAPUTA_TINYLAND_GHOSTTY_PROOF_READY") and ! boot_failed(console)
}

pure boottime_ns_field(words: List[Str]) -> Int {
  for word in words {
    if word.starts_with("boottime_ns=") {
      return word.replace("boottime_ns=", with: "").parse_int() ?? -1
    }
  }
  -1
}

## Parse the guest boot-clock phase lines the profile proof writes.
export pure boot_timings(console: Bytes) -> BootTimings {
  var first_userspace = 0
  var profile_marker = 0
  var services: List[ServiceReadyTiming] = []
  let text = console.utf8() ?? ""
  for line in text.lines() {
    if line.starts_with("LAPUTA_TINYLAND_T ") {
      let words = line.split(" ")
      continue when words.len() < 2
      let label = words[1]
      let stamp = boottime_ns_field(words[2..])
      continue when stamp < 0
      if label == "first-userspace" and first_userspace == 0 {
        first_userspace = stamp
      } else if label.starts_with("service-ready-") {
        let name = label.replace("service-ready-", with: "")
        if name != "" and [entry for entry in services if entry.name == name].is_empty() {
          services += [{name, boottime_ns: stamp}]
        }
      } else if label == "profile-ready" {
        profile_marker = stamp
      }
    } else if line.starts_with("LAPUTA_TINYLAND_GHOSTTY_PROOF_READY") {
      let words = line.split(" ")
      let stamp = boottime_ns_field(words[1..])
      if stamp > 0 {
        profile_marker = stamp
      }
    }
  }
  {
    first_userspace_boottime_ns: first_userspace,
    profile_marker_boottime_ns: profile_marker,
    service_ready_boottime_ns: services,
  }
}

## Read the oracle fields from a decoded xinit status document.
export pure service_state(value: Any) -> ServiceState {
  let desired = (json.get(value, ["desired"]) ?? "").require(Str) ?? ""
  let state = (json.get(value, ["state"]) ?? "").require(Str) ?? ""
  {
    pid: (json.get(value, ["pid"]) ?? 0).require(Int) ?? 0,
    wanted_down: desired == "down",
    running: state == "running",
    ready: (json.get(value, ["ready"]) ?? false).require(Bool) ?? false,
  }
}

## A stopped service became a running, ready service owned by the notifier.
export pure service_oracle(before: ServiceState, after: ServiceState, notified: Int) -> Bool {
  before.pid == 0 and before.wanted_down and after.pid > 0 and after.ready and after.running and after.pid == notified
}

proc digest(file: Path) [fs, error] -> Str {
  hash.digest_file(file, "sha256")?.hex()
}

proc fetch(url: Str, limit: Duration) -> Result[Bytes] {
  return fp"{url.replace("file://", with: "")}".read_bytes()? when url.starts_with("file://")
  # net.request caps a response body at 10 MiB unless told otherwise; package
  # payloads are larger.
  let response = net.request({method: "GET", url, timeout: limit, max_body_bytes: 4294967296})?
  fail f"HTTP {response.status} from {url}" when response.status < 200 or response.status >= 300
  response.body
}

## Every planned artifact is indexed once and matches the store's bytes.
export proc publish_oracle(plan: Any, store: Path, url: Str) [fs, net, error] -> Result[Bool, Error] {
  let rows = json.decode(fetch(f"{url}/index.json", 10s)?.utf8()?)?.require(List[IndexRow])?
  let nodes = plan.require(Plan)?.nodes
  return false when nodes.is_empty() or rows.len() != nodes.len()
  for node in nodes {
    let matches = [row for row in rows if row.artifact_key == node.artifact_key and row.proof_key == node.proof_key]
    return false when matches.len() != 1
    let row = matches[0]
    let artifact = fp"{store}/v2/sha256/{node.artifact_key}"
    let receipt = json.read(fp"{artifact}/artifact.json")?.require(Receipt)?
    let proof = if receipt.proof_key == node.proof_key {
      fp"{artifact}/proof.json"
    } else {
      fp"{store}/v2/proofs/{node.artifact_key}/{node.proof_key}.json"
    }
    return false when row.proof_receipt_sha256 != digest(proof)
    let served = [
      {path: row.tarball, expected: digest(fp"{artifact}/payload.tar.gz")},
      {path: row.metadata, expected: row.metadata_sha256},
      {path: row.proof, expected: row.proof_receipt_sha256},
    ]
    for item in served {
      return false when hash.sha256(fetch(f"{url}/{item.path}", 30s)?).hex() != item.expected
    }

    return false when row.sha256 != digest(fp"{artifact}/payload.tar.gz")
  }

  true
}

## A live, unreaped-or-running process; a zombie has already exited.
export proc running(pid: Int) [fs] -> Bool {
  # /proc/PID/stat puts the state after the parenthesized command name, which
  # may itself contain spaces and parentheses.
  if let Ok(text) = fp"/proc/{pid}/stat".read_text() {
    let fields = text.split(") ")
    ! fields[-1].starts_with("Z")
  } else {
    false
  }
}

proc signal_group(pgid: Int, signal: Str) [process, error] {
  if let Err(failure) = process.kill_group(pgid, signal) {
    # ESRCH: every member has already exited.
    fail failure.message when failure.errno != 3
  }
}

proc exited_within(pid: Int, limit_ms: Int) -> Bool {
  let deadline = time.monotonic()? + limit_ms * 1000000
  while running(pid) {
    return false when time.monotonic()? >= deadline
    time.sleep(10ms)
  }

  true
}

## Terminate the group a child leads and require that no other member survives.
export proc stop_group(leader: Int) [fs, process, time, error] {
  signal_group(leader, "TERM")
  if ! exited_within(leader, 10000) {
    signal_group(leader, "KILL")
    fail f"process did not exit: {leader}" unless exited_within(leader, 10000)
  }

  for _ in range(100) {
    return when [entry for entry in process.list()? if entry.pgrp == leader and entry.pid != leader].is_empty()
    time.sleep(10ms)
  }

  fail f"process group survived: {leader}"
}

## Stop every group led by a direct child, for a driver that has been signalled.
export proc stop_children() [fs, process, time, error] {
  let own = process.current_pid()?
  let leaders = [entry.pid for entry in process.list()? if entry.parent_pid == own and entry.pgrp == entry.pid]
  for leader in leaders {
    stop_group(leader)
  }
}

## Resolve the locally built XSH test image pinned by its definition's digest.
export proc service_image(xsh_root: Path) [fs, process, error] -> Result[Str, Error] {
  let dockerfile = fp"{xsh_root}/Dockerfile.test"
  fail f"missing XSH test image definition: {dockerfile}" unless dockerfile.is_file() ?? false
  let image = f"xsh-test:{digest(dockerfile)[..16]}"
  let inspected = run.capture --text docker image inspect $image
  fail f"missing pinned XSH test image {image}; build it with make host-xsh" unless inspected.status.ok
  image
}
