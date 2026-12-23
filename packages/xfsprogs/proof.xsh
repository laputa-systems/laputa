##! Artifact proof for xfsprogs: format an image, refuse one that may hold data, and rebuild a damaged primary superblock.
use pm.proof
use pm.util as pm_util

const image_bytes = 320MiB

proc main(root = p"/rootfs") [fs, process, env, error] {
  proof.package_metadata(root, "xfsprogs")
  proof.target_elf(root, p"usr/bin/mkfs.xfs", "xfsprogs")
  proof.target_elf(root, p"usr/bin/xfs_repair", "xfsprogs")

  if pm_util.build_arch()? != pm_util.target_arch()? {
    print f"xfsprogs ok: cross-built {pm_util.target_arch()?}"
    return
  }

  let version = proof.package_version(root, "xfsprogs")?
  let loader = fp"{root}/usr/lib/ld-musl-{system.uname()?.machine}.so.1"
  let mkfs = fp"{root}/usr/bin/mkfs.xfs"
  let repair = fp"{root}/usr/bin/xfs_repair"
  for tool in [mkfs, repair] {
    let banner = run.text $loader $tool "-V"
    proof.ensure(f"version {version}" in banner, "xfsprogs-version", f"unexpected {tool.name()} version: {banner.trim()}")
  }

  tempdir tmp at fp"{root}/var/tmp/proof-xfsprogs" {
    let image = fp"{tmp}/image"
    image.write(b"")
    image.truncate(image_bytes)
    let unforced = run.capture --text $loader $mkfs "-q" $image
    proof.ensure(! unforced.status.ok, "xfsprogs-overwrite", "mkfs.xfs formatted a device without -f")

    let geometry = run.text $loader $mkfs "-f" "-L" LAPUTA_STATE $image
    proof.ensure("reflink=1" in geometry, "xfsprogs-reflink", f"the format has no reflinks: {geometry}")
    run $loader $repair "-n" $image

    let _ = bytes.zero_at(image, 0, 512)?
    let damaged = run.capture --text $loader $repair "-n" $image
    proof.ensure(! damaged.status.ok, "xfsprogs-damage", "xfs_repair -n accepted a zeroed superblock")
    run $loader $repair $image
    run $loader $repair "-n" $image
  }

  print "xfsprogs ok: format with reflinks, refuse without -f, and repair a superblock"
}
