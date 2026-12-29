##! Run the WPA2 station prototype against a simulated access point in an isolated Workstation guest.
use system.build
use system.installer_disk
use system.profile
use system.qemu
use system.types
use tests.integration.fixtures.workstation_drill
use vmlib.vm

pure no_host_requests(request: List[Str]) -> Result[List[vm.QmpStep], Error] {
  fail f"unexpected guest request: {request.join(" ")}"
}

cli main(image: Path, kernel: Path, access_point: Path, runtime: Path, core: Path, memory = "4G", minutes = 6) [fs, process, net, time, io, error] {
  let root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent().parent()
  let work = fp"{root}/.work/tmp/wifi-rsn-{process.current_pid()?}-{time.monotonic()?}"
  work.mkdir()
  let kernel_copy = fp"{work}/vmlinuz"
  let access_point_copy = fp"{work}/wpa_supplicant-ap"
  kernel.copy(to: kernel_copy)
  access_point.copy(to: access_point_copy)
  let disk = fp"{work}/disk.qcow2"
  installer_disk.installer_disk_qcow2_from_raw(image, disk)
  let fixtures = fp"{root}/tests/integration/fixtures"
  let inputs = workstation_drill.inputs(root, work, fp"{fixtures}/wifi_rsn_launch.xsh", [
    {from: fp"{fixtures}/workstation_wifi_ap.xsh", to: "ap.xsh"},
    {from: fp"{fixtures}/wifi_rsn_guest.xsh", to: "wifi_rsn_guest.xsh"},
    {from: runtime, to: "xsh"},
    {from: fp"{core}/lib/gnu.xsh", to: "gnu.xsh"},
    {from: fp"{core}/lib/nl80211.xsh", to: "nl80211.xsh"},
    @[{from: fp"{root}/system/{name}.xsh", to: f"{name}.xsh"} for name in ["wifi_station", "wifi_rsn", "wifi_wpa_frame", "wifi_wpa_handshake", "wifi_wpa_keys"]],
    {from: access_point_copy, to: "wpa_supplicant-ap"},
  ])?
  let config = vm.qemu_config(vm.host_target()?)?
  let declared = profile.load_system_profile("qemu-workstation", fp"{root}/profiles")?
  let outputs = {...build.outputs(work), disk: disk, kernel: kernel_copy}
  let argv = qemu.qemu_command_argv(config, {...declared, qemu_memory: memory}, outputs, types.Test, qemu.DirectKernel, qemu.Qcow2Overlay, .ExtraDisk("inputs", inputs))
  let result = workstation_drill.run_drill(config, argv, workstation_drill.setup_words("/dev/vdb"), outputs, minutes, no_host_requests)?
  print f"WPA2 station: ok in {result.elapsed_ms} ms"
}
