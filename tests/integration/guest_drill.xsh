##! Host harness shared by the maintained-guest QEMU drills: one unprivileged
##! user and network namespace, a tap per guest, the virtio-serial control agent,
##! QMP, state-disk staging, and the scripted DHCP and DNS server.
use system.build_store
use system.timers
use vmlib.vm

## The MAC address given to the guest's virtio-net device.
export const GUEST_MAC = "02:00:00:00:00:01"
## The default tap name inside the private network namespace.
export const TAP = "ltap0"
## The DHCP server and first resolver address.
export const SERVER_IP = "192.0.2.1"
## The second resolver address.
export const DNS_B_IP = "192.0.2.2"
## The first lease address.
export const LEASE_A = "192.0.2.100"
## The replacement lease address.
export const LEASE_B = "192.0.2.101"
## The name the guest resolves to prove which resolver answers.
export const DNS_NAME = "dhcp-test.laputa"
## The first resolver's answer for DNS_NAME.
export const DNS_A_ANSWER = "192.0.2.71"
## The second resolver's answer for DNS_NAME.
export const DNS_B_ANSWER = "192.0.2.72"
## The gateway of a host-route lease, outside the leased /32.
export const OFF_PREFIX_GATEWAY = "198.51.100.1"
## The MTU of a host-route lease.
export const HOST_ROUTE_MTU = 1460
## The size of the disposable state disk in bytes.
export const STATE_SIZE = 268435456

## The maintained guest's kernel command line.
export const CMDLINE = "earlyprintk=serial console=ttyS0 ignore_loglevel devtmpfs.mount=1 root=PARTUUID=33333333-3333-3333-3333-333333333333 rootfstype=ext4 rootwait rootdelay=2 rw init=/init loglevel=8 XSH_LINUX_REAL=1 XSH_UNIX_REAL=1 LAPUTA_GENERATION_ID=current LAPUTA_BOOT_SERIAL=1"

## The command-line options every guest drill accepts; an empty path selects the default.
export const DRILL_OPTIONS = {
  xsh: {form: "--xsh PATH", kind: "Path", default: p""},
  core: {form: "--core PATH", kind: "Path", default: p""},
  bundle: {form: "--bundle PATH", kind: "Path", default: p""},
  keep: {form: "--keep", default: false},
}

## The XSH `ip` applet used to address a tap.
export const IP_TOOL_OPTION = {form: "--ip-tool PATH", kind: "Path", default: p""}

## The tools and locations one drill run uses.
export type Drill = {xsh: Path, core: Path, bundle: Path, ip_tool: Path, root: Path, keep: Bool, lease: build_store.BuildLease?}
## A host path a drill cannot run without.
export type Requirement = {name: Str, path: Path}
## A directory and its mode on the state disk.
export type StateDir = {path: Str, mode: Int}
## A running QEMU guest and its host-side sockets.
export type Guest = {child: ProcessHandle, control: Path, qmp: Path, tap: Str}
## The scripted DHCP and DNS server process.
export type LeaseServer = {child: ProcessHandle, log: Path, control: Path}
## What the scripted DHCP server answers with. It advances some modes itself.
export enum Mode: Str {
  LeaseA = "lease_a",
  Initial = "initial",
  RenewChange = "renew_change",
  SilentRenew = "silent_renew",
  Steady2 = "steady2",
  NakRenew = "nak_renew",
  NakHold = "nak_hold",
  SelectingB = "selecting_b",
  SteadyB = "steady_b",
  Expire = "expire",
  NormalLong = "normal_long",
  SteadyLong = "steady_long",
  HostRoute = "host_route",
}
## The server mode request; a new `seq` restarts the mode.
export type ModeCommand = {seq: Int, mode: Mode}
## The DHCP message the server answered with.
export enum ReplyType: Str { Offer = "offer", Ack = "ack", Nak = "nak" }
## The kind of one server log line.
export enum LogRecord: Str { Dhcp = "dhcp", Dns = "dns", Ready = "ready", SendError = "send-error" }
## The captured result of one host command.
export type Output = {status: Status, stdout: Str, stderr: Str}

