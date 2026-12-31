##! Structured QEMU construction and supervision for the QEMU profiles.
use system.build
use system.build_store
use system.efi
use system.image
use system.launcher
use system.proof
use system.text_pixels
use system.types
use vmlib.vm

## Seconds a qualification guest has to power off after it prints its completion marker.
export const guest_poweroff_timeout_seconds = 60
const capture_request_prefix = "LAPUTA_PROOF_SCREENSHOT "
const capture_name = rx"^[a-z]+(-[a-z]+)*$"

## Whether a disposable qualification guest has a virtio network device and
## which existing host TAP device it uses.
export enum QemuReferenceNetwork { NoNetwork, Tap(Str) }

## Whether the host can pause the disposable qualification guest through a QMP socket.
export enum QemuReferenceControl { NoControl, QmpSocket(Path) }

## The qualification contract a disposable reference guest must complete.
export enum QemuReferenceProof { Laputa, NativeXsh }

## Whether a disposable qualification guest has a second raw disk.
export enum QemuReferenceDataDisk { NoDataDisk, DataDisk(Path) }

## Inputs for a disposable initramfs and raw ext2 guest.
export type QemuAsterinasReference = {kernel: Path, initramfs: Path, disk: Path, memory_mib: Int, data_disk: QemuReferenceDataDisk, network: QemuReferenceNetwork, control: QemuReferenceControl}

## Construct the headless qualification guest without host networking.
export pure qemu_asterinas_reference_argv(value: vm.QemuConfig, input: QemuAsterinasReference) -> Result[List[Str], Error] {
  let target = value.target
  guard target.arch == "x86_64" and target.machine == "q35,accel=kvm" and (input.memory_mib == 1024 or input.memory_mib == 4096) else {
    return Err(types.LaputaError.Profile("qualification guest requires Linux x86_64 KVM and 1024 or 4096 MiB"))
  }
  guard !("," in input.disk.display()) else {
    return Err(types.LaputaError.Profile("qualification disk path cannot contain a comma"))
  }
  let data_disk = (match input.data_disk {
    NoDataDisk => Ok([]),
    DataDisk(image) => if "," in image.display() {
      Err(types.LaputaError.Profile("qualification data disk path cannot contain a comma"))
    } else {
      Ok(["-drive", f"if=none,id=data,format=raw,file={image}", "-device", f"{target.block_device},drive=data"])
    },
  })?
  let network = (match input.network {
    NoNetwork => Ok([]),
    Tap(interface) => if interface == "" or "," in interface {
      Err(types.LaputaError.Profile("qualification TAP name must be nonempty and cannot contain a comma"))
    } else {
      Ok(["-netdev", f"tap,id=net0,ifname={interface},script=no,downscript=no", "-device", "virtio-net-pci,netdev=net0,mac=AA:FC:00:00:00:01"])
    },
  })?
  let control = (match input.control {
    NoControl => Ok([]),
    QmpSocket(socket) => if "," in socket.display() {
      Err(types.LaputaError.Profile("qualification control socket path cannot contain a comma"))
    } else {
      Ok(["-qmp", f"unix:{socket},server=on,wait=off"])
    },
  })?
  [
    value.qemu.display(), "-machine", target.machine, "-cpu", target.cpu,
    "-smp", "2", "-m", f"{input.memory_mib}", "-nographic", "-no-reboot",
    "-nodefaults", "-serial", "stdio", "-kernel", input.kernel.display(),
    "-initrd", input.initramfs.display(), "-append", "console=ttyS0 loglevel=3 rdinit=/init",
    "-drive", f"if=none,id=root,format=raw,file={input.disk}",
    "-device", f"{target.block_device},drive=root",
  ].extend(data_disk).extend(network).extend(control)
}

enum QmpOperation { QmpReady, QmpParkPointer, QmpInput, QmpInputModified, QmpInputBrowser, QmpOpenBrowser, QmpCloseBrowser, QmpRequestDownload, QmpCancelDownload, QmpSaveDownload, QmpAddress(Str), QmpChord(Str, Str), QmpKey(Str), QmpFrameClick, QmpWheel, QmpScreenshot(Path) }
enum QmpRetryOperation { QmpRetryReady, QmpRetryScreenshot(Path) }
error QmpFailure = OutcomeIndeterminate(operation: QmpOperation)

## How a profile root disk is attached: a raw image with `snapshot=on`, or an already-created QCOW2 overlay.
export enum QemuDiskStorage { SnapshotRaw, Qcow2Overlay }

## A second disk attached beside the root disk, with its own block device id, or one that takes two minutes to answer a request. QEMU waits for the open request before it exits, and reads the disk itself at startup unless it is told a geometry.
export enum QemuExtraDisk { NoExtraDisk, ExtraDisk(Str, Path), UnansweringDisk }

## A disk whose setup puts a guest proof into the root file system, the program and arguments of the proof, and the command that the setup of a kernel boot becomes.
export type ProofDisk = {disk: Path, program: List[Str], init: Str}

## The block statistics one QMP `query-blockstats` device reports.
export type QmpBlockStats = {
  device: Str,
  node_name: Str,
  rd_bytes: Int,
  wr_bytes: Int,
  rd_operations: Int,
  wr_operations: Int,
}

## The installed-disk probe marker a guest prints for LAPUTA_INSTALLED_DISK_PROBE=1.
export type GuestBootMarker = {
  format: Str,
  profile: Str,
  generation_sha256: Str,
  root_arg: Str,
  root_device: Str,
}

## Return the stable root PARTUUID written by Laputa's GPT image module.
export pure root_partuuid() -> Str {
  image.image_root_partuuid()
}

# The kernel words that put the console on the target's serial device. An aarch64 guest also needs its PL011 early console.
pure kernel_console_words(target: vm.QemuTarget) -> Str {
  if target.arch == "aarch64" {
    f"earlycon=pl011,mmio,0x09000000 keep_bootcon console={target.console}"
  } else {
    f"earlyprintk=serial console={target.console}"
  }
}

pure user_net_argv() -> List[Str] {
  ["-netdev", "user,id=net0", "-device", "virtio-net-pci,netdev=net0"]
}

# The display an interactive guest shows on: Cocoa under the macOS accelerator, otherwise GTK with GL for a GL guest and none for a 2D guest.
pure interactive_display(target: vm.QemuTarget, gl: Bool) -> List[Str] {
  if "accel=hvf" in target.machine {
    ["-display", "cocoa,zoom-to-fit=on,show-cursor=on"]
  } else if gl {
    ["-display", "gtk,gl=on"]
  } else {
    []
  }
}

## Build the serial-console kernel command line for a host target and profile mode.
export pure kernel_cmdline(target: vm.QemuTarget, mode: types.QemuMode, proof: types.ProofMarkers) -> Str {
  let base = f"{kernel_console_words(target)} ignore_loglevel devtmpfs.mount=1 root=PARTUUID={root_partuuid()} rootfstype=ext4 rootwait rootdelay=2 rw init=/init loglevel=8 XSH_LINUX_REAL=1 XSH_UNIX_REAL=1"

  return f"{base} {proof.cmdline_flag}=1" when mode == .Test

  base
}

