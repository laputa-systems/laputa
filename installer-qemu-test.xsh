#!/bin/xsh
use installer.host
use installer.payload
use installer.phase
use system.build as system_build
use system.profile as system_profile
use system.qemu
use system.types

error InstallerQemuTestError = Failed(kind: Str, message: Str)

const rejected_extra_word = "init=/laputa-rejected-extra"

const stub_dropped_word_line = "laputa stub: dropped an SMBIOS word that is not LAPUTA_NAME=value"

const LARGE_GROW_BYTES = 25769803776

pure ceil_div(value: Int, divisor: Int) -> Int {
  (value + divisor - 1) / divisor
}

proc env_int(name: Str, fallback: Int) -> Result[Int] {
  host.installer_env_value(name, f"{fallback}") as Int
}

proc command_path(name: Str) -> Result[Path] {
  return fp"{name}" when "/" in name

  process.which(name)?
}

proc ensure_dir(path_value: Path) {
  return when path_value.exists()

  path_value.mkdir()
}

proc ensure_file(path_value: Path, kind: Str) {
  return when path_value.exists()

  return Err(InstallerQemuTestError.Failed(kind:, message: f"missing {path_value}"))
}

proc process_live(kill: Path, pid: Int, cwd: Path) -> Result[Bool] {
  let status = process.run(process.command_argv(kill, ["kill", "-0", f"{pid}"], cwd, {}))?
  status.ok
}

proc terminate_if_live(pid: Int) {
  guard pid > 0 else {
    return
  }

  match process.kill(pid, signal: "TERM") {
    Ok(_) | Err(_) => {}
  }
}

proc dump_tail(tail: Path, log: Path, lines: Int) {
  guard log.exists() else {
    return
  }

  if let Ok(out) = try run.text $tail "-n" $lines $log {
    if out != "" {
      print $out
    }
  }
}

proc has_line_marker(log: Path, marker: Str) -> Result[Bool] {
  guard log.exists() else {
    return false
  }

  let body = log.read_text()?.replace("\r", with: "")

  for line in body.lines() {
    return true when line.trim() == marker
  }

  false
}

proc has_panic(log: Path) -> Result[Bool] {
  guard log.exists() else {
    return false
  }

  let body = log.read_text()?
  "Kernel panic" in body or "not syncing" in body or "Attempted to kill init" in body
}

proc wait_for_marker(
  pid: Int,
  kill: Path,
  tail: Path,
  log: Path,
  ok: Str,
  failed: Str,
  timeout_seconds: Int,
  cwd: Path,
) {
  var elapsed = 0

  while process_live(kill, pid, cwd) {
    if has_line_marker(log, ok) {
      time.sleep(2s)

      if has_panic(log) {
        dump_tail(tail, log, 120)
        terminate_if_live(pid)
        return Err(InstallerQemuTestError.Failed(kind: "qemu", message: f"{ok} was followed by a kernel panic"))
      }

      terminate_if_live(pid)
      return
    }

    if has_line_marker(log, failed) or has_panic(log) {
      dump_tail(tail, log, 120)
      terminate_if_live(pid)
      return Err(InstallerQemuTestError.Failed(kind: "qemu", message: f"failed while waiting for {ok}"))
    }

    if elapsed >= timeout_seconds {
      dump_tail(tail, log, 120)
      terminate_if_live(pid)
      return Err(InstallerQemuTestError.Failed(kind: "qemu-timeout", message: f"timed out waiting for {ok}"))
    }

    time.sleep(1s)
    elapsed += 1
  }

  dump_tail(tail, log, 120)
  return Err(InstallerQemuTestError.Failed(kind: "qemu-exit", message: f"qemu exited before {ok}"))
}

pure qemu_machine(arch: Str) -> Str {
  return "pc" when arch == "x86_64"

  "virt"
}

pure qemu_cpu(arch: Str) -> Str {
  return "max" when arch == "x86_64"

  "neoverse-n2"
}

pure qemu_block_device(arch: Str, drive: Str) -> Str {
  return f"virtio-blk-pci,drive={drive}" when arch == "x86_64"

  f"virtio-blk-device,drive={drive}"
}

pure qemu_net_device(arch: Str) -> Str {
  return "virtio-net-pci,netdev=net0" when arch == "x86_64"

  "virtio-net-device,netdev=net0"
}

pure qemu_rng_device(arch: Str) -> Str {
  return "virtio-rng-pci,rng=rng0" when arch == "x86_64"

  "virtio-rng-device,rng=rng0"
}

pure qemu_memory(arch: Str) -> Str {
  return "512M" when arch == "x86_64"

  "256M"
}

