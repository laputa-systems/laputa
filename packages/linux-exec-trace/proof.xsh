##! linux-exec-trace proof: the kernel image is installed and its configuration traces execs.
use pm.proof

proc main(root = p"/rootfs") [fs, error] {
  let version = proof.package_version(root, "linux-exec-trace")?
  proof.ensure(fp"{root}/boot/vmlinuz".exists()?, "linux-exec-trace", "missing kernel image")
  let config = fp"{root}/usr/share/linux/config-{version}".read_text()?.split("\n")
  for option in ["CONFIG_EVENT_TRACING=y", "CONFIG_UPROBE_EVENTS=y", "CONFIG_X86_64=y"] {
    proof.ensure(option in config, "linux-exec-trace", f"{option} is not set")
  }
  print "linux-exec-trace ok"
}
