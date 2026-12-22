##! Unit coverage for installed-disk base keys, clean-shutdown promotion, interrupted staging, and overlay isolation.
use system.installer_disk

proc digest(text: Str) -> Result[Str, Error] {
  Ok(bytes.from_text(text).sha256().hex())
}

proc write_base_fixture(
  staging: Path,
  key: Str,
  clean_shutdown: Bool,
  firmware: Bool,
  install_ms: Int,
) -> Result[installer_disk.InstallerBaseManifest, Error] {
  let disk = fp"{staging}/base.qcow2"
  disk.write(bytes.concat([bytes.from_ints([81, 70, 73, 251])?, bytes.from_text("base disk\n")])?)
  var vars_sha = ""
  if firmware {
    let vars = fp"{staging}/vars.fd"
    vars.write("firmware vars\n")
    vars_sha = hash.sha256(vars)?.hex()
  }
  let shape = installer_disk.installer_disk_shape("x86_64", "qemu-fixture", 16, 512, 256)
  let manifest = installer_disk.InstallerBaseManifest(
    format: installer_disk.installer_base_format,
    key: key,
    clean_shutdown: clean_shutdown,
    firmware: firmware,
    receipt_sha256: digest("receipt")?,
    generation_sha256: digest("generation")?,
    installer_image_sha256: digest("image")?,
    installer_kernel_sha256: digest("kernel")?,
    shape: shape,
    install_ms: install_ms,
    disk_sha256: hash.sha256(disk)?.hex(),
    vars_sha256: vars_sha,
  )
  installer_disk.installer_base_write_manifest(staging, manifest)?
  manifest
}

test test_installer_base_key_covers_receipt_image_kernel_and_shape [error] {
  let shape = installer_disk.installer_disk_shape("x86_64", "qemu-tinyland-ghostty", 16, 512, 256)
  let receipt = digest("receipt")?
  let image = digest("installer-image")?
  let kernel = digest("installer-kernel")?
  let key = installer_disk.installer_base_key(shape, receipt, image, kernel)
  assert key.count_chars() == 64
  assert key == installer_disk.installer_base_key(shape, receipt, image, kernel)
  assert key != installer_disk.installer_base_key(shape, digest("other-receipt")?, image, kernel)
  assert key != installer_disk.installer_base_key(shape, receipt, digest("other-image")?, kernel)
  assert key != installer_disk.installer_base_key(shape, receipt, image, digest("other-kernel")?)
  for changed in [
    installer_disk.installer_disk_shape("aarch64", shape.profile, shape.esp_mib, shape.image_mib, shape.growth_mib),
    installer_disk.installer_disk_shape(shape.arch, "qemu-maintained", shape.esp_mib, shape.image_mib, shape.growth_mib),
    installer_disk.installer_disk_shape(shape.arch, shape.profile, shape.esp_mib + 16, shape.image_mib, shape.growth_mib),
    installer_disk.installer_disk_shape(shape.arch, shape.profile, shape.esp_mib, shape.image_mib + 1, shape.growth_mib),
    installer_disk.installer_disk_shape(shape.arch, shape.profile, shape.esp_mib, shape.image_mib, shape.growth_mib + 1),
  ] {
    assert key != installer_disk.installer_base_key(changed, receipt, image, kernel)
  }
}

test test_installer_base_promotes_only_after_clean_shutdown [fs, env, error] { |ctx|
  let work = test.temp_dir(ctx, name: "installer-base-promote")?
  let key = digest("promotion-key")?
  let base = installer_disk.installer_base_paths(work, key)
  let staging = installer_disk.installer_base_staging(work, key)?
  let manifest = write_base_fixture(staging, key, true, true, 4321)?
  assert ! base.dir.exists()?
  assert ! installer_disk.installer_base_is_ready(base, key, true)?

  installer_disk.installer_base_promote(staging, base, true)?
  assert ! staging.exists()?
  assert base.dir.exists()? and base.disk.exists()? and base.vars.exists()? and base.manifest.exists()?
  assert installer_disk.installer_base_is_ready(base, key, true)?
  assert fp"{base.disk}".read_bytes()? == bytes.concat([bytes.from_ints([81, 70, 73, 251])?, bytes.from_text("base disk\n")])?
  assert fp"{base.vars}".read_text()? == "firmware vars\n"
  assert json.read(base.manifest)?.require(installer_disk.InstallerBaseManifest)?.install_ms == 4321
  assert manifest.disk_sha256 == hash.sha256(base.disk)?.hex()

  let refused_staging = installer_disk.installer_base_staging(work, key)?
  let _ = write_base_fixture(refused_staging, key, true, true, 1)?
  match installer_disk.installer_base_promote(refused_staging, base, false) {
    Ok(_) => fail "promoted a base without a clean guest shutdown"
    Err(_) => {}
  }
  assert ! refused_staging.exists()?
  assert installer_disk.installer_base_is_ready(base, key, true)?

  let bad_manifest_key = digest("bad-manifest-key")?
  let bad_base = installer_disk.installer_base_paths(work, bad_manifest_key)
  let bad_staging = installer_disk.installer_base_staging(work, bad_manifest_key)?
  let _ = write_base_fixture(bad_staging, bad_manifest_key, false, true, 1)?
  match installer_disk.installer_base_promote(bad_staging, bad_base, true) {
    Ok(_) => fail "promoted a base whose manifest was not clean"
    Err(_) => {}
  }
  assert ! bad_staging.exists()?
  assert ! bad_base.dir.exists()?
}

