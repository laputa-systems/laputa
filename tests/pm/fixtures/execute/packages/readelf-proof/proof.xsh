use pm.proof

proc main(root = p"/rootfs") [fs, process, env, error] {
  proof.target_elf(root, p"usr/share/readelf-proof.txt", "readelf-proof")
}

main(@args)?
