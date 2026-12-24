##! Run one Laputa qualification cohort on the Asterinas and Linux backends. Usage: xsh infra/asterinas/qualify-cohort.xsh -- COHORT linux|asterinas|both CASE
use cancellable

const USAGE = "usage: qualify-cohort.xsh COHORT linux|asterinas|both CASE"
const ANSI = rx"\x1b\[[0-9;]*m"
const IPV6_SKIP = rx"^NET_[A-Za-z0-9_]*_(ADDR|ROUTE|RULE) (\S+ )?inet6 "
const COMPARED_WITNESSES = ["network/route_types", "network/route_lookup", "network/addr_config"]

proc refuse(message: Str, code: Int) [error, io] {
  io.write_stderr(f"{message}\n")
  io.flush_stderr()
  exit code
}

pure strip_newlines(text: Str) -> Str {
  var end = text.byte_len()
  while end > 0 and text.byte_slice(end - 1, 1) == "\n" {
    end -= 1
  }

  text[0..end]
}

proc capture_text(argv: List[Str]) [process, error, io] -> Result[Str, Error] {
  let out = run.capture --text @argv
  if ! out.status.ok {
    io.write_stderr(out.stderr)
    io.flush_stderr()
    exit out.status.shell_code()?
  }

  strip_newlines(out.stdout)
}

proc run_must(argv: List[Str]) [process, error, io] {
  let status = run.status @argv ?
  exit status.shell_code()? unless status.ok
}

pure tail_text(output: Str, count: Int) -> Str {
  let ended = output.ends_with("\n")
  let lines = output.split("\n")
  let kept = if ended { lines[0..lines.len() - 1] } else { lines }
  let last = if kept.len() > count { kept[kept.len() - count..] } else { kept }
  last.join("\n") + (if ended { "\n" } else { "" })
}

proc read_text_or_empty(path: Path) [fs, error] -> Result[Str, Error] {
  if let Ok(data) = path.read_bytes() { data.decode_lossy() } else { "" }
}

proc transcript(console: Path, prefix: Str) [fs, error] -> Result[Str, Error] {
  let cleaned = ANSI.replace(read_text_or_empty(console)?, with: "").replace("\r", with: "")
  var kept = [line for line in cleaned.split("\n") if line.starts_with(prefix) and ! IPV6_SKIP.matches(line)]
  kept.join("\n") + (if kept.is_empty() { "" } else { "\n" })
}

proc run_job(label: Str, side: Str, work: Path, argv: List[Str]) [fs, process, time, error, io] -> Result[Bool, Error] {
  let dir = f"{work}/{label}-{side}"
  let log = fp"{work}/{label}-{side}.log"
  run_must(["mkdir", "-p", dir])
  let status = cancellable.run_container("", argv, stdout: log, stderr: log)?
  if status != 0 {
    io.write_stderr(f"qualification: {label} failed on {side}\n")
    io.write_stderr(tail_text(read_text_or_empty(log)?, 20))
    io.flush_stderr()
    return false
  }

  true
}

proc run_expecting_failure(
  label: Str,
  side: Str,
  work: Path,
  argv: List[Str],
  marker: Str,
) [fs, process, time, error, io] -> Result[Bool, Error] {
  let dir = f"{work}/{label}-{side}"
  let log = fp"{work}/{label}-{side}.log"
  run_must(["mkdir", "-p", dir])
  let status = cancellable.run_container("", argv, stdout: log, stderr: log)?
  if status == 0 {
    io.write_stderr(f"qualification: {label} passed on {side} but must fail\n")
    io.flush_stderr()
    return false
  }

  let console = fp"{dir}/console.log"
  if ! (marker in read_text_or_empty(console)?) {
    io.write_stderr(f"qualification: {label} failed on {side} without reporting {marker}\n")
    io.write_stderr(tail_text(read_text_or_empty(log)?, 20))
    io.flush_stderr()
    return false
  }

  true
}

proc witness_argv(repo_root: Path, regression: Path, side: Str, dir: Str, path: Str) -> List[Str] {
  [
    f"{repo_root}/.out/host/x86_64/xsh",
    f"{repo_root}/infra/asterinas/run-witness.xsh",
    "--",
    side,
    f"{regression}/{path}.c",
    dir,
  ]
}

