#!/bin/xsh
##! In-guest Tinyland and browser proof for qemu-tinyland-browser.
##! The seat service lends the devices as root; the compositor, Ghostty terminal and browser run
##! unprivileged as laputa. The browser serves its fixtures inside the guest,
##! takes native keyboard and pointer input through Tinyland, plays audio on
##! virtio-snd, and closes while the compositor and terminal stay healthy.
error GuestProofError = Failed(phase: Str, message: Str)

proc guest_console(message: Str) [fs, error] {
  p"/dev/console".write(
    f"""{message}
""",
  )
}

proc guest_tick_boottime(label: Str, boottime_ns: Int) {
  if let Ok(text) = p"/proc/uptime".read_text() {
    guest_console(f"LAPUTA_TINYLAND_T {label} uptime={text.trim()} boottime_ns={boottime_ns}")
  } else {
    guest_console(f"LAPUTA_TINYLAND_T {label} uptime=unknown boottime_ns={boottime_ns}")
  }
}

proc guest_tick(label: Str) {
  let boottime_ns = match time.boottime() {
    Ok(value) => value
    Err(_) => -1
  }
  guest_tick_boottime(label, boottime_ns)
}

proc first_userspace_boottime_ns() -> Int {
  let probe = p"/run/laputa-boot-probe.json"
  if probe.exists() {
    if let Ok(value) = json.read(probe) {
      if let Ok(recorded) = json.get(value, ["first_userspace_boottime_ns"], 0).require(Int) {
        return recorded when recorded > 0
      }
    }
  }
  match time.boottime() {
    Ok(value) => value
    Err(_) => 0
  }
}

proc guest_report_browser_log(runtime: Path) {
  var count = 0
  for line in [line for name in ["laputa-browser.log", "laputa-browser-2.log"] for line in fp"{runtime}/{name}".read_text()?.split("\n")] {
    let lower = line.lower()
    if "error" in lower or "warning" in lower or "dbus" in lower or "portal" in lower or "dri" in lower or "egl" in lower or "gpu" in lower or "alsa" in lower or "snd" in lower or "udev" in lower or "vulkan" in lower {
      guest_console(f"LAPUTA_BROWSER_RUNTIME {line}")
      count += 1
      break when count >= 80
    }
  }
}

proc guest_asound_report() {
  for path_value in [p"/proc/asound/cards", p"/proc/asound/pcm"] {
    if path_value.exists() {
      guest_console(f"LAPUTA_BROWSER_ASOUND {path_value}\n{path_value.read_text()?}")
    }
  }
}

proc guest_logs(runtime: Path) {
  for log in [p"/var/log/tinyland/current", p"/var/log/seat/current", fp"{runtime}/laputa-browser.log", fp"{runtime}/laputa-browser-2.log", fp"{runtime}/laputa-browser-events.log", fp"{runtime}/laputa-browser-fixture-server.log"] {
    if log.exists() {
      guest_console(f"LAPUTA_BROWSER_LOG {log}\n{log.read_text()?}")
    }
  }
}

proc guest_fail(phase: Str, message: Str, runtime = fp"/run/user/1000") {
  guest_logs(runtime)
  guest_console(f"LAPUTA_TINYLAND_BROWSER_PROOF_FAILED {phase}: {message}")
  fail f"{phase}: {message}"
}

# Chromium's --enable-logging text from content/browser/gpu/gpu_process_host.cc; the browser log is its only report of a GPU process exit.
proc guest_require_gpu_process(runtime: Path) {
  let crashes = [line for name in ["laputa-browser.log", "laputa-browser-2.log"] for line in fp"{runtime}/{name}".read_text()?.split("\n") if "GPU process exited unexpectedly" in line or "The GPU process has crashed" in line]
  if ! crashes.is_empty() {
    guest_fail("gpu-process", crashes[0], runtime)
  }
  guest_console("LAPUTA_BROWSER_GPU_PROCESS crashes=0 ok")
}

proc guest_wait_for(path_value: Path, phase: Str, seconds: Int) {
  var elapsed = 0
  while ! path_value.exists() {
    if elapsed >= seconds {
      guest_fail(phase, f"missing {path_value}")
    }

    time.sleep(1s)
    elapsed += 1
  }
}

