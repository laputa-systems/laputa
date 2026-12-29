# xnet mesh node

xnet is a private encrypted mesh: WireGuard over an underlay adapter, a
controller-issued peer map, path discovery with a TLS relay fallback and its own
DNS. The `xnet` package installs the node without enabling a configured device:
the operator or a lab writes `/etc/xnet/agent.json`, and the supervised daemon
does the rest.

## Package

| Path | Contents |
| --- | --- |
| `/usr/lib/xnet/src/` | the pinned xnet sources (`src/`), the module path of the daemon |
| `/usr/lib/xnet/bin/xsh` | the pinned XSH release the sources need (their crypto primitives postdate the image's `xsh` pin) |
| `/usr/lib/xnet/bin/xnet-adapter` | the static adapter binary from the checksum-pinned xnet release |
| `/usr/lib/xinit/services/xnet.xsh` | the `xnet` xinit service |
| `/etc/xnet/` | empty; the operator's `agent.json` (0600), optional CA and invitation live here |
| `/var/lib/xnet/` | empty state directory, mode 0700 root: enrollment keys, controller map, relay grant, adapter state and `daemon.status.json` |

The package pins one xnet commit and the adapter release built from it in
`packages/xnet/PKGBUILD.xsh`; the recipe ships no license because the upstream
repository carries none yet.

## Service

`xnet` is a boot longrun. It `need`s `firewall` and `net` and restarts with
backoff (1 s doubling to 30 s) after a failure. It runs

```text
/usr/lib/xnet/bin/xsh /usr/lib/xnet/src/node/daemon.xsh \
  --agent /etc/xnet/agent.json --stop-file /run/xnet/stop \
  --reload-file /run/xnet/reload --tick-ms 200
```

with `XSH_MODULE_PATH=/usr/lib/xnet/src`. Without `/etc/xnet/agent.json` the
daemon exits at startup and xinit retries it at the backoff cap; the rest of the
system boots normally. The service is confined: it reads `/usr`, `/etc`, `/proc`,
`/var/lib/xnet`, `/var/lib/laputa/trust` (where `/etc/laputa/trust-policy`
links for the XSH TLS client) and `/dev/null` (the adapters it spawns), writes
`/etc/xnet`, `/var/lib/xnet` and `/run/xnet`, and keeps network access because
its adapters open UDP sockets and the daemon speaks rtnetlink and WireGuard
generic netlink. The 200 ms tick keeps path-probe RTT under the direct-upgrade
threshold of the path contract.

Enrollment persists across reboot because `/var/lib/xnet` is on the installed
disk's state tree. `xinit status xnet` appends the daemon's own status fields
(`state`, `generation`, `peers`, `active`, `path`). Writing `rotate` to
`/run/xnet/reload` rotates keys online; touching `/run/xnet/stop` stops the
daemon and its adapters cleanly.

The configuration, the initial enrollment and any lab address on a second
interface are operator or lab steps, not package state.

## Firewall

`/etc/nftables.conf` keeps its default-drop input policy and adds only the two
rules the mesh node needs:

```text
iifname "wg0" accept
udp dport 52840-52903 accept
```

- `wg0` accepts the decrypted mesh traffic, so SSH, DNS and Git reach the node
  as they reach any other interface.
- The UDP range covers the adapter underlay binds (`underlay_bind_base` 52840
  plus up to 64 peer slots) and the daemon's path-probe port (52900). The
  adapter drops datagrams from any source other than the peer endpoint it was
  started with. No interface name is pinned: the underlay may be any NIC, and
  workstation NIC names differ.
- Existing rules stay: established and related traffic, `lo`, TCP 22 for
  `oxish`, ICMP and the ICMPv6 a host needs. `forward` stays drop and `output`
  stays accept; the relay is outbound TCP.

No profile replaces this ruleset, and the xnet daemon never edits nftables.

## Git and SSH over the mesh

`qemu-maintained` and `qemu-workstation` carry `git` and `oxish-client`, which
installs the owned client as `/usr/bin/ssh`. Git finds `ssh` in its own
directory, so a clone or push to a peer's mesh address needs no
`GIT_SSH_COMMAND` or wrapper.

## Installed generation rollback (x86_64)

The installed x86_64 disk carries the first generation with the xnet package,
and `/usr/bin/laputa-generation` activates, confirms and rolls back further
published generations on slot B. Activation is x86_64 only: the aarch64
installed loader is a bare kernel that cannot select root slot B.

A second `qemu-workstation` bundle with a newer xnet pin is attached as an ext4
disk holding `generation.json`, `vmlinuz`, `disk.img` and `SHA256SUMS`. The
CI-installed disk's boot hook `/etc/rc.d/02-installed-generation-proof.boot`
drives the commands when the kernel command line carries:

| Word | Effect |
| --- | --- |
| `LAPUTA_GENERATION_PROOF=report` | print `LAPUTA_GENERATION_RUNNING` and `laputa-generation status` |
| `LAPUTA_GENERATION_PROOF=activate` | mount the bundle read-only at `/run/laputa-bundle`, run `laputa-generation activate`, print status |
| `LAPUTA_GENERATION_PROOF=confirm` | run `laputa-generation confirm`, print status |
| `LAPUTA_GENERATION_PROOF=rollback` | run `laputa-generation rollback`, print status |
| `LAPUTA_GENERATION_PROOF=confirm,rollback` | run both in order in one boot |
| `LAPUTA_GENERATION_BUNDLE_DISK=/dev/vdc` | bundle disk device; default `/dev/vdb` |

Every boot that sets the word prints
`LAPUTA_GENERATION_RUNNING {"release":...,"root":...,"generation":...}`
before the actions (the generation is the `LAPUTA_INSTALLED_GENERATION` word
the booted loader carries), the text of `laputa-generation status` after them
(`running`, `current`, `fallback`, `pending`), and
`LAPUTA_GENERATION_PROOF_OK ACTION...`. Early boot prints
`LAPUTA_GENERATION_ATTEMPT <generation> <serial>` for a candidate boot and
`LAPUTA_GENERATION_FELL_BACK <generation>` when an unconfirmed candidate gives
way to the confirmed generation.

A rollback over reboots:

1. gen-1 boot: `LAPUTA_GENERATION_PROOF=activate` stages gen-2; reboot.
2. gen-2 candidate boot: `LAPUTA_GENERATION_PROOF=report` leaves it unconfirmed; reboot.
3. gen-1 fallback boot: early boot prints `LAPUTA_GENERATION_FELL_BACK`; status shows `running` and `current` gen-1 and no `pending`.
4. gen-1 boot: `LAPUTA_GENERATION_PROOF=activate` again; reboot.
5. gen-2 candidate boot: `LAPUTA_GENERATION_PROOF=confirm,rollback` makes gen-2 current with gen-1 fallback and stages gen-1 for one boot; reboot.
6. gen-1 boot: `LAPUTA_GENERATION_PROOF=confirm` makes gen-1 current with gen-2 fallback.

The firmware variables must survive the reboot: `activate` and `rollback`
write a `BootNext` entry, so an OVMF variables file attached with
`snapshot=on` drops it when QEMU exits and never starts the candidate. Copy
the OVMF variables template to a per-machine file once and reuse it across
boots without `snapshot=on`. `/etc`, `/home` and `/var`, including
`/var/lib/xnet` enrollment, live on the state partition and survive both
slot switches.

## Checks

```sh
$XSHT test tests/system/maintained_services.xsh   # service record, confine, argv and profile roots
$XSHT test tests/system/first_boot.xsh            # firewall rules and oneshot
$XSHT test tests/system/dhcp6_policy.xsh          # firewall admission inventory
make build PKGS="xnet"                            # builds the package and its proof
```
