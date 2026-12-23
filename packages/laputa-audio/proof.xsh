##! Package proof for `laputa-audio`.
use pm.proof

const kind = "proof-laputa-audio"

proc main(root = p"/rootfs") [fs, error] {
  proof.package_metadata(root, "laputa-audio")
  for path_value in ["etc/asound.conf", "usr/lib/laputa-audio/audio.xsh", "usr/lib/laputa-audio/route.xsh", "usr/lib/xinit/services/audio.xsh", "usr/lib/xinit/services/audio-levels.xsh"] {
    proof.ensure(fp"{root}/{path_value}".exists()?, kind, f"missing {path_value}")
  }
  let link = fp"{root}/usr/share/alsa/laputa-capture.conf"
  let target = fp"{link.parent}/{link.readlink()?}".normalize()
  proof.ensure(target == fp"{root}/run/laputa-audio/capture.conf", kind, f"the capture route points at {target}")
  print "laputa-audio ok"
}