proc guest_process_alive(pid: Int) -> Result[Bool, Error] {
  for entry in process.list()? {
    return true when entry.pid == pid and entry.status != "Z"
  }

  false
}

proc guest_wait_unit(name: Str, previous: Int, ready: Bool) -> Result[Int, Error] {
  let path_value = fp"/run/xinit/{name}.json"
  var elapsed = 0
  while elapsed < 60 {
    if path_value.exists() {
      if let Ok(status) = json.read(path_value) {
        let pid = json.get(status, ["pid"], 0).require(Int)?
        let state = json.get(status, ["state"], "").require(Str)?
        let is_ready = json.get(status, ["ready"], false).require(Bool)?
        if state == "running" and (! ready or is_ready) and pid != previous {
          if previous < 0 {
            guest_tick(f"service-ready-{name}")
          }
          return pid
        }
      }
    }
    time.sleep(1s)
    elapsed += 1
  }
  guest_fail(name, "service did not become ready")
  Err(GuestProofError.Failed(phase: name, message: "service did not become ready"))
}

proc guest_wait_session(runtime: Path, previous: Int) -> Result[Int, Error] {
  let path_value = fp"{runtime}/laputa-tinyland.pid"
  var elapsed = 0
  while elapsed < 90 {
    if path_value.exists() and fp"{runtime}/laputa-direct-denied".exists() and fp"{runtime}/laputa-ghostty-read-ready".exists() {
      if let Ok(pid_text) = path_value.read_text() {
        if let Ok(pid) = pid_text.trim().parse_int() {
          let session_id = fp"{runtime}/laputa-session-id"
          let ready_id = fp"{runtime}/laputa-ghostty-read-ready"
          if session_id.exists() and pid != previous and guest_process_alive(pid) {
            if let Ok(expected) = session_id.read_text() {
              if let Ok(observed) = ready_id.read_text() {
                return pid when expected != "" and expected == observed
              }
            }
          }
        }
      }
    }
    time.sleep(1s)
    elapsed += 1
  }
  guest_fail("session", "tinyland session did not become ready", runtime)
  Err(GuestProofError.Failed(phase: "session", message: "tinyland session did not become ready"))
}

proc guest_gl_count() -> Result[Int, Error] {
  let log = p"/var/log/tinyland/current"
  return 0 unless log.exists()
  log.read_text()?.split("\n") |> where "info(opengl): loaded OpenGL 4.3" in . |> count
}

proc guest_wait_gl(previous: Int, phase: Str) -> Result[Int, Error] {
  var elapsed = 0
  while elapsed < 60 {
    let count = guest_gl_count()?
    return count when count > previous
    time.sleep(1s)
    elapsed += 1
  }
  guest_fail(phase, "Ghostty did not load an OpenGL 4.3 renderer")
  Err(GuestProofError.Failed(phase: phase, message: "Ghostty did not load an OpenGL 4.3 renderer"))
}

proc guest_require_broker_census(devices_pid: Int, seat_pid: Int) {
  var devices_count = 0
  var seat_count = 0
  var matching_devices = false
  var matching_seat = false
  for entry in process.list()? {
    if "/usr/lib/laputa-devices/devices.xsh" in entry.argv {
      devices_count += 1
      matching_devices = matching_devices or entry.pid == devices_pid
    }
    if "/usr/lib/laputa-seat/seat.xsh" in entry.argv {
      seat_count += 1
      matching_seat = matching_seat or entry.pid == seat_pid
    }
  }
  guard devices_count == 1 and matching_devices else { fail "device service census differs from scanner ownership" }
  guard seat_count == 1 and matching_seat else { fail "seat service census differs from scanner ownership" }
  guest_console(f"LAPUTA_TINYLAND_BROKER_CENSUS devices={devices_pid} seat={seat_pid}")
}

proc guest_run_required(command: Command, phase: Str) {
  if let Ok(status) = process.run(command) {
    if ! status.ok {
      guest_fail(phase, "command exited unsuccessfully")
    }
  } else {
    guest_fail(phase, "command could not start")
  }
}