## An IPv4 route destination.
export type Destination = {destination: Str, prefix: Int}
## The classless route offered with the first lease.
export const ROUTE_OLD = {destination: "203.0.113.0", prefix: 24}
## The classless route offered on renewal.
export const ROUTE_NEW = {destination: "203.0.114.0", prefix: 24}
## The classless route offered with the replacement lease.
export const ROUTE_B = {destination: "203.0.115.0", prefix: 24}

## One address the guest reports.
export type Address = {ifindex: Int, family: Str, local: Str?, prefix: Int}
## One next hop of a guest route.
export type Hop = {ifindex: Int, gateway: Str?}
## One route the guest reports.
export type Route = {family: Str, destination: Str?, prefix: Int, output_ifindex: Int?, gateway: Str?, hops: List[Hop]}
## The guest control agent's view of the DHCP client.
export type Observation = {
  status: Any,
  service: Any,
  health: Any,
  resolv: Str,
  carrier: Str,
  ifindex: Str,
  addresses: List[Address],
  routes: List[Route],
  leases: List[Str],
}

## One line of the scripted server's log.
export type Entry = {
  record: LogRecord,
  type_name: Str,
  kind: Int,
  ciaddr: Str,
  requested_ip: Str?,
  server_id: Str?,
  destination: Str,
  reply: ReplyType?,
  answer: Str,
  error: Str,
  at: Int,
}

## Whether a client datagram was broadcast.
export pure is_broadcast_destination(destination: Str) -> Bool {
  destination in ["255.255.255.255", "192.0.2.255", "0.0.0.0"]
}

## The repository root that holds this script.
export proc drill_root() [fs, process, error] -> Result[Path, Error] {
  Ok(process.script_path()?.resolve()?.parent().parent().parent())
}

## The seed XSH binary.
export proc default_xsh() [fs, process, error] -> Result[Path, Error] {
  Ok(fp"{drill_root()?}/.out/seed/x86_64/xsh")
}

## The seed core applets.
export proc default_core() [fs, process, error] -> Result[Path, Error] {
  Ok(fp"{drill_root()?}/.out/seed/x86_64/core")
}

## The built qemu-maintained bundle.
export proc default_bundle() [fs, process, error] -> Result[Path, Error] {
  Ok(fp"{drill_root()?}/target/laputa/qemu-maintained/current")
}

## Resolve the run's tools; an empty path selects the default.
export proc drill_tools(xsh: Path, core: Path, bundle: Path, ip_tool: Path, keep: Bool) [fs, process, error] -> Result[Drill, Error] {
  let drill_xsh = if xsh == p"" { default_xsh()? } else { xsh }
  let drill_core = if core == p"" { default_core()? } else { core }
  let drill_bundle = if bundle == p"" { default_bundle()? } else { bundle }
  var tool = ip_tool
  if tool == p"" {
    let candidate = fp"{drill_core}/ip"
    tool = if candidate.exists() { candidate } else { fp"{drill_core}/ip.xsh" }
  }
  let lease = build_store.lease_bundle(drill_bundle)?
  Ok({xsh: drill_xsh, core: drill_core, bundle: drill_bundle, ip_tool: tool, root: drill_root()?, keep, lease})
}

## Print one progress line.
export proc log(message: Str) {
  print f"[dhcp-lifecycle] {message}"
}

## A drill assertion that is not a plain `assert` statement.
export pure drill_failure(message: Str) -> Error {
  AssertionError.Failed(message)
}

## The failure of a bounded wait, keeping what the last attempt saw.
export pure timed_out(what: Str, last: Error) -> Error {
  AssertionError.Failed(f"timed out waiting for {what}; last={last.message}")
}

## Print the failing verdict line for a drill error.
export proc report_failure(problem: Error) {
  if let AssertionError.Failed {message} = problem {
    eprint f"FAIL: {message}"
  } else {
    eprint f"ERROR: {problem.message}"
  }
}

## A monotonic deadline in nanoseconds.
export proc deadline_after(seconds: Int) [time, error] -> Result[Int, Error] {
  Ok(time.monotonic()? + seconds * 1000000000)
}

