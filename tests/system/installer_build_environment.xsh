use installer.host
use installer.installation_profile as installation

proc environment_for(purpose: host.InstallerBuildPurpose, kernel_source: Str?) -> Record {
  host.installer_build_environment(
    purpose,
    fp"/tools/xsh",
    fp"/laputa",
    fp"/laputa/target/work",
    fp"/laputa/target/work/installer.iso",
    fp"/laputa/target/work/kernel",
    "qemu-tinyland-ghostty",
    kernel_source,
  )
}

test test_installer_build_environment_names_the_deployed_profile_and_the_ci_mode [error] {
  let manual = environment_for(host.installer_manual_build_purpose(), null)
  let proof = environment_for(host.installer_qemu_proof_build_purpose(), null)

  for environment in [manual, proof] {
    assert environment.get("XSH_HOST")?.require(Str)? == "/tools/xsh"
    assert environment.get("LAPUTA_ROOT")?.require(Str)? == "/laputa"
    assert environment.get("LAPUTA_INSTALLER_WORK")?.require(Str)? == "/laputa/target/work"
    assert environment.get("LAPUTA_INSTALLER_ISO")?.require(Str)? == "/laputa/target/work/installer.iso"
    assert environment.get("LAPUTA_INSTALLER_KERNEL")?.require(Str)? == "/laputa/target/work/kernel"
    assert environment.get("LAPUTA_INSTALLER_PROFILE")?.require(Str)? == "qemu-tinyland-ghostty"
    assert "LAPUTA_INSTALLER_KERNEL_SOURCE" not in environment.keys()
  }

  assert manual.get("LAPUTA_INSTALLER_CI")?.require(Str)? == "0"
  assert proof.get("LAPUTA_INSTALLER_CI")?.require(Str)? == "1"
}

test test_installer_build_environment_passes_a_kernel_source_through [error] {
  for purpose in [host.installer_manual_build_purpose(), host.installer_qemu_proof_build_purpose()] {
    let environment = environment_for(purpose, "/kernels/local.bzImage")
    assert environment.get("LAPUTA_INSTALLER_KERNEL_SOURCE")?.require(Str)? == "/kernels/local.bzImage"
  }
}

test test_installer_make_builds_both_combined_candidates_before_one_image [process, error] {
  let output = run.text make -n --no-print-directory installer-image INSTALLER_PROFILE=combined ARCH=x86_64
  let steps = [line for line in output.lines() if (" laputa.xsh -- build " in line) or (" build-installer-common.xsh -- " in line)]
  assert steps.len() == 3
  assert steps[0].ends_with(" laputa.xsh -- build qemu-maintained")
  assert steps[1].ends_with(" laputa.xsh -- build qemu-workstation")
  assert installation.installation_profile_candidate(.Server) == "qemu-maintained"
  assert installation.installation_profile_candidate(.Desktop) == "qemu-workstation"
  assert "LAPUTA_INSTALLER_PROFILE=\"combined\"" in steps[2]
  assert steps[2].ends_with(" build-installer-common.xsh -- x86_64")
}

test test_installer_make_keeps_single_profile_build [process, error] {
  let output = run.text make -n --no-print-directory installer-image INSTALLER_PROFILE=qemu-maintained ARCH=x86_64
  let builds = [line for line in output.lines() if " laputa.xsh -- build " in line]
  let images = [line for line in output.lines() if " build-installer-common.xsh -- " in line]
  assert builds.len() == 1
  assert builds[0].ends_with(" laputa.xsh -- build qemu-maintained")
  assert images.len() == 1
  assert "LAPUTA_INSTALLER_PROFILE=\"qemu-maintained\"" in images[0]
}