proc guest_rss_kb(pid: Int) -> Result[Int, Error] {
  let status = fp"/proc/{pid}/status".read_text()?
  for line in status.split("\n") {
    return line.split(":")[1].trim().split(" ")[0] as Int when line.starts_with("VmRSS:")
  }
  0
}

proc guest_granted_device_control(runtime: Path) {
  let device = p"/dev/dri/card0"
  let original = fs.stat(device, follow_symlinks: false)?.mode % 4096
  let marker = fp"{runtime}/laputa-direct-opened"
  marker.remove()
  defer device.chmod(original)
  device.chmod(0o666)
  let result = process.run(process.command_argv(
    p"/usr/bin/su",
    ["su", "laputa", "-s", "/usr/bin/xsh", "/usr/lib/laputa/tinyland-session.xsh"],
    env: {PATH: "/usr/local/bin:/usr/bin:/bin"},
    timeout: 10s,
  ))
  device.chmod(original)
  let status = result?
  guard ! status.ok else { fail "device denial probe accepted granted DRM access" }
  guard marker.read_text()? == device.display() else { fail "granted DRM access did not reach the denial probe" }
  marker.remove()
  guest_console("LAPUTA_TINYLAND_GRANTED_DEVICE_REJECTED")
}

proc guest_wait_client_marker(client_pid: Int, path_value: Path, phase: Str, seconds: Int, runtime: Path) {
  var elapsed = 0
  while ! path_value.exists() {
    if ! guest_process_alive(client_pid)? {
      guest_fail(phase, f"browser client exited before {phase}", runtime)
    }
    if elapsed >= seconds {
      guest_fail(phase, f"missing {path_value}", runtime)
    }
    time.sleep(1s)
    elapsed += 1
  }
}

