#!/bin/xsh
use installer.host
use installer.phase
use system.build as system_build
use system.build_store
use system.installed_boot
use system.installed_state_proof
use system.installer_proof
use system.profile as system_profile
use system.qemu
use system.types
use system.workstation_proof
use vmlib.vm

enum MediumFaultMode { Normal, Corrupt, ReadError }

proc medium_fault_mode() [env, error] -> Result[MediumFaultMode, Error] {
  match host.installer_env_value("LAPUTA_INSTALLER_MEDIUM_FAULT", "0") {
    "0" => .Normal
    "1" => .Corrupt
    "read-error" => .ReadError
    else => Err(error.failure("LAPUTA_INSTALLER_MEDIUM_FAULT must be 0, 1, or read-error"))
  }
}

enum TargetFaultMode { TargetNone, TargetSector(installer_proof.InstallerTargetFault), TargetDisconnect(installer_proof.InstallerDisconnectPoint), TargetPowerCut(installer_proof.InstallerPowerCutPoint) }

proc target_fault_mode() [env, error] -> Result[TargetFaultMode, Error] {
  match host.installer_env_value("LAPUTA_INSTALLER_TARGET_FAULT", "") {
    "" => .TargetNone
    "esp" => .TargetSector(installer_proof.Esp)
    "root" => .TargetSector(installer_proof.Root)
    "state" => .TargetSector(installer_proof.State)
    "disconnect" => .TargetDisconnect(.Copy)
    "disconnect-esp" => .TargetDisconnect(.EspWrite)
    "disconnect-grow" => .TargetDisconnect(.GrowWrite)
    "disconnect-state" => .TargetDisconnect(.StateWrite)
    "power-cut" => .TargetPowerCut(.RootCopy)
    "power-cut-reconstruction" => .TargetPowerCut(.Reconstruction)
    else => Err(error.failure("LAPUTA_INSTALLER_TARGET_FAULT must be esp, root, state, disconnect, disconnect-esp, disconnect-grow, disconnect-state, power-cut, or power-cut-reconstruction"))
  }
}

proc topology() [env, error] -> Result[installer_proof.InstallerTopology, Error] {
  match host.installer_env_value("LAPUTA_INSTALLER_TOPOLOGY", "virtio") {
    "virtio" => .VirtioControl
    "usb-sata" => .UsbSata
    else => Err(error.failure("LAPUTA_INSTALLER_TOPOLOGY must be virtio or usb-sata"))
  }
}

proc env_int(name: Str, fallback: Int) -> Result[Int] {
  host.installer_env_value(name, f"{fallback}") as Int
}