## The next occurrence of a daily UTC time after `now_ms`, in epoch milliseconds.
export proc next_daily_ms(hour: Int, minute: Int, now_ms: Int) [time, error] -> Result[Int, Error] {
  let today = time.to_calendar(now_ms * 1000000, utc: true)?
  let target = time.from_calendar(today.year, today.month, today.day, hour:, minute:, utc: true)? / 1000000
  Ok(if target <= now_ms { target + 86400000 } else { target })
}

## The host's iproute2 `ip`, which an unprivileged PATH often omits with `/sbin`.
export proc host_ip() [process, env, error] -> Result[Path, Error] {
  Ok(process.which("ip") ?? p"/sbin/ip")
}

## The requirements every guest drill has on the host.
export proc host_requirements() [fs, process, env, error] -> Result[List[Requirement], Error] {
  Ok([
    {name: "mkfs.ext4", path: p"/sbin/mkfs.ext4"},
    {name: "qemu-system-x86_64", path: process.which("qemu-system-x86_64") ?? p"/nonexistent"},
    {name: "ip", path: host_ip()?},
    {name: "kvm", path: p"/dev/kvm"},
  ])
}

## Describe each requirement that is absent.
export proc missing_requirements(items: List[Requirement]) [fs, error] -> Result[List[Str], Error] {
  let missing: List[Str] = collect {
    for item in items {
      yield f"{item.name}: {item.path}" unless item.path.exists()
    }
  }
  Ok(missing)
}

## Describe a host that cannot run the x86_64 guest.
export proc host_arch_problem() [process, env, error] -> Result[List[Str], Error] {
  let machine = system.uname()?.machine
  return Ok([f"host architecture {machine} is not x86_64"]) when machine != "x86_64"
  Ok([])
}

## Exit 77 when a prerequisite is missing.
export proc skip_if_missing(missing: List[Str]) [process] {
  guard missing.is_empty() else {
    eprint ("SKIP: missing prerequisites:\n  " + missing.join("\n  "))
    exit 77
  }
}

## Replace this process with the same script inside a private user and network
## namespace, unless `variable` says that already happened.
export proc enter_netns(variable: Str, argv: List[Str]) [fs, process, env, error] {
  return when env.get_or(variable, "")? == "1"

  let found = process.which("unshare")
  if found is Err(_) {
    eprint "SKIP: unshare is required to own the tap without host privileges"
    exit 77
  }

  let unshare = found?
  let interpreter = p"/proc/self/exe".readlink()?
  let script = process.script_path()?.resolve()?
  var overlay: Map[Str] = {}
  overlay[variable] = "1"
  let command_line = [f"{unshare}", "-Urn", f"{interpreter}", f"{script}", "--", @argv]
  env (overlay) {
    unix.exec(process.command_argv(unshare, command_line))
  }
}

## Create a private per-run directory under `.work/tmp`.
export proc scratch_dir(drill: Drill, prefix: Str) [fs, process, time, error] -> Result[Path, Error] {
  let parent = fp"{drill.root}/.work/tmp"
  fp"{parent}/tmp".mkdir()
  let scratch = fp"{parent}/{prefix}{process.current_pid()?}-{time.now()}"
  scratch.mkdir()
  scratch.chmod(0o700)
  Ok(scratch)
}

## The short directory that holds this run's UNIX sockets.
export proc socket_dir(drill: Drill) [process, error] -> Result[Path, Error] {
  Ok(fp"{drill.root}/.work/tmp/dlc{process.current_pid()?}")
}

## Remove the run's sockets and, unless kept, its scratch directory.
export proc finish_scratch(drill: Drill, scratch: Path) [fs, process, error] {
  socket_dir(drill)?.remove(missing_ok: true)
  if drill.keep {
    log(f"kept {scratch}")
  } else {
    scratch.remove()?
  }
}

## The environment that matches the guest's XSH.
export pure xsh_env(drill: Drill) -> Map[Str] {
  {
    XSH_MODULE_PATH: f"{drill.root}:{drill.core}",
    LC_ALL: "C",
    TMPDIR: f"{drill.root}/.work/tmp/tmp",
  }
}

