##! USB drill: boot the built qemu-workstation image with the doas policy of an installed system, and plug emulated USB drives into it.
##! The desktop user mounts, uses and ejects them, a drive goes away during a write, and hostile drives, links and requests get nowhere. A second boot runs the system from a USB drive.
##!   xsh tests/integration/workstation_drives.xsh -- [--memory 4G] [--minutes 20]
##! The image stays as it is. The drill is put on the guest's own copy before its init starts, so the image holds no part of it.
use system.build
use system.profile
use system.qemu
use system.types
use tests.integration.fixtures.usb_images
use tests.integration.fixtures.workstation_drill
use vmlib.vm

const SLOW_BYTES = 8000000
const DRIVES = ["vfat", "exfat", "ext4", "xfs", "hostile", "spare", "loader"]
const PULLED = ["pull-vfat", "pull-exfat", "pull-ext4", "pull-xfs"]

type Drill = {work: Path, config: vm.QemuConfig, declared: types.SystemProfile, image: build.ProfileOutputs, inputs: Path, minutes: Int}

# A FAT16 file system of 64 MiB, whose label is at byte 43.
proc fat_image(output: Path) -> Result[Path, Error] {
  output.write(b"")
  output.truncate(64MiB)
  run mkfs.vfat "-F" 16 $output
  output
}

# An ext4 file system that asks the kernel to panic on an error. The guest image has no mkfs.ext4.
proc ext4_image(output: Path) -> Result[Path, Error] {
  output.write(b"")
  output.truncate(96MiB)
  run mkfs.ext4 "-q" "-F" "-e" panic $output
  output
}

proc write_drives(work: Path) {
  let ext4 = ext4_image(fp"{work}/ext4.part")?
  let fat = fat_image(fp"{work}/fat.part")?
  let labelled = fat_image(fp"{work}/labelled.part")?
  let _ = bytes.write_at(labelled, 43, b"../../\x1b[2J\n")?
  let ntfs = fp"{work}/ntfs.part"
  ntfs.write(b"\xeb\x52\x90NTFS    ")
  usb_images.write_drive(fp"{work}/vfat.img", [{name: "Holiday photos", mib: 64, content: fat}])
  usb_images.write_drive(fp"{work}/pull-vfat.img", [{name: "photos", mib: 64, content: fat}])
  usb_images.write_drive(fp"{work}/hostile.img", [{name: f"../../../etc/x\u{1b}[31m\u{7}\n/\u{1}{"A".repeat(14)?}", mib: 64, content: labelled}])
  usb_images.write_drive(fp"{work}/loader.img", [{name: "LAPUTA_ESP", mib: 64, content: fat}, {name: "LAPUTA_ROOT", mib: 8, content: null}])
  usb_images.write_drive(fp"{work}/spare.img", [{name: "blank", mib: 32, content: null}, {name: "swap", mib: 32, content: null}, {name: "windows", mib: 8, content: ntfs}, {name: "linux", mib: 96, content: ext4}])
  for name in ["ext4", "pull-ext4"] { usb_images.write_drive(fp"{work}/{name}.img", [{name: "data", mib: 96, content: ext4}]) }
  for name in ["xfs", "pull-xfs"] { usb_images.write_drive(fp"{work}/{name}.img", [{name: "data", mib: 320, content: null}]) }
  for name in ["exfat", "pull-exfat"] { usb_images.write_exfat(fp"{work}/{name}.img", 64) }
}

proc blockdevs(work: Path) -> Result[List[Str], Error] {
  let nodes: List[Str] = collect {
    for name in [@DRIVES, @PULLED] {
      let file = {driver: "file", filename: f"{work}/{name}.img"}
      yield "-blockdev"
      if name in PULLED {
        yield json.encode({driver: "throttle", "node-name": name, "throttle-group": "slow", file: {driver: "raw", file: file}})?
      } else {
        yield json.encode({driver: "raw", "node-name": name, file: file})?
      }
    }
  }
  ["-object", f"throttle-group,id=slow,x-bps-write={SLOW_BYTES}", @nodes]
}

pure step(command: Str, arguments: Record) -> Result[vm.QmpStep, Error] {
  Ok(.QmpExecute(command, json.encode(arguments)?, vm.QmpMutation))
}

pure plug_steps(name: Str) -> Result[List[vm.QmpStep], Error] {
  if name == "hostile" {
    return Ok([
      step("device_add", {driver: "usb-bot", id: "stick", bus: "xhci.0"})?,
      step("device_add", {driver: "scsi-hd", id: "disk", bus: "stick.0", drive: name, vendor: "../..", product: "../etc\u{1b}[2J\n"})?,
      step("qom-set", {path: "/machine/peripheral/stick", property: "attached", value: true})?,
    ])
  }
  Ok([step("device_add", {driver: "usb-storage", id: "stick", bus: "xhci.0", drive: name})?])
}

pure steps(request: List[Str]) -> Result[List[vm.QmpStep], Error] {
  if request[0] == "plug" { plug_steps(request[1]) } else { Ok([step("device_del", {id: "stick"})?]) }
}

proc boot(drill: Drill, label: Str, from_usb: Bool) -> Result[Int, Error] {
  let directory = fp"{drill.work}/{label}"
  directory.mkdir()
  let outputs = {...build.outputs(directory), disk: drill.image.disk, kernel: drill.image.kernel}
  let device = if from_usb { "/dev/vda" } else { "/dev/vdb" }
  let base = qemu.qemu_command_argv(drill.config, drill.declared, outputs, types.Test, extra_disk: .ExtraDisk("inputs", drill.inputs))
  let words = f"{if from_usb { "LAPUTA_DRIVES_LIVE " } else { "" }}{workstation_drill.setup_words(device)}"
  let root_device = f"{drill.config.target.block_device},drive=root"
  let argv = [if from_usb and word == root_device { "usb-storage,drive=root,bus=xhci.0" } else { word } for word in base]
  guard ! from_usb or root_device not in argv else { fail "the root disk is not on USB" }
  workstation_drill.run_drill(drill.config, [argv[0], "-device", "qemu-xhci,id=xhci", @blockdevs(drill.work)?, @argv[1..]], words, outputs, drill.minutes, steps)?.elapsed_ms
}

cli main(memory = "4G", minutes = 20) [fs, process, net, env, time, io, error] {
  let root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  let profile_root = fp"{root}/target/laputa/qemu-workstation"
  let work = fp"{profile_root}/drives"
  work.remove()
  work.mkdir()
  write_drives(work)
  let inputs = workstation_drill.inputs(root, work, fp"{root}/tests/integration/fixtures/workstation_drives.xsh")?
  let declared = profile.load_system_profile("qemu-workstation", fp"{root}/profiles")?
  let drill = Drill(
    work:,
    config: vm.qemu_config(vm.host_target()?)?,
    declared: {...declared, qemu_memory: memory, proof.cmdline_flag: "LAPUTA_WORKSTATION_DRIVES"},
    image: build.outputs(profile_root),
    inputs:,
    minutes:,
  )
  let first = boot(drill, "desktop", false)?
  let second = boot(drill, "live", true)?
  print f"workstation drives: ok, {first} ms and {second} ms after power-on"
}
