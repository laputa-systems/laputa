use installer.setup-laputa as setup
use installer.payload
use installer.installation_profile as profile

proc fixture(root: Path, name: Str, profile: Str) {
  let dir = root / name
  (dir / "esp").mkdir(parents: true)
  payload.payload_write(dir / "payload.json", {format: payload.payload_format, profile: profile, image_bytes: 4, image_sha256: "image", receipt_sha256: "receipt"})
  (dir / payload.payload_efi_directory / "stubx64.efi").write("stub")
  (dir / payload.payload_efi_kernel_path).write("kernel")
}

proc partition(sys: Path, disk: Str, index: Int, id: Str) {
  let dir = fp"{sys}/{disk}/{disk}{index}"
  dir.mkdir(parents: true)
  (dir / "partition").write(f"{index}\n")
  (dir / "uevent").write(f"PARTUUID={id}\n")
}

test test_both_generations_must_share_the_boot_disk [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "combined-disks")?
  let sys = root / "sys"
  fixture(root, "server", "qemu-maintained")
  fixture(root, "desktop", "qemu-workstation")
  let server = setup.installer_payload(root, profile.Server)?
  let desktop = setup.installer_payload(root, profile.Desktop)?
  partition(sys, "sdb", 1, payload.payload_installer_root_partuuid())
  partition(sys, "sdb", 2, server.partuuid)
  partition(sys, "sda", 1, desktop.partuuid)
  for choice in [server, desktop] {
    assert setup.installer_medium(sys, root, choice) is Err(_)
  }
  partition(sys, "sdb", 3, desktop.partuuid)
  assert setup.installer_medium(sys, root, server) is Err(_)
  (sys / "sda").remove()
  assert setup.installer_medium(sys, root, server)? == p"/dev/sdb2"
  assert setup.installer_medium(sys, root, desktop)? == p"/dev/sdb3"
  partition(sys, "sdc", 1, payload.payload_installer_root_partuuid())
  assert setup.installer_medium(sys, root, desktop) is Err(_)
}

test test_combined_selection_validates_both_payloads [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "combined-setup")?
  fixture(root, "server", "qemu-maintained")
  fixture(root, "desktop", "qemu-workstation")
  let server = setup.installer_payload(root, profile.Server)?
  let desktop = setup.installer_payload(root, profile.Desktop)?
  assert server.directory == root / "server"
  assert server.manifest.profile == "qemu-maintained"
  assert server.partuuid == "66666666-6666-6666-6666-666666666666"
  assert desktop.directory == root / "desktop"
  assert desktop.manifest.profile == "qemu-workstation"
  assert desktop.partuuid == "88888888-8888-8888-8888-888888888888"
  assert setup.installer_payload(root, null) is Err(_)
  (root / "server" / "payload.json").remove()
  assert setup.installer_payload(root, profile.Desktop) is Err(_)
  fixture(root, "server", "qemu-maintained")
  (root / "desktop" / payload.payload_efi_kernel_path).remove()
  assert setup.installer_payload(root, profile.Server) is Err(_)
  fixture(root, "desktop", "qemu-maintained")
  assert setup.installer_payload(root, profile.Server) is Err(_)
}

test test_payload_needs_the_stub_of_one_architecture [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "stub-setup")?
  fixture(root, ".", "qemu-maintained")
  let esp = root / payload.payload_efi_directory
  (esp / "stubaa64.efi").write("stub")
  assert setup.installer_payload(root, null) is Err(_)
  (esp / "stubx64.efi").remove()
  assert setup.installer_payload(root, null)?.directory == root
  (esp / "stubaa64.efi").remove()
  assert setup.installer_payload(root, null) is Err(_)
}

test test_legacy_selection_preserves_single_payload [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "single-setup")?
  fixture(root, ".", "qemu-maintained")
  assert setup.installer_payload(root, null)?.directory == root
  assert setup.installer_payload(root, profile.Server)?.partuuid == payload.payload_image_partuuid()
  assert setup.installer_payload(root, profile.Desktop) is Err(_)
  fixture(root, "server", "qemu-maintained")
  assert setup.installer_payload(root, profile.Server) is Err(_)
}
