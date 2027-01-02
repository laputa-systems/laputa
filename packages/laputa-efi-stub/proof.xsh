##! The stub is a PE32+ EFI application for the architecture its name says.
use pm.proof
use system.efi

error ProofError = Failed(kind: Str, message: Str)

proc main(root = p"/rootfs") [fs, error] {
  proof.package_metadata(root, "laputa-efi-stub")
  let stub = efi.efi_find_stub(root / efi.efi_stub_directory)?
  guard stub != null else {
    return Err(ProofError.Failed(kind: "proof-laputa-efi-stub", message: "the package holds no stub"))
  }

  let image = stub.file.read_bytes()?
  let pe = bytes.unpack_le(image, 4, offset: 60)?

  guard image[..2] == b"MZ" and image[pe..pe + 4] == bytes.from_ints([80, 69, 0, 0])? else {
    return Err(ProofError.Failed(kind: "proof-laputa-efi-stub", message: f"{stub.file.name} is not a PE image"))
  }

  # IMAGE_SUBSYSTEM_EFI_APPLICATION.
  guard efi.efi_image_machine(image)? == stub.machine and bytes.unpack_le(image, 2, offset: pe + 24 + 68)? == 10 else {
    return Err(ProofError.Failed(kind: "proof-laputa-efi-stub", message: f"{stub.file.name} is not an EFI application for its architecture"))
  }

  print "laputa-efi-stub ok"
}