## How the guest kernel starts: QEMU injects it with -kernel and -append, or UEFI firmware boots the disk's ESP and the EFI stub there reads the extra kernel words from an SMBIOS OEM string.
export enum QemuKernelBoot { DirectKernel, Firmware(vm.Firmware) }

## What happens to the firmware variables a guest writes: they are gone when QEMU exits, or they stay in the machine's own variable store.
export enum QemuVariables { DiscardVariables, KeepVariables }

## The firmware flash drives and the SMBIOS OEM string that carries WORDS to the EFI stub. Discarded variables leave the store's file unwritten.
export pure qemu_firmware_argv(firmware: vm.Firmware, words: Str, variables: QemuVariables = DiscardVariables) -> List[Str] {
  let snapshot = if variables == .KeepVariables { "" } else { "snapshot=on," }
  [
    "-drive", f"if=pflash,format=raw,unit=0,readonly=on,file={vm.qemu_option_value(firmware.code.display())}",
    "-drive", f"if=pflash,format=raw,unit=1,{snapshot}file={vm.qemu_option_value(firmware.vars.display())}",
    "-smbios", f"type=11,value={efi.efi_cmdline_extra_prefix}{vm.qemu_option_value(words)}",
  ]
}

## The kernel words a firmware boot adds to the disk's bundled command line: the proof flag in test mode.
export pure firmware_kernel_words(mode: types.QemuMode, proof: types.ProofMarkers) -> Str {
  return f"{proof.cmdline_flag}=1" when mode == .Test

  ""
}

pure boot_selection_words(id: Str, serial: Int) -> Str {
  f"LAPUTA_GENERATION_ID={id} LAPUTA_BOOT_SERIAL={serial}"
}

## Add WORDS to the kernel command line an argv passes, whether through -append or the firmware OEM string.
export pure append_kernel_words(argv: List[Str], words: Str) -> List[Str] {
  let firmware_value = f"type=11,value={efi.efi_cmdline_extra_prefix}"
  var appended = argv
  for index in range(appended.len() - 1) {
    if appended[index] == "-append" {
      appended[index + 1] += f" {words}"
    }

    if appended[index] == "-smbios" and appended[index + 1].starts_with(firmware_value) {
      let separator = if appended[index + 1] == firmware_value { "" } else { " " }
      appended[index + 1] += f"{separator}{vm.qemu_option_value(words)}"
    }
  }
  appended
}

## Attach PROOF as the last disk of ARGV and have the guest start it. A kernel boot sets it up before the guest's init, and gives what follows `--` to that first program, so no words may be added after these. The boot stub takes no such word from firmware, so there the CI medium's boot hook looks for the disk.
export pure with_proof_disk(argv: List[Str], target: vm.QemuTarget, proof: ProofDisk?) -> List[Str] {
  return argv when proof == null

  let attached = [word for word in argv if word.starts_with(f"{target.block_device},drive=")].len()
  let device = f"/dev/vd{"abcdefgh"[attached..attached + 1]}"
  let setup = f"/usr/bin/xsh /usr/lib/xsh/core/mount -t ext4 -o ro {device} /run && /usr/bin/xsh /run/setup.xsh {proof.program.join(" ")} && exec {proof.init}"
  append_kernel_words(
    [@argv, "-drive", f"if=none,id=proof,format=qcow2,readonly=on,file={proof.disk}", "-device", f"{target.block_device},drive=proof"],
    if "-append" in argv { f"init=/usr/bin/sh -- -c \"{setup}\"" } else { f"LAPUTA_PROOF_DISK={device} LAPUTA_PROOF_PROGRAM={proof.program.join(",")}" },
  )
}

# A virgl profile gets a 2D scanout device first so card0 stays host-readable:
# QEMU cannot screendump the GL device's scanout, which travels as GL textures,
# so the compositor scans out on card0 while OpenGL clients use the virgl
# device's render node.
pure gpu_args(profile: types.SystemProfile) -> List[Str] {
  let resolution = f"xres={profile.qemu_width},yres={profile.qemu_height}"
  match profile.qemu_gpu {
    types.Virtio2d => ["-device", f"virtio-gpu-pci,{resolution}"]
    types.Virgl => [
      "-device", f"virtio-gpu-pci,{resolution}",
      "-device", f"virtio-gpu-gl-pci,{resolution}",
    ]
    types.Venus(hostmem_mib) => [
      "-device", f"virtio-gpu-pci,{resolution}",
      "-device", f"virtio-gpu-gl-pci,{resolution},venus=on,blob=on,hostmem={hostmem_mib}M",
    ]
  }
}

## The WAV file the host audio backend records for a profile with a guest sound device.
export pure audio_wav_path(outputs: build.ProfileOutputs) -> Path {
  fp"{outputs.root}/audio.wav"
}

## Where a maintained guest keeps its state: the profile's own state disk, or the state partition of the installed disk it boots.
export enum QemuState { ProfileStateDisk, InstalledState }

## Construct an exact QEMU argv without a shell command boundary.
export pure qemu_command_argv(
  value: vm.QemuConfig,
  profile: types.SystemProfile,
  outputs: build.ProfileOutputs,
  mode: types.QemuMode,
  kernel_boot: QemuKernelBoot = DirectKernel,
  storage: QemuDiskStorage = SnapshotRaw,
  extra_disk: QemuExtraDisk = NoExtraDisk,
  state: QemuState = ProfileStateDisk,
  variables: QemuVariables = DiscardVariables,
) -> List[Str] {
  let target = value.target
  let display: List[Str] = match profile.qemu_gpu {
    types.Virtio2d => if mode == .Test { ["-display", "none"] } else { interactive_display(target, false) }
    types.Virgl => if mode == .Test { ["-display", "egl-headless"] } else { interactive_display(target, true) }
    types.Venus(_) => if mode == .Test { ["-display", "egl-headless"] } else { interactive_display(target, true) }
  }
  let kernel_args = match kernel_boot {
    DirectKernel => ["-kernel", outputs.kernel.display(), "-append", kernel_cmdline(target, mode, profile.proof)]
    Firmware(firmware) => qemu_firmware_argv(firmware, firmware_kernel_words(mode, profile.proof), variables)
  }
  let boot_order = match kernel_boot {
    DirectKernel => ""
    Firmware(_) => ",bootindex=0"
  }
  let root_format = match storage {
    SnapshotRaw => f"if=none,id=root,format=raw,file={outputs.disk},snapshot=on"
    Qcow2Overlay => f"if=none,id=root,format=qcow2,file={outputs.disk}"
  }
  let root_drive = ["-drive", root_format, "-device", f"{target.block_device},drive=root{boot_order}"]
  let extra_drive = match extra_disk {
    NoExtraDisk => []
    UnansweringDisk => ["-blockdev", "driver=null-co,node-name=unanswering,size=1048576,latency-ns=120000000000", "-device", f"{target.block_device},drive=unanswering,cyls=2,heads=16,secs=63"]
    ExtraDisk(id, backing) => ["-drive", f"if=none,id={id},format=qcow2,file={backing}", "-device", f"{target.block_device},drive={id}"]
  }
  let state_drive = if profile.development or state == .InstalledState { [] } else {
    ["-drive", f"if=none,id=state,format=raw,file={outputs.root}/state.ext4", "-device", f"{target.block_device},drive=state"]
  }

  let disks = if target.arch == "aarch64" { state_drive.extend(root_drive).extend(extra_drive) } else { root_drive.extend(extra_drive).extend(state_drive) }
  let audio_args: List[Str] = match profile.qemu_audio {
    types.NoAudio => []
    types.VirtioSnd => [
      "-audiodev",
      f"wav,id=snd0,path={vm.qemu_option_value(audio_wav_path(outputs).display())}",
      "-device",
      "virtio-sound-pci,streams=1,audiodev=snd0",
    ]
  }

  [
    value.qemu.display(),
    "-M",
    target.machine,
    @target.machine_args,
    "-cpu",
    target.cpu,
    "-smp",
    f"{profile.qemu_smp}",
    "-m",
    profile.qemu_memory,
    @kernel_args,
    @disks,
    @user_net_argv(),
    @gpu_args(profile),
    @audio_args,
    "-device",
    "virtio-keyboard-pci",
    "-device",
    "virtio-tablet-pci",
    "-device",
    "virtio-mouse-pci",
    "-qmp",
    f"unix:{outputs.qmp_socket},server,nowait",
    @display,
    "-serial",
    "stdio",
    "-no-reboot",
  ]
}

