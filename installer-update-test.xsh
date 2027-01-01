#!/bin/xsh
##! Prove laputa-update on the disk installer-qemu-test.xsh installed, from a store that this host serves.
use installer.host
use system.build as system_build
use system.installed_boot
use system.installed_generation_proof
use system.installed_update_proof
use system.installer_disk
use system.profile as system_profile
use system.qemu
use vmlib.vm

proc main() [fs, process, env, net, time, error] {
  let started = time.monotonic()?
  let root = host.installer_env_path("LAPUTA_ROOT", fs.cwd()?)?
  let host_target = vm.host_target()?
  guard host_target.arch == "x86_64" else { fail "installed generations need the x86_64 firmware loader" }
  let profile_name = host.installer_profile()?
  let installer_work = host.installer_env_path("LAPUTA_INSTALLER_WORK", fp"{root}/target/laputa-installer-x86_64-qemu")?
  let installed = host.installer_env_path("LAPUTA_INSTALLER_TARGET_IMAGE", fp"{installer_work}/laputa-target.img")?
  guard installed.exists()? else { fail f"{installed} is missing; run make installer-qemu-test first" }

  let config = vm.qemu_config(host_target)?
  let profile = system_profile.load_system_profile(profile_name, fp"{root}/profiles")?
  let built = system_build.outputs(fp"{root}/target/laputa/{profile_name}")
  let work = fp"{installer_work}/installed-update"
  work.remove()
  work.mkdir()
  let base = fp"{work}/base.qcow2"
  installer_disk.installer_disk_qcow2_from_raw(installed, base)
  let plan = installed_boot.InstalledBootPlan(
    config:,
    # The profile's own proof can reboot its guest. No program answers to this flag.
    profile: {...profile, proof: {...profile.proof, cmdline_flag: "LAPUTA_NO_PROFILE_PROOF"}},
    kernel_boot: qemu.Firmware(vm.firmware(config)?),
    kernel: built.kernel,
    work:,
    root_words: [],
    timeout_seconds: host.installer_env_value("LAPUTA_INSTALLER_QEMU_TIMEOUT", "600") as Int,
    proof_disk: null,
  )
  let result = installed_update_proof.prove_installed_update({
    plan: {plan, disk: installed, bundle_disk: base, panicking_disk: base},
    built,
    checkout: root,
    xsh: host.installer_env_path("XSH_HOST", process.which("xsh")?)?,
  }, base)?
  work.remove()
  let report = json.encode({peak_bytes: result.peak_bytes, delta_bytes: result.delta_bytes, full_bytes: result.full_bytes, total_ms: (time.monotonic()? - started) / 1000000})?
  print "LAPUTA_INSTALLED_UPDATE_OK" $report
}