proc main(...argv: List[Str]) [fs, process, env, net, time, error] {
  let media_profile = host.installer_profile()?
  let target = host.installer_test_profile(media_profile, argv)?
  let profile_name = target.profile_name

  let total_started = time.monotonic()?
  let root = host.installer_env_path("LAPUTA_ROOT", fs.cwd()?)?
  let arch = host.installer_env_value("LAPUTA_INSTALLER_ARCH", "aarch64") |> host.installer_arch(_)?
  let work = host.installer_env_path("LAPUTA_INSTALLER_WORK", fp"{root}/target/laputa-installer-{arch}-qemu")?
  let installer_iso = host.installer_env_path("LAPUTA_INSTALLER_ISO", fp"{work}/laputa-installer-{arch}.iso")?
  let installer_kernel = host.installer_env_path("LAPUTA_INSTALLER_KERNEL", fp"{work}/laputa-installer-{arch}.vmlinuz")?
  let target_image = host.installer_env_path("LAPUTA_INSTALLER_TARGET_IMAGE", fp"{work}/laputa-target.img")?
  let installer_log = host.installer_env_path("LAPUTA_INSTALLER_QEMU_LOG", fp"{work}/qemu-installer.log")?
  let installer_qemu_log = fp"{work}/qemu-installer-qemu.log"

  let xsh = host.installer_env_path("XSH_HOST", process.which("xsh")?)?
  let timeout_seconds = env_int("LAPUTA_INSTALLER_QEMU_TIMEOUT", 600)?
  let growth_mib = env_int("LAPUTA_INSTALLER_GROWTH_MB", 256)?
  let declared = system_profile.load_system_profile(profile_name, fp"{root}/profiles")?
  let profile = {...declared, qemu_memory: host.installer_env_value("LAPUTA_INSTALLED_MEMORY", declared.qemu_memory)}
  let outputs = system_build.outputs(fp"{root}/target/laputa/{profile_name}")

  let request = {
    root,
    arch,
    media_profile,
    profile_choice: target.choice,
    profile,
    outputs,
    work,
    installer_iso,
    installer_kernel,
    target_image,
    installer_log,
    installer_qemu_log,
    xsh,
    timeout_seconds,
    growth_mib,
  }
  let mode = medium_fault_mode()?
  let target_fault = target_fault_mode()?
  guard mode == .Normal or target_fault == .TargetNone else { fail "medium and target faults cannot be combined" }
  if target_fault != .TargetNone {
    installer_proof.installer_proof_build(root, arch, work, installer_iso, installer_kernel, media_profile, xsh, installer_proof.proof_first_boot(root, profile))
    match target_fault {
      TargetSector(fault) => installer_proof.installer_proof_target_write_error(request, fault)
      TargetDisconnect(point) => installer_proof.installer_proof_target_disconnect(request, point)
      TargetPowerCut(point) => {
        let interrupted = installer_proof.installer_proof_target_power_cut(request, point)?
        installer_proof.installer_proof_power_cut_recovery(request, interrupted)
      }
      TargetNone => {}
    }
    return
  }
  if mode != .Normal {
    installer_proof.installer_proof_build(root, arch, work, installer_iso, installer_kernel, media_profile, xsh, installer_proof.proof_first_boot(root, profile))
    match mode {
      Corrupt => installer_proof.installer_proof_medium_fault(request)
      ReadError => installer_proof.installer_proof_medium_read_error(request)
      Normal => {}
    }
    return
  }

  if topology()? == .UsbSata {
    guard mode == .Normal and target_fault == .TargetNone else { fail "the USB SATA proof takes no fault" }
    let install = installer_proof.installer_proof_build_and_install(request, .UsbSata)?
    let ready_ms = installer_proof.installer_proof_sata_reboot(request, workstation_proof.proof_disk(profile, root, work)?)?
    for report in install.reports {
      print f"  {phase.phase_name(report.phase)} {report.ms} ms"
    }
    let timing = json.encode({
      profile: profile_name,
      boot: "usb-sata",
      build_ms: install.build_ms,
      install_ms: install.install_ms,
      ready_ms,
      total_ms: (time.monotonic()? - total_started) / 1000000,
      receipt_sha256: install.receipt_sha256,
      iso_sha256: hash.sha256(installer_iso)?.hex(),
    })?
    print "LAPUTA_INSTALLER_TIMING" $timing
    return
  }

  let install = installer_proof.installer_proof_build_and_install(request)?

  let output_lease = build_store.lease_path(outputs.disk)?
  defer {
    if let held = output_lease {
      let _ = build_store.release_build(held)
    }
  }

  installer_proof.installer_proof_check_large_grow(root, work, arch, outputs.disk)

  let boot_outputs = {...system_build.outputs(work), disk: target_image, kernel: outputs.kernel}
  # An injected kernel gets no words from the installed loader, and the installer gives each root its own PARTUUID. The label is what an installed aarch64 kernel's built-in command line selects.
  let root_words = match install.kernel_boot {
    qemu.DirectKernel => ["root=PARTLABEL=LAPUTA_ROOT"]
    qemu.Firmware(_) => []
  }
  let proof = workstation_proof.proof_disk(profile, root, work)?
  print "installed disk qemu argv:" qemu.qemu_command_argv(install.qemu_config, profile, boot_outputs, types.Test, install.kernel_boot, state: qemu.InstalledState).join(" ") $root_words.join(" ")
  let plan = {
    config: install.qemu_config,
    profile,
    kernel_boot: install.kernel_boot,
    kernel: outputs.kernel,
    work: fp"{work}/installed-state",
    root_words,
    timeout_seconds,
    proof_disk: proof,
  }
  let state = installed_state_proof.prove_installed_state({plan, disk: target_image, root, work, arch})?
  print "LAPUTA_INSTALLED_STATE_OK" json.encode(state)?

  # The profile's own disk image boots the same way the installed disk does, with a maintained profile's state on a second disk.
  if ! profile.development {
    fp"{outputs.root}/state.ext4".remove(missing_ok: true)
    run LAPUTA_XSH=$xsh $xsh fp"{root}/tests/integration/maintained_guest.xsh" -- --state-disk $outputs.root
  }
  let disk_ready_ms = match install.kernel_boot {
    qemu.DirectKernel => 0
    qemu.Firmware(_) => {
      print "profile disk qemu argv:" qemu.qemu_command_argv(install.qemu_config, profile, outputs, types.Test, install.kernel_boot).join(" ")
      if proof == null {
        qemu.run_until_ready(install.qemu_config, profile, outputs, timeout_seconds, install.kernel_boot)?
      } else {
        let boot = workstation_proof.start_from_image({...plan, work}, "profile-disk", outputs.disk)?
        defer vm.stop(boot.guest)
        installed_boot.await_marker(boot, profile.proof.ready_marker, qemu.profile_failure_markers(profile))?
      }
    }
  }
  let total_ms = (time.monotonic()? - total_started) / 1000000

  print "installer phases:"
  for report in install.reports {
    print f"  {phase.phase_name(report.phase)} {report.ms} ms"
  }
  let boot = match install.kernel_boot {
    qemu.DirectKernel => "kernel"
    qemu.Firmware(_) => "firmware"
  }
  let timing = json.encode({
    profile: profile_name,
    boot,
    build_ms: install.build_ms,
    install_ms: install.install_ms,
    ready_ms: state.ready_ms,
    restarted_ms: state.restarted_ms,
    rescue_ms: state.rescue_ms,
    disk_ready_ms,
    total_ms,
    receipt_sha256: install.receipt_sha256,
    iso_sha256: hash.sha256(installer_iso)?.hex(),
  })?
  print "LAPUTA_INSTALLER_TIMING" $timing
  print "installer qemu logs:" $installer_log $installer_qemu_log fp"{work}/installed-state"
}
