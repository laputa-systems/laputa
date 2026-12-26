##! Package proof for `laputa-seat`.
use pm.proof

proc main(root = p"/rootfs") [fs, error] {
  proof.package_metadata(root, "laputa-seat")
  for path_value in ["usr/lib/xinit/services/seat.xsh", @[f"usr/lib/laputa-seat/{name}.xsh" for name in ["seat", "console", "device"]]] {
    proof.ensure(fp"{root}/{path_value}".exists()?, "proof-laputa-seat", f"missing {path_value}")
  }
  print "laputa-seat ok"
}