## Run a program from the repository root with the guest-matching XSH environment.
export proc capture_in_env(drill: Drill, program: Path, argv: List[Str], limit: Duration = 120s) [fs, process, env, error] -> Result[Output, Error] {
  let overlay = xsh_env(drill)
  let output = env (overlay) {
    cd (drill.root) {
      run.capture --text --timeout=limit $program @argv
    }?
  }?
  Ok({status: output.status, stdout: output.stdout, stderr: output.stderr})
}

## Run the guest-matching XSH and return its stdout, failing on a nonzero exit.
export proc run_xsh(drill: Drill, argv: List[Str], limit: Duration = 120s) [fs, process, env, error] -> Result[Str, Error] {
  let output = capture_in_env(drill, drill.xsh, argv, limit)?
  if !output.status.ok {
    fail if output.stderr != "" { output.stderr } else { output.stdout }
  }
  Ok(output.stdout)
}

## Create a tap, address it, and bring it up.
export proc create_tap(drill: Drill, name: Str, address: Str, secondary: Str = "") [fs, process, env, net, error] {
  let ip = host_ip()?
  run $ip tuntap add dev $name mode tap
  let _ = run_xsh(drill, [f"{drill.ip_tool}", "addr", "add", f"{address}/24", "dev", name])?
  if secondary != "" {
    let _ = run_xsh(drill, [f"{drill.ip_tool}", "addr", "add", f"{secondary}/24", "dev", name])?
  }
  linux.link_up(name)
}

## A persistent tap outlives its guest, so remove it where a descriptor-backed tap would vanish.
export proc delete_tap(name: Str) [process, env, error] {
  let ip = host_ip()?
  let _ = run.capture --text $ip link del $name
}

## Run one QMP command.
export proc qmp_execute(socket: Path, execute: Str, arguments: Any = {}) [net, process, time, error] {
  vm.qmp_run(socket, [.QmpExecute(execute, json.encode(arguments)?, vm.QmpMutation)], 10000)
}

## Wait until the guest's QMP socket completes a handshake.
export proc qmp_connect(socket: Path) [net, process, time, error] {
  let deadline = deadline_after(10)?
  loop {
    let attempt = vm.qmp_run(socket, [], 10000)
    match attempt {
      Ok(_) => break
      Err(problem) => {
        return Err(problem) when time.monotonic()? >= deadline
        time.sleep(50ms)
      }
    }
  }
}

## Connect to the guest control agent's socket.
export proc agent_connect(socket: Path) [net, process, time, error] -> Result[Int, Error] {
  let deadline = deadline_after(240)?
  loop {
    if let Ok(fd) = unix.connect_stream(socket, timeout: 60s) {
      return Ok(fd)
    } else {
      if time.monotonic()? >= deadline {
        fail f"guest control agent did not appear at {socket}"
      }

      time.sleep(200ms)
    }
  }
}

proc agent_wait(fd: Int, event: Str, op: Str) [net, process, error] {
  let ready = unix.poll_fd(fd, [event], timeout_ms: 60000)?
  if !(event in ready) {
    fail f"guest control agent timed out during {op}"
  }
}

## Send one agent request and return its result or observation.
export proc agent_request(fd: Int, payload: Any) [net, process, error] -> Result[Any, Error] {
  let op = json.get(payload, ["op"], "").require(Str)?
  let body = bytes.from_text(json.encode(payload)? + "\n")
  var sent = 0
  while sent < body.len() {
    agent_wait(fd, "writable", op)
    let written = unix.write_fd(fd, body.slice(sent))?
    if written == 0 {
      fail f"guest control agent closed during {op}"
    }
    sent += written
  }
  let chunks: List[Bytes] = collect {
    loop {
      agent_wait(fd, "readable", op)
      let chunk = unix.read_fd(fd, 65536)?
      if chunk.is_empty() {
        fail f"guest control agent closed during {op}"
      }
      yield chunk
      break when chunk.ends_with(b"\n")
    }
  }
  let reply = json.decode(bytes.concat(chunks).utf8()?.trim())?
  if json.get(reply, ["ok"], false) != true {
    fail f"guest control agent failed {op}: {json.encode(json.get(reply, ["error"], null))?}"
  }
  Ok(json.get(reply, ["result"], json.get(reply, ["observation"], null)))
}

