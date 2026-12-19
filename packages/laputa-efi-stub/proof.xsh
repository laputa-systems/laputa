##! The stub is a PE32+ EFI application for x86-64.
use pm.proof

error ProofError = Failed(kind: Str, message: Str)

proc main(root = p"/rootfs") [fs, error] {
  proof.package_metadata(root, "laputa-efi-stub")
  let stub = fp"{root}/usr/lib/laputa-efi-stub/stubx64.efi".read_bytes()?
  let pe = bytes.unpack_le(stub, 4, offset: 60)?

  guard stub[..2] == b"MZ" and stub[pe..pe + 4] == bytes.from_ints([80, 69, 0, 0])? else {
    return Err(ProofError.Failed(kind: "proof-laputa-efi-stub", message: "stubx64.efi is not a PE image"))
  }

  # IMAGE_FILE_MACHINE_AMD64 and IMAGE_SUBSYSTEM_EFI_APPLICATION.
  guard bytes.unpack_le(stub, 2, offset: pe + 4)? == 34404 and bytes.unpack_le(stub, 2, offset: pe + 24 + 68)? == 10 else {
    return Err(ProofError.Failed(kind: "proof-laputa-efi-stub", message: "stubx64.efi is not an x86-64 EFI application"))
  }

  print "laputa-efi-stub ok"
}