proc main() [fs, process, time, error] {
  guest_tick_boottime("first-userspace", first_userspace_boottime_ns())
  guest_tick("start")
  let devices_pid = guest_wait_unit("devices", -1, true)?
  let seat_pid = guest_wait_unit("seat", -1, true)?
  let _ = guest_wait_unit("tinyland", -1, true)?
  guest_require_broker_census(devices_pid, seat_pid)
  guest_console("LAPUTA_TINYLAND_DEVICES_SETTLED")

  guest_wait_for(p"/dev/dri/card0", "drm-device", 20)
  for device in [p"/dev/input/event0", p"/dev/input/event1"] {
    guest_wait_for(device, "input-devices", 20)
  }
  for node in [p"/dev/ptmx", p"/dev/console"] {
    if let Ok(meta) = node.metadata() {
      guest_console(f"LAPUTA_TINYLAND_NODE {node} mode={meta.mode % 4096}")
    } else {
      guest_fail("device-nodes", f"missing {node}")
    }
  }
  if let Ok(meta) = p"/run/seatd.sock".metadata() {
    guest_console(f"LAPUTA_TINYLAND_NODE /run/seatd.sock mode={meta.mode % 4096}")
    if meta.mode % 4096 != 0o660 {
      guest_fail("seat-socket", f"unexpected seat socket mode {meta.mode % 4096}")
    }
  } else {
    guest_fail("seat-socket", "missing seat socket")
  }

  let account = user.lookup("laputa")?
  let runtime = fp"/run/user/{account.uid}"
  guest_run_required(process.command_argv(
    p"/usr/bin/su",
    ["su", "nobody", "-s", "/usr/bin/xsh", "/usr/lib/laputa/tinyland-runtime-attack.xsh"],
    stdout: p"/dev/console", stderr: p"/dev/console",
    env: {PATH: "/usr/local/bin:/usr/bin:/bin"},
    timeout: 10s,
  ), "runtime-attack")
  guest_granted_device_control(runtime)
  p"/run/tinyland-proof-prepared".write("ready\n")
  let tinyland_pid = guest_wait_session(runtime, 0)?
  guest_tick("session-ready")
  let _ = guest_wait_gl(0, "opengl")?
  guest_console("LAPUTA_TINYLAND_GHOSTTY_GL43")

  guest_wait_for(p"/dev/snd", "sound-device", 20)
  guest_console("LAPUTA_BROWSER_SOUND_DEVICE /dev/snd")

  let client = spawn process.command_argv(
    p"/usr/bin/su",
    ["su", "-p", "laputa", "-s", "/usr/bin/xsh", "/usr/lib/laputa/tinyland-browser-client.xsh"],
    stdout: p"/dev/console",
    stderr: p"/dev/console",
    env: {
      PATH: "/usr/local/bin:/usr/bin:/bin",
      XDG_RUNTIME_DIR: runtime.display(),
      WAYLAND_DISPLAY: "wayland-0",
    },
    timeout: 150s,
  )?

  guest_wait_client_marker(client.pid, fp"{runtime}/laputa-browser-page-loaded", "browser-page", 120, runtime)
  let profile_marker_boottime_ns = match time.boottime() {
    Ok(value) => value
    Err(_) => 0
  }
  guest_tick_boottime("profile-ready", profile_marker_boottime_ns)
  guest_console(f"LAPUTA_TINYLAND_BROWSER_PROOF_READY boottime_ns={profile_marker_boottime_ns}")

  guest_wait_client_marker(client.pid, fp"{runtime}/laputa-browser-input-ok", "browser-input", 90, runtime)
  guest_console("LAPUTA_PROOF_SCREENSHOT browser-page")
  time.sleep(6s)
  fp"{runtime}/laputa-browser-screenshot-done".write("done\n")

  let done = process.wait_timeout([client], 120s)?
  var client_ok = false
  if done == null {
    let _ = process.kill(client.pid, signal: "KILL")
    guest_fail("browser-client", "browser client did not finish", runtime)
  } else {
    client_ok = done.status.ok
  }
  if ! client_ok {
    guest_fail("browser-client", "browser client exited unsuccessfully", runtime)
  }
  if ! fp"{runtime}/laputa-browser-done".exists() {
    guest_fail("browser-client", "browser client did not report completion", runtime)
  }

  guest_require_gpu_process(runtime)
  let remaining_browser = [entry for entry in process.list()? if entry.status != "Z" and entry.command.starts_with("chrome")]
  if ! remaining_browser.is_empty() {
    guest_fail("browser-close", f"{remaining_browser.len()} browser processes remained after close", runtime)
  }
  guest_console("LAPUTA_BROWSER_NO_FORBIDDEN_FLAGS processes=clean ok")
  let compositor_alive = guest_process_alive(tinyland_pid)?
  if ! compositor_alive {
    guest_fail("compositor-health", "tinyland exited when the browser closed", runtime)
  }
  let terminal = [entry for entry in process.list()? if entry.status != "Z" and entry.command == "ghostty-custom"]
  if terminal.len() != 1 {
    guest_fail("compositor-health", f"expected one ghostty terminal after browser close, found {terminal.len()}", runtime)
  }
  guest_console(f"LAPUTA_BROWSER_COMPOSITOR_ALIVE pid={tinyland_pid} terminal={terminal[0].pid} ok")
  guest_console(f"LAPUTA_BROWSER_RSS tinyland_kb={guest_rss_kb(tinyland_pid)?} ghostty_kb={guest_rss_kb(terminal[0].pid)?}")
  guest_asound_report()
  guest_report_browser_log(runtime)
  let stat = fs.statvfs(p"/")?
  let used = (stat.blocks - stat.blocks_free) * stat.fragment_size
  let total = stat.blocks * stat.fragment_size
  let binary = fs.stat(p"/usr/lib/chromium/chrome", follow_symlinks: false)?.size
  guest_console(f"LAPUTA_BROWSER_DISK used_bytes={used} total_bytes={total} binary_bytes={binary}")
  let mem = p"/proc/meminfo".read_text()?
  for line in mem.split("\n") {
    if line.starts_with("MemTotal:") or line.starts_with("MemAvailable:") {
      guest_console(f"LAPUTA_BROWSER_MEM {line}")
    }
  }
  time.sleep(3s)
  guest_console("LAPUTA_TINYLAND_BROWSER_PROOF_OK")
}

main()
