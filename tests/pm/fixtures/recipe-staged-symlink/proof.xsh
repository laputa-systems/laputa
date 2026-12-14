##! Fixture proof for the runtime mount link.
proc main(root: Path = p"/rootfs") [fs, error] {
  assert fp"{root}/etc/mtab".readlink()? == p"../proc/self/mounts"
}

main(@args)?
