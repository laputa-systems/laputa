##! Device drill: boot the built qemu-workstation image, plug a USB drive and a USB sound card in and out, and check the owner and mode of the nodes.
##! The device service is restarted and killed, misses messages of the kernel, gets forged ones, and finds a link in place of a node.
##!   xsh tests/integration/workstation_devices.xsh -- [--memory 4G] [--minutes 10]
##! The image stays as it is. The drill is put on the guest's own copy before its init starts, so the image holds no part of it.
use system.build
use system.profile
use system.qemu
use system.types
use tests.integration.fixtures.usb_images
use tests.integration.fixtures.workstation_drill
use vmlib.vm

pure step(command: Str, arguments: Record) -> Result[List[vm.QmpStep], Error] {
  Ok([.QmpExecute(command, json.encode(arguments)?, vm.QmpMutation)])
}

pure steps(request: List[Str]) -> Result[List[vm.QmpStep], Error] {
  match request {
    ["plug", "drive"] => step("device_add", {driver: "usb-storage", id: "drive", bus: "xhci.0", drive: "stick"})
    ["plug", "sound"] => step("device_add", {driver: "usb-audio", id: "sound", bus: "xhci.0", audiodev: "usb0"})
    ["pull", name] => step("device_del", {id: name})
    else => { fail f"the guest asked for {request.join(" ")}" }
  }
}

cli main(memory = "4G", minutes = 10) [fs, process, net, env, time, io, error] {
  let root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  let profile_root = fp"{root}/target/laputa/qemu-workstation"
  let work = fp"{profile_root}/devices"
  work.remove()
  work.mkdir()
  usb_images.write_drive(fp"{work}/stick.img", [{name: "blank", mib: 8, content: null}])
  let inputs = workstation_drill.inputs(root, work, fp"{root}/tests/integration/fixtures/workstation_devices.xsh")?
  let declared = profile.load_system_profile("qemu-workstation", fp"{root}/profiles")?
  let config = vm.qemu_config(vm.host_target()?)?
  let image = build.outputs(profile_root)
  let outputs = {...build.outputs(work), disk: image.disk, kernel: image.kernel}
  let argv = qemu.qemu_command_argv(config, {...declared, qemu_memory: memory, proof.cmdline_flag: "LAPUTA_WORKSTATION_DEVICES"}, outputs, types.Test, extra_disk: .ExtraDisk("inputs", inputs))
  let devices = [
    "-device", "qemu-xhci,id=xhci",
    "-audiodev", "none,id=usb0",
    "-blockdev", json.encode({driver: "raw", "node-name": "stick", file: {driver: "file", filename: f"{work}/stick.img"}})?,
  ]
  let finished = workstation_drill.run_drill(config, [argv[0], @devices, @argv[1..]], workstation_drill.setup_words("/dev/vdb"), outputs, minutes, steps)?
  print f"workstation devices: ok, {finished.checks.len()} checks, {finished.elapsed_ms} ms after power-on"
}
