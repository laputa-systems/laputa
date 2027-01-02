error ProofError = Failed(message: Str)

proc main(root = p"/rootfs") [fs, error] {
  guard fp"{root}/usr/share/stderr-failure.txt".exists()? else {
    return Err(ProofError.Failed("missing stderr-failure payload"))
  }
}

main(@args)?
