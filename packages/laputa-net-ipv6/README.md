# laputa-net-ipv6

laputa-net-ipv6 turns IPv6 on for a profile that installs it, today
`qemu-maintained`: stateless autoconfiguration from router advertisements
(SLAAC), and one leased address from a stateful DHCPv6 server where the network
has one. It requires laputa-net, whose `dhcp-eth0` configures the resolver
coordinator both services join, and crabtables, whose ruleset filters the IPv6
traffic it admits. laputa-net alone keeps IPv6 off, so a root without the
firewall, such as the installer's, has none.

| State | Owner | Lifetime |
|---|---|---|
| SLAAC addresses, on-link prefix routes, the advertised default route (protocol `ra`), the IPv6 MTU (`/proc/sys/net/ipv6/conf/eth0/mtu`) | the kernel, from each advertisement | the advertised lifetimes |
| Advertised resolvers (RDNSS) and search names (DNSSL) | `ra-eth0`, as the resolver contribution `eth0.ra` | the advertised lifetimes, tracked by `ra-eth0` |
| The DHCPv6 address (one /128 on eth0) | `dhcp6-eth0` | the lease's preferred and valid lifetimes, counted down by the kernel |
| DHCPv6 resolvers (option 23) and search names (option 24) | `dhcp6-eth0`, as the contribution `eth0.dhcp6` | the lease |
| IPv4 address, routes and resolvers | `dhcp-eth0` (dhcpc), as the contribution `eth0` | the DHCPv4 lease |
| `/etc/resolv.conf` | XSH's resolver coordinator (`lib.dhcp_dns`), the one writer for all three services | rewritten under one lock on every contribution change |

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
`eth0.dhcp6`, then `eth0.ra`, at most three servers in all.

`xinit status ra-eth0` reports the policy as one line, for example
`ipv6=autoconfigured policy=installed sysctl=disable_ipv6:0,forwarding:0,accept_ra:1,autoconf:1,accept_ra_mtu:1 slaac=1 static=0 routes=1 mtu=1460 servers=1 search=1 enumerated=1 source=ra`.
`ipv6=waiting` means the policy holds and no router has advertised both an
address and a default route yet; `ipv6=unexpected` means the drop-in is
missing, a setting on eth0 differs, or the observation was incomplete; and
`ipv6=unobserved` means the report could not run. It never counts the DHCPv6
address, so a network that assigns addresses only by DHCPv6 reads `ipv6=waiting`
with `routes=1`. `dhcp-eth0`'s status reports only the DHCPv4 lease.

## DHCPv6

`dhcp6-eth0` runs `/usr/lib/laputa-net-ipv6/dhcp6-client.xsh`, an RFC 8415
client for one IA_NA address. `dhcp6_wire.xsh` is the codec, `dhcp6_machine.xsh`
the state machine, and `dhcp6_client.xsh` the only part with effects.

- **Exchange.** Solicit, Advertise, Request, Reply; Renew at T1 and Rebind at
  T2; Confirm after a link change or a restart; Decline when duplicate address
  detection fails. Retransmission times and jitter are the RFC's. A reply counts
  only with the current transaction id and this client's DUID, and for Request
  and Renew only from the chosen server's DUID. Anything malformed is dropped.
- **Identity.** The DUID is DUID-LL and the IAID comes from the same MAC address,
  so a rebooted or reinstalled machine keeps its identity with nothing stored.
- **Address.** It installs the address as /128 with the lease's lifetimes and
  `IFA_F_NOPREFIXROUTE`, and a renewal replaces the lifetimes in place. It adds
  no route, and it never changes or removes an address it did not install.
- **When it asks.** Whenever eth0 has a link, whatever the advertisement's M flag
  says, because the kernel's flag is not visible to it. Without a server the
  RFC backoff settles at one Solicit an hour.
- **Readiness.** The service is ready when it is armed, not when it holds a
  lease, so a missing server does not hold back boot.

Stopping the service sends no Release and leaves the address in place. SSH
sessions on that address survive a restart; the kernel removes the address when
its valid lifetime ends if no client renews it. The resolver contribution is
withdrawn on stop. The lease stays in `/run/dhcp6/eth0.json`, which only the same
boot trusts; the next start publishes the resolvers again before it reports
ready, then confirms the lease with the server. A crash leaves the same state.

`xinit status dhcp6-eth0` prints one line, for example
`dhcp6=leased phase=bound address=2001:db8:6::100/128 valid=118 renew=28 servers=1 search=1 resolver=published source=dhcp6`.
`dhcp6=leased` means the interface holds the leased address in a usable state;
`checking`, that duplicate address detection has not passed; `missing`, that the
lease is live and the address is not on the interface; `waiting`, that there is no
live lease; and `unobserved`, that the report could not run.

Not implemented: stateless DHCPv6 (Information-request), prefix delegation,
temporary addresses, Rapid Commit, Reconfigure and authentication.

## Firewall

The packaged firewall (`packages/crabtables/nftables.conf`) is one `inet`
table. IPv4 is unchanged. Inbound IPv6 accepts established and related traffic,
loopback, TCP 22, the ICMPv6 errors (destination unreachable, packet too big,
time exceeded, parameter problem) and echo requests, router advertisements and
neighbour solicitations and advertisements only with hop limit 255, and MLD
queries only from link-local sources. UDP from port 547 to port 546 is accepted
only from `fe80::/10`: connection tracking does not match a server's unicast
reply to a multicast Solicit. Redirects, router solicitations and all
other ICMPv6 are dropped.

Tailscale no longer switches IPv6 off: the package installed a sysctl drop-in
that disabled IPv6 on every interface whenever it was installed, and it is
gone. tailscaled owns `tailscale0` and its own routes and rules;
laputa-net-ipv6 owns the host policy.

Limits: the advertised MTU governs IPv6 only; the link
MTU and IPv4 keep theirs. Lifetimes `ra-eth0` tracks are monotonic and do not
survive a restart; a restart relearns from the next advertisement.