## Attach read-only declared inputs and an output disk.
export pure qemu_self_hosting_disks_argv(target: vm.QemuTarget, inputs: Path, output: Path) -> List[Str] {
  [
    "-drive", f"if=none,id=inputs,format=raw,file={inputs},readonly=on",
    "-device", f"{target.block_device},drive=inputs",
    "-drive", f"if=none,id=output,format=raw,file={output}",
    "-device", f"{target.block_device},drive=output",
  ]
}

## Whether OUTPUT contains any of FAILURES.
export pure qemu_reports_failure(output: Str, failures: List[Str]) -> Bool {
  for marker in failures {
    return true when marker in output
  }

  false
}

## Where an installer guest's serial console goes: a log file for the headless CI proof, or the caller's stdio for the manual harness.
export enum QemuInstallerConsole { SerialFile(Path), SerialStdio }

pure installer_target(host: vm.QemuTarget) -> vm.QemuTarget {
  return {...host, machine: "pc", machine_args: ["-accel", "kvm"], cpu: "max"} when host.arch == "x86_64"

  host
}

## Construct an installer guest's QEMU argv: the boot kernel or UEFI firmware, the installer ISO, and a blank target disk on the host target. x86_64 installer firmware boots keep the pc board under KVM and the max CPU model without q35's -vga none; other targets use the host target unchanged. FIRMWARE_WORDS goes into the SMBIOS OEM string for a firmware boot; KERNEL_CMDLINE goes onto -append for a direct kernel boot.
export pure qemu_installer_argv(
  value: vm.QemuConfig,
  kernel_boot: QemuKernelBoot,
  kernel_cmdline: Str,
  firmware_words: Str,
  memory: Str,
  installer_kernel: Path,
  installer_iso: Path,
  target_image: Path,
  console: QemuInstallerConsole,
  qmp_socket: Path? = null,
) -> List[Str] {
  let target = installer_target(value.target)
  let kernel_args: List[Str] = match kernel_boot {
    DirectKernel => ["-kernel", installer_kernel.display(), "-append", kernel_cmdline]
    Firmware(firmware) => qemu_firmware_argv(firmware, firmware_words)
  }
  let boot_order = match kernel_boot {
    DirectKernel => ""
    Firmware(_) => ",bootindex=0"
  }
  let random: List[Str] = match console {
    SerialFile(_) => ["-object", "rng-random,filename=/dev/urandom,id=rng0", "-device", "virtio-rng-pci,rng=rng0"]
    SerialStdio => []
  }
  let graphics: List[Str] = match console {
    SerialFile(_) => []
    SerialStdio => ["-nographic"]
  }
  let serial: List[Str] = match console {
    SerialFile(log) => ["-display", "none", "-serial", f"file:{log}", "-monitor", "none"]
    SerialStdio => ["-serial", "stdio", "-monitor", "none"]
  }
  let qmp = if let socket = qmp_socket { ["-qmp", f"unix:{socket},server,nowait"] } else { [] }
  let base = [value.qemu.display(), "-M", target.machine, @target.machine_args, "-cpu", target.cpu, "-m", memory].extend(random).extend(graphics)
  base.extend(kernel_args).extend(
    [
      "-drive", f"if=none,id=installer,format=raw,file={installer_iso}",
      "-device", f"{target.block_device},drive=installer{boot_order}",
      "-drive", f"if=none,id=target,format=raw,file={target_image}",
      "-device", f"{target.block_device},drive=target",
    ],
  ).extend(user_net_argv()).extend(qmp).extend(serial)
}

## Run the disposable qualification guest until it powers off after its completion marker, or the deadline.
export proc qemu_run_asterinas_reference(
  value: vm.QemuConfig,
  input: QemuAsterinasReference,
  console_log: Path,
  qemu_log: Path,
  timeout_seconds: Int,
  poweroff_timeout_seconds: Int,
  proof: QemuReferenceProof = Laputa,
) [fs, process, time, error] -> Result[Unit, Error] {
  guard timeout_seconds > 0 and timeout_seconds <= 3000 else { fail "qualification timeout must be between 1 and 3000 seconds" }
  guard poweroff_timeout_seconds > 0 else { fail "qualification poweroff timeout must be positive" }
  let argv = qemu_asterinas_reference_argv(value, input)?
  let markers = match proof {
    Laputa => {success: "LAPUTA_ASTERINAS_TEST_OK", failure: "LAPUTA_ASTERINAS_TEST_FAILED"},
    NativeXsh => {success: "XSH_NATIVE_RESULT pass", failure: "XSH_NATIVE_RESULT fail"},
  }
  let failures = [markers.failure, "LAPUTA_ASTERINAS_TEST_FAILED", "Kernel panic", "Uncaught panic"]
  let guest = vm.start(value.qemu, argv, console_log, qemu_log)?
  defer vm.stop(guest)
  let started = time.monotonic()?
  let seen = match vm.watch(guest, markers.success, failures, started, started + timeout_seconds * 1000000000) {
    Ok(ready) => ready
    Err(vm.VmError.GuestFailed {marker: _}) => { fail "qualification guest reported failure" }
    Err(vm.VmError.Deadline {phase: _}) => { fail "qualification guest timed out" }
    Err(vm.VmError.Exited {phase: _, status: _}) => { fail "qualification guest exited before its completion marker" }
    Err(problem) => { return Err(problem) }
  }
  let status = seen.exited ?? (match vm.wait_exit(guest, time.monotonic()? + poweroff_timeout_seconds * 1000000000) {
    Ok(done) => done
    Err(vm.VmError.Deadline {phase: _}) => { fail "qualification guest did not power off after its completion marker" }
    Err(problem) => { return Err(problem) }
  })
  if qemu_reports_failure(vm.qemu_log_text(console_log, qemu_log)?, failures) { fail "qualification guest reported failure" }
  guard status.ok else { fail "qualification guest powered off with a failing QEMU status" }
}

