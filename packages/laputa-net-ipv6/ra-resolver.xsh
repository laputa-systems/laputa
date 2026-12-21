#!/usr/bin/xsh
##! Entry point for the router-advertisement resolver listener of one interface.
##!
##! The listener contributes to the resolver coordinator that laputa-net's
##! dhcp-eth0 configures, at the paths that service owns. It handles its own
##! stop signals: on TERM, INT, HUP or QUIT it withdraws its contribution between passes and
##! exits 0, so a stopped listener leaves behind no server whose lifetime nobody
##! tracks any more.

type ResolverPaths = {run_dir: Path, resolv_dir: Path, resolv_name: Str, static_file: Path}

type DhcpService = module {
  export pure resolver_paths() -> ResolverPaths
}

type RaModule = module {
  export proc listen_with(interface: Str, paths: ResolverPaths) [fs, net, process, env, time, error] -> Result[Unit, Error]
}

const dhcp_service = p"/usr/lib/xinit/services/dhcp-eth0.xsh"
const library = p"/usr/lib/laputa-net-ipv6/ra_resolver.xsh"

proc main(interface: Str) [fs, net, process, env, time, error] {
  let paths = module.load(dhcp_service)?.require(DhcpService)?.resolver_paths()
  let resolver = module.load(library)?.require(RaModule)?
  resolver.listen_with(interface, paths)
}
