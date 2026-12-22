#!/bin/xsh
##! Boot the built qemu-maintained image on a Cloud Hypervisor binary and run
##! the maintained guest proof assertions. Cloud Hypervisor's 8250 serial
##! device returns EIO to guest userspace writes, so the console device word
##! is changed to its virtio-console hvc0; the image and root disk stay intact.
##!   xsh tests/integration/cloud_hypervisor_boot.xsh -- CH_BINARY [--network]
##!       [--firmware PATH] [--console-device ttyS0|hvc0] [--timeout SECONDS] [--keep]
use guest_drill
use maintained_guest
use profiles.qemu-maintained as maintained
use system.build
use system.build_store
use system.efi
use system.proof
use system.qemu as qemu
use system.types as types
use vmlib.vm

const ready_marker = "LAPUTA_MAINTAINED_PROOF_READY"
const ok_marker = "LAPUTA_MAINTAINED_PROOF_OK"
const failed_marker = "LAPUTA_MAINTAINED_PROOF_FAILED"
const logger_ok_marker = "LAPUTA_MAINTAINED_LOGGER_OK"
const dhcp_ok_marker = "LAPUTA_MAINTAINED_DHCP_OK"
const boot_marker_count = "LAPUTA_BOOT_MARKER_COUNT 2"
const netns_variable = "LAPUTA_CHV_BOOT_NETNS"
const tap_name = "ctap0"

type Options = {
  binary: Path,
  firmware: Path?,
  network: Bool,
  console_device: Str,
  timeout_seconds: Int,
  keep: Bool,
}

type GuestRun = {marker: Str, elapsed_ms: Int, peak_kb: Int, usage_kb: Int, exited: Bool, console: Str}

proc parse_options(args: List[Str]) -> Result[Options, Error] {
  var binary = p""
  var firmware: Path? = null
  var network = false
  var console_device = "hvc0"
  var timeout_seconds = 180
  var keep = false
  var index = 0
  while index < args.len() {
    let arg = args[index]
    if arg == "--network" { network = true; index += 1; continue }
    if arg == "--keep" { keep = true; index += 1; continue }
    if arg == "--firmware" or arg == "--console-device" or arg == "--timeout" {
      guard index + 1 < args.len() else { fail f"{arg} needs a value" }
      let value = args[index + 1]
      if arg == "--firmware" { firmware = fp"{value}" }
      if arg == "--console-device" { console_device = value }
      if arg == "--timeout" { timeout_seconds = value as Int }
      index += 2
      continue
    }
    guard ! arg.starts_with("--") else { fail f"unknown option {arg}" }
    guard binary == p"" else { fail "one Cloud Hypervisor binary path is required" }
    binary = fp"{arg}"
    index += 1
  }
  guard binary != p"" else { fail "usage: cloud_hypervisor_boot.xsh -- CH_BINARY [--network] [--firmware PATH]" }
  guard timeout_seconds > 0 else { fail "timeout must be positive" }
  let resolved_firmware: Path? = if let value = firmware { path.absolute(value)? } else { null }
  Options(binary: path.absolute(binary)?, firmware: resolved_firmware, network: network, console_device: console_device, timeout_seconds: timeout_seconds, keep: keep)
}

proc log_tail(console: Path, serial: Path, errlog: Path, limit: Int) -> Result[Str, Error] {
  var text = ""
  for path_value in [serial, console, errlog] {
    if path_value.exists()? {
      let part = path_value.read_bytes()?.utf8() ?? ""
      text = text + part
    }
  }
  return text when text.byte_len() <= limit
  text[text.byte_len() - limit..]
}