pure qmp_mode(operation: QmpOperation) -> Str {
  match operation {
    QmpReady => "ready"
    QmpParkPointer => "park pointer"
    QmpInput => "input"
    QmpInputModified => "input"
    QmpInputBrowser => "input"
    QmpOpenBrowser => "input"
    QmpCloseBrowser => "input"
    QmpRequestDownload => "input"
    QmpCancelDownload => "input"
    QmpSaveDownload => "input"
    QmpAddress(_) => "input"
    QmpChord(_, _) => "input"
    QmpFrameClick => "input"
    QmpWheel => "input"
    QmpKey(_) => "input"
    QmpScreenshot(_) => "screenshot"
  }
}

pure qmp_retry_operation(operation: QmpRetryOperation) -> QmpOperation {
  match operation {
    QmpRetryReady => QmpReady
    QmpRetryScreenshot(output) => QmpScreenshot(output)
  }
}

proc qmp_click(dx: Int, dy: Int, press_ms: Int, settle_ms: Int) -> Result[List[vm.QmpStep], Error] {
  let motion = [{type: "rel", data: {axis: "x", value: dx}}, {type: "rel", data: {axis: "y", value: dy}}]
  let steps: List[vm.QmpStep] = collect {
    yield .QmpExecute("input-send-event", json.encode({events: motion})?, vm.QmpMutation)
    yield .QmpDelay(150)
    for down in [true, false] {
      let events = [{type: "btn", data: {button: "left", down}}]
      yield .QmpExecute("input-send-event", json.encode({events})?, vm.QmpMutation)
      yield .QmpDelay(if down { press_ms } else { settle_ms })
    }
  }
  Ok(steps)
}

proc qmp_steps(operation: QmpOperation) -> Result[List[vm.QmpStep], Error] {
  match operation {
    QmpReady => Ok([]),
    QmpParkPointer => Ok([
      .QmpExecute(
        "input-send-event",
        json.encode({events: [{type: "abs", data: {axis: "x", value: 28672}}, {type: "abs", data: {axis: "y", value: 8192}}]})?,
        vm.QmpMutation,
      ),
    ]),
    QmpScreenshot(output) => Ok([.QmpExecute("screendump", json.encode({filename: output.display()})?, vm.QmpReadOnly)]),
    QmpInput => {
      let steps: List[vm.QmpStep] = collect {
        for key in ["l", "a", "p", "u", "t", "a", "ret"] {
          yield @[vm.key_step([key], true)?, .QmpDelay(40), vm.key_step([key], false)?, .QmpDelay(40)]
        }

        for pair in [
          {key: "ctrl", down: true},
          {key: "d", down: true},
          {key: "d", down: false},
          {key: "ctrl", down: false},
        ] {
          yield vm.key_step([pair.key], pair.down)?
        }
      }
      Ok(steps)
    },
    QmpInputModified => {
      let steps: List[vm.QmpStep] = collect {
        for key in ["caps_lock", "l", "a", "p", "u", "t", "a", "caps_lock"] {
          yield @[vm.key_step([key], true)?, .QmpDelay(40), vm.key_step([key], false)?, .QmpDelay(40)]
        }

        for pair in [
          {key: "shift", down: true},
          {key: "1", down: true},
          {key: "1", down: false},
          {key: "shift", down: false},
        ] {
          yield @[vm.key_step([pair.key], pair.down)?, .QmpDelay(40)]
        }

        for pair in [{key: "shift", down: true}, {key: "shift", down: false}] {
          yield @[vm.key_step([pair.key], pair.down)?, .QmpDelay(40)]
        }

        yield @[vm.key_step(["ret"], true)?, .QmpDelay(40), vm.key_step(["ret"], false)?]
      }
      Ok(steps)
    },
    QmpOpenBrowser => Ok([vm.key_step(["meta_l", "b"], true)?, .QmpDelay(80), vm.key_step(["b", "meta_l"], false)?]),
    QmpCloseBrowser => Ok([vm.key_step(["ctrl", "q"], true)?, .QmpDelay(80), vm.key_step(["q", "ctrl"], false)?]),
    QmpRequestDownload => Ok([vm.key_step(["ret"], true)?, .QmpDelay(80), vm.key_step(["ret"], false)?]),
    QmpCancelDownload => Ok([vm.key_step(["esc"], true)?, .QmpDelay(80), vm.key_step(["esc"], false)?]),
    QmpSaveDownload => Ok([vm.key_step(["ctrl", "shift", "s"], true)?, .QmpDelay(80), vm.key_step(["s", "shift", "ctrl"], false)?]),
    QmpChord(modifier, key) => Ok([vm.key_step([modifier, key], true)?, .QmpDelay(80), vm.key_step([key, modifier], false)?, .QmpDelay(180)]),
    QmpKey(key) => Ok([vm.key_step([key], true)?, .QmpDelay(80), vm.key_step([key], false)?, .QmpDelay(100)]),
    QmpFrameClick => qmp_click(-10, 0, press_ms: 100, settle_ms: 200),
    QmpWheel => {
      let events = [{type: "btn", data: {button: "wheel-down", down}} for down in [true, false]]
      Ok([.QmpExecute("input-send-event", json.encode({events})?, vm.QmpMutation)])
    },
    QmpAddress(suffix) => {
      let steps: List[vm.QmpStep] = collect {
        # Tinyland gives the new window the left tile once the terminal has mapped.
        yield @qmp_click(-160, 0, press_ms: 100, settle_ms: 200)? when suffix == ""
        for chord in [
          ["ctrl", "l"], ["h"], ["t"], ["t"], ["p"], ["shift", "semicolon"], ["slash"], ["slash"],
          ["1"], ["2"], ["7"], ["dot"], ["0"], ["dot"], ["0"], ["dot"], ["1"],
          ["shift", "semicolon"], ["1"], ["8"], ["0"], ["8"], ["0"], ["slash"],
        ] {
          yield @[vm.key_step(chord, true)?, .QmpDelay(40), vm.key_step(chord, false)?, .QmpDelay(40)]
        }
        if suffix != "" {
          yield @[vm.key_step([suffix], true)?, .QmpDelay(40), vm.key_step([suffix], false)?, .QmpDelay(40)]
        }
        yield @[vm.key_step(["ret"], true)?, .QmpDelay(40), vm.key_step(["ret"], false)?]
      }
      Ok(steps)
    },
    QmpInputBrowser => {
      let steps: List[vm.QmpStep] = collect {
        yield @qmp_click(0, -200, press_ms: 100, settle_ms: 200)?
        for key in ["l", "a", "p", "u", "t", "a"] {
          yield @[vm.key_step([key], true)?, .QmpDelay(50), vm.key_step([key], false)?, .QmpDelay(50)]
        }

        yield .QmpDelay(300)
        yield @qmp_click(0, 400, press_ms: 120, settle_ms: 100)?
      }
      Ok(steps)
    },
  }
}