test test_installer_base_promotion_does_not_replace_an_existing_base [fs, env, error] { |ctx|
  let work = test.temp_dir(ctx, name: "installer-base-existing")?
  let key = digest("existing-key")?
  let base = installer_disk.installer_base_paths(work, key)
  let first = installer_disk.installer_base_staging(work, key)?
  let _ = write_base_fixture(first, key, true, true, 10)?
  installer_disk.installer_base_promote(first, base, true)?
  let before = hash.sha256(base.disk)?.hex()

  let second = installer_disk.installer_base_staging(work, key)?
  let _ = write_base_fixture(second, key, true, true, 20)?
  match installer_disk.installer_base_promote(second, base, true) {
    Ok(_) => fail "replaced an existing promoted base"
    Err(_) => {}
  }
  assert ! second.exists()?
  assert hash.sha256(base.disk)?.hex() == before
  assert installer_disk.installer_base_is_ready(base, key, true)?
}

test test_interrupted_install_staging_never_becomes_a_base [fs, env, error] { |ctx|
  let work = test.temp_dir(ctx, name: "installer-base-interrupted")?
  let key = digest("interrupted-key")?
  let base = installer_disk.installer_base_paths(work, key)
  let staging = installer_disk.installer_base_staging(work, key)?
  fp"{staging}/base.qcow2".write("partial install without manifest\n")

  assert ! base.dir.exists()?
  assert ! installer_disk.installer_base_is_ready(base, key, true)?
  installer_disk.installer_base_clean_staging(work)?
  assert ! staging.exists()?
  assert ! base.dir.exists()?
  assert fs.children(fp"{work}/bases")?.collect().is_empty()
}

test test_installer_boot_overlays_and_vars_are_isolated_from_each_other_and_the_base [fs, process, env, error] { |ctx|
  let work = test.temp_dir(ctx, name: "installer-overlay-isolation")?
  let fake_bin = fp"{work}/bin"
  fake_bin.mkdir(parents: true)?
  let fake = fp"{fake_bin}/qemu-img"
  fake.write(
    """#!/bin/sh
printf '%s\n' "$*" >> "$FAKE_QEMU_IMG_LOG"
if [ "$1" = create ]; then
  printf 'overlay-of:%s\n' "$5" > "$8"
  exit 0
fi
if [ "$1" = convert ]; then
  for last do :; done
  printf 'converted\n' > "$last"
  exit 0
fi
exit 1
""",
    mode: 0o755,
  )
  let invocation_log = fp"{work}/qemu-img.log"
  let base_disk = fp"{work}/base.qcow2"
  let base_vars = fp"{work}/base-vars.fd"
  base_disk.write("base disk bytes\n")
  base_vars.write("base vars bytes\n")
  let disk_before = hash.sha256(base_disk)?.hex()
  let vars_before = hash.sha256(base_vars)?.hex()
  let scenarios = fp"{work}/scenarios"

  env ({PATH: f"{fake_bin}:{e"PATH" ?? ""}", FAKE_QEMU_IMG_LOG: invocation_log.display()}) {
    let boot_paths = installer_disk.installer_boot_paths(scenarios, "boot", "installed")
    let installed_first = installer_disk.installer_boot_paths(scenarios, "both", "installed-first")
    let profile_first = installer_disk.installer_boot_paths(scenarios, "both", "profile-first")
    let all = [boot_paths, installed_first, profile_first]
    for index in range(all.len()) {
      let paths = all[index]
      assert paths.dir.exists()? == false
      assert installer_disk.installer_disk_overlay(base_disk, paths.root_overlay)? == null
      installer_disk.installer_disk_copy_vars(base_vars, paths.vars)?
      paths.root_overlay.write(f"overlay edit {index}\n")
      paths.vars.write(f"vars edit {index}\n")
    }
    let profile_base = fp"{scenarios}/profile-base.qcow2"
    installer_disk.installer_disk_qcow2_from_raw(base_disk, profile_base)?
    assert profile_base.read_text()? == "converted\n"
    assert installer_disk.installer_disk_overlay(profile_base, installed_first.secondary_overlay)? == null
    assert installer_disk.installer_disk_overlay(profile_base, profile_first.secondary_overlay)? == null

    let roots = [paths.root_overlay for paths in all]
    let vars_files = [paths.vars for paths in all]
    assert roots.len() == 3
    assert roots[0] != roots[1] and roots[1] != roots[2] and roots[0] != roots[2]
    assert vars_files[0] != vars_files[1] and vars_files[1] != vars_files[2] and vars_files[0] != vars_files[2]
    assert installed_first.secondary_overlay != profile_first.secondary_overlay
    for index in range(all.len()) {
      assert all[index].root_overlay.read_text()? == f"overlay edit {index}\n"
      assert all[index].vars.read_text()? == f"vars edit {index}\n"
    }
    assert "overlay-of:" in installed_first.secondary_overlay.read_text()?
    assert "profile-base.qcow2" in installed_first.secondary_overlay.read_text()?
  }?

  assert hash.sha256(base_disk)?.hex() == disk_before
  assert hash.sha256(base_vars)?.hex() == vars_before
  assert base_disk.read_text()? == "base disk bytes\n"
  assert base_vars.read_text()? == "base vars bytes\n"
}
