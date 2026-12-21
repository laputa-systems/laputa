##! Experimental Firecracker driver for one direct-kernel Linux guest proof.
##!
##! The module owns the pinned Firecracker binary's API dance, serial console
##! redirection, per-run socket, and parent-death signal. It adds no network
##! device. It is a Laputa-local helper for the opt-in trust_guest experiment,
##! not a general VM backend.
##!
##! A guest launched interactively takes lines on its serial console. A guest
##! that has reached its readiness barrier, with no per-run state, can be
##! snapshotted once and restored many times. Each restore is a fresh process
##! and API socket over its own writable disk; the snapshot files are only
##! read, and the restored guest still has the identity and random pool it had
##! at the barrier until its own code replaces them.

const FIRECRACKER_BINARY = ".out/asterinas-firecracker/bin/firecracker"
const API_SOCKET_NAME = "firecracker.sock"
const PLACEHOLDER_NAME = "placeholder.raw"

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

## A guest booted to a readiness barrier. Its one drive is a placeholder that
## the launcher creates in `run_dir` and names by a path relative to it, so the
## snapshot does not record any directory of the run that made it.
export type FirecrackerBarrierGuest = {
  kernel: Path,
  initramfs: Path,
  boot_args: Str,
  run_dir: Path,
  vcpu_count: Int,
  memory_mib: Int,
  drive_mib: Int,
}

## The spawned Firecracker process and its per-run console and diagnostics.
export type FirecrackerProcess = {
  pid: Int,
  serial_log: Path,
  firecracker_log: Path,
  run_dir: Path,
}