## Query a running guest's block statistics over QMP and return one row per block backend.
export proc qmp_query_blockstats(socket: Path, timeout_ms: Int) [net, process, time, error] -> Result[List[QmpBlockStats], Error] {
  let rows = vm.qmp_query(socket, "query-blockstats", {}, timeout_ms)?.require(List[Record])?
  var stats: List[QmpBlockStats] = []
  for row in rows {
    let raw_stats = json.get(row, ["stats"], null).require(Record)?
    let device = match json.get(row, ["device"], "").require(Str) { Ok(text) => text; Err(_) => "" }
    let node_name = match json.get(row, ["node-name"], "").require(Str) { Ok(text) => text; Err(_) => "" }
    stats += [QmpBlockStats(
      device:,
      node_name:,
      rd_bytes: json.get(raw_stats, ["rd_bytes"], 0).require(Int)?,
      wr_bytes: json.get(raw_stats, ["wr_bytes"], 0).require(Int)?,
      rd_operations: json.get(raw_stats, ["rd_operations"], 0).require(Int)?,
      wr_operations: json.get(raw_stats, ["wr_operations"], 0).require(Int)?,
    )]
  }
  Ok(stats)
}

## The block statistics row for DEVICE, or null when QMP reported no such backend.
export pure qmp_blockstats_device(stats: List[QmpBlockStats], device: Str) -> QmpBlockStats? {
  for row in stats {
    return row when row.device == device
  }
  null
}

## Capture one failure screenshot through QMP. Callers invoke this only after a failed assertion.
export proc qmp_screenshot(socket: Path, output: Path, timeout_ms: Int) [net, process, time, error] -> Result[Unit, Error] {
  vm.qmp_run(socket, [.QmpExecute("screendump", json.encode({filename: output.display()})?, vm.QmpReadOnly)], timeout_ms)
}

## Ask QEMU to quit through QMP after the guest has finished and its block backends are flushed.
export proc qmp_quit(socket: Path, timeout_ms: Int) [net, process, time, error] -> Result[Unit, Error] {
  match vm.qmp_run(socket, [.QmpExecute("quit", "{}", vm.QmpMutation)], timeout_ms) {
    Ok(_) => Ok()
    Err(vm.QmpError.Indeterminate {operation: _}) => Ok()
    Err(problem) => Err(problem)
  }
}

## Parse the installed-disk probe marker from CONSOLE and check its identity against the expected PROFILE and generation.
export pure guest_boot_marker_report(console: Str, profile: Str, generation: Str) -> Result[GuestBootMarker, Error] {
  var found = ""
  for line in console.lines() {
    if line.starts_with("LAPUTA_BOOT_MARKER ") {
      let raw = line.byte_slice(19).trim()
      if let Ok(decoded) = json.decode(raw) {
        let format = match json.get(decoded, ["format"], "").require(Str) { Ok(text) => text; Err(_) => "" }
        if format == "laputa-guest-boot-1" {
          found = raw
        }
      }
    }
  }
  guard found != "" else { fail "guest console names no installed-disk boot marker" }
  let marker = json.decode(found)?.require(GuestBootMarker)?
  guard marker.format == "laputa-guest-boot-1" else { fail "installed-disk boot marker has the wrong format" }
  guard marker.profile == profile else { fail f"installed-disk boot marker names profile {marker.profile}, expected {profile}" }
  guard marker.generation_sha256 == generation else { fail "installed-disk boot marker names the wrong generation receipt" }
  guard marker.root_arg != "" and marker.root_device != "" else { fail "installed-disk boot marker names no mounted root" }
  Ok(marker)
}

proc qemu_qmp(operation: QmpOperation, socket: Path, deadline: Int) {
  let now = time.monotonic()?
  return Err(types.LaputaError.Docker("QMP proof deadline expired")) when now >= deadline
  let limit = if deadline < now + 60000000000 { deadline } else { now + 60000000000 }
  match vm.qmp_run_until(socket, qmp_steps(operation)?, limit) {
    Ok(_) => Ok(),
    Err(vm.QmpError.Indeterminate {operation: _}) => Err(QmpFailure.OutcomeIndeterminate(operation)),
    Err(problem) => Err(problem),
  }
}

proc qemu_qmp_retry(operation: QmpRetryOperation, socket: Path, deadline: Int) {
  let qmp_operation = qmp_retry_operation(operation)
  var attempt = 0
  while attempt < 20 {
    match qemu_qmp(qmp_operation, socket, deadline) {
      Ok(_) => return
      Err(QmpFailure.OutcomeIndeterminate {operation: detail}) => return Err(QmpFailure.OutcomeIndeterminate(detail))
      Err(_) => {
        let remaining_ms = (deadline - time.monotonic()?) / 1000000
        if remaining_ms <= 0 { return Err(types.LaputaError.Docker("QMP proof deadline expired")) }
        let pause_ms = if remaining_ms < 250 { remaining_ms } else { 250 }
        time.sleep(time.millis(pause_ms))
        attempt += 1
      }
    }
  }

  return Err(types.LaputaError.Docker(f"QMP {qmp_mode(qmp_operation)} operation did not become ready"))
}

pure ppm_data_offset(image: Bytes) -> Int {
  return -1 unless image.starts_with(b"P6\n")

  var line_feeds = 0
  var index = 0
  while index < image.len() {
    if (image.byte_at(index) ?? -1) == 10 {
      line_feeds += 1
      if line_feeds == 3 {
        return index + 1 when image.slice(0, index + 1).ends_with(b"255\n")
        return -1
      }
    }

    index += 1
  }

  -1
}

pure ppm_has_visual_marker(image: Bytes) -> Bool {
  let pixel_offset = ppm_data_offset(image)
  return false when pixel_offset < 0

  var marker_pixels = 0
  var index = pixel_offset
  while index + 2 < image.len() {
    let red = image.byte_at(index) ?? -1
    let green = image.byte_at(index + 1) ?? -1
    let blue = image.byte_at(index + 2) ?? -1
    if red == 255 and green == 0 and blue == 255 {
      marker_pixels += 1
      return true when marker_pixels >= 16
    } else {
      marker_pixels = 0
    }

    index += 3
  }

  false
}

proc screenshot_has_visual_marker(path_value: Path) -> Result[Bool, Error] {
  ppm_has_visual_marker(path_value.read_bytes()?)
}

pure qemu_output_locations(outputs: build.ProfileOutputs) -> Str {
  f"console={outputs.console_log}; qemu-log={outputs.qemu_log}; screenshot={outputs.screenshot}"
}

## One profile audio recording's observable size and nonzero PCM samples.
export type AudioWavCheck = {bytes: Int, nonzero: Int, peak: Int}

pure wav_data_offset(data: Bytes) -> Int {
  var index = 12
  while index + 8 <= data.len() {
    let is_data = (data.byte_at(index) ?? 0) == 100 and (data.byte_at(index + 1) ?? 0) == 97 and (data.byte_at(index + 2) ?? 0) == 116 and (data.byte_at(index + 3) ?? 0) == 97
    return index + 8 when is_data
    let size = (data.byte_at(index + 4) ?? 0) + (data.byte_at(index + 5) ?? 0) * 256 + (data.byte_at(index + 6) ?? 0) * 65536 + (data.byte_at(index + 7) ?? 0) * 16777216
    index += 8 + size + size % 2
  }
  -1
}

