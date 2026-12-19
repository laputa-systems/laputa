use installer.host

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