proc wait_guest(
  child: ProcessHandle,
  console: Path,
  serial: Path,
  errlog: Path,
  wanted: Str,
  seconds: Int,
  wait_exit: Bool,
) -> Result[GuestRun, Error] {
  let failures = [failed_marker, "Kernel panic", "not syncing", "Attempted to kill init", "LAPUTA_MAINTAINED_READY_FAILED", "LAPUTA_MAINTAINED_HEALTH_FAILED", "LAPUTA_GUEST_BOOT_PROBE_FAILED"]
  let started = time.monotonic()?
  var marker = ""
  var peak_kb = 0
  var done_status: Status? = null
  var done = false
  var check = time.monotonic()?
  while check - started < seconds * 1000000000 {
    if console.exists()? or serial.exists()? or errlog.exists()? {
      let text = (log_tail(console, serial, errlog, 1048576)?).trim()
      if marker == "" {
        if wanted in text { marker = wanted }
        if marker == "" {
          for failure in failures {
            if failure in text { marker = failure; break }
          }
        }
      }
    }
    let status_path = fp"/proc/{child.pid}/status"
    if status_path.exists()? {
      let status_text = status_path.read_text()?
      for line in status_text.lines() {
        if line.starts_with("VmHWM:") {
          let kb = line.split(":")[1].trim().split(" ")[0] as Int
          if kb > peak_kb { peak_kb = kb }
        }
      }
    }
    if marker != "" and (!wait_exit or marker != wanted) { break }
    let finished = process.wait_timeout([child], 0ms)?
    if finished != null {
      done_status = finished.status
      done = true
      break
    }
    if marker != "" and wait_exit { break }
    time.sleep(100ms)
    check = time.monotonic()?
  }
  let elapsed_ms = (time.monotonic()? - started) / 1000000
  let console_text = log_tail(console, serial, errlog, 1048576)?
  if marker == wanted and marker != "" and wait_exit and !done {
    let exited = process.wait_timeout([child], 60s)?
    if exited != null {
      done_status = exited.status
      done = true
    }
  }
  if !done {
    let _ = process.kill(child.pid, signal: "TERM")
    let exited = process.wait_timeout([child], 10s)?
    if exited != null {
      done_status = exited.status
      done = true
    } else {
      child.cancel(signal: "KILL", kill_after: 5s)
    }
  }
  let usage_kb = if done_status != null { done_status.usage()?.max_rss_bytes / 1024 } else { 0 }
  let final_text = if marker == "" and console_text == "" { log_tail(console, serial, errlog, 1048576)? } else { console_text }
  GuestRun(marker: marker, elapsed_ms: elapsed_ms, peak_kb: peak_kb, usage_kb: usage_kb, exited: done, console: final_text)
}

proc ch_argv(
  options: Options,
  outputs: build.ProfileOutputs,
  cmdline: Str,
  disk: Path,
  state: Path,
  console: Path,
  serial: Path,
  errlog: Path,
) -> List[Str] {
  var argv = [options.binary.display()]
  if let firmware = options.firmware {
    argv += [
      "--firmware", firmware.display(),
      "--platform", f"oem_strings={efi.efi_cmdline_extra_prefix}{qemu.firmware_kernel_words(types.Test, maintained.profile.proof)}",
    ]
  } else {
    argv += ["--kernel", outputs.kernel.display(), "--cmdline", cmdline]
  }
  argv += [
    "--cpus", f"boot={maintained.profile.qemu_smp}",
    "--memory", f"size={maintained.profile.qemu_memory}",
    "--disk", f"path={disk},image_type=raw",
    "--disk", f"path={state},image_type=raw",
    "--log-file", errlog.display(),
    "--guest-reset-action", "exit-vmm",
  ]
  if options.network {
    argv += ["--net", f"tap={tap_name},mac={guest_drill.GUEST_MAC}"]
  }
  if options.console_device == "ttyS0" {
    argv += ["--serial", f"file={console}", "--console", "off"]
  } else {
    argv += ["--serial", f"file={serial}", "--console", f"file={console}"]
  }
  argv
}

proc boot_round(
  options: Options,
  outputs: build.ProfileOutputs,
  scratch: Path,
  cmdline: Str,
  round: Int,
  wanted: Str,
  wait_exit: Bool,
) -> Result[GuestRun, Error] {
  let disk = fp"{scratch}/disk.img"
  let state = fp"{scratch}/state.ext4"
  let console = fp"{scratch}/console-{round}.log"
  let serial = fp"{scratch}/serial-{round}.log"
  let errlog = fp"{scratch}/ch-{round}.err"
  let _ = fs.copy_file(outputs.disk, disk, sparse: "auto", reflink: "auto", overwrite: true)?
  console.remove()
  serial.remove()
  errlog.remove()
  let argv = ch_argv(options, outputs, cmdline, disk, state, console, serial, errlog)
  let child = spawn process.command_argv(argv[0], argv, cwd: scratch, stdout: p"/dev/null", stderr: p"/dev/null")?
  wait_guest(child, console, serial, errlog, wanted, options.timeout_seconds, wait_exit)
}

proc tail_text(text: Str, limit: Int) -> Str {
  return text when text.byte_len() <= limit
  text[text.byte_len() - limit..]
}

proc assertion(label: Str, condition: Bool, detail: Str) -> Bool {
  if condition {
    print f"assertion {label}: passed"
    true
  } else {
    print f"assertion {label}: failed: {detail}"
    false
  }
}