## Require the agent to answer.
export proc agent_ping(fd: Int) [net, process, error] {
  let _ = agent_request(fd, {op: "ping"})?
}

## Read the guest's DHCP state.
export proc observe(fd: Int) [net, process, error] -> Result[Observation, Error] {
  agent_request(fd, {op: "status"})?.require()
}

## Start one guest on the shared bundle with its own state disk.
export proc launch(drill: Drill, scratch: Path, name: Str, state: Path, tap: Str, console: Path) [fs, process, env, error] -> Result[Guest, Error] {
  let sockets = socket_dir(drill)?
  sockets.mkdir()
  let initial = name.byte_slice(0, 1)
  let control = fp"{sockets}/{initial}c.sock"
  let qmp_socket = fp"{sockets}/{initial}q.sock"
  control.remove()
  qmp_socket.remove()
  let qemu = process.which("qemu-system-x86_64")?
  let argv = [
    "qemu-system-x86_64", "-M", "q35,accel=kvm", "-cpu", "host", "-smp", "2", "-m", "1536M",
    "-kernel", f"{drill.bundle}/vmlinuz", "-append", CMDLINE,
    "-drive", f"if=none,id=root,format=raw,file={drill.bundle}/disk.img,snapshot=on",
    "-device", "virtio-blk-pci,drive=root",
    "-drive", f"if=none,id=state,format=raw,file={state}",
    "-device", "virtio-blk-pci,drive=state",
    "-netdev", f"tap,id=net0,ifname={tap},script=no,downscript=no,vnet_hdr=off",
    "-device", f"virtio-net-pci,netdev=net0,mac={GUEST_MAC}",
    "-chardev", f"socket,id=ctl,path={control},server=on,wait=off",
    "-device", "virtio-serial-pci",
    "-device", "virtserialport,chardev=ctl,name=laputa-ctl",
    "-qmp", f"unix:{qmp_socket},server=on,wait=off",
    "-display", "none", "-monitor", "none", "-no-reboot",
    "-serial", f"file:{console}",
  ]
  let child = spawn process.command_argv(
    qemu,
    argv,
    cwd: drill.root,
    stdout: p"/dev/null",
    stderr: fp"{scratch}/{name}.qemu.log",
    same_group: true,
  )?
  Ok({child, control, qmp: qmp_socket, tap})
}

## Quit the guest, reap QEMU, and remove its tap.
export proc stop_guest(guest: Guest) [net, process, env, time, error] {
  let _ = try { qmp_execute(guest.qmp, "quit")? }
  guest.child.cancel(signal: "TERM", kill_after: 15s)
  if guest.tap != "" {
    delete_tap(guest.tap)
  }
}

## Whether the console bytes contain `needle`.
export proc console_contains(data: Bytes, needle: Str) [error] -> Result[Bool, Error] {
  Ok(!regex.find_bytes(needle, data)?.is_empty())
}

## Fail if the guest console shows a kernel panic.
export proc panic_guard(console: Path) [fs, error] {
  if console.exists() {
    let data = console.read_bytes()?
    assert !console_contains(data, "Kernel panic")?, f"guest kernel panicked; inspect {console}"
  }
}

## Wait for a console marker, failing on a panic or a failure marker.
export proc wait_console(console: Path, needle: Str, seconds: Int, bad: List[Str] = []) [fs, process, time, error] {
  let deadline = deadline_after(seconds)?
  var found = false
  while !found and time.monotonic()? < deadline {
    if console.exists() {
      let data = console.read_bytes()?
      assert !console_contains(data, "Kernel panic")?, f"guest kernel panicked; inspect {console}"
      for marker in bad {
        assert !console_contains(data, marker)?, f"guest reported {marker}; inspect {console}"
      }
      found = console_contains(data, needle)?
    }
    if !found {
      time.sleep(200ms)
    }
  }
  assert found, f"timed out waiting for {needle} in {console}"
}

## The guest interface index, or 0.
export pure ifindex_of(observation: Observation) -> Int {
  observation.ifindex.trim().parse_int() ?? 0
}

