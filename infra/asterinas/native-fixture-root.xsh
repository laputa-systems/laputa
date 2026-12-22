##! Build the native qualification fixture root inside the Asterinas tools container.

const PRODUCTS = ["xsh", "xsht", "xshi", "xsh-test-helper"]
const IMAGE_SIZE = 8 * 1024 * 1024 * 1024

proc set_tree_owner(root: Path, uid: Int, gid: Int) [fs, error] {
  fs.set_owner(root, uid: uid, gid: gid, follow_symlinks: false)?
  for entry in fs.walk(root, gitignore: false, hidden: true, stat: false)? {
    fs.set_owner(entry.path, uid: uid, gid: gid, follow_symlinks: false)?
  }
}

proc replace_link(path: Path, target: Path) [fs, error] {
  let existing = path.kind()? ?? ""
  if existing != "" {
    path.remove()?
  }
  path.symlink(to: target)?
}

proc must_run(command: Command) [process, error] {
  let status = process.run(command)?
  exit status.shell_code()? unless status.ok
}

proc main() [fs, process, env, error] {
  let stage = p"/stage"
  let rootfs = stage / "rootfs"
  let inputs = p"/inputs"
  rootfs.mkdir()?
  archive.extract(
    stage / "image.tar",
    rootfs,
    .Tar,
    compression: .Auto,
    links: .Verbatim,
    special: .Create,
    modes: .Exact,
    ownership: .Apply,
  )?
  (stage / "image.tar").remove()?

  let work = rootfs / "work"
  let _ = fs.copy_tree(stage / "source", work, parents: true, overwrite: true, follow_symlinks: false)?
  let verification = work / "target/x86_64-unknown-linux-musl/verification"
  verification.mkdir(parents: true)?
  for product in PRODUCTS {
    (inputs / "products" / product).copy(to: rootfs / "usr/bin" / product, overwrite: true)?
    replace_link(verification / product, fp"/usr/bin/{product}")?
  }

  let bin_xsh = rootfs / "bin/xsh"
  let usr_xsh = rootfs / "usr/bin/xsh"
  let bin_stat = fs.stat(bin_xsh, follow_symlinks: true)
  let usr_stat = fs.stat(usr_xsh, follow_symlinks: true)
  let same_file = match bin_stat {
    Ok(first) => match usr_stat {
      Ok(second) => first.dev == second.dev and first.ino == second.ino
      Err(_) => false
    }
    Err(_) => false
  }
  if !same_file {
    replace_link(bin_xsh, p"/usr/bin/xsh")?
  }

  (inputs / "init").copy(to: rootfs / "init", overwrite: true)?
  (inputs / "linker").copy(to: rootfs / "usr/local/bin/xsh-mold-linker", overwrite: true)?
  (inputs / "mold").copy(to: rootfs / "usr/local/bin/mold", overwrite: true)?
  (rootfs / "init").chmod(0o755)?
  (rootfs / "usr/local/bin/xsh-mold-linker").chmod(0o755)?
  (rootfs / "usr/local/bin/mold").chmod(0o755)?
  (stage / "image.env").copy(to: rootfs / "etc/xsh-native.env", overwrite: true)?
  (rootfs / "etc/xsh-native.selection").write("all\n")
  (rootfs / "etc/hosts").write("127.0.0.1 localhost xsh-qualification\n::1 localhost ip6-localhost\n")
  set_tree_owner(work, 1000, 1000)?

  let root_image = stage / "root.ext2"
  if !root_image.exists()? {
    root_image.write("")
  }
  root_image.truncate(IMAGE_SIZE)?
  must_run(process.command_argv(
    "/sbin/mke2fs",
    [
      "/sbin/mke2fs", "-q", "-F", "-t", "ext2", "-L", "XSHNATIVE",
      "-d", f"{rootfs}", "-E", "lazy_itable_init=0", f"{root_image}",
    ],
    env: {SOURCE_DATE_EPOCH: "1"},
  ))
  must_run(process.command_argv("/sbin/e2fsck", ["/sbin/e2fsck", "-fn", f"{root_image}"]))
  rootfs.remove()
  let host_uid = env.get_or("HOST_UID", "")?.parse_int() ?? -1
  let host_gid = env.get_or("HOST_GID", "")?.parse_int() ?? -1
  if host_uid < 0 or host_gid < 0 {
    fail "native-fixture-root: HOST_UID and HOST_GID must name numeric owners"
  }
  fs.set_owner(root_image, uid: host_uid, gid: host_gid, follow_symlinks: false)?
}

main()
