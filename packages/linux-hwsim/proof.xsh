##! linux-hwsim proof: the kernel image is installed and has the simulated radios.
use pm.proof

proc main(root = p"/rootfs") [fs, error] {
  let version = proof.package_version(root, "linux-hwsim")?
  proof.ensure(fp"{root}/boot/vmlinuz".exists()?, "linux-hwsim", "missing kernel image")
  let config = fp"{root}/usr/share/linux/config-{version}".read_text()?.split("\n")
  for option in ["CONFIG_MAC80211_HWSIM=y", "CONFIG_X86_64=y"] {
    proof.ensure(option in config, "linux-hwsim", f"{option} is not set")
  }
  print "linux-hwsim ok"
}