## Require a QEMU WAV recording with actual nonzero PCM samples, not an empty header.
export proc verify_audio_wav(outputs: build.ProfileOutputs) [fs, error] -> Result[AudioWavCheck, Error] {
  let path_value = audio_wav_path(outputs)
  guard path_value.exists() else {
    return Err(types.LaputaError.Profile(f"QEMU recorded no WAV file at {path_value}"))
  }
  let data = path_value.read_bytes()?
  guard data.len() >= 44 and data.slice(0, 4) == b"RIFF" and data.slice(8, 4) == b"WAVE" else {
    return Err(types.LaputaError.Profile(f"QEMU audio recording at {path_value} is not a WAV file"))
  }
  let offset = wav_data_offset(data)
  guard offset >= 0 and offset < data.len() else {
    return Err(types.LaputaError.Profile(f"QEMU audio recording at {path_value} has no PCM data chunk"))
  }
  var nonzero = 0
  var peak = 0
  var index = offset
  while index + 1 < data.len() {
    let sample = sample_i16(data, index)
    let magnitude = if sample < 0 { -sample } else { sample }
    if magnitude > 0 {
      nonzero += 1
      peak = magnitude when magnitude > peak
    }
    index += 2
  }
  guard nonzero >= 1000 and peak >= 32 else {
    return Err(types.LaputaError.Profile(f"QEMU WAV recording at {path_value} has only {nonzero} nonzero samples (peak {peak})"))
  }
  Ok({bytes: data.len(), nonzero: nonzero, peak: peak})
}

pure sample_i16(data: Bytes, index: Int) -> Int {
  let raw = (data.byte_at(index) ?? 0) + (data.byte_at(index + 1) ?? 0) * 256
  if raw >= 32768 { raw - 65536 } else { raw }
}

## Check the order page's half second of stereo PCM in the QEMU 44.1 kHz WAV recording.
export proc verify_order_sound(data: Bytes) [error] -> Result[Unit, Error] {
  let offset = wav_data_offset(data)
  guard data.len() >= 44 and data[..4] == b"RIFF" and data[8..12] == b"WAVE" and offset >= 44 and offset < data.len() and (data.len() - offset) % 4 == 0 and
      data[20..28] == b"\x01\x00\x02\x00\x44\xac\x00\x00" and data[32..36] == b"\x04\x00\x10\x00" else {
    fail "expected 16-bit stereo PCM at 44.1 kHz"
  }
  var positive = 0
  var negative = 0
  var edges = 0
  var sign = 0
  var index = offset
  while index < data.len() {
    let left = sample_i16(data, index)
    let right = sample_i16(data, index + 2)
    # Resampling changes the samples around each transition. Count the two steady levels.
    if left >= 4094 and left <= 4098 and right >= -2050 and right <= -2046 {
      positive += 1
      edges += 1 when sign == -1
      sign = 1
    } else if left >= -4098 and left <= -4094 and right >= 2046 and right <= 2050 {
      negative += 1
      edges += 1 when sign == 1
      sign = -1
    }
    index += 4
  }
  guard positive >= 10000 and negative >= 10000 and edges >= 95 and edges <= 103 else {
    fail f"unexpected browser audio with {positive} positive frames, {negative} negative frames and {edges} transitions"
  }
}

pure requested_captures(console: Str) -> List[Str] {
  [
    line[capture_request_prefix.byte_len()..].trim()
    for line in console.split("\n")
    if line.starts_with(capture_request_prefix) and capture_name.matches(line[capture_request_prefix.byte_len()..].trim())
  ]
}

proc verify_capture(name: Str, screenshot: Path, outputs: build.ProfileOutputs) {
  guard vm.screenshot_is_valid(screenshot) else {
    return Err(types.LaputaError.Profile(f"QMP did not create a nonempty {name} screenshot; inspect {qemu_output_locations(outputs)}"))
  }
  match name {
    "ghostty-text" => text_pixels.check_terminal_text(screenshot.read_bytes()?)
    "play-text" => text_pixels.check_player_text(screenshot.read_bytes()?)
    "browser-page" => text_pixels.check_browser_page(screenshot.read_bytes()?)
    "browser-pdf" => text_pixels.check_browser_pdf(screenshot.read_bytes()?)
    "desktop-windows" => text_pixels.check_desktop_windows(screenshot.read_bytes()?)
    else => Err(types.LaputaError.Profile(f"the guest requested a screenshot named {name} that no check owns"))
  }
}

## Where the screenshot a guest requested by name is written.
export pure capture_path(outputs: build.ProfileOutputs, name: Str) -> Path {
  fp"{outputs.root}/screenshot-{name}.ppm"
}

# Which of the two profile waits a supervision failure came from.
enum Watching { WatchProof, WatchReady }

## Fatal console markers that invalidate a profile proof: kernel faults plus the profile's failure marker.
export pure profile_failure_markers(profile: types.SystemProfile) -> List[Str] {
  [@proof.failure_markers, profile.proof.failure_marker]
}

# Name the profile and its logs on a failed wait. Any other failure passes through.
pure profile_watch(
  result: Result[vm.Ready, Error],
  watching: Watching,
  profile: types.SystemProfile,
  outputs: build.ProfileOutputs,
) -> Result[Int, Error] {
  let logs = qemu_output_locations(outputs)
  let name = profile.name
  let proving = watching == WatchProof
  match result {
    Err(vm.VmError.GuestFailed {marker}) => Err(
      types.LaputaError.Profile(
        if proving { f"QEMU proof failed with {marker}; inspect {logs}" } else { f"{name} guest reported {marker}; inspect {logs}" },
      ),
    )
    Err(vm.VmError.Deadline {phase: _}) => Err(
      types.LaputaError.Profile(
        if proving { f"timed out waiting for {name} proof; inspect {logs}" } else { f"timed out waiting for {name} to be ready; inspect {logs}" },
      ),
    )
    Err(vm.VmError.Exited {phase: _}) => Err(
      types.LaputaError.Profile(
        if proving { f"QEMU exited before {name} proof; inspect {logs}" } else { f"QEMU exited before {name} was ready; inspect {logs}" },
      ),
    )
    Err(problem) => Err(problem)
    Ok(seen) => Ok(seen.elapsed_ms)
  }
}

# One proof run: its guest and where the run started and must end.
type ProofRun = {guest: vm.Guest, profile: types.SystemProfile, outputs: build.ProfileOutputs, started: Int, deadline: Int}

proc wait_download_banner(proving: ProofRun, visible: Bool) {
  let outputs = proving.outputs
  let capture = capture_path(outputs, if visible { "browser-download" } else { "browser-cancelled" })
  loop {
    qemu_qmp_retry(QmpRetryScreenshot(capture), outputs.qmp_socket, proving.deadline)
    break when text_pixels.browser_download_visible(capture.read_bytes()?)? == visible
    guard time.monotonic()? < proving.deadline else { fail f"expected visible={visible} for the receipt prompt" }
    time.sleep(100ms)
  }
}

