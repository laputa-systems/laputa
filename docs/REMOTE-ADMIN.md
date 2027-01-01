# Remote administration

`system/remote.xsh` administers one Laputa machine from another host over XSH's
native SSH client. It owns Laputa policy only; the transport, host-key checks and
streams belong to XSH ([native SSH](https://github.com/laputa-systems/xsh/blob/master/docs/ssh.md)).
It never runs `ssh`.

## Design

- **A fixed program.** Every request runs `system/remote_guest.xsh`. The admin
  host sends that exact text as the SSH exec command, so the operator's login
  shell (`xsh-login`) runs it; no request value is ever interpolated into shell
  or XSH source.
- **A bounded, versioned request.** Stdin starts with one JSON header line of at
  most 4,096 bytes carrying `protocol: "laputa-remote-1"` and an `op`. A `stage`
  request then carries exactly `size` payload bytes. The program answers with one
  JSON line and exits zero whenever it produced an answer, so a nonzero exit or a
  missing completion is a transport fault, never a refusal.
- **Operator authority.** The program runs as the first-boot operator and uses
  only that account's access. The guest's SSH server is `oxish-server --mode login`
  (from [ssh-build](https://github.com/laputa-systems/ssh-build)): it authenticates
  as root, then `oxish-session` drops to the operator's uid, groups and login shell
  before the shell runs, so the exec command still reaches `xsh-login` as that
  operator. The operator's login keys are the `authorized-key` lines of the
  first-boot document, rendered into the root-owned `/etc/oxish/accounts`; the
  server never reads `~/.ssh`. Reads work without elevated authority; a log the
  operator cannot read is reported as `readable: false`.

## Dedicated observation key

An isolated machine can replace remote administration with a single
operation. Add one `force-exec /absolute/program arg` line to a
first-boot document with exactly one Ed25519 key and a new operator
name. Use a trusted program and fixed printable ASCII arguments with
single spaces, no double quotes and at most 4096 bytes in total.
The command is public. Keep secrets out of it.

First boot stages the restricted OxiSH record before publishing state
and omits the operator from `xinit-admin`. Reapplication requires a
dedicated account without supplementary groups. The server accepts
only the exact exec request and passes no client input. Shell, terminal,
SFTP, forwarding and the general remote operations below are unavailable.
The [fork's login tests](https://github.com/laputa-systems/ssh-build/blob/561ab1dd0bc5a2419a06e71b3c07ebd5708dc937/vendor/oxish/oxish/src/login_tests.rs#L339-L375)
exercise command substitution refusal, PTY, SFTP, local and remote
forwarding denial and discarded input. The package proof repeats exact
execution, changed-command refusal and listener recovery on the installed files.

## Operations

| Library call | Guest operation | Behavior |
|---|---|---|
| `remote_inspect` | `inspect` | running generation receipt, health report, xinit service states, hostname, kernel |
| `remote_run` | `run`, `run-scoped` | an explicit argv without a shell, with an optional environment overlay and working directory; exact exit status, signal, bounded stdout and stderr |
| `remote_stage`, `remote_digest` | `stage` | stream a file into `~/staging`, verify size and the caller's SHA-256, publish without replacing |
| `remote_staged` | `staged` | whether a name is staged, its digest, and any scratch files a failed transfer left |
| `remote_diagnose`, `remote_diagnose_afresh` | `diagnose` | unhealthy services and bounded log tails |

### Remote command environment and directory

`remote_run` takes an optional `environment` (`Map[Str]`) and `cwd` (an
absolute directory path). The environment overlays the operator's: variables it
does not name are inherited. Without `cwd`, the command runs in the guest
program's working directory. Names must be nonempty and contain neither `=` nor
NUL, values cannot contain NUL, and `cwd` must be an existing directory; the
guest refuses anything else with kind `env` or `cwd` before running. The command
keeps the operator's authority and runs without a shell.

Either option sends the `run-scoped` operation instead of `run`. A guest that
predates it refuses the unknown operation before running anything, so an older
guest never runs the command without the requested environment or directory.
`run` itself is unchanged.

Staging verifies size and digest only. The digest should come from a trusted
receipt, not from the file just sent, and verified staging is not an authenticity
claim: package admission and activation stay with the PM and `system/activation.xsh`.

A refused or interrupted transfer leaves no file. A name that already holds the
same bytes reports `present`; one that holds different bytes is refused.

## Failures and unknown outcomes

A returned `ssh.exec` result contains exit status, signal, missing-completion
status and captured output. It carries no certainty field: the request was
submitted. `remote.ExecResult` uses the same fields.

`ssh.exec` reports an `SshError` whose `certainty` says whether the request may
have reached the machine. After any failure the session is unusable. The library
never retries and never reconnects. After a `submitted` failure, open a fresh
session and reconcile (`remote_staged`, `remote_inspect`) before deciding. Closing
a connection does not prove a remote process stopped.

## Host key trust

`RemoteTarget.host_key` is the `SHA256:` fingerprint of the guest's ed25519 host
key, checked before authentication. It comes from `oxish-keygen -l -f
/etc/oxish/host_ed25519_key` (a `.pub` file works too; the second word of its
output is the pin). For an `identity restore` guest the harness makes the key with
`oxish-keygen`, reads that fingerprint, and places the key on the state disk
before first boot, so the pin is known out of band. For `identity new` the guest's
`oxish-hostkey` oneshot makes the key at first boot, and the pin must be read from
a trusted channel such as the console. The oneshot never replaces an existing key.

## Qualification

The drills below ran against `oxish-server --mode login` from the `oxish` 0.2.0
package (ssh-build `release-ba4e5e2`, artifact `64565a0a`). On 2026-11-14, on Linux
x86_64/KVM at Laputa `98e9f542` with the XSH seed built from `befe5ced1`, each passed:
`remote_admin.py` (16 s), `ssh_network_recovery.py` (61 s), `g2_lifecycle.py` steps 1-6 (252 s),
`maintained_guest.py --proof`, `--fallback` and `--firewall`, `dhcp_lifecycle.py`,
`diagnostics_reboot.py`, `backup_schedule.py`, `timers_guest.py` and
`installer-qemu-test.xsh`. Per-drill results are in [QEMU](QEMU.md#oxish-and-nfcrt-guest-qualification).
On Asterinas, the `ssh-login` cohort covers login, privilege drop and terminal sessions, but not
these drills. It passes on the pinned kernel and on Linux; see [Asterinas](ASTERINAS.md).
The `.py` drills named in this record are now the `.xsh` files of the same name under `tests/integration`.

The first runs found three Laputa defects, fixed with regression tests where code was
involved, and two behaviors of OxiSH that the drills had assumed away. Neither behavior is
an OxiSH defect:

- **Writable `/usr/bin`.** `oxish-server` refuses to start when the directory holding
  its session helper is writable by others. Root composition created every parent
  directory a payload does not list with mode 0777, because a rooted `mkdir` ignores
  the umask. `confined.ensure_dir` now creates them 0755
  (`test_root_creates_implicit_parent_directories_without_world_write`).
- **State-disk ownership.** `oxish-server` also requires `/etc` and `/etc/oxish` to be
  owned by root. Drills that populated the state disk with `mkfs.ext4 -d` as the host
  user gave them the host uid; `maintained_guest.py` and `diagnostics_reboot.py` now run
  the formatter under `unshare -Ur` so every inode is root-owned and the journal stays.
- **No banner before the client's.** `oxish-server` sends its identification string only
  after reading the client's, so the host-side readiness probes (`remote_admin.py`,
  `g2_lifecycle.py`) send one before they read.
- **Sessions end with the connection.** When a connection closes, OxiSH ends the
  session's command (stdin EOF, then `TERM`, then `KILL`); Dropbear left it running. The
  activation disconnect drill (`activation_ssh.py`, run by `g2_lifecycle.py`) therefore
  starts its tracing writer in its own session, so the write that the disconnect
  interrupts still completes and the reconnect can reconcile it. A writer left in the
  session did not finish. A protocol client must treat a lost connection as a possible
  interruption of the remote program, not only as a lost reply.
- **Installer target.** `installer/setup-laputa.xsh` wrote a group file without
  `xinit-admin`, so the boot scanner exited and no service started; the smoke target also
  carried `oxish` without `crabtables`, whose `firewall` oneshot `oxish` needs. Both are
  fixed, and the installer's bare path literals in the boot hooks now use `p"..."`.

`tests/system/remote_guest.xsh` runs the guest program as a script and covers
refusals, bounded input and the staging contract. `tests/integration/remote_admin.xsh`
boots the maintained x86_64 image headless under KVM, provisions an operator, an
authorized key and a pinned OxiSH host key on the state disk, and runs
`tests/integration/fixtures/remote-admin-drill.xsh` over a forwarded port:

```sh
xsh tests/integration/remote_admin.xsh --xsh PATH/TO/xsh --oxish-keygen PATH/TO/oxish-keygen \
  [--bundle target/laputa/qemu-maintained/current]
```

The xsh must be one that has the XSH-55 `ssh` module (`ssh.info`, `SshError`, `known_hosts`) and
the opaque `SshSession` handle; an older host xsh cannot check `system/remote.xsh`. `RemoteSession`
is that handle: it cannot be built from a record or shown, so a caller keeps the value
`remote_connect` returns. Text from the guest (a failed program's stderr, a refusal's kind and
message) reaches errors with its control and escape characters removed.

The drill pins the host key provisioned for `identity restore`, refuses a wrong
one before authentication, inspects the generation and services, runs an explicit
argv and a failing one, stages and re-stages a candidate, refuses a wrong digest,
interrupts a transfer by deadline and reconciles it from a fresh session, and
collects diagnostics that name a service once it is stopped. It does not cover macOS or
aarch64 clients, reboot identity, network loss, privilege delegation or
activation of the staged candidate.

`tests/integration/ssh_network_recovery.xsh` qualifies the same client over the
network under test rather than a forwarded port. A scripted DHCPv4 server
declares one address on a tap owned by an unprivileged user+network namespace,
and the client connects to that address inside the namespace with the pinned
OxiSH host key. After link loss, lease expiry and re-acquisition, a supervised
`dhcp-eth0` restart, and NIC reappearance on a new ifindex, it requires a fresh
verified connection to recover on the declared address and reads the guest's own
`xinit status dhcp-eth0` and `xinit status ra-eth0` there. The same run checks
the profile's IPv6 policy on a network without an IPv6 router: autoconfiguration
is on, no global address or advertised route appears, and `ra-eth0` reports
`ipv6=waiting` explicitly.

`tests/integration/dhcp6_lease.xsh` qualifies SSH over IPv6: `oxish` listens on
`[::]` and serves both families from it, or IPv4 alone where the kernel has no
IPv6.

`tests/integration/g2_lifecycle.xsh` reuses this library for the roadmap G2
inspect/run/stage/diagnose and link-loss work on the same maintained guest (see
[maintained activation](QEMU.md#maintained-vm-activation)). Its supervised
`xinit restart` calls run as the non-root `probe` operator; first boot adds that
account to the reserved `xinit-admin` group, which authorizes `start`, `stop`,
`restart`, and `reload` through xinit's verified control inbox. No UID 0
administrator is provisioned. The drill also does not establish macOS or
aarch64 clients.

The harness formats the state disk with `system/maintained_state_image.xsh`, so the
operator keeps the id `first_boot.apply` allocates (1001 beside baselayout's `laputa`)
and owns `home/admin` in the image; `etc/oxish/accounts` stays root-owned.