pure qemu_accel_args(arch: Str) -> List[Str] {
  return ["-accel", "kvm"] when arch == "x86_64"

  []
}

pure qemu_console_args(log: Path) -> List[Str] {
  ["-display", "none", "-serial", f"file:{log}", "-monitor", "none"]
}

# x86-64 boots the media through UEFI firmware from its ESP; aarch64, which has no EFI stub yet, still has QEMU inject the kernel and the installer command line. The firmware boot offers the stub a word it must drop: if the stub took it, the installer would have no init and never report.
pure installer_kernel_args(kernel_boot: qemu.QemuKernelBoot, arch: Str, installer_kernel: Path) -> List[Str] {
  match kernel_boot {
    qemu.DirectKernel => ["-kernel", installer_kernel.display(), "-append", payload.payload_installer_kernel_cmdline(arch)]
    qemu.Firmware(firmware) => qemu.qemu_firmware_argv(firmware, rejected_extra_word)
  }
}

pure qemu_installer_args(
  arch: Str,
  target: qemu.QemuTarget,
  qemu_name: Str,
  kernel_boot: qemu.QemuKernelBoot,
  installer_kernel: Path,
  installer_iso: Path,
  target_image: Path,
  installer_log: Path,
) -> List[Str] {
  let base = if arch == "aarch64" { [qemu_name, "-M", target.machine] } else { [qemu_name, "-M", qemu_machine(arch)].extend(qemu_accel_args(arch)) }
  let boot_order = match kernel_boot {
    qemu.DirectKernel => ""
    qemu.Firmware(_) => ",bootindex=0"
  }

  let with_devices = base.extend(
    [
      "-cpu",
      if arch == "aarch64" { target.cpu } else { qemu_cpu(arch) },
      "-m",
      qemu_memory(arch),
      "-object",
      "rng-random,filename=/dev/urandom,id=rng0",
      "-device",
      qemu_rng_device(arch),
      @installer_kernel_args(kernel_boot, arch, installer_kernel),
      "-drive",
      f"if=none,id=installer,format=raw,file={installer_iso}",
      "-device",
      f"{qemu_block_device(arch, "installer")}{boot_order}",
      "-drive",
      f"if=none,id=target,format=raw,file={target_image}",
      "-device",
      qemu_block_device(arch, "target"),
      "-netdev",
      "user,id=net0",
      "-device",
      qemu_net_device(arch),
    ],
  )

  with_devices.extend(qemu_console_args(installer_log))
}


## The CI target disk: the 1 MiB GPT lead, the ESP, the 8 MiB CI swap, the root
## filesystem image with room to grow, and the 1 MiB tail and alignment the
## installer reserves.
pure target_disk_mib(esp_mib: Int, image_mib: Int, growth_mib: Int) -> Int {
  1 + esp_mib + 8 + image_mib + growth_mib + 2
}

proc clean_build_state(work: Path) {
  for name in ["rootfs-installer", "rootfs-tools", "packages"] {
    fp"{work}/{name}".remove()
  }
}

proc build_installer(
  root: Path,
  arch: Str,
  work: Path,
  installer_iso: Path,
  installer_kernel: Path,
  profile_name: Str,
  xsh: Path,
) {
  let kernel_source = host.installer_env_value("LAPUTA_INSTALLER_KERNEL_SOURCE", "")

  let build_env = host.installer_build_environment(
    purpose: host.installer_qemu_proof_build_purpose(),
    xsh:,
    root:,
    work:,
    installer_iso:,
    installer_kernel:,
    profile: profile_name,
    kernel_source: if kernel_source == "" { null } else { kernel_source },
  )

  host.installer_run_argv(xsh, ["xsh", fp"{root}/build-installer-common.xsh".display(), "--", arch], root, build_env)
}

# The console lines the installer printed, each one parsed.
proc installer_phase_reports(log: Path) -> Result[List[phase.PhaseReport]] {
  let lines = log.read_text()?.replace("\r", with: "").lines()
  [phase.phase_parse(line)? for line in lines if phase.phase_is_report(line)]
}

# The installer reports each phase once, every one succeeded, and the receipt it read back from the installed root is the profile's.
proc check_phase_reports(reports: List[phase.PhaseReport], receipt_sha256: Str) {
  for expected in phase.phase_all() {
    let seen = [report for report in reports if report.phase == expected]

    guard seen.len() == 1 else {
      return Err(InstallerQemuTestError.Failed(kind: "phase", message: f"expected one report for each install phase, saw {seen.len()} for {phase.phase_name(expected)}"))
    }

    guard seen[0].ok else {
      return Err(InstallerQemuTestError.Failed(kind: "phase", message: f"install phase {phase.phase_name(expected)} failed"))
    }

    if expected == .Receipt and seen[0].detail.sha256 != receipt_sha256 {
      return Err(InstallerQemuTestError.Failed(kind: "receipt", message: f"installed receipt {seen[0].detail.sha256} is not the profile's {receipt_sha256}"))
    }
  }
}

