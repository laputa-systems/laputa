##! Boot the archive tests/integration/cloud_image.xsh made the way a Google
##! Cloud e2 instance does, and run guest/cloud-network-check.xsh in it over SSH.
##!   xsh tests/integration/cloud_network.xsh -- --archive disk.tar.gz --key PRIVATE_KEY
##!
##! The guest has UEFI firmware, one virtio-net interface, and its one disk on
##! virtio-scsi, which is larger than the image as the declared one is. Its
##! processor is a Broadwell, the oldest Intel one with the ADX instructions that
##! the guest's TLS requires. A private user and network namespace holds the other end of that
##! interface: the DHCPv4 server of dhcp_host_route.xsh, the router and DHCPv6
##! server of dhcp6_lease.xsh with its short lease, and resolvers that give the
##! check's HTTPS target an address in the namespace. A relay takes those
##! connections to the real target, so the guest verifies a real certificate and
##! the host needs a route to the Internet.
##!
##! The check must find every function working and no difference from the values
##! it holds, which keeps those values equal to what these servers give.
use cloud_image
use dhcp6_lease
use guest_drill
use ipv6_drill
use vmlib.vm

const TARGET = "www.googleapis.com"
const DISK_BYTES = 10GiB
const NETNS = "LAPUTA_CLOUD_NETWORK_NETNS"
const RELAY = "LAPUTA_CLOUD_NETWORK_RELAY"

type Ssh = {key: Path, scratch: Path}

proc remote(session: Ssh, address: Str, command: Str, limit: Duration, input: Path = p"/dev/null") [fs, process, env, error] -> Result[guest_drill.Output] {
  let output = run.capture --text --timeout=limit ssh -F /dev/null -i $session.key \
    -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=accept-new \
    -o f"UserKnownHostsFile={session.scratch}/known_hosts" -o ConnectTimeout=5 \
    f"{cloud_image.OPERATOR}@{address}" $command < $input
  Ok({status: output.status, stdout: output.stdout, stderr: output.stderr})
}

proc wait_ssh(session: Ssh, address: Str, seconds: Duration) [fs, process, env, time, error] {
  let outcome = retry backoff 1s..1s within seconds {
    let result = remote(session, address, "print \"up\"", 20s)?
    assert result.status.ok and result.stdout.trim() == "up", result.stderr.trim()
  }
  let _ = outcome ?? { |last| return Err(guest_drill.timed_out(f"SSH to {address}", last)) }
}

proc start_guest(scratch: Path, disk: Path) [fs, process, env, error] -> Result[vm.Guest] {
  let config = vm.qemu_config(vm.host_target()?)?
  let firmware = vm.firmware(config)?
  let argv = [
    config.qemu.display(), "-M", "q35,accel=kvm", "-cpu", "Broadwell-noTSX", "-smp", "2", "-m", "2048M",
    "-drive", f"if=pflash,format=raw,unit=0,readonly=on,file={vm.qemu_option_value(firmware.code.display())}",
    "-drive", f"if=pflash,format=raw,unit=1,snapshot=on,file={vm.qemu_option_value(firmware.vars.display())}",
    "-device", "virtio-scsi-pci,id=scsi0",
    "-drive", f"if=none,id=boot,format=raw,file={vm.qemu_option_value(disk.display())}",
    "-device", "scsi-hd,drive=boot,bus=scsi0.0,bootindex=0",
    "-netdev", f"tap,id=net0,ifname={ipv6_drill.ROUTER_TAP},script=no,downscript=no,vnet_hdr=off",
    "-device", f"virtio-net-pci,netdev=net0,mac={guest_drill.GUEST_MAC}",
    "-display", "none", "-monitor", "none", "-no-reboot",
    "-serial", f"file:{scratch}/console.log",
  ]
  vm.start(config.qemu, argv, fp"{scratch}/console.log", fp"{scratch}/qemu.log")
}

proc relay_in(relay: Path, listen: Str, options: Str, scratch: Path) [fs, process, error] -> Result[ProcessHandle] {
  let socat = process.which("socat")?
  let argv = ["socat", f"{listen}:443,fork,reuseaddr{options}", f"UNIX-CONNECT:{relay}"]
  let child = spawn process.command_argv(socat, argv, stdout: p"/dev/null", stderr: fp"{scratch}/{listen}.log", same_group: true)?
  Ok(child)
}

proc check_guest(session: Ssh, script: Path) [fs, process, env, time, error] {
  wait_ssh(session, guest_drill.LEASE_A, 180s)
  let booted = remote(
    session,
    guest_drill.LEASE_A,
    "print p\"/sys/firmware/efi\".is_dir()?; print p\"/sys/class/block/sda/device/vendor\".read_text()?.trim(); print p\"/proc/mounts\".read_text()?",
    30s,
  )?
  assert booted.status.ok and booted.stdout.starts_with("true\nQEMU\n") and "/dev/sda3 /run/laputa-state ext4" in booted.stdout, f"the guest did not boot with UEFI from its one SCSI disk: {booted.stdout}{booted.stderr}"
  guest_drill.log("PASS boot: UEFI, root and state on the one virtio-scsi disk, SSH over IPv4 with the image's key")

  let checked = remote(session, guest_drill.LEASE_A, "xsh /dev/stdin", 600s, script)?
  print checked.stdout.trim()
  guest_drill.log(f"the check exited with {checked.status.shell_code()?}")
  assert checked.status.ok, f"the check failed: {checked.stderr.trim()}"
  assert "DIFFERENCE" not in checked.stdout, "the check's values are not what the scripted network gives"
  for wanted in ["IPV4 PASS: 0 failures, 0 differences", "IPV6 PASS: 0 failures, 0 differences"] {
    assert wanted in checked.stdout, f"the check did not end with '{wanted}'"
  }

  assert "NOT OBSERVED" not in checked.stdout, "a renewal of a short lease was not observed"
  wait_ssh(session, dhcp6_lease.LEASE, 30s)
  guest_drill.log("PASS SSH over IPv6 with the same host key policy")
}

