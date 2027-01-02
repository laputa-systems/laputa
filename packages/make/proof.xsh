##! Artifact proof for the make package: a static executable that reads a Makefile and builds a target.
use pm.proof
use pm.util as pm_util

proc main(rootfs = p"/rootfs") [fs, process, env, error] {
  proof.package_metadata(rootfs, "make")
  proof.target_elf(rootfs, p"usr/bin/make", "make")

  if pm_util.build_arch()? != pm_util.target_arch()? {
    print f"make ok: cross-built {pm_util.target_arch()?}"
    return
  }

  let make = fp"{rootfs}/usr/bin/make"
  let version = run.text $make "--version"
  proof.ensure(version.trim().split("\n")[0] == "GNU Make 4.4.1", "make-version", f"unexpected make --version: {version.trim()}")
  tempdir tmp at fp"{rootfs}/var/tmp/proof-make" {
    let shell = fp"{tmp}/xshi"
    shell.symlink(to: applet.current_exe()?)
    fp"{tmp}/Makefile".write("out.txt: in.txt\n\tcp in.txt out.txt\n")
    fp"{tmp}/in.txt".write("built\n")
    run $make "-C" $tmp f"SHELL={shell}"
    proof.ensure(fp"{tmp}/out.txt".read_text()? == "built\n", "make-build", "make did not build the target")
    let again = run.text $make "-C" $tmp f"SHELL={shell}"
    proof.ensure("up to date" in again, "make-reuse", f"make rebuilt an up-to-date target: {again}")
  }

  print "make ok: reads a Makefile and builds a target"
}
