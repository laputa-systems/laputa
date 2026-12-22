##! Confirm the packaged e2fsck, mke2fs, and resize2fs are the e2fsprogs binaries and print their version.
use pm.proof
use pm.util as pm_util

proc main(root = p"/rootfs") [fs, process, env, error] {
  proof.package_metadata(root, "e2fsprogs")
  proof.target_elf(root, p"usr/bin/e2fsck", "e2fsprogs")
  proof.target_elf(root, p"usr/bin/mke2fs", "e2fsprogs")
  proof.target_elf(root, p"usr/bin/resize2fs", "e2fsprogs")

  if pm_util.build_arch()? != pm_util.target_arch()? {
    print f"e2fsprogs ok: cross-built {pm_util.target_arch()?}"
    return
  }

  let os = system.uname()?
  let loader = fp"{root}/usr/lib/ld-musl-{os.machine}.so.1"
  # resize2fs prints its banner before it parses arguments and exits 1 on -V, so only the banner is checked.
  for tool in ["e2fsck", "mke2fs", "resize2fs"] {
    let binary = fp"{root}/usr/bin/{tool}"
    let version = run.capture --text $loader $binary "-V"
    let banner = f"{version.stdout}{version.stderr}"
    proof.ensure(
      f"{tool} 1.47.4 (6-Mar-2025)" in banner,
      "e2fsprogs-version",
      f"unexpected {tool} version banner: {banner.trim()}",
    )
  }
  print "e2fsprogs ok: e2fsck, mke2fs, and resize2fs banners"
}
