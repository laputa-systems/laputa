##! Network drill: boot the built qemu-workstation image with two simulated radios and the doas policy of an installed system. One radio is the desktop's, the other an access point in a network namespace of its own.
##! The desktop user joins and forgets networks, the access point goes away and comes back, and hostile names and an open network with the name of a saved one get nowhere. The cable is pulled and plugged while Wi-Fi is up.
##! Then the same disk starts on machines whose network differs, which must not make the desktop wait, and a last boot joins again by itself.
##!   xsh tests/integration/workstation_wifi.xsh -- [--memory 4G] [--minutes 15]
##! `make wifi-workstation` builds what it needs: the image, the kernel with the simulated radios and the access point. The image has neither, and stays as it is.
use pm.cli as pm_cli
use system.build
use system.installer_disk
use system.profile
use system.qemu
use system.types
use tests.integration.fixtures.workstation_drill
use vmlib.vm

# QEMU's own network. With restrict=on its DHCP answer would name no router and no name server.
const CABLE = ["-netdev", "user,id=net0", "-device", "virtio-net-pci,netdev=net0"]
const CABLE_WITHOUT_DHCP = ["-netdev", "hubport,id=net0,hubid=1", "-device", "virtio-net-pci,netdev=net0"]
const NO_SOCKET = ["-nic", "none"]
# A wait for an address would take at least the ten seconds of the first DHCP retries.
const LATER_MS = 5000
const DESKTOP = rx"^LAPUTA_DRILL_CHECK desktop ok: ([0-9]+) ms"

type Drill = {config: vm.QemuConfig, declared: types.SystemProfile, work: Path, disk: Path, inputs: Path, minutes: Int}

type Machine = {label: Str, kernel: Path, network: List[Str]}

# The kernel and the access point come from packages that no profile has.
proc proof_packages(root: Path, arch: Str, work: Path) -> Result[Path, Error] {
  let composed = fp"{work}/composed"
  pm_cli.pm_cli_root_compose({
    input: fp"{root}/.out/world/{arch}/plan.json", store: fp"{root}/.out/artifacts/{arch}", runtime_roots: ["linux-hwsim", "wpa_supplicant-ap"], output: composed,
  })
  composed
}

pure steps(request: List[Str]) -> Result[List[vm.QmpStep], Error] {
  Ok([.QmpExecute("set_link", json.encode({name: "net0", up: request == ["cable", "in"]})?, vm.QmpMutation)])
}

pure with_network(argv: List[Str], network: List[Str]) -> Result[List[Str], Error] {
  let usual = ["-netdev", "user,id=net0", "-device", "virtio-net-pci,netdev=net0"]
  for index in range(argv.len() - usual.len() + 1) {
    return Ok([@argv[..index], @network, @argv[index + usual.len()..]]) when argv[index..index + usual.len()] == usual
  }
  fail "the guest has another network device than this drill replaces"
}

proc boot(drill: Drill, machine: Machine, words: Str) -> Result[workstation_drill.Finished, Error] {
  let directory = fp"{drill.work}/{machine.label}"
  directory.mkdir()
  let outputs = {...build.outputs(directory), disk: drill.disk, kernel: machine.kernel}
  let argv = qemu.qemu_command_argv(drill.config, drill.declared, outputs, types.Test, qemu.DirectKernel, qemu.Qcow2Overlay, .ExtraDisk("inputs", drill.inputs))
  print f"{machine.label}:"
  workstation_drill.run_drill(drill.config, with_network(argv, machine.network)?, words, outputs, drill.minutes, steps)?
}

# How long after its kernel the desktop was there.
proc started_ms(drill: Drill, machine: Machine) -> Result[Int, Error] {
  for line in boot(drill, machine, "LAPUTA_DRILL_START=1")?.checks {
    return DESKTOP.captures(line)[1] as Int when DESKTOP.matches(line)
  }
  fail f"{machine.label}: no desktop was reported"
}

cli main(memory = "4G", minutes = 15, station = false) [fs, process, net, env, time, io, error] {
  let root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  let profile_root = fp"{root}/target/laputa/qemu-workstation"
  let work = profile_root / (if station { "wifi-station" } else { "wifi" })
  work.remove()
  work.mkdir()
  let config = vm.qemu_config(vm.host_target()?)?
  let composed = proof_packages(root, config.target.arch, work)?
  let fixtures = fp"{root}/tests/integration/fixtures"
  let image = build.outputs(profile_root)
  if station {
    let host = e"XSH_HOST"?
    let scenario = fixtures / "wifi_station_run.xsh"
    let kernel = composed / "boot/vmlinuz"
    let peer = composed / "usr/bin/wpa_supplicant-ap"
    let disk = image.disk.resolve()?
    run $host $scenario -- $disk $kernel $peer --memory $memory --minutes $minutes
    return
  }
  let inputs = workstation_drill.inputs(root, work, fp"{fixtures}/workstation_wifi.xsh", [
    {from: fp"{fixtures}/workstation_wifi_ap.xsh", to: "ap.xsh"},
    {from: fp"{composed}/usr/bin/wpa_supplicant-ap", to: "wpa_supplicant-ap"},
  ])?
  let disk = fp"{work}/disk.qcow2"
  installer_disk.installer_disk_qcow2_from_raw(image.disk.resolve()?, disk)
  let declared = profile.load_system_profile("qemu-workstation", fp"{root}/profiles")?
  let drill = Drill(
    config:,
    declared: {...declared, qemu_memory: memory},
    work:,
    disk:,
    inputs:,
    minutes:,
  )
  let radios = fp"{composed}/boot/vmlinuz"
  let first = boot(drill, {label: "first", kernel: radios, network: CABLE}, workstation_drill.setup_words("/dev/vdb"))?

  # A busy host slows a boot down by seconds, but a wait is in every boot: compare the fastest ones.
  let cable = Machine(label: "cable", kernel: image.kernel, network: CABLE)
  let before = started_ms(drill, cable)?
  let others = [
    Machine(label: "no-adapter", kernel: image.kernel, network: NO_SOCKET),
    Machine(label: "no-dhcp", kernel: image.kernel, network: CABLE_WITHOUT_DHCP),
    Machine(label: "access-point-away", kernel: radios, network: NO_SOCKET),
  ]
  let times = [started_ms(drill, machine)? for machine in others]
  let after = started_ms(drill, {...cable, label: "cable-2"})?
  let usual = if after < before { after } else { before }
  for index in range(others.len()) {
    let machine = others[index]
    var took = times[index]
    for again in range(2) {
      break when took < usual + LATER_MS
      let next = started_ms(drill, {...machine, label: f"{machine.label}-{again + 2}"})?
      if next < took { took = next }
    }
    guard took < usual + LATER_MS else { fail f"{machine.label}: the desktop took {took} ms, and {usual} ms with a cable" }
  }

  let last = boot(drill, {label: "second", kernel: radios, network: CABLE}, "")?
  disk.remove()
  print f"workstation wifi: ok, {first.elapsed_ms} ms and {last.elapsed_ms} ms after power-on"
}
