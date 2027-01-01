##! The installer payload: one composed generation image, the receipt it carries, and the manifest that binds them to the media.

## The payload manifest's format name.
export const payload_format = "laputa-installer-payload-1"

## The x86_64 EFI stub shipped in the installer payload, relative to the payload directory.
export const payload_efi_stub_path = "esp/stubx64.efi"

## The kernel shipped in the installer payload for the installed x86_64 loader, relative to the payload directory.
export const payload_efi_kernel_path = "esp/vmlinuz"

const copy_chunk_bytes = 4MiB
# So little that the kernel never makes a write wait for a disk that is gone. It would wait forever.
const copy_unsynced_bytes = 32MiB

## The payload could not be read or copied.
export error PayloadError = Failed(message: Str)

## The GPT partition GUID of the installer's own root filesystem on the media.
export pure payload_installer_root_partuuid() -> Str {
  "55555555-5555-5555-5555-555555555555"
}

## The kernel command line that boots the installer root, with the console on the serial UART QEMU's machine model provides and the screen.
export pure payload_installer_kernel_cmdline(arch: Str) -> Str {
  let console = if arch == "x86_64" { "console=ttyS0 console=tty0" } else { "console=ttyAMA0 console=tty0" }
  let video = if arch == "x86_64" { "vga=normal " } else { "" }
  let loglevel = if arch == "x86_64" { "7" } else { "4" }
  f"root=PARTUUID={payload_installer_root_partuuid()} rootfstype=ext4 rootflags=noload rootwait rootdelay=2 ro {console} {video}loglevel={loglevel} devtmpfs.mount=1 init=/init XSH_LINUX_REAL=1 XSH_UNIX_REAL=1"
}

## The GPT partition GUID of the raw generation image on the media.
export pure payload_image_partuuid() -> Str {
  "66666666-6666-6666-6666-666666666666"
}

## The second generation on media carrying both Server and Desktop.
export pure payload_desktop_partuuid() -> Str {
  "88888888-8888-8888-8888-888888888888"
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

## Copy the first LENGTH bytes of the payload partition MEDIUM to TARGET. The source is a block device, which `bytes.copy_file` refuses, so the copy moves fixed chunks.
export proc payload_copy_image(medium: Path, target: Path, length: Int) [fs, error] -> Result[Unit, Error] {
  var start = 0
  while start < length {
    let want = if length - start < copy_chunk_bytes { length - start } else { copy_chunk_bytes }
    let block = bytes.read_at(medium, start, want) ?? {|problem|
      return Err(PayloadError.Failed(f"the install medium {medium} could not be read: {problem.message}"))
    }
    let _ = bytes.write_at(target, start, block, create: false) ?? {|problem|
      return Err(PayloadError.Failed(f"{target} could not be written: {problem.message}"))
    }
    start += want
    if start % copy_unsynced_bytes == 0 or start == length {
      if let Err(problem) = fs.fsync(target) {
        return Err(PayloadError.Failed(f"{target} could not be written: {problem.message}"))
      }
    }
  }
}

stream image_chunks(device: Path, length: Int) -> Stream[Bytes] {
  var start = 0
  while start < length {
    let want = if length - start < copy_chunk_bytes { length - start } else { copy_chunk_bytes }
    yield bytes.read_at(device, start, want)?
    start += want
  }
}

## Hash exactly LENGTH bytes of an image, excluding space after it on the device.
export proc payload_image_sha256(device: Path, length: Int) [fs, error] -> Result[Str, Error] {
  return Err(PayloadError.Failed("image length must be positive")) when length <= 0
  hash.digest_stream(image_chunks(device, length), "sha256")?.hex()
}

## Reject a target whose image does not match the manifest.
export proc payload_verify_image(target: Path, length: Int, expected: Str) [fs, error] -> Result[Str, Error] {
  let actual = payload_image_sha256(target, length)?
  if actual != expected {
    return Err(PayloadError.Failed(f"the image on {target} does not match its manifest"))
  }
  Ok(actual)
}

## Write the manifest for a payload to PATH.
export proc payload_write(manifest_path: Path, manifest: PayloadManifest) [fs, error] {
  manifest_path.write(
    f"""{json.encode(manifest, pretty: true)?}
""",
  )
}
