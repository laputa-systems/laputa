error ProofError = Failed(message: Str)

proc main(root = p"/rootfs") [fs, error] {
  guard fp"{root}/var/lib/xsh-pm/packages/gnu-stubs/metadata.json".exists()? else {
    return Err(ProofError.Failed("missing gnu-stubs fixture metadata"))
  }
}

main(@args)?