# Check the grown root filesystem read-only with the packaged e2fsck, on the partition the installer wrote, in the target disk image.
proc check_installed_filesystem(work: Path, arch: Str, target_image: Path) {
  let entry = bytes.read_at(target_image, 2 * 512 + 2 * 128, 128)?
  let root_start = bytes.unpack_le(entry, 8, offset: 32)? * 512
  check_clean(work, arch, f"{target_image}?offset={root_start}", "the grown root filesystem is not clean")
}

# The installer's e2fsck, run through the installer root's musl loader, must find the filesystem at TARGET clean.
proc check_clean(work: Path, arch: Str, target: Str, failure: Str) {
  let loader = fp"{work}/rootfs-installer/usr/lib/ld-musl-{arch}.so.1"
  let e2fsck = fp"{work}/rootfs-installer/usr/bin/e2fsck"
  ensure_file(loader, "e2fsck-loader")
  ensure_file(e2fsck, "e2fsck")
  let checked = run.capture --text $loader $e2fsck "-fn" $target
  print $checked.stdout

  guard checked.status.ok else {
    print $checked.stderr
    return Err(InstallerQemuTestError.Failed(kind: "e2fsck", message: failure))
  }
}

# Grow a copy of the profile image far past the proof disk's 256 MiB with the packaged resize2fs. The image has no reserved GDT blocks and its groups are 128 MiB, so a large grow moves metadata in every group, which the install proof's small grow does not.
proc check_large_grow(work: Path, arch: Str, rootfs: Path) {
  let loader = fp"{work}/rootfs-installer/usr/lib/ld-musl-{arch}.so.1"
  let resize2fs = fp"{work}/rootfs-installer/usr/bin/resize2fs"
  ensure_file(resize2fs, "resize2fs")
  let copy = fp"{work}/large-grow.ext4"
  rootfs.copy(to: copy, overwrite: true)
  defer copy.remove()
  copy.truncate(LARGE_GROW_BYTES)
  let grown = run.capture --text $loader $resize2fs $copy

  guard grown.status.ok else {
    print $grown.stderr
    return Err(InstallerQemuTestError.Failed(kind: "resize2fs", message: f"resize2fs could not grow the profile image to {LARGE_GROW_BYTES} bytes"))
  }

  check_clean(work, arch, copy.display(), "the profile image grown to 24 GiB is not clean")
}

