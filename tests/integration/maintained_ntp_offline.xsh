##! Prove ntpd-rs reaches initialization readiness on a maintained guest with no NTS route.
##!
##! The guest boots the qemu-maintained bundle on an isolated link with no DHCP
##! server: a tap on Linux and a QEMU hub with no uplink on macOS. eth0 carries no
##! address, default route, or resolver and none of the configured NTS-KE servers
##! can be reached. The state disk mirrors the G2 activation drill's
##! provisioning, including the service state directory that drill creates. The
##! daemon must report readiness while unsynchronized (stratum 16) and stay up
##! for the observation window instead of exiting into the restart policy.
use guest_drill

type NtpStatus = {service: Any, log: Str, ctl_exit: Int, ctl: Str, ctl_error: Str}

type Boot = {argv: List[Str]}

proc is_darwin() [process, env, error] -> Result[Bool] {
  Ok(system.uname()?.sysname == "Darwin")
}

proc xsh_checkout() [fs, process, env, error] -> Result[Path] {
  let sibling = fp"{guest_drill.drill_root()?.parent()}/xsh"
  env.path("XSH_ROOT", sibling)
}

proc ntp_default_xsh() [fs, process, env, error] -> Result[Path] {
  return Ok(fp"{xsh_checkout()?}/target/debug/xsh") when is_darwin()
  guest_drill.default_xsh()
}

proc ntp_default_core() [fs, process, env, error] -> Result[Path] {
  return Ok(fp"{xsh_checkout()?}/core") when is_darwin()
  guest_drill.default_core()
}

proc require_prerequisites(drill: guest_drill.Drill, darwin: Bool) [fs, process, env, error] {
  var missing = guest_drill.missing_requirements(
    [
      {name: "xsh", path: drill.xsh},
      {name: "core", path: drill.core},
      {name: "bundle", path: drill.bundle},
      {name: "kernel", path: fp"{drill.bundle}/vmlinuz"},
      {name: "disk", path: fp"{drill.bundle}/disk.img"},
      {name: "state formatter", path: fp"{drill.root}/packages/laputa-fs/files/mkfs.ext4.xsh"},
      {name: "agent fixture", path: guest_drill.agent_fixture(drill)},
      {name: "apply fixture", path: guest_drill.apply_fixture(drill)},
    ],
  )?
  if ! darwin {
    if process.which("qemu-system-x86_64") is Err(_) or ! p"/dev/kvm".exists() {
      missing += ["qemu-system-x86_64 and /dev/kvm are required"]
    }

    if ! guest_drill.host_ip()?.exists() {
      missing += ["iproute2 ip is required"]
    }

    missing += guest_drill.host_arch_problem()?
  }

  guest_drill.skip_if_missing(missing)
}

proc seed_trust_store(drill: guest_drill.Drill, staging: Path) [fs, process, error] {
  let files = fp"{drill.root}/packages/ca-certificates/files"
  let generation = fp"{staging}/var/lib/laputa/trust/generations/1"
  generation.mkdir()
  guest_drill.copy_mode(fp"{files}/cacert.pem", fp"{generation}/ca-certificates.crt")
  guest_drill.copy_mode(fp"{files}/trust-policy", fp"{generation}/trust-policy")
  fp"{generation}/owner".write("package-seed\n")
  fp"{staging}/var/lib/laputa/trust/accepted".write("1\n")
  fp"{staging}/var/lib/laputa/trust/active".symlink(to: p"generations/1")
  fp"{staging}/etc/laputa".mkdir()
  fp"{staging}/etc/laputa/trust-policy".symlink(to: p"../../var/lib/laputa/trust/active/trust-policy")
  fp"{staging}/etc/ssl/certs".mkdir()
  fp"{staging}/etc/ssl/cert.pem".symlink(to: p"certs/ca-certificates.crt")
  fp"{staging}/etc/ssl/certs/ca-certificates.crt".symlink(
    to: p"../../../var/lib/laputa/trust/active/ca-certificates.crt",
  )
}

proc provision_state(drill: guest_drill.Drill, scratch: Path) [fs, process, env, error] -> Result[Path] {
  let staging = fp"{scratch}/state-staging"
  let state = fp"{scratch}/state.ext4"
  guest_drill.stage_base(
    drill,
    staging,
    [
      {path: "var/lib/dhcpc", mode: 0o700},
      {path: "var/lib/laputa", mode: 0o755},
      {path: "var/log", mode: 0o755},
    ],
  )
  seed_trust_store(drill, staging)
  guest_drill.install_agent(drill, staging)
  guest_drill.apply_state(drill, staging)
  guest_drill.build_state_image(drill, staging, state)
  Ok(state)
}