## The interface's IPv4 addresses.
export pure addresses(observation: Observation, ifindex: Int) -> List[Address] {
  [
    item for item in observation.addresses
    if item.ifindex == ifindex and item.family == "inet" and item.local != null and item.local != ""
  ]
}

## Whether the interface holds `address`.
export pure has_address(observation: Observation, ifindex: Int, address: Str) -> Bool {
  ! [item for item in addresses(observation, ifindex) if item.local == address].is_empty()
}

pure route_on(route: Route, ifindex: Int) -> Bool {
  route.output_ifindex == ifindex or ! [hop for hop in route.hops if hop.ifindex == ifindex].is_empty()
}

## The interface's IPv4 routes.
export pure routes(observation: Observation, ifindex: Int) -> List[Route] {
  [item for item in observation.routes if item.family == "inet" and route_on(item, ifindex)]
}

## Whether the interface has the wanted route.
export pure route_present(observation: Observation, ifindex: Int, wanted: Destination) -> Bool {
  ! [item for item in routes(observation, ifindex) if item.destination == wanted.destination and item.prefix == wanted.prefix].is_empty()
}

## The number of default routes on the interface.
export pure default_count(observation: Observation, ifindex: Int) -> Int {
  [item for item in routes(observation, ifindex) if item.prefix == 0 and item.destination == null].len()
}

## The resolvers in the guest's resolv.conf.
export pure nameservers(observation: Observation) -> List[Str] {
  [line.words()[1] for line in observation.resolv.lines() if line.trim().starts_with("nameserver ")]
}

## The DHCP client state named by a status document.
export pure status_state(status: Any) -> Str {
  guard status != null else {
    return "none"
  }
  json.get(status, ["state"], "none").require(Str) ?? "none"
}

## The DHCP client state of an observation.
export pure state_of(observation: Observation) -> Str {
  status_state(observation.status)
}

## One field of the DHCP service status, or null.
export pure service_field(observation: Observation, field: Str) -> Any {
  guard observation.service != null else {
    return null
  }
  json.get(observation.service, [field], null)
}

## The DHCP service pid, or 0.
export pure service_pid(observation: Observation) -> Int {
  guard observation.service != null else {
    return 0
  }
  json.get(observation.service, ["pid"], 0).require(Int) ?? 0
}

## The DHCP service restart count, or 0.
export pure service_restarts(observation: Observation) -> Int {
  guard observation.service != null else {
    return 0
  }
  json.get(observation.service, ["restarts"], 0).require(Int) ?? 0
}

## A route as the drill messages print it.
export pure route_label(wanted: Destination) -> Str {
  f"('{wanted.destination}', {wanted.prefix})"
}

## Assert the interface holds exactly the leased configuration.
export proc assert_config(observation: Observation, ifindex: Int, address: Str, resolver: Str, route: Destination, label: Str) [error] {
  let held = json.encode(addresses(observation, ifindex))?
  let owned = json.encode(routes(observation, ifindex))?
  assert has_address(observation, ifindex, address), f"{label}: lease address {address} is absent: {held}"
  assert addresses(observation, ifindex).len() == 1, f"{label}: expected one IPv4 address, found {held}"
  assert default_count(observation, ifindex) == 1, f"{label}: expected one default route, found {default_count(observation, ifindex)} on {owned}"
  assert route_present(observation, ifindex, route), f"{label}: route {route_label(route)} is absent: {owned}"
  let servers = nameservers(observation)
  assert servers == [resolver], f"{label}: expected nameserver {resolver}, found {servers.join(", ")}"
  assert "# Managed by dhcpc" in observation.resolv, f"{label}: resolv.conf is not owned by dhcpc"
}

## Copy a tree preserving links and modes.
export proc copy_entry(source: Path, dest: Path) [process, error] {
  run cp -a -- $source $dest
}

## Copy one file with its mode.
export proc copy_mode(source: Path, dest: Path) [process, error] {
  run cp -- $source $dest
}

