##! Runs the router-advertisement resolver listener on loopback against a
##! coordinator under ROOT, for ipv6_policy.xsh's stop test.
use lib.dhcp_dns
use packages.laputa-net-ipv6.ra_resolver as ra

proc main(root: Str) [fs, net, process, env, time, error] {
  let layout = {run_dir: fp"{root}/run", destination_dir: fp"{root}/etc", destination: "resolv.conf", static_path: null, lock_wait_ms: dhcp_dns.LOCK_WAIT_MS}
  ra.listen("lo", layout)
}
