#!/bin/xsh
##! Prove generation activation, rollback, and loader power cuts on the disk installer-qemu-test.xsh installed.
##! LAPUTA_SECOND_BUNDLE names a published profile bundle whose kernel differs from the installed one.
use installer.host
use system.build as system_build
use system.installed_generation_proof
use system.profile as system_profile
use system.qemu
use vmlib.vm

proc require_file(file: Path, remedy: Str) {
  guard file.exists()? and file.is_file()? else { fail f"{file} is missing; {remedy}" }
}

proc main() [fs, process, env, net, time, error] {
  let started = time.monotonic()?
  let root = host.installer_env_path("LAPUTA_ROOT", fs.cwd()?)?
  let host_target = vm.host_target()?
  guard host_target.arch == "x86_64" else { fail "installed generations need the x86_64 firmware loader" }
  let profile_name = host.installer_profile()?
  let work = host.installer_env_path("LAPUTA_INSTALLER_WORK", fp"{root}/target/laputa-installer-x86_64-qemu")?
  let disk = host.installer_env_path("LAPUTA_INSTALLER_TARGET_IMAGE", fp"{work}/laputa-target.img")?
  let bundle = host.installer_env_path("LAPUTA_SECOND_BUNDLE", p"")?
  guard bundle != p"" else { fail "LAPUTA_SECOND_BUNDLE is required" }
  require_file(disk, "run make installer-qemu-test first")

  let panicking = fp"{work}/panicking-bundle"
  installed_generation_proof.write_panicking_bundle(bundle, panicking)
  defer panicking.remove()
  let config = vm.qemu_config(host_target)?
  let result = installed_generation_proof.prove_installed_generation({
    plan: {
      config,
      profile: system_profile.load_system_profile(profile_name, fp"{root}/profiles")?,
      kernel_boot: qemu.Firmware(vm.firmware(config)?),
      kernel: system_build.outputs(fp"{root}/target/laputa/{profile_name}").kernel,
      work: fp"{work}/installed-generation",
      root_words: [],
      timeout_seconds: host.installer_env_value("LAPUTA_INSTALLER_QEMU_TIMEOUT", "600") as Int,
    },
    disk,
    bundle_disk: installed_generation_proof.write_bundle_disk(bundle, work)?,
    panicking_disk: installed_generation_proof.write_bundle_disk(panicking, work, "panicking-bundle")?,
  })?
  for cut in result.cuts {
    print f"cut at {cut.step}: settled on {cut.release} from {cut.root}{if cut.finished { ", finished by early boot" } else { "" }}"
  }
  let report = json.encode({first: result.first, second: result.second, cuts: result.cuts.len(), total_ms: (time.monotonic()? - started) / 1000000})?
  print "LAPUTA_INSTALLED_GENERATION_OK" $report
}
