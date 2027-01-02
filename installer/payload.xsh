##! The installer payload: one composed generation image, the receipt it carries, and the manifest that binds them to the media.
use system.update_pack

## The payload manifest's format name.
export const payload_format = "laputa-installer-payload-2"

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

## The GPT partition GUID of the first generation on the media.
export pure payload_image_partuuid() -> Str {
  "66666666-6666-6666-6666-666666666666"
}

## The second generation on media carrying both Server and Desktop.
export pure payload_desktop_partuuid() -> Str {
  "88888888-8888-8888-8888-888888888888"
}

## The compressed partition prefix and kernel. The root and receipt identities stay in the payload manifest.
export type Packed = {object: update_pack.FileDigest, kernel: update_pack.FileDigest}

## The profile's composed image and receipt. Single-profile media carry a raw image.
export type PayloadManifest = {
  format: Str,
  profile: Str,
  image_bytes: Int,
  image_sha256: Str,
  receipt_sha256: Str,
  pack: Packed?,
}

## One pack on the boot medium, with setup inputs on the read-only live root.
export type Partition = {device: Path, directory: Path, manifest: PayloadManifest}

## Read and check the manifest at PATH.
export proc payload_read(manifest_path: Path) [fs, error] -> Result[PayloadManifest, Error] {
  let document = json.read(manifest_path)?
  let format = document.require(Record)?.get("format")?.require(Str)?
  guard format == payload_format else {
    return Err(error.failure(f"{manifest_path} is a {format} manifest, not {payload_format}"))
  }
  document.require(PayloadManifest)?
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

## Verify only the pack bytes. GPT sector padding is outside the compressed object.
export proc verify_partition(source: Partition) [fs, error] -> Result[Unit, Error] {
  guard let packed = source.manifest.pack else { fail "expected a packed generation" }
  let actual = payload_image_sha256(source.device, packed.object.size)?
  guard actual == packed.object.sha256 else { fail f"the pack on {source.device} does not match its manifest" }
}

## The exact output identities that the payload manifest binds.
export proc partition_outputs(source: Partition) [fs, error] -> Result[List[update_pack.FileDigest], Error] {
  guard let packed = source.manifest.pack else { fail "expected a packed generation" }
  [
    {size: source.manifest.image_bytes, sha256: source.manifest.image_sha256},
    packed.kernel,
    {size: (source.directory / "generation.json").metadata()?.size, sha256: source.manifest.receipt_sha256},
  ]
}

## Check the recipe's expected base and outputs before partitioning.
export proc check_partition_recipe(source: Partition, base: List[update_pack.FileDigest]) [fs, error] {
  guard let packed = source.manifest.pack else { fail "expected a packed generation" }
  update_pack.check_partition_recipe(source.device, packed.object.size, base, partition_outputs(source)?)
}

## Restore the exact release on XFS. The verified root becomes the initial rollback image.
export proc restore_partition(source: Partition, directory: Path, base: update_pack.Release?) [fs, error] -> Result[update_pack.Release, Error] {
  let manifest = source.manifest
  guard let packed = manifest.pack else { fail "expected a packed generation" }
  let before = if base != null { update_pack.Base(root: base.root, kernel: base.kernel) } else { null }
  let expected = partition_outputs(source)?
  (directory / "esp").mkdir()
  let release = update_pack.Release(root: directory / "root.ext4", kernel: directory / payload_efi_kernel_path, receipt: directory / "generation.json")
  let _ = update_pack.apply_partition(source.device, packed.object.size, before, release, expected)?
  (source.directory / payload_efi_stub_path).copy(to: directory / payload_efi_stub_path)
  release
}

## Write the manifest for a payload to PATH.
export proc payload_write(manifest_path: Path, manifest: PayloadManifest) [fs, error] {
  manifest_path.write(
    f"""{json.encode(manifest, pretty: true)?}
""",
  )
}
