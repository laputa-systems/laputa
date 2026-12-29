##! Boot an isolated station drill with a chosen reference AP and candidate runtime.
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

## Stages the runtime and AP plus the station-specific input files. The saved image is read only.
export proc run_lab(image: Path, kernel: Path, access_point: Path, runtime: Path, core: Path, hostapd: Bool, launch: Path, files: List[workstation_drill.Staged], memory: Str, minutes: Int) [fs, process, net, time, io, error] -> Result[workstation_drill.Finished, Error] {
  let root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent().parent()
  let work = fp"{root}/.work/tmp/wifi-rsn-{process.current_pid()?}-{time.monotonic()?}"
  work.mkdir()
  let kernel_copy = fp"{work}/vmlinuz"
  let ap_name = if hostapd { "hostapd" } else { "wpa_supplicant-ap" }
  let access_point_copy = fp"{work}/{ap_name}"
  kernel.copy(to: kernel_copy)
  access_point.copy(to: access_point_copy)
  let disk = fp"{work}/disk.qcow2"
  installer_disk.installer_disk_qcow2_from_raw(image, disk)
  let fixtures = fp"{root}/tests/integration/fixtures"
  let inputs = workstation_drill.inputs(root, work, launch, [
    {from: fp"{fixtures}/workstation_wifi_ap.xsh", to: "ap.xsh"},
    {from: runtime, to: "xsh"},
    {from: fp"{core}/lib/gnu.xsh", to: "gnu.xsh"},
    {from: fp"{core}/lib/nl80211.xsh", to: "nl80211.xsh"},
    @files,
    {from: access_point_copy, to: ap_name},
  ])?
  let config = vm.qemu_config(vm.host_target()?)?
  let declared = profile.load_system_profile("qemu-workstation", fp"{root}/profiles")?
  let outputs = {...build.outputs(work), disk: disk, kernel: kernel_copy}
  let argv = qemu.qemu_command_argv(config, {...declared, qemu_memory: memory}, outputs, types.Test, qemu.DirectKernel, qemu.Qcow2Overlay, .ExtraDisk("inputs", inputs))
  workstation_drill.run_drill(config, argv, workstation_drill.setup_words("/dev/vdb"), outputs, minutes, no_host_requests)
}
