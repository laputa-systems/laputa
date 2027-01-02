error ProofError = Failed(message: Str)

proc main(root = p"/rootfs") [fs, error] {
  guard fp"{root}/usr/bin/strip-consumer".exists()? else {
    return Err(ProofError.Failed("missing strip-consumer binary"))
  }
}

main(@args)?
