##! XSH module `proof` package and build operations.
use pm.proof

proc main(root = p"/rootfs") [fs, error] {
  proof.package_metadata(root, "laputa-net-ipv6")
  proof.ensure(fp"{root}/usr/lib/sysctl.d/30-ipv6-autoconf.conf".exists()?, "laputa-net-ipv6", "missing IPv6 policy drop-in")
  proof.ensure(fp"{root}/usr/lib/xinit/services/ra-eth0.xsh".exists()?, "laputa-net-ipv6", "missing ra-eth0 service module")
  proof.ensure(fp"{root}/usr/lib/laputa-net-ipv6/ra_resolver.xsh".exists()?, "laputa-net-ipv6", "missing IPv6 resolver listener module")
  proof.ensure(fp"{root}/usr/lib/laputa-net-ipv6/ra-resolver.xsh".exists()?, "laputa-net-ipv6", "missing IPv6 resolver listener entry")
  proof.ensure(fp"{root}/usr/lib/xinit/services/dhcp6-eth0.xsh".exists()?, "laputa-net-ipv6", "missing dhcp6-eth0 service module")
  proof.ensure(fp"{root}/usr/lib/laputa-net-ipv6/dhcp6_wire.xsh".exists()?, "laputa-net-ipv6", "missing DHCPv6 message codec")
  proof.ensure(fp"{root}/usr/lib/laputa-net-ipv6/dhcp6_machine.xsh".exists()?, "laputa-net-ipv6", "missing DHCPv6 state machine")
  proof.ensure(fp"{root}/usr/lib/laputa-net-ipv6/dhcp6_client.xsh".exists()?, "laputa-net-ipv6", "missing DHCPv6 client module")
  proof.ensure(fp"{root}/usr/lib/laputa-net-ipv6/dhcp6-client.xsh".exists()?, "laputa-net-ipv6", "missing DHCPv6 client entry")
  print "laputa-net-ipv6 ok"
}