# Wait for MARKER while taking and checking every screenshot the guest asks for that CAPTURED does not name yet. Returns the names taken so far.
proc serve_captures_until(proving: ProofRun, marker: Str, captured: List[Str]) -> Result[List[Str], Error] {
  let outputs = proving.outputs
  let failures = profile_failure_markers(proving.profile)
  var taken = captured
  loop {
    let now = time.monotonic()?
    let tick = if proving.deadline < now + 1000000000 { proving.deadline } else { now + 1000000000 }
    let seen = vm.watch(proving.guest, marker, failures, proving.started, tick)
    let ticked = seen is Err(vm.VmError.Deadline {phase: _}) and time.monotonic()? < proving.deadline
    if ! ticked {
      let _ = profile_watch(seen, WatchProof, proving.profile, outputs)?
    }

    for name in requested_captures(vm.qemu_log_text(outputs.console_log, outputs.qemu_log)?) {
      if ! (name in taken) {
        qemu_qmp_retry(QmpRetryScreenshot(capture_path(outputs, name)), outputs.qmp_socket, proving.deadline)
        if ticked and name == "play-text" and "ghostty-text" in taken and
            capture_path(outputs, name).read_bytes()? == capture_path(outputs, "ghostty-text").read_bytes()? {
          continue
        }
        verify_capture(name, capture_path(outputs, name), outputs)
        taken = [@taken, name]
      }
    }

    return taken when ! ticked
  }
}

## Run a bounded headless proof, inject input through QMP, and validate its output. A guest may ask for screenshots at any time before its success marker.
export proc run_test(
  value: vm.QemuConfig,
  profile: types.SystemProfile,
  outputs: build.ProfileOutputs,
  proof_disk: ProofDisk? = null,
) [fs, process, net, time, error] {
  if ! outputs.kernel.exists() or ! outputs.disk.exists() {
    return Err(types.LaputaError.Profile(f"{profile.name} image is missing; run laputa build first"))
  }

  let lease = build_store.lease_path(outputs.disk)?
  defer {
    if let held = lease {
      let _ = build_store.release_build(held)
    }
  }

  outputs.qmp_socket.remove()
  outputs.screenshot.remove()
  if profile.qemu_audio != types.NoAudio {
    audio_wav_path(outputs).remove()
  }
  let guest = vm.start(
    value.qemu,
    append_kernel_words(qemu_command_argv(value, profile, outputs, types.Test), boot_selection_words("current", 1)) |> with_proof_disk(_, value.target, proof_disk),
    outputs.console_log,
    outputs.qemu_log,
  )?
  defer vm.stop(guest)
  let started = time.monotonic()?
  let deadline = started + 180000000000
  let proving = ProofRun(guest:, profile:, outputs:, started:, deadline:)
  var captured = serve_captures_until(proving, profile.proof.ready_marker, [])?
  qemu_qmp_retry(QmpRetryReady, outputs.qmp_socket, deadline)
  let samples = match profile.name {
    "qemu-tinyland-terminal" => ["ghostty-text"]
    "qemu-tinyland-ghostty" => {
      # The centered cursor can form a sixth row in Play before it hides.
      # Park it at (7/8, 1/4) outside both text samples using the virtio tablet.
      qemu_qmp(QmpParkPointer, outputs.qmp_socket, deadline)
      ["ghostty-text", "play-text"]
    }
    else => []
  }
  if profile.name == "qemu-tinyland-terminal" {
    let first_frame = capture_path(outputs, "terminal-ready")
    loop {
      qemu_qmp_retry(QmpRetryScreenshot(first_frame), outputs.qmp_socket, deadline)
      break when screenshot_has_visual_marker(first_frame)
      guard time.monotonic()? < deadline else { fail "Ghostty never presented its first frame" }
      time.sleep(100ms)
    }
  }
  let input_operation = match profile.proof.input_mode {
    types.ProofPlain => QmpInput
    types.ProofModifiers => QmpInputModified
    types.ProofBrowser => QmpInputBrowser
    types.ProofAddress => {
      qemu_qmp(QmpOpenBrowser, outputs.qmp_socket, deadline)
      captured = serve_captures_until(proving, "LAPUTA_BROWSER_WINDOW_1", captured)?
      qemu_qmp(QmpAddress(""), outputs.qmp_socket, deadline)
      captured = serve_captures_until(proving, "LAPUTA_BROWSER_FIELD_READY", captured)?
      qemu_qmp(QmpInputModified, outputs.qmp_socket, deadline)
      captured = serve_captures_until(proving, "LAPUTA_BROWSER_RECEIPT", captured)?
      qemu_qmp(QmpRequestDownload, outputs.qmp_socket, deadline)
      wait_download_banner(proving, true)
      qemu_qmp(QmpCancelDownload, outputs.qmp_socket, deadline)
      wait_download_banner(proving, false)
      qemu_qmp(QmpRequestDownload, outputs.qmp_socket, deadline)
      captured = serve_captures_until(proving, "LAPUTA_BROWSER_SAVE_READY", captured)?
      wait_download_banner(proving, true)
      qemu_qmp(QmpSaveDownload, outputs.qmp_socket, deadline)
      captured = serve_captures_until(proving, "LAPUTA_BROWSER_ORDERED", captured)?
      qemu_qmp(QmpChord("ctrl", "t"), outputs.qmp_socket, deadline)
      qemu_qmp(QmpAddress("a"), outputs.qmp_socket, deadline)
      captured = serve_captures_until(proving, "LAPUTA_TAB_FIRST", captured)?
      qemu_qmp(QmpAddress("b"), outputs.qmp_socket, deadline)
      captured = serve_captures_until(proving, "LAPUTA_TAB_SECOND", captured)?
      qemu_qmp(QmpChord("alt", "left"), outputs.qmp_socket, deadline)
      captured = serve_captures_until(proving, "LAPUTA_TAB_BACK", captured)?
      qemu_qmp(QmpCloseBrowser, outputs.qmp_socket, deadline)
      captured = serve_captures_until(proving, "LAPUTA_BROWSER_STOPPED", captured)?
      qemu_qmp(QmpChord("meta_l", "n"), outputs.qmp_socket, deadline)
      captured = serve_captures_until(proving, "LAPUTA_BROWSER_WINDOW_2", captured)?
      qemu_qmp(QmpAddress(""), outputs.qmp_socket, deadline)
      captured = serve_captures_until(proving, "LAPUTA_SECONDARY_EMPTY", captured)?
      qemu_qmp(QmpCloseBrowser, outputs.qmp_socket, deadline)
      captured = serve_captures_until(proving, "LAPUTA_SECONDARY_STOPPED", captured)?
      qemu_qmp(QmpOpenBrowser, outputs.qmp_socket, deadline)
      captured = serve_captures_until(proving, "LAPUTA_TABS_RESTORED", captured)?
      captured = serve_captures_until(proving, "LAPUTA_BROWSER_WINDOW_3", captured)?
      qemu_qmp(QmpChord("alt", "right"), outputs.qmp_socket, deadline)
      captured = serve_captures_until(proving, "LAPUTA_TAB_FORWARD", captured)?
      qemu_qmp(QmpFrameClick, outputs.qmp_socket, deadline)
      qemu_qmp(QmpKey("a"), outputs.qmp_socket, deadline)
      captured = serve_captures_until(proving, "LAPUTA_FRAME_EDIT", captured)?
      qemu_qmp(QmpWheel, outputs.qmp_socket, deadline)
      captured = serve_captures_until(proving, "LAPUTA_WHEEL_CANCEL", captured)?
      qemu_qmp(QmpWheel, outputs.qmp_socket, deadline)
      captured = serve_captures_until(proving, "LAPUTA_FRAME_SCROLL", captured)?
      qemu_qmp(QmpChord("ctrl", "l"), outputs.qmp_socket, deadline)
      qemu_qmp(QmpKey("x"), outputs.qmp_socket, deadline)
      qemu_qmp(QmpKey("esc"), outputs.qmp_socket, deadline)
      qemu_qmp(QmpChord("ctrl", "tab"), outputs.qmp_socket, deadline)
      qemu_qmp(QmpKey("p"), outputs.qmp_socket, deadline)
      captured = serve_captures_until(proving, "LAPUTA_RECEIPT_FOCUS", captured)?
      qemu_qmp(QmpChord("ctrl", "tab"), outputs.qmp_socket, deadline)
      qemu_qmp(QmpKey("c"), outputs.qmp_socket, deadline)
      captured = serve_captures_until(proving, "LAPUTA_FRAME_FOCUS", captured)?
      qemu_qmp(QmpChord("ctrl", "tab"), outputs.qmp_socket, deadline)
      QmpChord("alt", "left")
    }
  }
  qemu_qmp(input_operation, outputs.qmp_socket, deadline)

  let verified = serve_captures_until(proving, profile.proof.success_marker, captured)?
  let required = if profile.proof.input_mode == .ProofAddress { samples.push("browser-page") } else { samples }
  for name in required {
    guard name in verified else {
      return Err(types.LaputaError.Profile(f"{profile.name} missing verified screenshot {name}; inspect {qemu_output_locations(outputs)}"))
    }
  }

  qemu_qmp_retry(QmpRetryScreenshot(outputs.screenshot), outputs.qmp_socket, deadline)
  if profile.name == "qemu-tinyland-terminal" {
    while ! text_pixels.terminal_input_visible(outputs.screenshot.read_bytes()?) {
      guard time.monotonic()? < deadline else { fail "Ghostty never presented the echoed input" }
      time.sleep(100ms)
      qemu_qmp_retry(QmpRetryScreenshot(outputs.screenshot), outputs.qmp_socket, deadline)
    }
  }
  if ! vm.screenshot_is_valid(outputs.screenshot) {
    return Err(types.LaputaError.Profile(f"QMP did not create a nonempty screenshot; inspect {qemu_output_locations(outputs)}"))
  }
  if profile.proof.input_mode == .ProofAddress {
    text_pixels.check_browser_page(outputs.screenshot.read_bytes()?)
  }
  if ! screenshot_has_visual_marker(outputs.screenshot) {
    return Err(
      types.LaputaError.Profile(
        f"QMP screenshot does not contain the terminal visual marker; inspect {qemu_output_locations(outputs)}",
      ),
    )
  }

  if time.monotonic()? >= deadline {
    return Err(types.LaputaError.Profile(f"timed out waiting for {profile.name} proof; inspect {qemu_output_locations(outputs)}"))
  }
  vm.stop(guest)
  if profile.qemu_audio != types.NoAudio {
    let wav = verify_audio_wav(outputs)?
    if profile.proof.input_mode == .ProofAddress {
      verify_order_sound(audio_wav_path(outputs).read_bytes()?)
    }
    eprint f"laputa test {profile.name}: audio wav bytes={wav.bytes} nonzero_samples={wav.nonzero} peak={wav.peak}"
  }
  proof.verify_console(profile.proof, vm.qemu_log_text(outputs.console_log, outputs.qemu_log)?)

  print f"laputa test {profile.name}: ok"
}

