error ProofError = Failed(message: Str)

proc main(root = p"/rootfs") [fs, error] {
  guard fp"{root}/usr/bin/readelf".exists()? else {
    return Err(ProofError.Failed("missing readelf fixture tool"))
  }
}

main(@args)?
