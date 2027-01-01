#!/bin/xsh
##! In-guest tinyland and Ghostty keyboard-input proof for qemu-tinyland-ghostty.
##! The seat service lends the devices as root; the compositor and Ghostty run unprivileged as laputa.
##! Before readiness the proof kills the compositor (crash reclaim) and the
##! broker (fail-closed loss) and recovers each behind the same markers.
error GuestProofError = Failed(phase: Str, message: Str)

proc guest_console(message: Str) [fs, error] {
  p"/dev/console".write(
    f"""{message}
""",
  )
}

# Phase timing for lifecycle recovery claims: boot-relative seconds and
# boottime_ns from the guest clock, logged raw and parsed on the host.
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

proc guest_fail(phase: Str, message: Str) {
  guest_console(f"LAPUTA_TINYLAND_GHOSTTY_PROOF_FAILED {phase}: {message}")
  return Err(GuestProofError.Failed(phase:, message:))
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

proc guest_require_input_node(device: Path) {
  guest_wait_for(device, "input-devices", 20)
  let input_gid = group.lookup("input")?.gid
  let node = device.metadata()?
  guest_console(f"LAPUTA_TINYLAND_NODE {device} mode={node.mode % 4096} gid={node.gid}")
  if node.gid != input_gid {
    guest_fail("input-devices", f"{device} has gid {node.gid}, expected input ({input_gid})")
  }
}

proc guest_wait_for_removed(path_value: Path, phase: Str, seconds: Int) {
  var elapsed = 0
  while path_value.exists() {
    if elapsed >= seconds {
      guest_fail(phase, f"{path_value} still present")
    }

    if elapsed % 10 == 0 {
      guest_tick(f"{phase}-wait")
    }

    time.sleep(1s)
    elapsed += 1
  }
}

proc guest_keyboard() -> Result[Path?, Error] {
  for entry in g"/dev/input/event*" {
    let candidate = fp"/sys/class/input/{entry.name}/device/name"
    return entry when candidate.exists() and candidate.read_text()?.trim() == "QEMU Virtio Keyboard"
  }
  null
}

# The ARM virt board has no PS/2 fallback. A fresh Tinyland session needs
# the keyboard back, including the access policy applied after devtmpfs.
proc guest_replug_keyboard(pci: Str) {
  p"/sys/bus/pci/rescan".write("1")
  let input_gid = group.lookup("input")?.gid
  for _ in range(100) {
    if let device = guest_keyboard()? {
      let node = device.metadata()?
      if node.gid == input_gid and node.mode % 4096 == 0o660 {
        if guest_pci_of_input(device.name, "device-return")? != pci {
          guest_fail("device-return", "a different keyboard appeared")
        }
        guest_console(f"LAPUTA_TINYLAND_REPLUG target={device} pci={pci} gid={node.gid} mode=0660")
        return
      }
    }
    time.sleep(100ms)
  }
  guest_fail("device-return", f"keyboard {pci} did not return with input access")
}

## Resolve the PCI address behind an input event node through sysfs, so the
## guest can remove the device itself: unplug must not depend on host
## scheduling.
proc guest_pci_of_input(event_name: Str, phase: Str) -> Result[Str, Error] {
  let link = fp"/sys/class/input/{event_name}"
  let target = link.readlink()?
  let physical = if target.starts_with("/") {
    target
  } else {
    fp"{link.parent}/{target}".normalize()
  }

  for component in physical.display().split("/") {
    return component when component.starts_with("0000:")
  }

  guest_fail(phase, f"no PCI parent for {event_name}")
  Err(GuestProofError.Failed(phase:, message: f"no PCI parent for {event_name}"))
}

proc guest_process_alive(pid: Int) -> Result[Bool, Error] {
  for entry in process.list()? {
    return true when entry.pid == pid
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
  while elapsed < 60 {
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
  for log in [p"/var/log/tinyland/current", p"/var/log/seat/current"] {
    if log.exists() { guest_console(log.read_text()?) }
  }
  guest_fail("session", "replacement session did not become ready")
  Err(GuestProofError.Failed(phase: "session", message: "replacement session did not become ready"))
}

## Count Ghostty renderer starts in the session log. Ghostty fails closed
## below an OpenGL 4.3 core context, which softpipe cannot create, so each
## start proves the session rendered on the virgl driver.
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
  if p"/var/log/tinyland/current".exists() { guest_console(p"/var/log/tinyland/current".read_text()?) }
  guest_fail(phase, "Ghostty did not load an OpenGL 4.3 renderer")
  Err(GuestProofError.Failed(phase:, message: "Ghostty did not load an OpenGL 4.3 renderer"))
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

proc seat_answer(fd: Int, word: Int, size: Int) -> Result[List[Int], Error] {
  guard !unix.poll_fds([{fd: fd, events: ["readable"]}], 5s)?.is_empty() else { fail f"seat timeout waiting for {word}" }
  let head = linux.recvfrom(fd, 4)?
  var data = head.data
  while data.len() < 4 + size {
    guard !unix.poll_fds([{fd: fd, events: ["readable"]}], 5s)?.is_empty() else { fail "incomplete seat reply" }
    let part = unix.read_fd(fd, 4 + size - data.len())?
    guard !part.is_empty() else { fail "seat disconnected" }
    data = bytes.concat([data, part])
  }
  assert data[..4] == bytes.concat([bytes.pack_le(word, 2)?, bytes.pack_le(size, 2)?])
  Ok([bytes.unpack_le(item.data, 4, 0)? for item in head.control])
}

proc seat_device(fd: Int, name: Str) -> Result[Int, Error] {
  let path = bytes.concat([bytes.from_text(name), b"\0"])
  let _ = unix.write_all_fd(fd, bytes.concat([b"\x03\0", bytes.pack_le(path.len() + 2, 2)?, bytes.pack_le(path.len(), 2)?, path]))?
  let lent = seat_answer(fd, 32771, 4)?
  assert lent.len() == 1
  Ok(lent[0])
}

proc guest_require_master_held() {
  let probe = unix.open_fd(p"/dev/dri/card0", write: true, nonblock: true)?
  defer unix.close_fd(probe)
  if let Err(problem) = linux.ioctl(probe, linux.net_constants().DRM_IOCTL_SET_MASTER, b"", 0) {
    assert problem.errno == 16
  } else { fail "another file could take DRM master" }
}

proc guest_seat_handoff() {
  let old = unix.connect_stream(p"/run/seatd.sock", 5s)?
  defer unix.close_fd(old)
  let next = unix.connect_stream(p"/run/seatd.sock", 5s)?
  defer unix.close_fd(next)
  for fd in [old, next] {
    let _ = unix.write_all_fd(fd, b"\x01\0\0\0")?
    let _ = seat_answer(fd, 32769, 8)?
  }
  let _ = seat_answer(old, 32774, 0)?
  let input = seat_device(old, "/dev/input/event0")?
  defer unix.close_fd(input)
  let screen = seat_device(old, "/dev/dri/card0")?
  defer unix.close_fd(screen)
  let names = linux.net_constants()
  guest_require_master_held()
  let _ = unix.write_all_fd(old, b"\x02\0\0\0")?
  let _ = seat_answer(next, 32774, 0)?
  let _ = seat_answer(old, 32770, 0)?
  if let Err(revoked) = unix.read_fd(input, 24) { assert revoked.errno == 19 } else { fail "old seat still reads input" }
  if let Err(dropped) = linux.ioctl(screen, names.DRM_IOCTL_DROP_MASTER, b"", 0) { assert dropped.errno == 22 } else { fail "old seat still owns DRM master" }
  let replacement = seat_device(next, "/dev/dri/card0")?
  defer unix.close_fd(replacement)
  guest_require_master_held()
  let _ = unix.write_all_fd(next, b"\x02\0\0\0")?
  let _ = seat_answer(next, 32770, 0)?
  guest_console("LAPUTA_SEAT_REVOKED input=ENODEV drm=EINVAL replacement=master")
}

proc main() [fs, net, process, env, time, error] {
  guest_tick_boottime("first-userspace", first_userspace_boottime_ns())
  guest_tick("start")
  let devices_pid = guest_wait_unit("devices", -1, true)?
  let seat_pid = guest_wait_unit("seat", -1, true)?
  let _ = guest_wait_unit("doas", -1, true)?
  let _ = guest_wait_unit("tinyland", -1, true)?
  guest_require_broker_census(devices_pid, seat_pid)
  guest_console("LAPUTA_TINYLAND_DEVICES_SETTLED")
  guest_run_required(process.command_argv(p"/usr/bin/xsh", ["xsh", "/usr/lib/laputa/doas-qualification.xsh"], stdout: p"/dev/console", stderr: p"/dev/console"), "doas-qualification")

  guest_wait_for(p"/dev/dri/card0", "drm-device", 20)
  guest_seat_handoff()

  for device in [p"/dev/input/event0", p"/dev/input/event1"] {
    guest_require_input_node(device)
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

  guest_tick("crash-before-kill")
  guest_console(f"LAPUTA_TINYLAND_CRASH target={tinyland_pid}")
  process.kill(tinyland_pid, signal: "KILL")
  let crash_pid = guest_wait_session(runtime, tinyland_pid)?
  if guest_process_alive(tinyland_pid) { guest_fail("compositor-crash", "old compositor survived") }
  guest_console("LAPUTA_TINYLAND_CRASH session exited")
  guest_tick("crash-reaped")
  guest_tick("crash-recovered")

  guard let virtio_event = guest_keyboard()? else {
    guest_fail("device-loss", "no input device named QEMU Virtio Keyboard")
    return
  }
  let virtio_pci = guest_pci_of_input(virtio_event.name, "device-loss")?
  guest_console(f"LAPUTA_TINYLAND_UNPLUG target={virtio_event} pci={virtio_pci}")
  fp"/sys/bus/pci/devices/{virtio_pci}/remove".write("1")
  guest_wait_for_removed(virtio_event, "device-loss", 60)
  guest_tick("unplugged")
  time.sleep(2s)

  let survivor_pid = fp"{runtime}/laputa-tinyland.pid".read_text()?.trim() as Int

  if !guest_process_alive(survivor_pid) {
    for log in [p"/var/log/tinyland/current", p"/var/log/seat/current"] {
      if log.exists() { guest_console(log.read_text()?) }
    }
    guest_fail("device-loss", "compositor died on single keyboard loss")
  }

  if ! fp"{runtime}/laputa-ghostty-read-ready".exists() {
    guest_fail("device-loss", "Ghostty reader died on single keyboard loss")
  }

  if system.uname()?.machine == "aarch64" {
    guest_replug_keyboard(virtio_pci)
  }

  guest_tick("broker-loss-before-kill")
  process.kill(seat_pid, signal: "KILL")
  let restarted_seat_pid = guest_wait_unit("seat", seat_pid, true)?
  guest_require_broker_census(devices_pid, restarted_seat_pid)
  let recovered_pid = guest_wait_session(runtime, crash_pid)?
  if guest_process_alive(crash_pid) { guest_fail("broker-loss", "old session survived broker loss") }
  guest_console("LAPUTA_TINYLAND_BROKER_LOSS session exited")
  guest_tick("broker-loss-reaped")
  guest_tick("broker-recovered")

  let applications = [entry.pid for entry in process.list()? if entry.command == "ghostty-custom"]
  if applications.len() != 1 {
    let commands = [f"{entry.command}:{entry.pid}/{entry.parent_pid}/{entry.pgrp ?? -1}/{entry.session ?? -1}" for entry in process.list()? if entry.uid != 0 or entry.command in ["su", "xinit", "tinyland-sessio"]].join(",")
    guest_fail("application-exit", f"expected one ghostty-custom process, found {applications.len()} among {commands}")
  }
  process.kill(applications[0], signal: "TERM")
  let application_restart_pid = guest_wait_session(runtime, recovered_pid)?
  guard ! guest_process_alive(recovered_pid) else { fail "old compositor survived application exit" }
  guest_console("LAPUTA_TINYLAND_APPLICATION_EXIT_RECOVERED")

  let scanner = json.get(json.read(p"/run/xinit/scanner.json")?, ["pid"], 0).require(Int)?
  guard scanner > 1 else { fail "missing service scanner ownership" }
  let shutdown_applications = [entry.pid for entry in process.list()? if entry.command == "ghostty-custom"]
  guard shutdown_applications.len() == 1 else { fail "expected one application before scanner shutdown" }
  let gl_before_final = guest_gl_count()?
  process.kill(scanner, signal: "TERM")
  let shutdown_devices = guest_wait_unit("devices", devices_pid, true)?
  let shutdown_seat = guest_wait_unit("seat", restarted_seat_pid, true)?
  let _ = guest_wait_session(runtime, application_restart_pid)?
  let _ = guest_wait_gl(gl_before_final, "opengl-final")?
  for old in [scanner, devices_pid, restarted_seat_pid, application_restart_pid, shutdown_applications[0]] {
    guard ! guest_process_alive(old) else { fail f"owned process {old} survived scanner shutdown" }
  }
  guest_require_broker_census(shutdown_devices, shutdown_seat)
  guest_console("LAPUTA_TINYLAND_SCANNER_SHUTDOWN_REAPED")

  let profile_marker_boottime_ns = match time.boottime() {
    Ok(value) => value
    Err(_) => 0
  }
  guest_tick_boottime("profile-ready", profile_marker_boottime_ns)
  guest_console(f"LAPUTA_TINYLAND_GHOSTTY_PROOF_READY boottime_ns={profile_marker_boottime_ns}")
  var waited = 0
  while ! fp"{runtime}/laputa-ghostty-input.txt".exists() {
    if waited >= 90 {
      if p"/var/log/tinyland/current".exists() { guest_console(p"/var/log/tinyland/current".read_text()?) }
      for name in ["laputa-ghostty-read-started", "laputa-ghostty-read-ready", "laputa-session-id"] {
        let marker = fp"{runtime}/{name}"
        if marker.exists() { guest_console(f"LAPUTA_TINYLAND_READER {name} {marker.read_text()?.trim()}") }
      }
      guest_fail("input", f"missing {runtime}/laputa-ghostty-input.txt")
    }
    time.sleep(1s)
    waited += 1
  }
  let input = fp"{runtime}/laputa-ghostty-input.txt".read_text()?.trim()
  if input != "LAPUTA!" {
    guest_fail("input", f"expected LAPUTA!, got {input}")
  }

  guest_console("LAPUTA_PROOF_SCREENSHOT ghostty-text")
  time.sleep(5s)

  guest_run_required(process.command_argv(
    p"/usr/bin/su",
    ["su", "laputa", "-s", "/usr/bin/xsh", "/usr/lib/laputa/tinyland-play-proof.xsh"],
    stdout: p"/dev/console", stderr: p"/dev/console",
    env: {PATH: "/usr/local/bin:/usr/bin:/bin"},
    timeout: 120s,
  ), "play-gpu-next")
  guest_console("LAPUTA_TINYLAND_PLAY_GPU_NEXT_OK")

  let idle_tinyland = fp"{runtime}/laputa-tinyland.pid".read_text()?.trim() as Int
  let idle_ghostty = [entry.pid for entry in process.list()? if entry.command == "ghostty-custom"]
  if idle_ghostty.len() == 1 {
    guest_console(f"LAPUTA_TINYLAND_RSS tinyland_kb={guest_rss_kb(idle_tinyland)?} ghostty_kb={guest_rss_kb(idle_ghostty[0])?}")
  }

  guest_console("LAPUTA_TINYLAND_GHOSTTY_PROOF_OK")
}

main()
