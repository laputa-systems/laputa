#!/bin/xsh
##! Prove generation activation, rollback, and loader power cuts on the disk installer-qemu-test.xsh installed.
##! LAPUTA_SECOND_BUNDLE names a published profile bundle whose kernel differs from the installed one.
use installer.host
use system.build as system_build
use system.installed_generation_proof
use system.installer_disk
use system.profile as system_profile
use system.qemu
use vmlib.vm

const bundle_files = ["generation.json", "vmlinuz", "disk.img"]
const bundle_slack_mib = 64

proc require_file(file: Path, remedy: Str) {
  guard file.exists()? and file.is_file()? else { fail f"{file} is missing; {remedy}" }
}

proc write_bundle_disk(bundle: Path, work: Path) -> Result[Path, Error] {
  let staging = fp"{work}/second-bundle"
  let raw = fp"{work}/second-bundle.ext4"
  let output = fp"{work}/second-bundle.qcow2"
  staging.remove()
  staging.mkdir(parents: true)
  defer staging.remove()
  var size = 0
  for name in bundle_files {
    let source = fp"{bundle}/{name}"
    require_file(source, "LAPUTA_SECOND_BUNDLE must name a published profile bundle")
    let _ = fs.copy_file(source, fp"{staging}/{name}", sparse: "auto")?
    size += source.metadata()?.size
  }

  raw.remove()
  let formatter = process.which("mkfs.ext4") ?? p"/sbin/mkfs.ext4"
  let mib = size / 1MiB + size / 20MiB + bundle_slack_mib
  run $formatter "-q" "-F" "-d" $staging $raw f"{mib}M"
  installer_disk.installer_disk_qcow2_from_raw(raw, output)
  raw.remove()
  output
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
    bundle_disk: write_bundle_disk(bundle, work)?,
  })?
  for cut in result.cuts {
    print f"cut at {cut.step}: booted {cut.release} from {cut.root}"
  }
  let report = json.encode({first: result.first, second: result.second, cuts: result.cuts.len(), total_ms: (time.monotonic()? - started) / 1000000})?
  print "LAPUTA_INSTALLED_GENERATION_OK" $report
}
