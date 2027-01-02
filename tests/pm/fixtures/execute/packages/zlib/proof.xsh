error ProofError = Failed(message: Str)

proc main(root = p"/rootfs") [fs, error] {
  guard fp"{root}/var/lib/xsh-pm/packages/zlib/metadata.json".exists()? else {
    return Err(ProofError.Failed("missing zlib fixture metadata"))
  }
}

main(@args)?
