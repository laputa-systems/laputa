#!/bin/xsh
use installer.host
use installer.payload
use system.qemu
use vmlib.vm

proc parse_size(value: Str) -> Result[Int] {
  let trimmed = value.trim()

  return trimmed.split("G")[0] as Int * 1024 * 1024 * 1024 when trimmed.ends_with("G")

  return trimmed.split("M")[0] as Int * 1024 * 1024 when trimmed.ends_with("M")

  return trimmed.split("K")[0] as Int * 1024 when trimmed.ends_with("K")

  trimmed as Int
}

proc main() [fs, process, env, error] {
  let arch = "aarch64"
  let root = host.installer_env_path("LAPUTA_ROOT", fs.cwd()?)?
  let work = host.installer_env_path("LAPUTA_INSTALLER_WORK", fp"{root}/target/laputa-installer")?
  let installer_iso = host.installer_env_path("LAPUTA_INSTALLER_ISO", fp"{work}/laputa-installer-manual-aarch64.iso")?
  let installer_kernel = host.installer_env_path("LAPUTA_INSTALLER_KERNEL", fp"{work}/laputa-installer-aarch64.vmlinuz")?
  let target_image = host.installer_env_path("LAPUTA_INSTALLER_TARGET_IMAGE", fp"{work}/laputa-target-manual.img")?
  let target_size = host.installer_env_value("LAPUTA_INSTALLER_TARGET_SIZE", "16G") |> parse_size(_)?

  let kernel_cmdline = host.installer_env_value(
    "LAPUTA_KERNEL_CMDLINE",
    payload.payload_installer_kernel_cmdline(arch),
  ) |> host.installer_env_value(
    "LAPUTA_INSTALLER_KERNEL_CMDLINE",
    _,
  )

  let host_target = vm.host_target()?
  guard host_target.arch == arch else {
    fail f"installer-qemu-manual boots the {arch} installer image; host is {host_target.arch}"
  }
  let qemu_config = vm.qemu_config(host_target)?
  let xsh = host.installer_env_path("XSH_HOST", process.which("xsh")?)?
  let kernel_source = host.installer_env_value("LAPUTA_INSTALLER_KERNEL_SOURCE", "")

  let build_env = host.installer_build_environment(
    purpose: host.installer_manual_build_purpose(),
    xsh:,
    root:,
    work:,
    installer_iso:,
    installer_kernel:,
    profile: host.installer_profile()?,
    kernel_source: if kernel_source == "" { null } else { kernel_source },
  )

  host.installer_run_argv(xsh, ["xsh", fp"{root}/build-installer-image.xsh".display()], root, build_env)
  let installer_iso_meta = installer_iso.metadata()?
  let installer_kernel_meta = installer_kernel.metadata()?
  let _ = {installer_iso_meta, installer_kernel_meta}
  target_image.remove()
  target_image.write("")
  target_image.truncate(target_size)
  print "manual target disk:" $target_image
  print "inside the installer, run: setup-laputa"
  print "CI-sized disk run: setup-laputa --ci"

  let manual_argv = qemu.qemu_installer_argv(
    qemu_config,
    qemu.DirectKernel,
    kernel_cmdline,
    "",
    "256M",
    installer_kernel,
    installer_iso,
    target_image,
    qemu.SerialStdio,
  )
  host.installer_run_argv(qemu_config.qemu, manual_argv, root)
}
