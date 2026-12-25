use pm.proof

proc main(root = p"/rootfs") [fs, error] {
  proof.package_metadata(root, "xsh")
  proof.ensure(fp"{root}/usr/bin/sh".exists()?, "proof-xsh", "missing sh runner")
  proof.ensure(fp"{root}/usr/bin/xsh".exists()?, "proof-xsh", "missing xsh runner")
  proof.ensure(fp"{root}/usr/bin/xshi".readlink() == Ok(p"xsh"), "proof-xsh", "xshi is not a link to xsh")
  proof.ensure(fp"{root}/usr/bin/xsht".exists()?, "proof-xsh", "missing xsht runner")
  proof.ensure(fp"{root}/usr/lib/xsh/core/cat".exists()?, "proof-xsh", "missing xsh core cat")
  proof.ensure(fp"{root}/usr/bin/cat".exists()?, "proof-xsh", "missing xsh cat applet")
  proof.ensure(fp"{root}/usr/bin/ifup".exists()?, "proof-xsh", "missing xsh ifup applet")
  proof.ensure(fp"{root}/usr/bin/env".exists()?, "proof-xsh", "missing xsh env applet")
  proof.ensure(fp"{root}/usr/bin/su".exists()?, "proof-xsh", "missing xsh su applet")
  print "xsh ok"
}
