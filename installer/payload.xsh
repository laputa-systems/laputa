##! The installer payload: one composed generation image, the receipt it carries, and the manifest that binds them to the media.

## The payload manifest's format name.
export const payload_format = "laputa-installer-payload-1"

## The x86_64 EFI stub shipped in the installer payload, relative to the payload directory.
export const payload_efi_stub_path = "esp/stubx64.efi"

## The kernel shipped in the installer payload for the installed x86_64 loader, relative to the payload directory.
export const payload_efi_kernel_path = "esp/vmlinuz"

## The GPT partition GUID of the installer's own root filesystem on the media.
export pure payload_installer_root_partuuid() -> Str {
  "55555555-5555-5555-5555-555555555555"
}

## The kernel command line that boots the installer root, with the console on the serial UART QEMU's machine model provides and the screen.
export pure payload_installer_kernel_cmdline(arch: Str) -> Str {
  let console = if arch == "x86_64" { "console=ttyS0 console=tty0" } else { "console=ttyAMA0 console=tty0" }
  let video = if arch == "x86_64" { "vga=normal " } else { "" }
  let loglevel = if arch == "x86_64" { "7" } else { "4" }
  f"root=PARTUUID={payload_installer_root_partuuid()} rootfstype=ext4 rootwait rootdelay=2 rw {console} {video}loglevel={loglevel} devtmpfs.mount=1 init=/init XSH_LINUX_REAL=1 XSH_UNIX_REAL=1"
}

## The GPT partition GUID of the raw generation image on the media.
export pure payload_image_partuuid() -> Str {
  "66666666-6666-6666-6666-666666666666"
}

## What the media carries: the profile's composed root filesystem image and the SHA-256 of its generation receipt.
export type PayloadManifest = {
  format: Str,
  profile: Str,
  image_bytes: Int,
  image_sha256: Str,
  receipt_sha256: Str,
}

## Read and check the manifest at PATH.
export proc payload_read(manifest_path: Path) [fs, error] -> Result[PayloadManifest, Error] {
  let manifest = json.read(manifest_path)?.require(PayloadManifest)?

  guard manifest.format == payload_format else {
    return Err(error.failure(f"{manifest_path} is a {manifest.format} manifest, not {payload_format}"))
  }

  manifest
}

## Write the manifest for a payload to PATH.
export proc payload_write(manifest_path: Path, manifest: PayloadManifest) [fs, error] {
  manifest_path.write(
    f"""{json.encode(manifest, pretty: true)?}
""",
  )
}
