##! Artifact proof for the gzip package: a static executable that compresses, decompresses and streams.
use pm.proof
use pm.util as pm_util

proc main(rootfs = p"/rootfs") [fs, process, env, error] {
  proof.package_metadata(rootfs, "gzip")
  proof.target_elf(rootfs, p"usr/bin/gzip", "gzip")

  if pm_util.build_arch()? != pm_util.target_arch()? {
    print f"gzip ok: cross-built {pm_util.target_arch()?}"
    return
  }

  let gzip = fp"{rootfs}/usr/bin/gzip"
  let version = run.text $gzip "--version"
  proof.ensure(version.trim().split("\n")[0] == "gzip 1.15", "gzip-version", f"unexpected gzip --version: {version.trim()}")
  tempdir tmp at fp"{rootfs}/var/tmp/proof-gzip" {
    let plain = fp"{tmp}/plain.txt"
    plain.write("alpha\nbeta\ngamma\n")
    run $gzip "-k" $plain
    let packed = fp"{tmp}/plain.txt.gz"
    proof.ensure(packed.exists()?, "gzip-output", "gzip -k wrote no .gz file")
    let streamed = run.text $gzip "-dc" $packed
    proof.ensure(streamed == "alpha\nbeta\ngamma\n", "gzip-stream", f"gzip -dc returned {streamed}")
    plain.remove()
    run $gzip "-d" $packed
    proof.ensure(plain.read_text()? == "alpha\nbeta\ngamma\n", "gzip-decompress", "gzip -d did not restore the file")
  }

  print "gzip ok: compress, stream and decompress"
}