## Populate a state staging tree with the maintained profile's writable files.
export proc stage_base(drill: Drill, staging: Path, state_dirs: List[StateDir]) [fs, process, error] {
  staging.remove()
  for name in ["etc", "home", "var"] {
    fp"{staging}/{name}".mkdir()
  }
  let base = fp"{drill.root}/packages/baselayout/files/rootfs/etc"
  for entry in fs.children(base)? |> sort-by .name {
    if entry.name != "inittab" {
      copy_entry(entry.path, fp"{staging}/etc/{entry.name}")
    }
  }
  copy_mode(fp"{drill.root}/profiles/qemu-maintained/etc/inittab", fp"{staging}/etc/inittab")
  copy_mode(fp"{drill.root}/packages/crabtables/nftables.conf", fp"{staging}/etc/nftables.conf")
  fp"{staging}/etc/network".mkdir()
  copy_mode(fp"{drill.root}/packages/laputa-net/interfaces", fp"{staging}/etc/network/interfaces")
  for directory in state_dirs {
    let target = fp"{staging}/{directory.path}"
    target.mkdir()
    target.chmod(directory.mode)
  }
  fp"{staging}/format".write("laputa-maintained-state-1\n")
}

## Write an executable file.
export proc write_executable(target: Path, text: Str) [fs, error] {
  target.write(text, mode: 0o755)
}

## Copy a file and make it executable.
export proc copy_executable(source: Path, target: Path) [fs, process, error] {
  copy_mode(source, target)
  target.chmod(0o755)
}

## The boot or interface hook that starts one guest control script in the background.
export pure spawn_hook(script: Str) -> Str {
  f"#!/usr/bin/xsh\nlet _ = unix.spawn_process_group(process.command_argv(p\"/usr/bin/xsh\", [\"/usr/bin/xsh\", \"{script}\"]))?\n"
}

## The guest DHCP control agent.
export pure agent_fixture(drill: Drill) -> Path {
  fp"{drill.root}/tests/integration/fixtures/dhcp_lifecycle_agent.xsh"
}

## The script that runs the state apply step on a staged tree.
export pure apply_fixture(drill: Drill) -> Path {
  fp"{drill.root}/tests/integration/fixtures/maintained-state-apply.xsh"
}

## Apply the maintained state over a staged tree.
export proc apply_state(drill: Drill, staging: Path) [fs, process, env, error] {
  let _ = run_xsh(drill, [f"{apply_fixture(drill)}", f"{staging}"])?
}

## Install the DHCP control agent and its interface hook.
export proc install_agent(drill: Drill, staging: Path) [fs, process, error] {
  let target = fp"{staging}/etc/laputa/dhcp-lifecycle-agent.xsh"
  target.parent().mkdir()
  copy_executable(agent_fixture(drill), target)
  let hooks = fp"{staging}/etc/network/if-up.d"
  hooks.mkdir()
  write_executable(fp"{hooks}/10-dhcp-lifecycle-agent", spawn_hook("/etc/laputa/dhcp-lifecycle-agent.xsh"))
}

## Format a staged tree with the first-boot operator's inode owners and drop the staging copy.
export proc build_state_image(drill: Drill, staging: Path, state: Path) [fs, process, env, error] {
  state.remove()
  let _ = run_xsh(
    drill,
    [
      f"{drill.root}/system/maintained_state_image.xsh",
      "--",
      f"{staging}",
      f"{state}",
      f"{STATE_SIZE}",
      f"{drill.root}/packages/laputa-fs/files/mkfs.ext4.xsh",
      f"{drill.xsh}",
    ],
    300s,
  )?
  state.chmod(0o600)
  staging.remove()
}

## Start the scripted DHCP server, plus one resolver per `address=answer` item, as its own process.
export proc start_server(drill: Drill, scratch: Path, interface: Str, mode: Mode, resolvers: List[Str] = []) [fs, process, env, time, error] -> Result[LeaseServer, Error] {
  let control = fp"{scratch}/dhcp-mode.json"
  let log_path = fp"{scratch}/dhcp-server.log"
  let error_path = fp"{scratch}/dhcp-server.err"
  let first: ModeCommand = ModeCommand(seq: 0, mode:)
  control.write_atomic(json.encode(first)?)
  log_path.write("")
  let interpreter = p"/proc/self/exe".readlink()?
  let program = fp"{drill.root}/tests/integration/dhcp_server.xsh"
  let argv = [f"{interpreter}", f"{program}", "--", interface, f"{control}", @resolvers]
  let child = spawn process.command_argv(interpreter, argv, stdout: log_path, stderr: error_path, same_group: true)?
  let server = {child, log: log_path, control}
  let deadline = deadline_after(20)?
  while server_records(server, .Ready)?.is_empty() {
    if time.monotonic()? >= deadline {
      fail f"the DHCP server did not start: {error_path.read_text()?}"
    }
    time.sleep(50ms)
  }
  Ok(server)
}

