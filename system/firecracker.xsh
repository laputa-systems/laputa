##! Experimental Firecracker driver for one direct-kernel Linux guest proof.
##!
##! The module owns the pinned Firecracker binary's API dance, serial console
##! redirection, per-run socket, and parent-death signal. It adds no network
##! device and never snapshots guest state. It is a Laputa-local helper for the
##! opt-in trust_guest experiment, not a general VM backend.

const FIRECRACKER_BINARY = ".out/asterinas-firecracker/bin/firecracker"
const API_SOCKET_NAME = "firecracker.sock"

## The direct-kernel guest inputs and explicit resource bounds for one boot.
export type FirecrackerGuest = {
  kernel: Path,
  initramfs: Path,
  disk: Path,
  boot_args: Str,
  run_dir: Path,
  vcpu_count: Int,
  memory_mib: Int,
}

## The spawned Firecracker process and its per-run console and diagnostics.
export type FirecrackerProcess = {
  pid: Int,
  serial_log: Path,
  firecracker_log: Path,
  run_dir: Path,
}

## A Firecracker launch or API failure.
export error FirecrackerError = Failed(message: Str)

proc firecracker_path() -> Result[Path, Error] {
  var candidates = []
  if fp"{FIRECRACKER_BINARY}".exists() {
    candidates += [fp"{FIRECRACKER_BINARY}"]
  }
  let module_path = (e"XSH_MODULE_PATH" ?? "").trim()
  for entry in module_path.split(":") {
    if entry != "" {
      let candidate = fp"{entry}/{FIRECRACKER_BINARY}"
      if candidate.exists() {
        candidates += [candidate]
      }
    }
  }
  for candidate in candidates {
    return Ok(candidate.resolve()?) when candidate.exists() and candidate.executable()
  }

  Err(FirecrackerError.Failed(f"Firecracker is not fetched at {FIRECRACKER_BINARY} under the repository root; run make firecracker-fetch"))
}

proc send_all(fd: Int, data: Bytes) {
  var offset = 0
  while offset < data.len() {
    let written = unix.write_fd(fd, data[offset..])?
    guard written > 0 else {
      return Err(FirecrackerError.Failed("Firecracker API socket accepted no bytes"))
    }
    offset += written
  }
}

proc response_body_offset(head: Str) -> Int {
  var length = 0
  for line in head.split("\r\n") {
    let lower = line.lower()
    if lower.starts_with("content-length:") {
      let found = lower.byte_slice(15, lower.byte_len()).trim().parse_int_decimal()
      if let Ok(value) = found {
        length = value
      }
    }
  }

  length
}

proc api_request(endpoint: Path, method: Str, route: Str, body: Str) {
  let fd = unix.connect_stream(endpoint, 2s)?
  defer unix.close_fd(fd)
  let body_bytes = bytes.from_text(body)
  let request = f"{method} {route} HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\nContent-Length: {body_bytes.len()}\r\nConnection: close\r\n\r\n"
  send_all(fd, bytes.concat([bytes.from_text(request), body_bytes]))
  var received = b""
  while received.len() <= 65536 {
    let ready = unix.poll_fd(fd, ["readable"], 5000)?
    guard "readable" in ready or "hangup" in ready else {
      return Err(FirecrackerError.Failed(f"{method} {route}: timed out waiting for the Firecracker API response"))
    }

    let chunk = unix.read_fd(fd, 4096)?
    guard !chunk.is_empty() else {
      break
    }
    received = bytes.concat([received, chunk])
    let text = received as Str
    let head_end = text.find("\r\n\r\n")
    if let end = head_end {
      let head = text[0..end]
      let body_length = response_body_offset(head)
      if received.len() >= end + 4 + body_length {
        let status_line = head.split("\r\n")[0]
        let status = status_line.split(" ")[1].parse_int_decimal()?
        guard status >= 200 and status < 300 else {
          return Err(FirecrackerError.Failed(f"{method} {route}: Firecracker API returned {status_line}: {text}"))
        }

        return
      }
    }
  }

  Err(FirecrackerError.Failed(f"{method} {route}: Firecracker API response exceeded 64 KiB"))
}

