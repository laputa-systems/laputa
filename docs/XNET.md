# xnet mesh node

xnet is a private encrypted mesh: WireGuard over an underlay adapter, a
controller-issued peer map, path discovery with a TLS relay fallback and its own
DNS. Only `qemu-maintained` includes the node. Workstation keeps its existing
package set. Verify the installed license and notices before distributing
an image with xnet.

## Package

| Path | Contents |
| --- | --- |
| `/usr/lib/xnet/src/` | the pinned xnet sources (`src/`), the module path of the daemon |
| `/usr/lib/xnet/configured.xsh` | pre-enrollment configuration check using the packaged xnet parser |
| `/usr/lib/xnet/bin/xnet-adapter` | the static adapter binary from the checksum-pinned xnet release |
| `/usr/share/licenses/xnet/LICENSE` | Apache License 2.0 for the first-party node and adapter |
| `/usr/share/licenses/xnet/THIRD-PARTY.txt` | OpenSSL and musl notices for the static adapter |
| `/usr/lib/xinit/services/xnet.xsh` | the `xnet` xinit service |
| `/etc/xnet/` | empty; the operator's `agent.json` (0600), optional CA and invitation live here |
| `/var/lib/xnet/` | empty state directory, mode 0700 root: enrollment keys, controller map, relay grant, adapter state and `daemon.status.json` |

The owner selected Apache-2.0 under [LAP-263/xnet](../work/decisions/lap-263-xnet.json)
for the first-party sources at `d910aac` and `285fb1c` and the adapter from
`release-d910aac`. Both source pins predate the
[upstream license](https://github.com/laputa-systems/xnet/blob/cf2ce3ae9ad10f813da1aeba3aaa99d444b56f12/LICENSE).
Keep a copy alongside the recipe. Both pinned Linux binaries identify
OpenSSL 3.5.10 and musl 1.2.6 in their build paths. Regenerate the notices
from the upstream files named in `THIRD-PARTY.txt` when either changes.
The artifact proof checks both file hashes. Compare both files in the
installed image with the recipe copies after each install and rollback.

## Service

Install `/etc/xnet/agent.json` as a private regular file owned by root (0600)
before boot. At service discovery, the xnet parser validates the document,
allowing empty identity keys for initial enrollment. The interface must be
`wg0` and the underlay base must be 52840. Missing or rejected configuration
leaves the service out of the boot target. Reboot after adding or removing
configuration so xinit and the firewall both apply the change.

Once selected, `xnet` needs `firewall` and `net` and restarts with
backoff (1 s doubling to 30 s) after a failure. It runs

```text
/usr/bin/xsh /usr/lib/xnet/src/node/daemon.xsh \
  --agent /etc/xnet/agent.json --stop-file /run/xnet/stop \
  --reload-file /run/xnet/reload --tick-ms 200
```

with `XSH_MODULE_PATH=/usr/lib/xnet/src`. The daemon uses the system XSH.
Until enrollment supplies keys, the daemon exits and xinit retries with
backoff. The service reads `/usr`, `/etc`, `/proc`,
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

The firewall loads `/etc/nftables.conf` unchanged when xnet is absent or
excluded from boot. When the installed unit selects boot, the firewall
submits the base ruleset and two additional input rules in one nf_tables
batch. A rejected batch fails the firewall service and blocks xnet.

```text
add rule inet filter input iifname "wg0" accept
add rule inet filter input udp dport 52840-52903 accept
```

- `wg0` accepts the decrypted mesh traffic, so SSH, DNS and Git reach the node
  as they reach any other interface.
- The UDP range covers the adapter underlay binds (`underlay_bind_base` 52840
  plus up to 64 peer slots) and the daemon's path-probe port (52900). The
  adapter drops datagrams from any source other than the peer endpoint it was
  started with. The underlay may use any NIC.
- Existing rules stay: established and related traffic, `lo`, TCP 22 for
  `oxish`, ICMP and the ICMPv6 a host needs. `forward` stays drop and `output`
  stays accept; the relay is outbound TCP.

No profile replaces this ruleset, and the xnet daemon never edits nftables.

## Git and SSH over the mesh

`qemu-maintained` carries `git` and `oxish-client`, which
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
