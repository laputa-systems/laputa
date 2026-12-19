#!/bin/xsh
use installer.host
use installer.payload
use installer.phase
use system.build as system_build
use system.profile as system_profile
use system.qemu
use system.types
use vmlib.vm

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

proc ensure_dir(path_value: Path) {
  return when path_value.exists()

  path_value.mkdir()
}

proc ensure_file(path_value: Path, kind: Str) {
  return when path_value.exists()

  return Err(InstallerQemuTestError.Failed(kind:, message: f"missing {path_value}"))
}

proc print_log_tail(log: Path, lines: Int) {
  guard log.exists() else {
    return
  }

  match log.read_text() {
    Ok(text) => {
      let all = text.replace("\r", with: "").lines()
      let kept = if all.len() <= lines { all } else { all[all.len() - lines..] }
      print f"--- {log} tail ---"
      print kept.join("\n")
    }
    Err(_) => {
      print f"--- {log} (unreadable) ---"
    }
  }
}

proc print_failure_logs(console_log: Path, qemu_log: Path) {
  print_log_tail(console_log, 120)
  print_log_tail(qemu_log, 120)
}

pure qemu_memory(arch: Str) -> Str {
  return "512M" when arch == "x86_64"

  "256M"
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
  let installer_qemu_log = fp"{work}/qemu-installer-qemu.log"

  let host_target = vm.host_target()?
  guard arch == host_target.arch else {
    return Err(InstallerQemuTestError.Failed(kind: "arch", message: f"installer guest {arch} does not match host {host_target.arch}"))
  }
  let qemu_config = vm.qemu_config(host_target)?
  let kernel_boot = if arch == "x86_64" { qemu.Firmware(vm.firmware(qemu_config)?) } else { qemu.DirectKernel }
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

  let installer_argv = qemu.qemu_installer_argv(
    qemu_config,
    kernel_boot,
    payload.payload_installer_kernel_cmdline(arch),
    rejected_extra_word,
    qemu_memory(arch),
    installer_kernel,
    installer_iso,
    target_image,
    qemu.SerialFile(installer_log),
  )
  print "installer qemu argv:" installer_argv.join(" ")

  let guest = vm.start(qemu_config.qemu, installer_argv, installer_log, installer_qemu_log)?
  defer vm.stop(guest)
  let watch_started = time.monotonic()?
  let failures = ["LAPUTA_INSTALLER_CI_FAILED", "Kernel panic", "not syncing", "Attempted to kill init"]
  let seen = match vm.watch(guest, "LAPUTA_INSTALLER_CI_OK", failures, watch_started, watch_started + timeout_seconds * 1000000000) {
    Ok(seen) => seen
    Err(vm.VmError.GuestFailed {marker}) => {
      print_failure_logs(installer_log, installer_qemu_log)
      print f"failure marker: {marker}"
      return Err(InstallerQemuTestError.Failed(kind: "qemu", message: f"failed while waiting for LAPUTA_INSTALLER_CI_OK"))
    }
    Err(vm.VmError.Deadline {phase: _}) => {
      print_failure_logs(installer_log, installer_qemu_log)
      return Err(InstallerQemuTestError.Failed(kind: "qemu-timeout", message: f"timed out waiting for LAPUTA_INSTALLER_CI_OK"))
    }
    Err(vm.VmError.Exited {phase: _, status: _}) => {
      print_failure_logs(installer_log, installer_qemu_log)
      return Err(InstallerQemuTestError.Failed(kind: "qemu-exit", message: f"qemu exited before LAPUTA_INSTALLER_CI_OK"))
    }
    Err(problem) => {
      print_failure_logs(installer_log, installer_qemu_log)
      return Err(problem)
    }
  }
  if seen.exited == null {
    let _ = vm.wait_exit(guest, time.monotonic()? + 2000000000)
  }
  if qemu.qemu_reports_failure(vm.qemu_log_text(installer_log, installer_qemu_log)?, ["Kernel panic", "not syncing", "Attempted to kill init"]) {
    print_failure_logs(installer_log, installer_qemu_log)
    return Err(InstallerQemuTestError.Failed(kind: "qemu", message: f"LAPUTA_INSTALLER_CI_OK was followed by a kernel panic"))
  }
  vm.stop(guest)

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
  print "installer qemu logs:" $installer_log $installer_qemu_log $boot_outputs.console_log $boot_outputs.qemu_log
}
