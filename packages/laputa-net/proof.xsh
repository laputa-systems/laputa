##! XSH module `proof` package and build operations.
use pm.proof

proc main(root = p"/rootfs") [fs, error] {
  proof.package_metadata(root, "laputa-net")
  proof.ensure(fp"{root}/usr/lib/xinit/services/net.xsh".exists()?, "laputa-net", "missing net service module")
  proof.ensure(fp"{root}/usr/lib/xinit/services/dhcp-eth0.xsh".exists()?, "laputa-net", "missing dhcp-eth0 service module")
  proof.ensure(fp"{root}/usr/lib/xinit/services/ra-eth0.xsh".exists()?, "laputa-net", "missing ra-eth0 service module")
  proof.ensure(fp"{root}/usr/lib/laputa-net/ra_resolver.xsh".exists()?, "laputa-net", "missing IPv6 resolver listener module")
  proof.ensure(fp"{root}/usr/lib/laputa-net/ra-resolver.xsh".exists()?, "laputa-net", "missing IPv6 resolver listener entry")
  proof.ensure(fp"{root}/etc/network/interfaces".exists()?, "laputa-net", "missing /etc/network/interfaces")
  proof.ensure(fp"{root}/usr/lib/sysctl.d/20-ipv6.conf".exists()?, "laputa-net", "missing IPv6 policy drop-in")
  proof.ensure(fp"{root}/etc/network/if-pre-down.d".is_dir()?, "laputa-net", "missing if-pre-down.d")
  proof.ensure(
    fp"{root}/etc/network/if-post-down.d".is_dir()?,
    "laputa-net",
    "missing if-post-down.d",
  )
  print "laputa-net ok"
}
