error ProofError = Failed(message: Str)

proc main(root = p"/rootfs") [fs, process, env, error] {
  guard fp"{root}/var/lib/xsh-pm/packages/musl/metadata.json".exists()? else {
    return Err(ProofError.Failed("missing musl fixture metadata"))
  }
  let _ = process.which("cc")?
}

main(@args)?
