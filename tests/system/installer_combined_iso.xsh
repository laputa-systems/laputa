use installer.installation_profile as installation
use installer.media_host as builder
use installer.payload
use system.efi
use system.image

test test_combined_payload_staging_and_gpt [fs, error] { |ctx|
  let dir = test.temp_dir(ctx, name: "combined-iso")?
  let server_image = dir / "server.img"
  let desktop_image = dir / "desktop.img"
  let server_kernel = dir / "server-kernel"
  let desktop_kernel = dir / "desktop-kernel"
  let server_stub = dir / "server-stub"
  let desktop_stub = dir / "desktop-stub"
  let receipt = dir / "receipt"
  server_image.write("server")
  desktop_image.write("desktop")
  server_kernel.write("server kernel")
  desktop_kernel.write("desktop kernel")
  server_stub.write("server stub")
  desktop_stub.write("desktop stub")
  receipt.write("receipt")
  let server: builder.ProfileBundle = {profile: .Combined(installation.Server), disk: server_image, receipt, kernel: server_kernel, efi_stub: efi.EfiStub(machine: .X64, file: server_stub)}
  let desktop: builder.ProfileBundle = {profile: .Combined(installation.Desktop), disk: desktop_image, receipt, kernel: desktop_kernel, efi_stub: efi.EfiStub(machine: .Aa64, file: desktop_stub)}
  let share = dir / "share"
  builder.stage_installer_payload(share / "server", {stub: server.efi_stub.require(efi.EfiStub)?, kernel: server_kernel}, server, server_image)
  builder.stage_installer_payload(share / "desktop", {stub: desktop.efi_stub.require(efi.EfiStub)?, kernel: desktop_kernel}, desktop, desktop_image)
  assert ! (share / "payload.json").exists()?
  let server_manifest = payload.payload_read(share / "server/payload.json")?
  let desktop_manifest = payload.payload_read(share / "desktop/payload.json")?
  assert server_manifest.profile == "qemu-maintained"
  assert desktop_manifest.profile == "qemu-workstation"
  assert server_manifest.image_sha256 == hash.sha256(server_image)?.hex()
  assert desktop_manifest.image_sha256 == hash.sha256(desktop_image)?.hex()
  assert (share / "server/esp/vmlinuz").read_text()? == "server kernel"
  assert (share / "desktop/esp/vmlinuz").read_text()? == "desktop kernel"
  assert (share / "server/esp/stubx64.efi").read_text()? == "server stub"
  assert (share / "desktop/esp/stubaa64.efi").read_text()? == "desktop stub"
  let iso = dir / "combined.iso"
  let linux_type = image.image_linux_partition_type_guid()?
  builder.build_installer_iso(iso, server_kernel, "x86_64", builder.combined_image_payloads(server_image, desktop_image, linux_type))
  assert bytes.read_at(iso, 1040, 16)? == bytes.from_ints([102, 102, 102, 102, 102, 102, 102, 102, 102, 102, 102, 102, 102, 102, 102, 102])?
  assert bytes.read_at(iso, 1168, 16)? == bytes.from_ints([136, 136, 136, 136, 136, 136, 136, 136, 136, 136, 136, 136, 136, 136, 136, 136])?
  assert bytes.read_at(iso, 1MiB, 6)? == bytes.from_text("server")
  assert bytes.read_at(iso, 2MiB, 7)? == bytes.from_text("desktop")
}

test test_combined_rejects_invalid_generation_receipt [fs, error] { |ctx|
  let dir = test.temp_dir(ctx, name: "invalid-combined-bundle")?
  let receipt = dir / "generation.json"
  receipt.write("{}")
  let bundle: builder.ProfileBundle = {profile: .Combined(installation.Server), disk: dir / "disk", receipt, kernel: dir / "kernel", efi_stub: efi.EfiStub(machine: .X64, file: dir / "stub")}
  assert builder.validate_combined_bundle(bundle, "x86_64") is Err(_)
  let single = builder.Single("qemu-tinyland-ghostty")
  assert builder.bundle_name(single) == "qemu-tinyland-ghostty"
  assert builder.validate_combined_bundle({...bundle, profile: single}, "x86_64") is Err(_)
}