proc run_drill(drill: guest_drill.Drill, archive: Path, key: Path, relay: Path) [fs, net, process, env, time, error] {
  let scratch = guest_drill.scratch_dir(drill, "cloud-network.")?
  defer guest_drill.finish_scratch(drill, scratch)
  let ip = guest_drill.host_ip()?
  run $ip link set dev lo up
  ipv6_drill.create_router_tap()
  defer guest_drill.delete_tap(ipv6_drill.ROUTER_TAP)
  for address in [guest_drill.SERVER_IP, guest_drill.OFF_PREFIX_GATEWAY] {
    run $ip addr add f"{address}/24" dev $ipv6_drill.ROUTER_TAP
  }

  let resolver4 = f"{guest_drill.OFF_PREFIX_GATEWAY}={guest_drill.SERVER_IP}"
  let dhcp4 = guest_drill.start_server(drill, scratch, ipv6_drill.ROUTER_TAP, .HostRoute, [resolver4])?
  defer dhcp4.child.cancel()
  let resolver6 = f"{ipv6_drill.DNS_A}={ipv6_drill.ROUTER}"
  let router = ipv6_drill.start_router(drill, scratch, dhcp6_lease.managed_router(), [resolver6])?
  defer router.child.cancel()
  let dhcp6 = dhcp6_lease.start_dhcp6(drill, scratch, dhcp6_lease.short_lease(0, dhcp6_lease.LEASE, ipv6_drill.DNS_A))?
  defer dhcp6.child.cancel()
  let https4 = relay_in(relay, "TCP4-LISTEN", "", scratch)?
  defer https4.cancel()
  let https6 = relay_in(relay, "TCP6-LISTEN", ",ipv6only=1", scratch)?
  defer https6.cancel()

  run tar -C $scratch -xzf $archive $cloud_image.DISK
  let private = fp"{scratch}/key"
  key.copy(to: private)
  private.chmod(0o600)
  let disk = fp"{scratch}/{cloud_image.DISK}"
  disk.truncate(DISK_BYTES)
  let guest = start_guest(scratch, disk)?
  defer vm.stop(guest)
  let checked = try { check_guest({key: private, scratch}, fp"{drill.root}/guest/cloud-network-check.xsh")? }
  if let Err(problem) = checked {
    print (f"DEBUG console " + guest_drill.tail_text(guest.console_log.read_text()?, 6000))
    return Err(problem)
  }

  guest_drill.panic_guard(guest.console_log)
  print "PASS cloud network: the archive boots with UEFI from virtio-scsi and passes the network check for IPv4 and for IPv6"
}

proc require_prerequisites() [fs, process, env, error] {
  let tools = [{name, path: process.which(name) ?? p"/nonexistent"} for name in ["socat", "ssh", "tar", "unshare"]]
  let missing = guest_drill.missing_requirements([@tools, @guest_drill.host_requirements()?])?
  guest_drill.skip_if_missing([@missing, @guest_drill.host_arch_problem()?])
}

# The relay's outer half must stay in the host's network namespace, so this
# process waits for the drill's namespace instead of becoming it.
proc run_in_netns(root: Path, argv: List[Str]) [fs, process, env, error] -> Result[Int] {
  let relay = fp"{root}/.work/tmp/cn{process.current_pid()?}.sock"
  let socat = process.which("socat")?
  let outer = spawn process.command_argv(
    socat,
    ["socat", f"UNIX-LISTEN:{relay},fork,mode=600", f"TCP:{TARGET}:443"],
    stdout: p"/dev/null",
    stderr: p"/dev/null",
    same_group: true,
  )?
  defer relay.remove()
  defer outer.cancel()
  let interpreter = p"/proc/self/exe".readlink()?
  let script = process.script_path()?.resolve()?
  env ({[NETNS]: "1", [RELAY]: f"{relay}"}) {
    let status = process.run(process.command_argv("unshare", ["unshare", "-Urn", f"{interpreter}", f"{script}", "--", @argv]))?
    status.shell_code()?
  }
}

proc main(...argv: List[Str]) {
  let options = cli.parse(
    argv,
    {
      ...guest_drill.DRILL_OPTIONS,
      archive: {form: "--archive PATH", kind: "Path", default: p""},
      key: {form: "--key PATH", kind: "Path", default: p""},
    },
    command: "cloud_network.xsh",
  )?
  fail "usage: cloud_network.xsh -- --archive DISK_TAR_GZ --key PRIVATE_KEY" when options.archive == p"" or options.key == p""
  require_prerequisites()
  exit run_in_netns(guest_drill.drill_root()?, argv)? when env.get_or(NETNS, "")? != "1"

  let outcome = try {
    let drill = guest_drill.drill_tools(options.xsh, options.core, options.bundle, p"", options.keep)?
    run_drill(drill, path.absolute(options.archive)?, path.absolute(options.key)?, fp"{env.get(RELAY)?}")?
  }
  if let Err(problem) = outcome {
    guest_drill.report_failure(problem)
    exit 1
  }
}
