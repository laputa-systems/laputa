##! Package proof for `laputa-doas`.
use pm.proof

const LIBRARY = "usr/lib/laputa-doas"

proc main(root = p"/rootfs") [fs, process, error] {
  proof.package_metadata(root, "laputa-doas")
  let programs = [f"{LIBRARY}/{name}.xsh" for name in ["unlock", "doas", "service", "request", "start", "confine", "policy", "wire"]]
  for path_value in ["usr/lib/xinit/services/doas.xsh", @programs] {
    let about = fp"{root}/{path_value}".metadata()?
    proof.ensure(about.kind == "file" and !about.setuid and about.mode.bit_and(0o022) == 0, "proof-laputa-doas", f"{path_value} has mode {about.mode}")
  }
  let link = fp"{root}/usr/bin/doas".readlink()?
  proof.ensure(link == p"../lib/laputa-doas/doas.xsh", "proof-laputa-doas", f"/usr/bin/doas leads to {link}")
  print "laputa-doas ok"
}
