#!/usr/bin/xsh
##! Entry point for the DHCPv6 client of one interface.
##!
##! The client contributes to the resolver coordinator that laputa-net's
##! dhcp-eth0 configures, at the paths that service owns. On TERM, INT, HUP or
##! QUIT it withdraws that contribution between passes, keeps the leased address
##! on the interface under its remaining lifetimes, and exits 0.

type ResolverPaths = {run_dir: Path, resolv_dir: Path, resolv_name: Str, static_file: Path}

type DhcpService = module {
  export pure resolver_paths() -> ResolverPaths
}

type Dhcp6Module = module {
  export proc serve_with(interface: Str, paths: ResolverPaths) [fs, net, process, env, time, error] -> Result[Unit, Error]
}

const dhcp_service = p"/usr/lib/xinit/services/dhcp-eth0.xsh"
const library = p"/usr/lib/laputa-net-ipv6/dhcp6_client.xsh"

proc main(interface: Str) [fs, net, process, env, time, error] {
  let paths = module.load(dhcp_service)?.require(DhcpService)?.resolver_paths()
  let client = module.load(library)?.require(Dhcp6Module)?
  client.serve_with(interface, paths)
}
