##! Runs the DHCPv6 client on loopback against a coordinator and a record under
##! ROOT, for dhcp6_policy.xsh's stop and restart test. Loopback has no
##! link-local address, so the client stays offline and sends nothing.
use lib.dhcp_dns
use packages.laputa-net-ipv6.dhcp6_client as client

proc main(root: Str) [fs, net, process, env, time, error] {
  let layout = {run_dir: fp"{root}/run", destination_dir: fp"{root}/etc", destination: "resolv.conf", static_path: null, lock_wait_ms: dhcp_dns.LOCK_WAIT_MS}
  client.serve("lo", layout, fp"{root}/dhcp6/lo.json")
}