proc ntp_status(agent: Int) [net, process, error] -> Result[NtpStatus] {
  guest_drill.agent_request(agent, {op: "ntp"})?.require()
}

proc describe(status: NtpStatus) [error] -> Result[Str] {
  Ok(
    f"service={json.encode(status.service)?} ctl_exit={status.ctl_exit} ctl={json.encode(status.ctl.trim())?} ctl_error={json.encode(status.ctl_error.trim())?}",
  )
}

pure stratum_of(text: Str) -> Int? {
  for raw in text.lines() {
    let line = raw.trim()
    if line.starts_with("Stratum:") {
      return line.split(":", maxsplit: 1)[1].trim().parse_int() ?? -1
    }
  }

  null
}

pure service_value(status: NtpStatus, field: Str) -> Any {
  guard status.service != null else {
    return null
  }
  json.get(status.service, [field], null)
}

pure service_number(status: NtpStatus, field: Str) -> Int {
  guard status.service != null else {
    return 0
  }
  json.get(status.service, [field], 0).require(Int) ?? 0
}

pure is_ready(status: NtpStatus) -> Bool {
  service_value(status, "state") == "running" and service_value(status, "ready") == true
}

proc wait_ready(agent: Int, seconds: Int) [net, process, time, error] -> Result[NtpStatus] {
  let deadline = guest_drill.deadline_after(seconds)?
  var last = "None"
  while time.monotonic()? < deadline {
    match ntp_status(agent) {
      Ok(status) => {
        last = describe(status)?
        return Ok(status) when is_ready(status) and service_number(status, "pid") > 0
        assert ! (service_number(status, "restarts") >= 2 and service_value(status, "state") != "running"), f"ntpd-rs is restarting instead of ready: {last}"
      }
      Err(problem) => last = f"error {problem.message}"
    }

    time.sleep(1s)
  }

  Err(guest_drill.drill_failure(f"ntpd-rs did not become ready: {last}"))
}

proc stability(agent: Int, window: Int) [net, process, time, error] {
  let first = wait_ready(agent, 180)?
  let pid = service_number(first, "pid")
  assert service_number(first, "restarts") == 0, f"ntpd-rs restarted before readiness: {describe(first)?}"
  assert first.ctl_exit == 0, f"ntp-ctl failed: {describe(first)?}"
  assert stratum_of(first.ctl) == 16, f"readiness did not precede synchronization: {describe(first)?}"
  print f"PASS ntpd-rs ready: pid={pid} state=running ready=true restarts=0 stratum=16 (unsynchronized)"
  let started = time.monotonic()?
  let deadline = started + window * 1000000000
  var samples = 0
  while time.monotonic()? < deadline {
    time.sleep(2s)
    let status = ntp_status(agent)?
    assert is_ready(status), f"ntpd-rs left readiness during the window: {describe(status)?}"
    assert service_number(status, "pid") == pid and service_number(status, "restarts") == 0, f"ntpd-rs restarted during the window: {describe(status)?}"
    samples += 1
  }

  let final = ntp_status(agent)?
  assert final.ctl_exit == 0 and stratum_of(final.ctl) == 16, f"ntpd-rs did not stay unsynchronized and serving: {describe(final)?}"
  print f"PASS ntpd-rs stayed up for {(time.monotonic()? - started) / 1000000000}s across {samples} samples: pid unchanged, restarts=0, stratum=16"
}

## The maintained boot argv on macOS, rewired onto an isolated hub, the drill's state disk and control port.
proc darwin_argv(
  drill: guest_drill.Drill,
  state: Path,
  console: Path,
  control: Path,
  qmp_socket: Path,
) [fs, process, env, error] -> Result[List[Str]] {
  let fixture = fp"{drill.root}/tests/integration/fixtures/maintained-fallback.xsh"
  let boot = json.decode(guest_drill.run_xsh(drill, [f"{fixture}", "--", "argv-plain"])?)?.require(Boot)?
  var argv = boot.argv
  for index in range(argv.len()) {
    if argv[index].starts_with("if=none,id=state,") {
      argv[index] = f"if=none,id=state,format=raw,file={state}"
    }
  }

  for index in range(argv.len() - 1) {
    if argv[index] == "-netdev" {
      argv[index + 1] = "hubport,id=net0,hubid=0"
    } else if argv[index] == "-serial" {
      argv[index + 1] = f"file:{console}"
    } else if argv[index] == "-qmp" {
      argv[index + 1] = f"unix:{qmp_socket},server=on,wait=off"
    } else if argv[index] == "-append" {
      argv[index + 1] = argv[index + 1].replace(" LAPUTA_MAINTAINED_PROOF_FLAG=1", with: "") + " LAPUTA_GENERATION_ID=current LAPUTA_BOOT_SERIAL=1"
    }
  }

  argv += [
    "-chardev",
    f"socket,id=ctl,path={control},server=on,wait=off",
    "-device",
    "virtio-serial-pci",
    "-device",
    "virtserialport,chardev=ctl,name=laputa-ctl",
  ]
  Ok(argv)
}

