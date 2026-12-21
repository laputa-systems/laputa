# laputa-net-ipv6

laputa-net-ipv6 turns IPv6 on for a profile that installs it, today
`qemu-maintained`, as stateless autoconfiguration from router advertisements
(SLAAC). It requires laputa-net, whose `dhcp-eth0` configures the resolver
coordinator its listener joins, and crabtables, whose ruleset filters the IPv6
traffic it admits. laputa-net alone keeps IPv6 off, so a root without the
firewall, such as the installer's, has none. DHCPv6 is not
configured; a profile whose network assigns addresses only by DHCPv6 must add
it (see the roadmap's R2 network lifecycle).

| State | Owner | Lifetime |
|---|---|---|
| SLAAC addresses, on-link prefix routes, the advertised default route (protocol `ra`), the IPv6 MTU (`/proc/sys/net/ipv6/conf/eth0/mtu`) | the kernel, from each advertisement | the advertised lifetimes |
| Advertised resolvers (RDNSS) and search names (DNSSL) | `ra-eth0`, as the resolver contribution `eth0.ra` | the advertised lifetimes, tracked by `ra-eth0` |
| IPv4 address, routes and resolvers | `dhcp-eth0` (dhcpc), as the contribution `eth0` | the DHCPv4 lease |
| `/etc/resolv.conf` | XSH's resolver coordinator (`lib.dhcp_dns`), the one writer for both services | rewritten under one lock on every contribution change |

`ipv6.conf` installs as `/usr/lib/sysctl.d/30-ipv6-autoconf.conf`, which
`rc.boot` applies after laputa-net's IPv6-off `20-ipv6.conf`; it sets again
every key that file sets. It sets `disable_ipv6 = 0` and `forwarding = 0` on
`all` and `default`, `accept_ra = 1` and `autoconf = 1` on both, and
`accept_ra_mtu = 1` and `use_tempaddr = 0` on `default`, so a NIC that appears later, including a re-enumerated one, gets
the policy. The `all` writes to `disable_ipv6` and `forwarding` also reach
every existing interface. The other keys reach only new interfaces, so an interface the kernel created before
`rc.boot` applied the file keeps the kernel's own values for them, which are
the same; `ra-eth0`'s status reports the values in force on eth0.

Linux does not act on RDNSS or DNSSL; it forwards them to route-netlink
listeners in the ND user-option group. `ra-eth0` runs
`/usr/lib/laputa-net-ipv6/ra-resolver.xsh` (logic in `ra_resolver.xsh`) on
the coordinator paths that laputa-net's `dhcp-eth0` gives in
`resolver_paths()`. It captures TERM, INT, HUP and QUIT, joins that group, withdraws any contribution an earlier run left, reports notify
readiness, and sends up to three router solicitations while it knows no server
and again after a lost or undecodable notification, which may have been the
one that withdrew a server.
It keeps each server and search name until its advertised lifetime ends; a
lifetime of zero withdraws it. Link-local servers are dropped because the
resolver file carries no zone. It acts on a stop signal between passes, at
most 250 ms after it arrives and never inside a coordinator update: it withdraws
the contribution and exits 0, inside the service's 2 s stop timeout. A lost or
undecodable notification keeps what was learned. The coordinator composes the static file, then `eth0`, then
`eth0.ra`, at most three servers in all.

`xinit status ra-eth0` reports the policy as one line, for example
`ipv6=autoconfigured policy=installed sysctl=disable_ipv6:0,forwarding:0,accept_ra:1,autoconf:1,accept_ra_mtu:1 slaac=1 static=0 routes=1 mtu=1460 servers=1 search=1 enumerated=1 source=ra`.
`ipv6=waiting` means the policy holds and no router has advertised both an
address and a default route yet; `ipv6=unexpected` means the drop-in is
missing, a setting on eth0 differs, or the observation was incomplete; and
`ipv6=unobserved` means the report could not run. `dhcp-eth0`'s status reports
only the DHCPv4 lease.

The packaged firewall (`packages/crabtables/nftables.conf`) is one `inet`
table. IPv4 is unchanged. Inbound IPv6 accepts established and related traffic,
loopback, TCP 22, the ICMPv6 errors (destination unreachable, packet too big,
time exceeded, parameter problem) and echo requests, router advertisements and
neighbour solicitations and advertisements only with hop limit 255, and MLD
queries only from link-local sources. Redirects, router solicitations and all
other ICMPv6 are dropped.

Tailscale no longer switches IPv6 off: the package installed a sysctl drop-in
that disabled IPv6 on every interface whenever it was installed, and it is
gone. tailscaled owns `tailscale0` and its own routes and rules;
laputa-net-ipv6 owns the host policy.

Limits: `oxish` binds `0.0.0.0`, so SSH does not yet answer over IPv6 even
though the firewall admits it. The advertised MTU governs IPv6 only; the link
MTU and IPv4 keep theirs. Lifetimes `ra-eth0` tracks are monotonic and do not
survive a restart; a restart relearns from the next advertisement.