## Switch the scripted server's behavior.
export proc set_mode(server: LeaseServer, mode: Mode) [fs, error] {
  let previous = json.read(server.control)?.require(ModeCommand)?
  let next: ModeCommand = ModeCommand(seq: previous.seq + 1, mode:)
  server.control.write_atomic(json.encode(next)?)
  log(f"server mode {mode}")
}

proc server_records(server: LeaseServer, record: LogRecord) [fs, error] -> Result[List[Entry]] {
  let text = server.log.read_text()?
  var lines = text.lines()
  if !text.ends_with("\n") and ! lines.is_empty() {
    lines = lines[..lines.len() - 1]
  }
  let found: List[Entry] = collect {
    for line in lines {
      let item = json.decode(line)?.require(Entry)?
      yield item when item.record == record
    }
  }
  Ok(found)
}

## Requests from the guest, oldest first.
export proc server_entries(server: LeaseServer) [fs, error] -> Result[List[Entry], Error] {
  server_records(server, .Dhcp)
}

## Whether the resolver that serves `answer` was queried.
export proc resolver_queried(server: LeaseServer, answer: Str) [fs, error] -> Result[Bool, Error] {
  Ok(! [item for item in server_records(server, .Dns)? if item.answer == answer].is_empty())
}

## The first `limit` bytes of `text`.
export pure head_text(text: Str, limit: Int) -> Str {
  let data = bytes.from_text(text)
  return text when data.len() <= limit
  data.slice(0, limit).utf8() ?? text
}

## The last `limit` bytes of `text`.
export pure tail_text(text: Str, limit: Int) -> Str {
  let data = bytes.from_text(text)
  return text when data.len() <= limit
  data.slice(data.len() - limit).utf8() ?? text
}

## The last server requests and send failures, clipped the way the drills print them.
export proc server_tail(server: LeaseServer) [fs, error] -> Result[Str, Error] {
  let text = server.log.read_text()?
  let entries: List[Entry] = collect {
    for line in text.lines() {
      if let Ok(value) = json.decode(line) {
        let item = value.require(Entry)?
        yield item when item.record == .Dhcp or item.record == .SendError
      }
    }
  }
  let first = if entries.len() > 16 { entries.len() - 16 } else { 0 }
  Ok(head_text(json.encode(entries[first..])?, 4000))
}

## Run one timers command through the guest agent and return its stdout.
export proc timers_command(fd: Int, arguments: List[Str]) [net, process, error] -> Result[Str, Error] {
  let reply = agent_request(fd, {op: "timers", args: arguments})?
  assert json.get(reply, ["exit"], null) == 0, f"timers {arguments.join(" ")} failed: {json.encode(reply)?}"
  json.get(reply, ["stdout"], "").require()
}

## The snapshot on the last line of `timers status --json` output.
export proc parse_timers_status(text: Str) [error] -> Result[timers.TimerStatus, Error] {
  let lines = [line for line in text.lines() if line.trim() != ""]
  assert !lines.is_empty(), "timers status printed no line"
  json.decode(lines[-1])?.require()
}

## The guest scheduler's current status.
export proc timers_status(fd: Int) [net, process, error] -> Result[timers.TimerStatus, Error] {
  parse_timers_status(timers_command(fd, ["status", "--json"])?)
}

## The named job of a status snapshot.
export proc timers_job(value: timers.TimerStatus, name: Str) [error] -> Result[timers.TimerStatusJob, Error] {
  for item in value.jobs {
    return Ok(item) when item.name == name
  }
  Err(drill_failure(f"job {name} is absent: {[item.name for item in value.jobs].join(", ")}"))
}