proc launch_darwin(
  drill: guest_drill.Drill,
  scratch: Path,
  state: Path,
  console: Path,
) [fs, process, env, error] -> Result[guest_drill.Guest] {
  let parent = fp"{drill.root}/.work/tmp"
  let control = fp"{parent}/ntp{process.current_pid()?}c.sock"
  let qmp_socket = fp"{parent}/ntp{process.current_pid()?}q.sock"
  control.remove()
  qmp_socket.remove()
  let argv = darwin_argv(drill, state, console, control, qmp_socket)?
  let qemu = process.which(argv[0])?
  let child = spawn process.command_argv(
    qemu,
    argv,
    cwd: drill.root,
    stdout: p"/dev/null",
    stderr: fp"{scratch}/offline.qemu.log",
    same_group: true,
  )?
  Ok({child, control, qmp: qmp_socket, tap: ""})
}

proc debug_ntp(agent: Int) [net, process, error] {
  let attempt = try {
    let status = ntp_status(agent)?
    print ("DEBUG ntp " + describe(status)?)
    print ("DEBUG ntpd-rs log:\n" + status.log)
  }
  if let Err(problem) = attempt {
    print f"DEBUG unavailable: {problem.message}"
  }
}

proc offline_checks(agent: Int, window: Int) [net, process, time, error] {
  let healthy = retry backoff 200ms..200ms within 300s {
    let item = guest_drill.observe(agent)?
    assert item.health != null, "no health report"
    true
  }
  let _ = healthy ?? { |last| return Err(guest_drill.timed_out("guest health", last)) }
  let outcome = try { stability(agent, window)? }
  if let Err(problem) = outcome {
    if problem is AssertionError.Failed {
      debug_ntp(agent)
    }

    return Err(problem)
  }

  print "PASS maintained ntpd-rs offline"
}

proc run_drill(drill: guest_drill.Drill, window: Int) [fs, net, process, env, time, error] {
  let darwin = is_darwin()?
  require_prerequisites(drill, darwin)
  let scratch = guest_drill.scratch_dir(drill, "ntp-offline.")?
  guest_drill.log(f"scratch {scratch}")
  defer guest_drill.finish_scratch(drill, scratch)
  if ! darwin {
    guest_drill.create_tap(drill, "otap0", "192.0.3.1")
  }

  defer {
    if ! darwin {
      guest_drill.delete_tap("otap0")
    }
  }
  let state = provision_state(drill, scratch)?
  let console = fp"{scratch}/offline-console.log"
  let guest = if darwin {
    launch_darwin(drill, scratch, state, console)?
  } else {
    guest_drill.launch(drill, scratch, "offline", state, "otap0", console)?
  }
  guest_drill.qmp_connect(guest.qmp)
  guest_drill.wait_console(console, "LAPUTA_DHCP_AGENT_READY", 420, ["LAPUTA_DHCP_AGENT_FAILED"])
  let agent = guest_drill.agent_connect(guest.control)?
  defer unix.close_fd(agent)
  guest_drill.agent_ping(agent)
  guest_drill.log("guest control agent answered")
  let checked = try { offline_checks(agent, window)? }
  guest_drill.stop_guest(guest)
  checked?
}

proc main(...argv: List[Str]) {
  let options = cli.parse(argv, {
    ...guest_drill.DRILL_OPTIONS,
    ip_tool: guest_drill.IP_TOOL_OPTION,
    window: {form: "--window SECONDS", kind: "Int", default: 120},
  }, command: "maintained_ntp_offline.xsh")?
  let outcome = try {
    var xsh = options.xsh
    if xsh == p"" {
      xsh = ntp_default_xsh()?
    }
    var core = options.core
    if core == p"" {
      core = ntp_default_core()?
    }
    let drill = guest_drill.drill_tools(
      xsh,
      core,
      options.bundle,
      options.ip_tool,
      options.keep,
    )?
    let window = options.window
    if ! is_darwin() {
      guest_drill.enter_netns("LAPUTA_NTP_OFFLINE_NETNS", argv)
    }
    run_drill(drill, window)?
  }
  if let Err(problem) = outcome {
    guest_drill.report_failure(problem)
    exit 1
  }
}
