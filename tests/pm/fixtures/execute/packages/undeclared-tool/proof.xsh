error ProofError = Failed(message: Str)

proc main(root = p"/rootfs") [fs, error] {
  guard fp"{root}/usr/share/undeclared-tool.txt".exists()? else {
    return Err(ProofError.Failed("missing undeclared-tool payload"))
  }
}

main(@args)?