proc main(...argv: List[Str]) [fs, process, env, time, error] {
  guard argv.is_empty() else {
    return Err(
      InstallerQemuTestError.Failed(kind: "argv", message: "installer-qemu-test.xsh does not accept arguments"),
    )
  }

  let total_started = time.monotonic()?
  let root = host.installer_env_path("LAPUTA_ROOT", fs.cwd()?)?
  let arch = host.installer_env_value("LAPUTA_INSTALLER_ARCH", "aarch64") |> host.installer_arch(_)?
  let profile_name = host.installer_profile()?
  let work = host.installer_env_path("LAPUTA_INSTALLER_WORK", fp"{root}/target/laputa-installer-{arch}-qemu")?
  let installer_iso = host.installer_env_path("LAPUTA_INSTALLER_ISO", fp"{work}/laputa-installer-{arch}.iso")?
  let installer_kernel = host.installer_env_path("LAPUTA_INSTALLER_KERNEL", fp"{work}/laputa-installer-{arch}.vmlinuz")?
  let target_image = host.installer_env_path("LAPUTA_INSTALLER_TARGET_IMAGE", fp"{work}/laputa-target.img")?
  let installer_log = host.installer_env_path("LAPUTA_INSTALLER_QEMU_LOG", fp"{work}/qemu-installer.log")?

  let qemu_name = if arch == "x86_64" {
    host.installer_env_value("QEMU_SYSTEM_X86_64", "qemu-system-x86_64")
  } else {
    host.installer_env_value("QEMU_SYSTEM_AARCH64", "qemu-system-aarch64")
  }

  let host_target = qemu.host_qemu_target()?
  guard arch == host_target.arch else {
    return Err(InstallerQemuTestError.Failed(kind: "arch", message: f"installer guest {arch} does not match host {host_target.arch}"))
  }
  let qemu_path = command_path(qemu_name)?
  let qemu_config = {...qemu.qemu_config(host_target)?, qemu: qemu_path}
  let kernel_boot = if arch == "x86_64" { qemu.Firmware(qemu.qemu_firmware(qemu_config)?) } else { qemu.DirectKernel }
  let kill = command_path("kill")?
  let tail = command_path("tail")?
  let xsh = host.installer_env_path("XSH_HOST", process.which("xsh")?)?
  let timeout_seconds = env_int("LAPUTA_INSTALLER_QEMU_TIMEOUT", 600)?
  let growth_mib = env_int("LAPUTA_INSTALLER_GROWTH_MB", 256)?
  let profile = system_profile.load_system_profile(profile_name, fp"{root}/profiles")?
  let outputs = system_build.outputs(fp"{root}/target/laputa/{profile_name}")
  ensure_file(outputs.rootfs, "profile-rootfs")
  ensure_file(outputs.generation, "profile-receipt")
  ensure_dir(work)
  clean_build_state(work)

  let build_started = time.monotonic()?
  build_installer(root, arch, work, installer_iso, installer_kernel, profile_name, xsh)
  let build_ms = (time.monotonic()? - build_started) / 1000000
  ensure_file(installer_iso, "installer-iso")
  ensure_file(installer_kernel, "installer-kernel")
  target_image.remove()
  installer_log.remove()
  let target_esp_mib = host.installer_env_value("LAPUTA_TARGET_ESP_MB", "16") as Int
  let image_mib = ceil_div(outputs.rootfs.metadata()?.size, 1MiB)
  target_image.write("")
  target_image.truncate(target_disk_mib(target_esp_mib, image_mib, growth_mib) * 1MiB)

  let install_started = time.monotonic()?

  let installer_argv = qemu_installer_args(arch, host_target, qemu_name, kernel_boot, installer_kernel, installer_iso, target_image, installer_log)
  print "installer qemu argv:" installer_argv.join(" ")

  let installer = spawn process.command_argv(
    qemu_path,
    installer_argv,
    cwd: root,
    env: {},
    stderr: p"/dev/null",
  )?

  defer terminate_if_live(installer.pid)

  wait_for_marker(
    installer.pid,
    kill,
    tail,
    installer_log,
    "LAPUTA_INSTALLER_CI_OK",
    "LAPUTA_INSTALLER_CI_FAILED",
    timeout_seconds,
    root,
  )

  let install_ms = (time.monotonic()? - install_started) / 1000000
  let receipt_sha256 = hash.sha256(outputs.generation)?.hex()
  let reports = installer_phase_reports(installer_log)?
  check_phase_reports(reports, receipt_sha256)
  match kernel_boot {
    qemu.DirectKernel => {}
    qemu.Firmware(_) => {
      guard stub_dropped_word_line in installer_log.read_text()? else {
        return Err(InstallerQemuTestError.Failed(kind: "stub", message: f"the EFI stub did not report dropping {rejected_extra_word}"))
      }
    }
  }
  check_installed_filesystem(work, arch, target_image)
  check_large_grow(work, arch, outputs.rootfs)

  let boot_outputs = {...system_build.outputs(work), disk: target_image, kernel: outputs.kernel}
  print "installed disk qemu argv:" qemu.qemu_command_argv(qemu_config, profile, boot_outputs, types.Test, kernel_boot).join(" ")
  let ready_ms = qemu.run_until_ready(qemu_config, profile, boot_outputs, timeout_seconds, kernel_boot)?

  # The profile's own disk image boots the same way the installed disk does.
  let disk_ready_ms = match kernel_boot {
    qemu.DirectKernel => 0
    qemu.Firmware(_) => {
      print "profile disk qemu argv:" qemu.qemu_command_argv(qemu_config, profile, outputs, types.Test, kernel_boot).join(" ")
      qemu.run_until_ready(qemu_config, profile, outputs, timeout_seconds, kernel_boot)?
    }
  }
  let total_ms = (time.monotonic()? - total_started) / 1000000

  print "installer phases:"
  for report in reports {
    print f"  {phase.phase_name(report.phase)} {report.ms} ms"
  }
  let boot = match kernel_boot {
    qemu.DirectKernel => "kernel"
    qemu.Firmware(_) => "firmware"
  }
  let timing = json.encode({profile: profile_name, boot, build_ms, install_ms, ready_ms, disk_ready_ms, total_ms, receipt_sha256})?
  print "LAPUTA_INSTALLER_TIMING" $timing
  print "installer qemu logs:" $installer_log $boot_outputs.console_log
}
