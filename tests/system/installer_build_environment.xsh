use installer.build_profiles
use installer.host
use installer.media_host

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

test test_combined_profile_build_order_and_single_profile_selection [error] {
  assert build_profiles.candidates(media_host.media_selection("combined")) == ["qemu-maintained", "qemu-workstation"]
  assert build_profiles.candidates(media_host.media_selection("qemu-maintained")) == ["qemu-maintained"]
  assert build_profiles.candidates(media_host.media_selection("qemu-tinyland-ghostty")) == ["qemu-tinyland-ghostty"]
}

test test_installer_make_prepares_the_selected_profiles_before_one_image [process, error] {
  for profile in ["combined", "qemu-maintained"] {
    let selection = f"INSTALLER_PROFILE={profile}"
    let output = run.text make -n --no-print-directory installer-image $selection ARCH=x86_64
    let steps = [line for line in output.lines() if (" installer/build_profiles.xsh -- " in line) or (" build-installer-common.xsh -- " in line)]
    assert steps.len() == 2
    assert steps[0].ends_with(f" installer/build_profiles.xsh -- {profile}")
    assert f"LAPUTA_INSTALLER_PROFILE=\"{profile}\"" in steps[1]
    assert steps[1].ends_with(" build-installer-common.xsh -- x86_64")
  }
}

proc installer_command(script: Str, target: Str, arch: Str) [process, error] -> Result[Str, Error] {
  let output = run.text make -n --no-print-directory $target f"ARCH={arch}"
  let found = [line for line in output.lines() if script in line]
  assert found.len() == 1, output
  Ok(found[0])
}

test test_installer_targets_default_to_combined_media_on_x86_64 [process, error] {
  let install = installer_command("installer-qemu-test.xsh", "installer-qemu-test", "x86_64")?
  assert "LAPUTA_INSTALLER_PROFILE=\"combined\"" in install
  assert install.ends_with(" -- --profile desktop")
  # A test of an installed disk needs the one profile on that disk.
  for target in ["installer-generation-test", "installer-update-test"] {
    assert "LAPUTA_INSTALLER_PROFILE=\"qemu-workstation\"" in installer_command(f"{target}.xsh", target, "x86_64")?
  }
  assert "LAPUTA_INSTALLER_PROFILE=\"qemu-tinyland-ghostty\"" in installer_command("installer-disk-test.xsh", "installer-disk-test", "x86_64")?
  let single = installer_command("installer-qemu-test.xsh", "installer-qemu-test", "aarch64")?
  assert "LAPUTA_INSTALLER_PROFILE=\"qemu-maintained\"" in single
  assert "--profile" not in single
}

test test_combined_ci_requires_explicit_qemu_proof [error] {
  let combined = media_host.media_selection("combined")
  assert host.installer_ci_setting(combined, "1", "0") == "0"
  assert host.installer_ci_setting(combined, "0", "1") == "0"
  assert host.installer_ci_setting(combined, "1", "1") == "1"
  assert host.installer_ci_setting(media_host.media_selection("qemu-maintained"), "1", "0") == "1"
  let manual = environment_for(host.installer_manual_build_purpose(), null)
  let proof = environment_for(host.installer_qemu_proof_build_purpose(), null)
  assert manual.get("LAPUTA_INSTALLER_QEMU_PROOF")?.require(Str)? == "0"
  assert proof.get("LAPUTA_INSTALLER_QEMU_PROOF")?.require(Str)? == "1"
}
