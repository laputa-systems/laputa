##! Installed-payload proof for laputa-pager.
use pm.proof

const kind = "proof-laputa-pager"

proc main(root = p"/rootfs") [fs, error] {
  proof.package_metadata(root, "laputa-pager")
  let script = fp"{root}/usr/lib/laputa-pager/less.xsh"
  let link = fp"{root}/usr/bin/less"
  proof.ensure(fp"{link.parent}/{link.readlink()?}".normalize() == script, kind, "the less command is not the pager")
  proof.ensure(script.metadata()?.mode % 0o1000 == 0o755, kind, "the pager is not executable")
  for file in ["document.xsh", "text.xsh"] {
    proof.ensure(fp"{script.parent}/{file}".exists()?, kind, f"missing {file}")
  }
  print "laputa-pager ok"
}