proc run_experiment(options: Options) {
  let root = maintained_guest.maintained_guest_root()?
  let outputs = build.outputs(fp"{root}/target/laputa/qemu-maintained")
  guard outputs.disk.exists()? else { fail f"maintained image is missing: {outputs.disk}" }
  if options.firmware == null {
    guard outputs.kernel.exists()? else { fail f"maintained kernel is missing: {outputs.kernel}" }
  }
  let lease = build_store.lease_path(outputs.disk)?
  defer {
    if let held = lease { let _ = build_store.release_build(held) }
  }
  let scratch = fp"{root}/.work/tmp/chv-boot-{process.current_pid()?}"
  scratch.remove()
  scratch.mkdir()

  let target = vm.host_target()?
  var cmdline = f"{qemu.kernel_cmdline(target, types.Test, maintained.profile.proof)} LAPUTA_GENERATION_ID=current LAPUTA_BOOT_SERIAL=1"
  if options.console_device != "ttyS0" {
    cmdline = cmdline.replace("console=ttyS0", with: f"console={options.console_device}")
  }
  maintained_guest.maintained_guest_ensure_state_image(scratch)

  var server: guest_drill.LeaseServer? = null
  if options.network {
    let drill = guest_drill.drill_tools(p"", p"", p"", p"", options.keep)?
    let ip = guest_drill.host_ip()?
    let address = f"{guest_drill.SERVER_IP}/24"
    run $ip tuntap add dev $tap_name mode tap vnet_hdr
    run $ip addr add $address dev $tap_name
    run $ip link set dev $tap_name up
    server = guest_drill.start_server(drill, scratch, tap_name, .Initial)?
  }
  defer {
    if let active = server { active.child.cancel(signal: "TERM", kill_after: 5s) }
    if options.network { guest_drill.delete_tap(tap_name) }
  }

  print f"cloud-hypervisor binary={options.binary} network={options.network} console={options.console_device}"
  let first = boot_round(options, outputs, scratch, cmdline, 1, ready_marker, true)?
  print f"round1 marker={first.marker} elapsed_ms={first.elapsed_ms} peak_kb={first.peak_kb} usage_kb={first.usage_kb} exited={first.exited}"
  var passed = assertion("ready marker", first.marker == ready_marker, f"saw {first.marker}; console tail: {tail_text(first.console, 4000)}")
  let round1_bad = proof.failure_marker(maintained.profile.proof, first.console) != "" or failed_marker in first.console
  let round1_ok = assertion("round1 no failure marker", !round1_bad, tail_text(first.console, 4000))
  passed = passed and round1_ok
  if first.marker != ready_marker {
    print f"scratch kept at {scratch}"
    print tail_text(first.console, 8000)
    exit 1
  }
  let exit_ok = assertion("round1 reset exits", first.exited, "Cloud Hypervisor did not exit after the guest reboot")
  passed = passed and exit_ok
  if !first.exited {
    print f"scratch kept at {scratch}"
    exit 1
  }
  let second = boot_round(options, outputs, scratch, cmdline, 2, ok_marker, false)?
  print f"round2 marker={second.marker} elapsed_ms={second.elapsed_ms} peak_kb={second.peak_kb} usage_kb={second.usage_kb} exited={second.exited}"
  let text = second.console
  let a1 = assertion("success marker", second.marker == ok_marker and proof.succeeded(maintained.profile.proof, text), f"saw {second.marker}")
  let failure = proof.failure_marker(maintained.profile.proof, text)
  let a2 = assertion("no failure marker", failure == "", failure)
  let a3 = assertion("supervised syslog", maintained_guest.maintained_guest_saw(bytes.from_text(text), logger_ok_marker), "missing supervised syslog marker")
  let a4 = assertion("supervised dhcp", maintained_guest.maintained_guest_saw(bytes.from_text(text), dhcp_ok_marker), "missing supervised dhcp marker")
  let a5 = assertion("boot marker count", maintained_guest.maintained_guest_saw(bytes.from_text(text), boot_marker_count), "boot marker log did not accumulate across reboot")
  let marker_ok = match try {
    let _ = maintained_guest.maintained_guest_validate_marker(fp"{scratch}/console-2.log", "current", 1, "")?
    true
  } {
    Ok(value) => value
    Err(_) => false
  }
  let a6 = assertion("boot marker fields", marker_ok, "boot marker missing or malformed")
  passed = passed and a1 and a2 and a3 and a4 and a5 and a6
  if passed {
    scratch.remove() when !options.keep
    print "PASS cloud-hypervisor boot: maintained guest assertions passed"
  } else {
    print f"scratch kept at {scratch}"
    print tail_text(text, 8000)
    exit 1
  }
}

proc main(...argv: List[Str]) {
  let options = parse_options(argv)?
  if options.network {
    guest_drill.enter_netns(netns_variable, argv)
  }
  run_experiment(options)?
}