## A launched or restored Firecracker process, its API socket and its serial
## input. `input_fd` is -1 unless the guest was started interactively.
export type FirecrackerSession = {
  process: FirecrackerProcess,
  api: Path,
  input_fd: Int,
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

proc api_request(endpoint: Path, method: Str, route: Str, body: Str, timeout_ms = 5000) {
  let fd = unix.connect_stream(endpoint, 2s)?
  defer unix.close_fd(fd)
  let body_bytes = bytes.from_text(body)
  let request = f"{method} {route} HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\nContent-Length: {body_bytes.len()}\r\nConnection: close\r\n\r\n"
  send_all(fd, bytes.concat([bytes.from_text(request), body_bytes]))
  var received = b""
  while received.len() <= 65536 {
    let ready = unix.poll_fd(fd, ["readable"], timeout_ms)?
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

## A restored guest with the milliseconds each restore phase took, in the order
## they ran.
export type FirecrackerRestored = {
  session: FirecrackerSession,
  timings: FirecrackerRestoreTimings,
}

## Per-phase milliseconds of one restore.
export type FirecrackerRestoreTimings = {
  spawn_ms: Float,
  load_ms: Float,
  swap_ms: Float,
  resume_ms: Float,
}

proc elapsed_ms(from_ns: Int) [time, error] -> Result[Float, Error] {
  (time.monotonic()? - from_ns).float() / 1000000.0
}

proc kill_quietly(pid: Int) [process] {
  match process.kill(pid, signal: "KILL") {
    Ok(_) | Err(_) => {},
  }
}

proc open_serial_input(fifo: Path, pid: Int) [process, time, error] -> Result[Int, Error] {
  var waited = 0
  while waited < 5000 {
    if let Ok(fd) = unix.open_fd(fifo, write: true, nonblock: true) {
      return Ok(fd)
    }
    guard process_alive(pid)? else {
      return Err(FirecrackerError.Failed("Firecracker exited before it opened its serial input"))
    }

    time.sleep(1ms)
    waited += 1
  }

  Err(FirecrackerError.Failed("Firecracker did not open its serial input within 5s"))
}

proc spawn_vmm(run_dir_in: Path, interactive: Bool) [fs, process, env, net, io, time, error] -> Result[FirecrackerSession, Error] {
  let binary = firecracker_path()?
  let setpriv = process.which("setpriv")?
  let planned_run_dir = path.absolute(run_dir_in)?
  planned_run_dir.mkdir()
  let run_dir = planned_run_dir.resolve()?
  let socket_path = fp"{run_dir}/{API_SOCKET_NAME}"
  guard !socket_path.exists() else {
    return Err(FirecrackerError.Failed(f"Firecracker API socket already exists; each run needs a fresh run directory: {socket_path}"))
  }

  let serial_log = fp"{run_dir}/serial.log"
  let firecracker_log = fp"{run_dir}/firecracker.log"
  let stderr_log = fp"{run_dir}/firecracker.stderr.log"
  let serial_input = fp"{run_dir}/serial.in"
  let guest_id = f"laputa{hash.sha256(run_dir.bytes()).hex().byte_slice(0, 16)}"
  let vmm = [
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
  var target = setpriv
  var argv = vmm
  if interactive {
    fs.mkfifo(serial_input, 0o600)?
    let shell = process.which("sh")?
    target = shell
    argv = ["sh", "-c", "fifo=$1; shift; exec \"$@\" < \"$fifo\"", "sh", serial_input.display()] + vmm
  }
  let spawned = process.spawn(process.command_argv(target, argv, run_dir, stdout: serial_log, stderr: stderr_log))?
  let pid = spawned.pid
  let endpoint = fp"/proc/{pid}/cwd/{API_SOCKET_NAME}"
  var input_fd = -1
  if interactive {
    match open_serial_input(serial_input, pid) {
      Ok(fd) => input_fd = fd,
      Err(problem) => {
        kill_quietly(pid)
        return Err(problem)
      },
    }
  }
  match wait_for_api(endpoint, pid, 5000) {
    Ok(_) => {},
    Err(problem) => {
      kill_quietly(pid)
      if input_fd >= 0 {
        unix.close_fd(input_fd)
      }
      return Err(problem)
    },
  }

  Ok({
    process: {pid: pid, serial_log: serial_log, firecracker_log: firecracker_log, run_dir: run_dir},
    api: endpoint,
    input_fd: input_fd,
  })
}

proc check_guest(guest: FirecrackerGuest) [fs, error] {
  guard guest.vcpu_count >= 1 and guest.memory_mib >= 64 else {
    return Err(FirecrackerError.Failed(f"Firecracker needs explicit vCPU and memory bounds, found vcpu_count={guest.vcpu_count} memory_mib={guest.memory_mib}"))
  }
  guard guest.kernel.exists() and guest.initramfs.exists() and guest.disk.exists() else {
    return Err(FirecrackerError.Failed("Firecracker guest needs an existing kernel, initramfs, and writable disk"))
  }
}

proc boot(guest: FirecrackerGuest, interactive: Bool) [fs, process, env, net, io, time, error] -> Result[FirecrackerSession, Error] {
  check_guest(guest)?
  let kernel = guest.kernel.resolve()?
  let initramfs = guest.initramfs.resolve()?
  let disk = guest.disk.resolve()?
  let session = spawn_vmm(guest.run_dir, interactive)?
  let configured = start_vm(session.api, kernel, initramfs, guest.boot_args, guest.vcpu_count, guest.memory_mib, disk.display())
  match configured {
    Ok(_) => Ok(session),
    Err(problem) => {
      kill_quietly(session.process.pid)
      if session.input_fd >= 0 {
        unix.close_fd(session.input_fd)
      }
      Err(problem)
    },
  }
}

proc create_placeholder(path_value: Path, size: Int) [fs, error] {
  bytes.resize(path_value, size, create: true, exclusive: true)?
}

proc start_vm(endpoint: Path, kernel: Path, initramfs: Path, boot_args: Str, vcpu_count: Int, memory_mib: Int, drive: Str) [net, process, time, error] {
  let machine = json.encode({vcpu_count: vcpu_count, mem_size_mib: memory_mib})?
  api_request(endpoint, "PUT", "/boot-source", json.encode({
    kernel_image_path: kernel.display(),
    initrd_path: initramfs.display(),
    boot_args: boot_args,
  })?)
  api_request(endpoint, "PUT", "/machine-config", machine)
  api_request(endpoint, "PUT", "/drives/store", json.encode({
    drive_id: "store",
    path_on_host: drive,
    is_root_device: false,
    is_read_only: false,
  })?)
  api_request(endpoint, "PUT", "/actions", json.encode({action_type: "InstanceStart"})?)
}

## Boot one direct-kernel guest under Firecracker over a fresh per-run API socket.
export proc firecracker_launch(guest: FirecrackerGuest) [fs, process, env, net, io, time, error] -> Result[FirecrackerProcess, Error] {
  Ok(boot(guest, false)?.process)
}

## Boot a guest whose serial console also takes lines from the caller, as for a
## readiness barrier. The caller ends it with firecracker_stop.
export proc firecracker_launch_interactive(guest: FirecrackerGuest) [fs, process, env, net, io, time, error] -> Result[FirecrackerSession, Error] {
  boot(guest, true)
}

## Boot a guest to its readiness barrier over a sparse placeholder drive of
## `drive_mib`, with the serial input open as for firecracker_launch_interactive.
## The caller snapshots it and ends it with firecracker_stop.
export proc firecracker_launch_barrier(guest: FirecrackerBarrierGuest) [fs, process, env, net, io, time, error] -> Result[FirecrackerSession, Error] {
  guard guest.vcpu_count >= 1 and guest.memory_mib >= 64 and guest.drive_mib >= 1 else {
    return Err(FirecrackerError.Failed(f"Firecracker needs explicit vCPU, memory and drive bounds, found vcpu_count={guest.vcpu_count} memory_mib={guest.memory_mib} drive_mib={guest.drive_mib}"))
  }
  guard guest.kernel.exists() and guest.initramfs.exists() else {
    return Err(FirecrackerError.Failed("Firecracker guest needs an existing kernel and initramfs"))
  }
  let kernel = guest.kernel.resolve()?
  let initramfs = guest.initramfs.resolve()?
  let session = spawn_vmm(guest.run_dir, true)?
  let started = barrier_start(session, guest, kernel, initramfs)
  match started {
    Ok(_) => Ok(session),
    Err(problem) => {
      firecracker_stop(session)
      Err(problem)
    },
  }
}

proc barrier_start(session: FirecrackerSession, guest: FirecrackerBarrierGuest, kernel: Path, initramfs: Path) [fs, net, process, time, error] {
  create_placeholder(fp"{session.process.run_dir}/{PLACEHOLDER_NAME}", guest.drive_mib * 1048576)?
  start_vm(session.api, kernel, initramfs, guest.boot_args, guest.vcpu_count, guest.memory_mib, PLACEHOLDER_NAME)
}

## The SHA-256 of the pinned Firecracker binary a launch would run.
export proc firecracker_binary_sha256() [fs, process, env, error] -> Result[Str, Error] {
  hash.digest_file(firecracker_path()?, "sha256")?.hex()
}

## Write one line to the guest's serial console.
export proc firecracker_send(session: FirecrackerSession, line: Str) [net, process, time, error] {
  guard session.input_fd >= 0 else {
    return Err(FirecrackerError.Failed("Firecracker session has no serial input"))
  }

  let payload = bytes.from_text(f"{line}\n")
  var offset = 0
  while offset < payload.len() {
    let ready = unix.poll_fd(session.input_fd, ["writable"], 5000)?
    guard "writable" in ready else {
      return Err(FirecrackerError.Failed("Firecracker serial input accepted no bytes within 5s"))
    }

    let written = unix.write_fd(session.input_fd, payload[offset..])?
    guard written > 0 else {
      return Err(FirecrackerError.Failed("Firecracker serial input accepted no bytes"))
    }
    offset += written
  }
}

## Kill the guest's process and close its serial input. Safe on an exited guest.
export proc firecracker_stop(session: FirecrackerSession) [process, error] {
  kill_quietly(session.process.pid)
  if session.input_fd >= 0 {
    match unix.close_fd(session.input_fd) {
      Ok(_) | Err(_) => {},
    }
  }
}

## Pause a booted guest and write its device state and memory. The guest keeps
## running paused; stop it afterwards. Writing the memory of a 1 GiB guest takes
## about a second.
export proc firecracker_snapshot(session: FirecrackerSession, state: Path, memory: Path) [fs, net, process, time, error] {
  api_request(session.api, "PATCH", "/vm", json.encode({state: "Paused"})?)
  api_request(session.api, "PUT", "/snapshot/create", json.encode({
    snapshot_type: "Full",
    snapshot_path: path.absolute(state)?.display(),
    mem_file_path: path.absolute(memory)?.display(),
  })?, 60000)
}

## Restore a snapshot made by firecracker_launch_barrier into a fresh process,
## point its one block device at `disk` before the guest runs, and resume it.
## The snapshot files are mapped privately and never written, so they may be
## read-only and shared by concurrent restores. The restore gives the snapshot's
## placeholder drive a sparse file of `disk`'s size in `run_dir`; the guest never
## sees it. The disk must have the size of the one the snapshot was taken with.
export proc firecracker_restore(
  run_dir: Path,
  state: Path,
  memory: Path,
  disk: Path,
) [fs, process, env, net, io, time, error] -> Result[FirecrackerRestored, Error] {
  guard disk.exists() else {
    return Err(FirecrackerError.Failed(f"Firecracker restore needs its writable disk at {disk}"))
  }
  let started = time.monotonic()?
  let session = spawn_vmm(run_dir, true)?
  let spawn_ms = elapsed_ms(started)?
  let restored = restore_into(session, state, memory, disk)
  match restored {
    Ok(timings) => Ok({session: session, timings: {spawn_ms: spawn_ms, load_ms: timings.load_ms, swap_ms: timings.swap_ms, resume_ms: timings.resume_ms}}),
    Err(problem) => {
      firecracker_stop(session)
      Err(problem)
    },
  }
}

proc restore_into(session: FirecrackerSession, state: Path, memory: Path, disk: Path) [fs, net, process, time, error] -> Result[FirecrackerRestoreTimings, Error] {
  create_placeholder(fp"{session.process.run_dir}/{PLACEHOLDER_NAME}", disk.metadata()?.size)?
  let load_at = time.monotonic()?
  api_request(session.api, "PUT", "/snapshot/load", json.encode({
    snapshot_path: path.absolute(state)?.display(),
    mem_backend: {backend_path: path.absolute(memory)?.display(), backend_type: "File"},
    enable_diff_snapshots: false,
    resume_vm: false,
  })?, 30000)
  let load_ms = elapsed_ms(load_at)?
  let swap_at = time.monotonic()?
  api_request(session.api, "PATCH", "/drives/store", json.encode({
    drive_id: "store",
    path_on_host: disk.resolve()?.display(),
  })?)
  let swap_ms = elapsed_ms(swap_at)?
  let resume_at = time.monotonic()?
  api_request(session.api, "PATCH", "/vm", json.encode({state: "Resumed"})?)
  let resume_ms = elapsed_ms(resume_at)?
  Ok({spawn_ms: 0.0, load_ms: load_ms, swap_ms: swap_ms, resume_ms: resume_ms})
}
