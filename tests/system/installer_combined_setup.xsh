use installer.setup-laputa as setup
use installer.payload
use installer.installation_profile as profile

proc fixture(root: Path, name: Str, profile: Str) {
  let dir = root / name
  (dir / "esp").mkdir(parents: true)
  payload.payload_write(dir / "payload.json", {format: payload.payload_format, profile: profile, image_bytes: 4, image_sha256: "image", receipt_sha256: "receipt"})
  (dir / payload.payload_efi_stub_path).write("stub")
  (dir / payload.payload_efi_kernel_path).write("kernel")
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

test test_legacy_selection_preserves_single_payload [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "single-setup")?
  fixture(root, ".", "qemu-maintained")
  assert setup.installer_payload(root, null)?.directory == root
  assert setup.installer_payload(root, profile.Server)?.partuuid == payload.payload_image_partuuid()
  assert setup.installer_payload(root, profile.Desktop) is Err(_)
  fixture(root, "server", "qemu-maintained")
  assert setup.installer_payload(root, profile.Server) is Err(_)
}
