##! Structured QEMU construction and supervision for the QEMU profiles.
use system.build
use system.efi
use system.image
use system.launcher
use system.proof
use system.qmp
use system.text_pixels
use system.types

## Seconds a qualification guest has to power off after it prints its completion marker.
export const guest_poweroff_timeout_seconds = 60
const capture_request_prefix = "LAPUTA_PROOF_SCREENSHOT "
const capture_name = rx"^[a-z]+(-[a-z]+)*$"

## The host half of a QEMU invocation, which the profile does not choose: the
## guest machine with its hardware accelerator and board options, the CPU
## model, the serial console arguments, the root disk transport, and the
## interactive displays for 2D and virgl guests.
export type QemuTarget = {
  arch: Str,
  qemu_name: Str,
  machine: Str,
  machine_args: List[Str],
  cpu: Str,
  console: Str,
  block_device: Str,
  interactive_display: List[Str],
  gl_interactive_display: List[Str],
}

## The host executable and target used by a QEMU invocation.
export type QemuConfig = {qemu: Path, target: QemuTarget}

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
export pure qemu_asterinas_reference_argv(value: QemuConfig, input: QemuAsterinasReference) -> Result[List[Str], Error] {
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

enum QmpOperation { QmpReady, QmpInput, QmpInputModified, QmpScreenshot(Path) }
enum QmpRetryOperation { QmpRetryReady, QmpRetryScreenshot(Path) }
error QmpFailure = OutcomeIndeterminate(operation: QmpOperation)

## The QEMU target for a host: the guest is the host's architecture, so the
## image runs under HVF on macOS and KVM on Linux.
export pure qemu_target(os: Str, arch: Str) -> Result[QemuTarget, Error] {
  let arm_console = "earlycon=pl011,mmio,0x09000000 keep_bootcon console=ttyAMA0"

  if os == "Darwin" and arch == "aarch64" {
    return {
      arch,
      qemu_name: "qemu-system-aarch64",
      machine: "virt,accel=hvf,highmem=on",
      machine_args: [],
      cpu: "host",
      console: arm_console,
      block_device: "virtio-blk-device",
      interactive_display: ["-display", "cocoa,zoom-to-fit=on,show-cursor=on"],
      gl_interactive_display: ["-display", "cocoa,zoom-to-fit=on,show-cursor=on"],
    }
  }

  if os == "Linux" and arch == "aarch64" {
    return {
      arch,
      qemu_name: "qemu-system-aarch64",
      machine: "virt,accel=kvm",
      machine_args: [],
      cpu: "host",
      console: arm_console,
      block_device: "virtio-blk-device",
      interactive_display: [],
      gl_interactive_display: ["-display", "gtk,gl=on"],
    }
  }

  if os == "Linux" and arch == "x86_64" {
    return {
      arch,
      qemu_name: "qemu-system-x86_64",
      machine: "q35,accel=kvm",
      machine_args: ["-vga", "none"],
      cpu: "host",
      console: "earlyprintk=serial console=ttyS0",
      block_device: "virtio-blk-pci",
      interactive_display: [],
      gl_interactive_display: ["-display", "gtk,gl=on"],
    }
  }

  Err(
    types.LaputaError.Profile(
      f"no QEMU target for {os} {arch}; profiles run natively on macOS aarch64 or Linux aarch64/x86_64",
    ),
  )
}

## The running host's QEMU target.
export proc host_qemu_target() [env, error] -> Result[QemuTarget, Error] {
  let os = system.uname()?
  let arch = match os.machine {
    "arm64" | "aarch64" => "aarch64",
    "amd64" | "x86_64" => "x86_64",
    other => other,
  }

  qemu_target(os.sysname, arch)?
}

## Return the stable root PARTUUID written by Laputa's GPT image module.
export pure root_partuuid() -> Str {
  image.image_root_partuuid()
}

## Build the serial-console kernel command line for a host target and profile mode.
export pure kernel_cmdline(target: QemuTarget, mode: types.QemuMode, proof: types.ProofMarkers) -> Str {
  let base = f"{target.console} ignore_loglevel devtmpfs.mount=1 root=PARTUUID={root_partuuid()} rootfstype=ext4 rootwait rootdelay=2 rw init=/init loglevel=8 XSH_LINUX_REAL=1 XSH_UNIX_REAL=1"

  return f"{base} {proof.cmdline_flag}=1" when mode == .Test

  base
}

## The UEFI firmware QEMU installs beside its binary: the read-only code flash and the variable-store template.
export type QemuFirmware = {code: Path, vars: Path}

## How the guest kernel starts: QEMU injects it with -kernel and -append, or UEFI firmware boots the disk's ESP and the EFI stub there reads the extra kernel words from an SMBIOS OEM string.
export enum QemuKernelBoot { DirectKernel, Firmware(QemuFirmware) }

## Resolve the firmware QEMU ships under share/qemu beside the bin directory that holds the QEMU binary. Only x86-64 has an EFI stub to boot.
export proc qemu_firmware(value: QemuConfig) [fs, error] -> Result[QemuFirmware, Error] {
  guard value.target.arch == "x86_64" else {
    return Err(types.LaputaError.Profile(f"firmware boot is not supported on {value.target.arch}"))
  }

  let share = fp"{value.qemu.parent.parent}/share/qemu"
  let firmware = QemuFirmware(code: fp"{share}/edk2-x86_64-code.fd", vars: fp"{share}/edk2-i386-vars.fd")

  for image in [firmware.code, firmware.vars] {
    guard image.exists() and image.is_file() else {
      return Err(types.LaputaError.Profile(f"QEMU UEFI firmware is missing: {image}"))
    }
  }

  firmware
}

# QEMU option values escape a literal comma by doubling it.
pure qemu_option_value(text: Str) -> Str {
  text.replace(",", with: ",,")
}

## The firmware flash drives and the SMBIOS OEM string that carries WORDS to the EFI stub. The variable store opens with snapshot=on, so the template stays unwritten.
export pure qemu_firmware_argv(firmware: QemuFirmware, words: Str) -> List[Str] {
  [
    "-drive", f"if=pflash,format=raw,unit=0,readonly=on,file={qemu_option_value(firmware.code.display())}",
    "-drive", f"if=pflash,format=raw,unit=1,snapshot=on,file={qemu_option_value(firmware.vars.display())}",
    "-smbios", f"type=11,value={efi.efi_cmdline_extra_prefix}{qemu_option_value(words)}",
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
      appended[index + 1] += f"{separator}{qemu_option_value(words)}"
    }
  }
  appended
}