proc process_alive(pid: Int) -> Result[Bool, Error] {
  for entry in process.list()? |> where .pid == pid {
    return entry.status != "Z"
  }

  false
}

proc wait_for_api(endpoint: Path, pid: Int, timeout_ms: Int) {
  var waited = 0
  while waited < timeout_ms {
    if let Ok(fd) = unix.connect_stream(endpoint, 100ms) {
      unix.close_fd(fd)
      return
    }
    guard process_alive(pid) else {
      return Err(FirecrackerError.Failed("Firecracker exited before its API socket accepted connections"))
    }

    time.sleep(10ms)
    waited += 110
  }

  Err(FirecrackerError.Failed("Firecracker API socket did not accept connections within 5s"))
}

## Boot one direct-kernel guest under Firecracker over a fresh per-run API socket.
export proc firecracker_launch(guest: FirecrackerGuest) [fs, process, env, net, io, time, error] -> Result[FirecrackerProcess, Error] {
  guard guest.vcpu_count >= 1 and guest.memory_mib >= 64 else {
    return Err(FirecrackerError.Failed(f"Firecracker needs explicit vCPU and memory bounds, found vcpu_count={guest.vcpu_count} memory_mib={guest.memory_mib}"))
  }
  guard guest.kernel.exists() and guest.initramfs.exists() and guest.disk.exists() else {
    return Err(FirecrackerError.Failed("Firecracker guest needs an existing kernel, initramfs, and writable disk"))
  }
  let binary = firecracker_path()?
  let setpriv = process.which("setpriv")?
  let kernel = guest.kernel.resolve()?
  let initramfs = guest.initramfs.resolve()?
  let disk = guest.disk.resolve()?
  let planned_run_dir = path.absolute(guest.run_dir)?
  planned_run_dir.mkdir()
  let run_dir = planned_run_dir.resolve()?
  let socket_path = fp"{run_dir}/{API_SOCKET_NAME}"
  guard !socket_path.exists() else {
    return Err(FirecrackerError.Failed(f"Firecracker API socket already exists; each run needs a fresh run directory: {socket_path}"))
  }

  let serial_log = fp"{run_dir}/serial.log"
  let firecracker_log = fp"{run_dir}/firecracker.log"
  let stderr_log = fp"{run_dir}/firecracker.stderr.log"
  let guest_id = f"laputa{hash.sha256(run_dir.bytes()).hex().byte_slice(0, 16)}"
  let argv = [
    setpriv.display(),
    "--pdeathsig", "KILL",
    "--",
    binary.display(),
    "--api-sock", API_SOCKET_NAME,
    "--enable-pci",
    "--id", guest_id,
    "--log-path", firecracker_log.display(),
    "--level", "Warning",
  ]
  let spawned = process.spawn(process.command_argv(setpriv, argv, run_dir, stdout: serial_log, stderr: stderr_log))?
  let pid = spawned.pid
  let endpoint = fp"/proc/{pid}/cwd/{API_SOCKET_NAME}"
  match wait_for_api(endpoint, pid, 5000) {
    Ok(_) => {},
    Err(problem) => {
      match process.kill(pid, signal: "KILL") {
        Ok(_) | Err(_) => {},
      }
      return Err(problem)
    },
  }

  let machine = json.encode({vcpu_count: guest.vcpu_count, mem_size_mib: guest.memory_mib})?
  api_request(endpoint, "PUT", "/boot-source", json.encode({
    kernel_image_path: kernel.display(),
    initrd_path: initramfs.display(),
    boot_args: guest.boot_args,
  })?)
  api_request(endpoint, "PUT", "/machine-config", machine)
  api_request(endpoint, "PUT", "/drives/store", json.encode({
    drive_id: "store",
    path_on_host: disk.display(),
    is_root_device: false,
    is_read_only: false,
  })?)
  api_request(endpoint, "PUT", "/actions", json.encode({action_type: "InstanceStart"})?)
  Ok({pid: pid, serial_log: serial_log, firecracker_log: firecracker_log, run_dir: run_dir})
}