proc guest_mode_argv(
  repo_root: Path,
  case_dir: Str,
  tap_modes: List[Str],
  side: Str,
  dir: Str,
  mode: Str,
) -> List[Str] {
  let network = if mode in tap_modes { "tap" } else { "" }
  [
    "env",
    f"LAPUTA_GUEST_NETWORK={network}",
    f"{repo_root}/.out/host/x86_64/xsh",
    f"{repo_root}/infra/asterinas/run-guest-case.xsh",
    "--",
    side,
    f"{repo_root}/guest/asterinas/{case_dir}",
    mode,
    dir,
  ]
}

proc compare_files(linux_file: Path, asterinas_file: Path) [process, error, io] -> Result[Bool, Error] {
  let diff_argv = ["diff", "-u", f"{linux_file}", f"{asterinas_file}"]
  let out = run.capture --bytes @diff_argv
  if ! out.stdout.is_empty() {
    io.write_stderr_bytes(out.stdout)
  }

  if ! out.stderr.is_empty() {
    io.write_stderr_bytes(out.stderr)
  }

  if ! out.stdout.is_empty() or ! out.stderr.is_empty() {
    io.flush_stderr()
  }

  out.status.ok
}

proc main() [fs, process, env, time, error, io] {
  cancellable.install()
  let repo_root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  let argv = args
  if argv.len() != 3 {
    refuse(USAGE, 2)
  }

  let cohort = argv[0]
  let backend = argv[1]
  let selected = argv[2]
  let host_xsh = f"{repo_root}/.out/host/x86_64/xsh"
  if cohort == "storage" {
    let status = cancellable.run_container(
      "",
      [
        host_xsh,
        f"{repo_root}/infra/asterinas/storage-cohort.xsh",
        "--",
        backend,
        selected,
      ],
    )?
    exit status
  }

  var witnesses = []
  var case_dir = ""
  var modes = []
  var tap_modes = []
  var failing_modes: Map[Str, Str] = {}
  var compare_transcripts = false
  var transcript_prefix = "NET_"
  if cohort == "device" {
    witnesses = ["device/block_uevent", "device/kmsg", "fs/sync/writeback"]
    case_dir = "device"
    modes = ["sysfs", "add", "nodes", "missing"]
    failing_modes = {missing: "DEV_EVENT_MISSING"}
    compare_transcripts = true
    transcript_prefix = "DEV_"
  } else if cohort == "clock-abi" {
    witnesses = ["time/clock_adjust", "time/leap_status", "time/settimeofday_step", "time/realtime_step"]
  } else if cohort == "clock" {
    witnesses = ["network/udp_ancillary"]
    case_dir = "clock"
    modes = ["behind", "ahead", "frequency", "pause", "jump"]
    tap_modes = ["pause", "jump"]
  } else if cohort == "network-state" {
    witnesses = [
      "network/rtnl_route_dump",
      "network/link_state",
      "network/addr_config",
      "network/route_config",
      "network/route_types",
      "network/route_lookup",
      "network/rtnl_ack",
      "network/rtnl_notify",
      "network/packet_bind",
      "network/packet_receive",
      "network/packet_send",
      "network/packet_options",
    ]
    case_dir = "network-state"
    modes = ["loopback", "link", "netlink-link", "address", "route", "events", "packet", "ioctl-config"]
    tap_modes = ["loopback", "link", "netlink-link", "address", "route", "events", "packet", "ioctl-config"]
    compare_transcripts = true
  } else if cohort == "network" {
    witnesses = ["fs/procfs/proc_boot_id", "network/udp_device"]
    case_dir = "dhcp"
    modes = [
      "lease-acquire",
      "lifecycle",
      "renewal",
      "reconfigure",
      "nak",
      "restart",
      "carrier",
      "tcp",
      "reject-routes",
      "syslog",
    ]
    tap_modes = [
      "lease-acquire",
      "lifecycle",
      "renewal",
      "reconfigure",
      "nak",
      "restart",
      "carrier",
      "tcp",
      "reject-routes",
      "syslog",
    ]
    compare_transcripts = true
  } else if cohort == "ssh-login" {
    case_dir = "ssh-login"
    modes = ["login", "root-allowed", "groups-dropped", "window-frozen"]
    failing_modes = {
      "root-allowed": "SSH_CHECK_FAILED root-account-refused",
      "groups-dropped": "SSH_CHECK_FAILED exec-identity",
      "window-frozen": "SSH_CHECK_FAILED pty-window-change",
    }
    compare_transcripts = true
    transcript_prefix = "SSH_"
  } else {
    refuse(f"qualification: unknown cohort: {cohort}", 2)
  }

  if selected != "" {
    var known = false
    for path in witnesses {
      if fp"{path}".basename() == selected {
        known = true
      }
    }

    for mode in modes {
      if mode == selected {
        known = true
      }
    }

    if ! known {
      refuse(f"qualification: unknown {cohort} case: {selected}", 2)
    }
  }

  var backends = []
  if backend == "linux" {
    backends = ["linux"]
  } else if backend == "asterinas" {
    backends = ["asterinas"]
  } else if backend == "both" {
    backends = ["linux", "asterinas"]
  } else {
    exit 2
  }

  let regression = fp"{repo_root}/asterinas/test/initramfs/src/regression"
  let tmp = fp"{repo_root}/.work/tmp"
  run_must(["mkdir", "-p", f"{tmp}"])
  env ({TMPDIR: f"{tmp}"}) {
    let work = fp"{capture_text(["mktemp", "-d", f"{tmp}/{cohort}.XXXXXXXX"])?}"
    var keep_work = false
    defer { work.remove() unless keep_work }
    var failed = false
    var passed_cases = 0

    for path in witnesses {
      let name = fp"{path}".basename()
      continue when selected != "" and selected != name
      let label = f"witness-{name}"
      var ok = true
      for side in backends {
        let dir = f"{work}/{label}-{side}"
        let job = witness_argv(repo_root, regression, side, dir, path)
        if ! run_job(label, side, work, job) {
          failed = true
          ok = false
        }
      }

      continue unless ok
      if path in COMPARED_WITNESSES and backend == "both" {
        let linux_transcript = fp"{work}/{label}-linux.transcript"
        let asterinas_transcript = fp"{work}/{label}-asterinas.transcript"
        linux_transcript.write(transcript(fp"{work}/{label}-linux/console.log", transcript_prefix)?)
        asterinas_transcript.write(transcript(fp"{work}/{label}-asterinas/console.log", transcript_prefix)?)
        let linux_size = if let Ok(entry) = linux_transcript.metadata() { entry.size } else { 0 }
        let same = if linux_size > 0 {
          compare_files(linux_transcript, asterinas_transcript)?
        } else {
          false
        }
        if ! same {
          io.write_stderr(f"qualification: {name} differs between Linux and Asterinas\n")
          io.flush_stderr()
          failed = true
          continue
        }
      }

      passed_cases += 1
      print f"qualification: {cohort} witness {name} passed for {backend}"
    }

    for mode in modes {
      continue when selected != "" and selected != mode
      let label = f"mode-{mode}"
      if let Ok(marker) = failing_modes.get(mode) {
        var ok = true
        for side in backends {
          let dir = f"{work}/{label}-{side}"
          let job = guest_mode_argv(repo_root, case_dir, tap_modes, side, dir, mode)
          if ! run_expecting_failure(label, side, work, job, marker) {
            failed = true
            ok = false
          }
        }

        if ok {
          passed_cases += 1
          print f"qualification: {cohort} case {mode} failed as required for {backend}"
        }

        continue
      }

      var ok = true
      for side in backends {
        let dir = f"{work}/{label}-{side}"
        let job = guest_mode_argv(repo_root, case_dir, tap_modes, side, dir, mode)
        if ! run_job(label, side, work, job) {
          failed = true
          ok = false
        }
      }

      continue unless ok
      if compare_transcripts and backend == "both" {
        let linux_transcript = fp"{work}/{label}-linux.transcript"
        let asterinas_transcript = fp"{work}/{label}-asterinas.transcript"
        linux_transcript.write(transcript(fp"{work}/{label}-linux/console.log", transcript_prefix)?)
        asterinas_transcript.write(transcript(fp"{work}/{label}-asterinas/console.log", transcript_prefix)?)
        let linux_size = if let Ok(entry) = linux_transcript.metadata() { entry.size } else { 0 }
        if linux_size == 0 {
          io.write_stderr(f"qualification: {mode} produced no transcript\n")
          io.flush_stderr()
          failed = true
          continue
        }

        if ! compare_files(linux_transcript, asterinas_transcript) {
          io.write_stderr(f"qualification: {mode} differs between Linux and Asterinas\n")
          io.flush_stderr()
          failed = true
          continue
        }
      }

      passed_cases += 1
      print f"qualification: {cohort} case {mode} passed for {backend}"
    }

    if failed {
      keep_work = true
      io.write_stderr(f"qualification: {cohort} failed; results kept in {work}\n")
      io.flush_stderr()
      exit 1
    }

    if passed_cases == 0 {
      keep_work = true
      io.write_stderr(f"qualification: {cohort} ran no case\n")
      io.flush_stderr()
      exit 1
    }

    work.remove()
    print f"qualification: {cohort} passed {passed_cases} cases for {backend}"
  }
}

main()