## Resolve only the documented host-side QEMU configuration surface.
export proc qemu_config(target: QemuTarget) [process, env, error] -> Result[QemuConfig, Error] {
  let raw_qemu = (env.get(f"QEMU_SYSTEM_{target.arch.upper()}") ?? "").trim()
  let qemu = if raw_qemu == "" { process.which(target.qemu_name)? } else { fp"{raw_qemu}" }
  {qemu, target}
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

## Construct an exact QEMU argv without a shell command boundary.
export pure qemu_command_argv(
  value: QemuConfig,
  profile: types.SystemProfile,
  outputs: build.ProfileOutputs,
  mode: types.QemuMode,
  kernel_boot: QemuKernelBoot = DirectKernel,
) -> List[Str] {
  let target = value.target
  let display: List[Str] = match profile.qemu_gpu {
    types.Virtio2d => if mode == .Test { ["-display", "none"] } else { target.interactive_display }
    types.Virgl => if mode == .Test { ["-display", "egl-headless"] } else { target.gl_interactive_display }
    types.Venus(_) => if mode == .Test { ["-display", "egl-headless"] } else { target.gl_interactive_display }
  }
  let kernel_args = match kernel_boot {
    DirectKernel => ["-kernel", outputs.kernel.display(), "-append", kernel_cmdline(target, mode, profile.proof)]
    Firmware(firmware) => qemu_firmware_argv(firmware, firmware_kernel_words(mode, profile.proof))
  }
  let boot_order = match kernel_boot {
    DirectKernel => ""
    Firmware(_) => ",bootindex=0"
  }
  let root_drive = ["-drive", f"if=none,id=root,format=raw,file={outputs.disk},snapshot=on", "-device", f"{target.block_device},drive=root{boot_order}"]
  let state_drive = if profile.development { [] } else {
    ["-drive", f"if=none,id=state,format=raw,file={outputs.root}/state.ext4", "-device", f"{target.block_device},drive=state"]
  }

  let disks = if target.arch == "aarch64" { state_drive.extend(root_drive) } else { root_drive.extend(state_drive) }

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
    "-netdev",
    "user,id=net0",
    "-device",
    "virtio-net-pci,netdev=net0",
    @gpu_args(profile),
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

## Whether the self-hosting guest builds into its output disk or inspects completed outputs.
export enum QemuSelfHostingOutput { BuildOutput, InspectOutput }

## Attach declared inputs and an output disk with explicit build or inspection authority.
export pure qemu_self_hosting_disks_argv(target: QemuTarget, inputs: Path, output: Path, output_access: QemuSelfHostingOutput = BuildOutput) -> List[Str] {
  let access = if output_access == InspectOutput { ",readonly=on" } else { "" }
  [
    "-drive", f"if=none,id=inputs,format=raw,file={inputs},readonly=on",
    "-device", f"{target.block_device},drive=inputs",
    "-drive", f"if=none,id=output,format=raw,file={output}{access}",
    "-device", f"{target.block_device},drive=output",
  ]
}

proc qemu_stop(launched: ProcessHandle) [process, error] {
  launched.cancel(signal: "TERM", kill_after: 5s)
}

proc qemu_process_live(pid: Int) -> Result[Bool] {
  for entry in process.list()? |> where .pid == pid {
    return entry.status != "Z"
  }

  false
}

## Run the disposable qualification guest until it powers off after its completion marker, or the deadline.
export proc qemu_run_asterinas_reference(
  value: QemuConfig,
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
  console_log.remove()
  qemu_log.remove()
  let launched = spawn process.command_argv(value.qemu, argv, stdout: console_log, stderr: qemu_log)?
  defer qemu_stop(launched)
  var deadline = time.monotonic()? + timeout_seconds * 1000000000
  var completed = false
  while qemu_process_live(launched.pid) {
    let output = qemu_log_text(console_log, qemu_log)?
    if markers.failure in output or "LAPUTA_ASTERINAS_TEST_FAILED" in output or "Kernel panic" in output or "Uncaught panic" in output {
      fail "qualification guest reported failure"
    }
    if markers.success in output and !completed {
      completed = true
      deadline = time.monotonic()? + poweroff_timeout_seconds * 1000000000
    }
    if time.monotonic()? >= deadline {
      if completed { fail "qualification guest did not power off after its completion marker" }
      fail "qualification guest timed out"
    }
    time.sleep(200ms)
  }
  let status = wait launched?
  let output = qemu_log_text(console_log, qemu_log)?
  if markers.failure in output or "LAPUTA_ASTERINAS_TEST_FAILED" in output or "Kernel panic" in output or "Uncaught panic" in output {
    fail "qualification guest reported failure"
  }
  guard markers.success in output else { fail "qualification guest exited before its completion marker" }
  guard status.ok else { fail "qualification guest powered off with a failing QEMU status" }
}

pure qmp_mode(operation: QmpOperation) -> Str {
  match operation {
    QmpReady => "ready"
    QmpInput => "input"
    QmpInputModified => "input"
    QmpScreenshot(_) => "screenshot"
  }
}

pure qmp_retry_operation(operation: QmpRetryOperation) -> QmpOperation {
  match operation {
    QmpRetryReady => QmpReady
    QmpRetryScreenshot(output) => QmpScreenshot(output)
  }
}

type QemuQmpKey = {type: Str, data: Str}
type QemuQmpKeyData = {key: QemuQmpKey, down: Bool}
type QemuQmpKeyEvent = {type: Str, data: QemuQmpKeyData}

proc qmp_key_step(keys: List[Str], down: Bool) -> Result[qmp.QmpStep, Error] {
  let events: List[QemuQmpKeyEvent] = [
    {type: "key", data: {key: {type: "qcode", data: key}, down}}
    for key in keys
  ]
  Ok(.QmpExecute("input-send-event", json.encode({events})?, qmp.QmpMutation))
}

proc qmp_steps(operation: QmpOperation) -> Result[List[qmp.QmpStep], Error] {
  match operation {
    QmpReady => Ok([]),
    QmpScreenshot(output) => Ok([.QmpExecute("screendump", json.encode({filename: output.display()})?, qmp.QmpReadOnly)]),
    QmpInput => {
      let steps: List[qmp.QmpStep] = collect {
        for key in ["l", "a", "p", "u", "t", "a", "ret"] {
          yield @[qmp_key_step([key], true)?, .QmpDelay(40), qmp_key_step([key], false)?, .QmpDelay(40)]
        }

        for pair in [
          {key: "ctrl", down: true},
          {key: "d", down: true},
          {key: "d", down: false},
          {key: "ctrl", down: false},
        ] {
          yield qmp_key_step([pair.key], pair.down)?
        }
      }
      Ok(steps)
    },
    QmpInputModified => {
      let steps: List[qmp.QmpStep] = collect {
        for key in ["caps_lock", "l", "a", "p", "u", "t", "a", "caps_lock"] {
          yield @[qmp_key_step([key], true)?, .QmpDelay(40), qmp_key_step([key], false)?, .QmpDelay(40)]
        }

        for pair in [
          {key: "shift", down: true},
          {key: "1", down: true},
          {key: "1", down: false},
          {key: "shift", down: false},
        ] {
          yield @[qmp_key_step([pair.key], pair.down)?, .QmpDelay(40)]
        }

        for pair in [{key: "shift", down: true}, {key: "shift", down: false}] {
          yield @[qmp_key_step([pair.key], pair.down)?, .QmpDelay(40)]
        }

        yield @[qmp_key_step(["ret"], true)?, .QmpDelay(40), qmp_key_step(["ret"], false)?]
      }
      Ok(steps)
    },
  }
}

proc qemu_qmp(operation: QmpOperation, socket: Path, deadline: Int) {
  let now = time.monotonic()?
  return Err(types.LaputaError.Docker("QMP proof deadline expired")) when now >= deadline
  let limit = if deadline < now + 60000000000 { deadline } else { now + 60000000000 }
  match qmp.qmp_run_until(socket, qmp_steps(operation)?, limit) {
    Ok(_) => Ok(),
    Err(qmp.QmpError.Indeterminate {operation: _}) => Err(QmpFailure.OutcomeIndeterminate(operation)),
    Err(problem) => Err(problem),
  }
}

## Pause or resume a disposable guest without retrying an unknown outcome.
export enum QemuControl { QemuStop, QemuContinue }

## Send one pause or resume command over the native Unix stream.
export proc qemu_control(socket: Path, control: QemuControl) [net, process, time, error] -> Result[Unit, Error] {
  let command = match control { QemuStop => "stop", QemuContinue => "cont" }
  qmp.qmp_run(socket, [.QmpExecute(command, "{}", qmp.QmpMutation)], 5000)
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

## Combine QEMU's serial console and stderr log before scanning proof markers:
## fatal QEMU diagnostics can be emitted on stderr rather than serial.
export proc qemu_log_text(console_log: Path, qemu_log: Path) [fs, error] -> Result[Str, Error] {
  let console = if console_log.exists() { console_log.read_text()? } else { "" }
  let qemu = if qemu_log.exists() { qemu_log.read_text()? } else { "" }
  f"""{console}
{qemu}"""
}

## A screenshot is proof evidence only when QMP wrote nonempty image bytes.
export proc screenshot_is_valid(path_value: Path) [fs, error] -> Result[Bool, Error] {
  path_value.exists()? and path_value.is_file()? and path_value.metadata()?.size > 0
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

pure requested_captures(console: Str) -> List[Str] {
  [
    line[capture_request_prefix.byte_len()..].trim()
    for line in console.split("\n")
    if line.starts_with(capture_request_prefix) and capture_name.matches(line[capture_request_prefix.byte_len()..].trim())
  ]
}

proc verify_capture(name: Str, screenshot: Path, outputs: build.ProfileOutputs) {
  guard screenshot_is_valid(screenshot) else {
    return Err(types.LaputaError.Profile(f"QMP did not create a nonempty {name} screenshot; inspect {qemu_output_locations(outputs)}"))
  }
  match name {
    "ghostty-text" => text_pixels.check_terminal_text(screenshot.read_bytes()?)
    "play-text" => text_pixels.check_player_text(screenshot.read_bytes()?)
    else => Err(types.LaputaError.Profile(f"the guest requested a screenshot named {name} that no check owns"))
  }
}

## Where the screenshot a guest requested by name is written.
export pure capture_path(outputs: build.ProfileOutputs, name: Str) -> Path {
  fp"{outputs.root}/screenshot-{name}.ppm"
}

## Run a bounded headless proof, inject input through QMP, and validate its output.
export proc run_test(
  value: QemuConfig,
  profile: types.SystemProfile,
  outputs: build.ProfileOutputs,
) [fs, process, net, time, error] {
  if ! outputs.kernel.exists() or ! outputs.disk.exists() {
    return Err(types.LaputaError.Profile(f"{profile.name} image is missing; run laputa build first"))
  }

  outputs.console_log.remove()
  outputs.qemu_log.remove()
  outputs.qmp_socket.remove()
  outputs.screenshot.remove()
  let command = process.command_argv(
    value.qemu,
    append_kernel_words(qemu_command_argv(value, profile, outputs, types.Test), boot_selection_words("current", 1)),
    stdout: outputs.console_log,
    stderr: outputs.qemu_log,
  )
  let launched = spawn command?
  defer qemu_stop(launched)
  let deadline = time.monotonic()? + 180000000000
  var injected = false
  var screenshot_taken = false
  var captured: List[Str] = []

  while qemu_process_live(launched.pid) {
    if time.monotonic()? >= deadline {
      return Err(types.LaputaError.Profile(f"timed out waiting for {profile.name} proof; inspect {qemu_output_locations(outputs)}"))
    }
    let log_text = qemu_log_text(outputs.console_log, outputs.qemu_log)?
    let failed = proof.failure_marker(profile.proof, log_text)
    if failed != "" {
      return Err(
        types.LaputaError.Profile(f"QEMU proof failed with {failed}; inspect {qemu_output_locations(outputs)}"),
      )
    }

    if ! injected and outputs.qmp_socket.exists() and profile.proof.ready_marker in log_text {
      qemu_qmp_retry(QmpRetryReady, outputs.qmp_socket, deadline)
      let input_operation = match profile.proof.input_mode {
        types.ProofPlain => QmpInput
        types.ProofModifiers => QmpInputModified
      }
      qemu_qmp(input_operation, outputs.qmp_socket, deadline)
      injected = true
    }

    for name in requested_captures(log_text) {
      if ! (name in captured) {
        qemu_qmp_retry(QmpRetryScreenshot(capture_path(outputs, name)), outputs.qmp_socket, deadline)
        captured = [@captured, name]
        verify_capture(name, capture_path(outputs, name), outputs)
      }
    }

    if proof.succeeded(profile.proof, log_text) {
      if ! screenshot_taken {
        qemu_qmp_retry(QmpRetryScreenshot(outputs.screenshot), outputs.qmp_socket, deadline)
        if ! screenshot_is_valid(outputs.screenshot) {
          return Err(
            types.LaputaError.Profile(f"QMP did not create a nonempty screenshot; inspect {qemu_output_locations(outputs)}"),
          )
        }
        if ! screenshot_has_visual_marker(outputs.screenshot) {
          return Err(
            types.LaputaError.Profile(
              f"QMP screenshot does not contain the terminal visual marker; inspect {qemu_output_locations(outputs)}",
            ),
          )
        }

        screenshot_taken = true
      }

      if time.monotonic()? >= deadline {
        return Err(types.LaputaError.Profile(f"timed out waiting for {profile.name} proof; inspect {qemu_output_locations(outputs)}"))
      }
      qemu_stop(launched)
      let final_log = qemu_log_text(outputs.console_log, outputs.qemu_log)?
      proof.verify_console(profile.proof, final_log)

      print f"laputa test {profile.name}: ok"
      return
    }

    let remaining_ms = (deadline - time.monotonic()?) / 1000000
    if remaining_ms <= 0 {
      return Err(
        types.LaputaError.Profile(f"timed out waiting for {profile.name} proof; inspect {qemu_output_locations(outputs)}"),
      )
    }

    let pause_ms = if remaining_ms < 1000 { remaining_ms } else { 1000 }
    time.sleep(time.millis(pause_ms))
  }

  let _ = wait launched?
  let final_log = qemu_log_text(outputs.console_log, outputs.qemu_log)?
  match proof.verify_console(profile.proof, final_log) {
    Ok(_) => return Err(
      types.LaputaError.Profile(
        f"QEMU exited after guest proof before supervisor completion; inspect {qemu_output_locations(outputs)}",
      ),
    )
    Err(_) => return Err(
      types.LaputaError.Profile(f"QEMU exited before {profile.name} proof; inspect {qemu_output_locations(outputs)}"),
    )
  }
}

## Boot the profile's image headless and return the milliseconds until the guest prints the profile's ready marker. The root disk is attached with `snapshot=on`, so the image on disk is the same afterwards. A failure marker, a kernel panic, an early QEMU exit and the deadline are errors.
export proc run_until_ready(
  value: QemuConfig,
  profile: types.SystemProfile,
  outputs: build.ProfileOutputs,
  timeout_seconds: Int,
  kernel_boot: QemuKernelBoot = DirectKernel,
) [fs, process, time, error] -> Result[Int, Error] {
  let kernel_missing = match kernel_boot {
    DirectKernel => ! outputs.kernel.exists()?
    Firmware(_) => false
  }

  if kernel_missing or ! outputs.disk.exists() {
    return Err(types.LaputaError.Profile(f"{profile.name} image is missing; run laputa build first"))
  }

  outputs.console_log.remove()
  outputs.qemu_log.remove()
  outputs.qmp_socket.remove()
  let launched = spawn process.command_argv(
    value.qemu,
    append_kernel_words(qemu_command_argv(value, profile, outputs, types.Test, kernel_boot), boot_selection_words("current", 1)),
    stdout: outputs.console_log,
    stderr: outputs.qemu_log,
  )?
  defer qemu_stop(launched)
  let started = time.monotonic()?
  let deadline = started + timeout_seconds * 1000000000

  while qemu_process_live(launched.pid) {
    let log_text = qemu_log_text(outputs.console_log, outputs.qemu_log)?
    let failed = proof.failure_marker(profile.proof, log_text)

    if failed != "" {
      return Err(types.LaputaError.Profile(f"{profile.name} guest reported {failed}; inspect {qemu_output_locations(outputs)}"))
    }

    if profile.proof.ready_marker in log_text {
      return (time.monotonic()? - started) / 1000000
    }

    if time.monotonic()? >= deadline {
      return Err(types.LaputaError.Profile(f"timed out waiting for {profile.name} to be ready; inspect {qemu_output_locations(outputs)}"))
    }

    time.sleep(100ms)
  }

  Err(types.LaputaError.Profile(f"QEMU exited before {profile.name} was ready; inspect {qemu_output_locations(outputs)}"))
}

## QEMU argv for one boot. A profile generations directory selects that record's kernel and disk
## and names it on the kernel command line. Without one, the command line names no generation.
export proc boot_command_argv(
  value: QemuConfig,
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
export proc boot(value: QemuConfig, profile: types.SystemProfile, outputs: build.ProfileOutputs) [fs, process, time, error] -> Result[Unit, Error] {
  let generations = launcher.launcher_state(outputs.root)?

  if generations == null and (! outputs.kernel.exists() or ! outputs.disk.exists()) {
    return Err(types.LaputaError.Profile(f"{profile.name} image is missing; run laputa build first"))
  }

  let argv = boot_command_argv(value, profile, outputs, types.Interactive, generations)?
  let status = process.run(process.command_argv(value.qemu, argv))?
  if ! status.ok {
    return Err(types.LaputaError.Docker("interactive QEMU exited unsuccessfully"))
  }
}