## Boot the profile's image headless and return the milliseconds until the guest prints the profile's ready marker. The root disk is attached with `snapshot=on`, so the image on disk is the same afterwards. A failure marker, a kernel panic, an early QEMU exit and the deadline are errors.
export proc run_until_ready(
  value: vm.QemuConfig,
  profile: types.SystemProfile,
  outputs: build.ProfileOutputs,
  timeout_seconds: Int,
  kernel_boot: QemuKernelBoot = DirectKernel,
  extra_words: List[Str] = [],
  proof_disk: ProofDisk? = null,
) [fs, process, time, error] -> Result[Int, Error] {
  let kernel_missing = match kernel_boot {
    DirectKernel => ! outputs.kernel.exists()?
    Firmware(_) => false
  }

  if kernel_missing or ! outputs.disk.exists() {
    return Err(types.LaputaError.Profile(f"{profile.name} image is missing; run laputa build first"))
  }

  let lease = build_store.lease_path(outputs.disk)?
  defer {
    if let held = lease {
      let _ = build_store.release_build(held)
    }
  }

  outputs.qmp_socket.remove()
  let guest = vm.start(
    value.qemu,
    append_kernel_words(
      qemu_command_argv(value, profile, outputs, types.Test, kernel_boot),
      [@extra_words, boot_selection_words("current", 1)].join(" "),
    ) |> with_proof_disk(_, value.target, proof_disk),
    outputs.console_log,
    outputs.qemu_log,
  )?
  defer vm.stop(guest)
  let started = time.monotonic()?
  profile_watch(
    vm.watch(guest, profile.proof.ready_marker, profile_failure_markers(profile), started, started + timeout_seconds * 1000000000),
    WatchReady,
    profile,
    outputs,
  )
}

## QEMU argv for one boot. A profile generations directory selects that record's kernel and disk
## and names it on the kernel command line. Without one, the command line names no generation.
export proc boot_command_argv(
  value: vm.QemuConfig,
  profile: types.SystemProfile,
  outputs: build.ProfileOutputs,
  mode: types.QemuMode,
  generations: Path? = null,
) [fs, time, error] -> Result[List[Str], Error] {
  if ! profile.development {
    let state_image = fp"{outputs.root}/state.ext4"
    guard state_image.exists() and state_image.is_file() else {
      fail "maintained state image is missing"
    }
    guard state_image.metadata()?.mode.bit_and(0o077) == 0 else {
      fail "maintained state image must be private"
    }
  }
  let argv = qemu_command_argv(value, profile, outputs, mode)

  if generations == null {
    argv
  } else {
    let image = launcher.launcher_select(generations)?
    let failed = if image.failed == "" { "" } else { f" LAPUTA_FAILED_GENERATION={image.failed}" }
    let words = f"{boot_selection_words(image.id, image.boot_serial)}{failed}"
    append_kernel_words(launcher.launcher_qemu_argv(argv, image)?, words)
  }
}

## Run the profile's normal interactive session and return its real QEMU exit status.
export proc boot(value: vm.QemuConfig, profile: types.SystemProfile, outputs: build.ProfileOutputs) [fs, process, time, error] -> Result[Unit, Error] {
  let generations = launcher.launcher_state(outputs.root)?

  if generations == null and (! outputs.kernel.exists() or ! outputs.disk.exists()) {
    return Err(types.LaputaError.Profile(f"{profile.name} image is missing; run laputa build first"))
  }

  let lease = build_store.lease_bundle(outputs.current)?
  defer {
    if let held = lease {
      let _ = build_store.release_build(held)
    }
  }

  let argv = boot_command_argv(value, profile, outputs, types.Interactive, generations)?
  let status = process.run(process.command_argv(value.qemu, argv))?
  if ! status.ok {
    return Err(types.LaputaError.Docker("interactive QEMU exited unsuccessfully"))
  }
}
