# Asterinas and Firecracker

## Kernel closure

The [inventory](../qualification/kernel-closure.toml) tracks Linux interfaces
needed by Laputa. Each row identifies a product, consumer, Linux configuration
symbol, required behavior and current evidence. The symbol locates a build
prerequisite. It cannot prove syscall semantics or device behavior.

Run `xsht test tests/system/kernel_closure.xsh` from the repository root.
The test checks both Linux base configurations and the Asterinas input pin.
It joins named package owners in the [execution census](EXECUTION-CENSUS.md)
to consumers and checks that each annotation has the required fields.
Status is a manual assessment against the run history below. The test
does not verify a guest receipt or prove that a cohort covers a contract.
Profile scripts with an empty
package field still need attribution. The census observes exec events, so
syscalls, flags, ioctl arguments and data durability need separate probes.
The inventory is an initial sample. Do not report its row count as a
percentage of Linux compatibility.

| Status | Evidence at the recorded Asterinas pin |
| --- | --- |
| `paired` | The named x86-64 cohort ran on Linux and Asterinas. Only its exercised cases count. |
| `fixture` | A related executable test exists. Its backend, assertions and coverage need qualification. |
| `missing` | The gap names the owning kernel task or workload. An executable product test is still needed. |

ARM64 is a target with no paired receipts here. Review every status on a
pin change. Run the named cohort with
`xsh infra/asterinas/qualify.xsh -- COHORT --backend both` using the prepared
inputs below. For recovery set `LAPUTA_RECOVERY_REPEATS=10`. Require a separate
native corpus comparison by test ID. Keep ext2 storage evidence scoped to
the temporary fixture. XFS installation, shared extents, recovery and removal
of the ext2 dependency need independent evidence.

## Current pin

The kernel pin is `ASTERINAS_COMMIT` in `infra/asterinas/inputs.lock`, and the
`asterinas` gitlink must match it. The pin of 2026-12-24 is `680d844df`, the
fork's `main` with upstream through `18c40bd24`. The December 24 kernel ELF SHA-256 was
`2094ddbf806ecab05c7956424fb5ba5805b5ce0c50fd16f9059925f799d5aceb`, compiled by the pinned
rustc `1.102.0-nightly (5b7b37aef 2026-11-08)`.

On 2026-12-24 every cohort in `all` passed on both backends with that kernel, `ssh-login` included,
with three recovery rounds: `qualify.xsh -- all --backend both` on a build from empty compiler caches
with `ASTERINAS_EXTRA_PACKAGES="ntpd-rs oxish oxish-client"`. `published-inputs` passed too.

The pin has two fixes that the one before it, `37b7b61cc`, lacked. No cohort covers either, so each
was checked in the Laputa guest with `run-witness.xsh`:
- Concurrent `open(O_CREAT)` calls without `O_EXCL` on a new name all open the file, and with
  `O_EXCL` one of them wins. The witness is the fork's `fs/ramfs/open_create_race`.
- After a `#!` script is executed, `/proc/self/exe` names the interpreter. The fork's
  `process/execve/script_exe` does not finish in the Laputa guest, so the witness was a program
  that runs itself as the interpreter of a script and compares the two paths.

On 2026-12-28 the x86-64 recovery cohort passed all ten rounds on each backend
in separate runs. Each round requires a boot, network restart and carrier
transition. The Asterinas run of `all` failed the clock frequency case.
After [correcting the NTP source precision](https://github.com/laputa-systems/laputa/pull/283),
the complete clock cohort passed on each backend. The Linux reference was
the November 20 `linux-7.2.9-1` payload with legacy ACPI poweroff. The rebuilt
kernel ELF SHA-256 was `0e5d645713c5685ee850f1556aefe54067c4c84e2aa87121761f5e3813d3a3f1`.
The compiler and source pin checks passed. The two builds differ.

**Every move of this pin reruns the recovery rounds and the full native XSH
corpus**, compared per test ID with the last run. The native corpus is still
outstanding at `680d844df`.

| Check | Command | Last run |
| --- | --- | --- |
| Recovery | `LAPUTA_RECOVERY_REPEATS=10 .out/host/x86_64/xsh infra/asterinas/qualify.xsh -- recovery --backend both` with `LAPUTA_LINUX_KERNEL_PACKAGE` set | 2026-12-28 at `680d844df`, 10 rounds per backend |
| Native corpus | [Full native qualification fixture](#full-native-qualification-fixture) | 2026-11-16 at `d27b665aa`: 15,670 passed, 5 failed under load and passed alone, 300 skipped |

The kernel builds in upstream's dev image with Rust that Laputa pins: the fork
stays on the fleet's nightly, which no upstream image contains. Setup mounts
that nightly and makes it the image's rustup default, because `cargo osdk build`
drops `RUSTUP_TOOLCHAIN` and builds outside the source tree, where
`rust-toolchain.toml` does not apply. `published-inputs` refuses a built kernel
whose `.comment` section names another rustc than its manifest records.
`make asterinas-fetch` downloads the archives in
`infra/asterinas/rust-toolchain.sums`, checks each SHA-256 and unpacks them under
`.cache/asterinas/toolchains/`; the offline build mounts that directory into the
image. The fetch, the build and `published-inputs` refuse a kernel whose
`rust-toolchain.toml` names a nightly the file does not pin. For a new nightly,
take the `xz_url` and `xz_hash` of the same five components from
`https://static.rust-lang.org/dist/DATE/channel-rust-nightly.toml`. The current
hashes come from the manifest whose SHA-256 Forge pins in its `sources.lock.json`.

An earlier pin was `21c9e9fb4`, with XSH `748dc69e5`; both are published
(`.out/host/x86_64/xsh infra/asterinas/qualify.xsh -- published-inputs --backend asterinas`). It is the fork's 186
commits rebased onto upstream Asterinas `12374d133` (2026-11-21), built in
upstream's dev image `0.19.0-20261012`. That image ships only
`nightly-2026-07-21`, so the fork reverts upstream's two toolchain bumps
(`12599001c`, `7c3c8a9ad`) until a matching image is published. The rebase
ports the fork onto upstream's new APIs: `errno!` and `Error::new`, the
thread-local, timer and path interfaces, the netlink framework
(`SegmentBody`, `AttrValidation`, `SendOptions`) and `append_uevent_vars` for
block uevents. Two fork behaviours the port had lost are restored, each with
its regression: uevent sockets send to multicast groups again, so mdevd
coldplug completes, and legacy state-changing rtnetlink requests reject a
malformed trailing attribute with `EINVAL` (`network/rtnl_ack`; Linux ignores
it, LAP-86). The fork also replaces upstream's
CI with `ci.yml` (unit tests, the PVH kernel and a Firecracker boot) and
`lint.yml` (`make lint`).

The kernel ELF SHA-256 is
`2fee2ecbcd444f34d6a1c4486abd4d03ce05c5c5869e3edd0081cd11644175af`. On
2026-11-21 the Asterinas backend passed every cohort, including all ten
recovery rounds and the clock and `rtnl_ack` witnesses:
`ASTERINAS_LOCAL=1 LAPUTA_RECOVERY_REPEATS=10 .out/host/x86_64/xsh infra/asterinas/qualify.xsh -- all --backend asterinas`,
after `ASTERINAS_EXTRA_PACKAGES=ntpd-rs .out/host/x86_64/xsh infra/asterinas/viability.xsh -- build`.
Later the same day both backends passed every cohort, again with all ten
recovery rounds:
`LAPUTA_LINUX_KERNEL_PACKAGE=<payload.tar.gz> LAPUTA_RECOVERY_REPEATS=10 .out/host/x86_64/xsh infra/asterinas/qualify.xsh -- all --backend both`.
The Linux reference was the store's Laputa `linux` 7.2.9-1 artifact built on
2026-11-20, whose configuration keeps the legacy ACPI power path
(`CONFIG_ACPI_REDUCED_HARDWARE_ONLY` unset) with built-in virtio and ext2 through
ext4; its `payload.tar.gz` serves as the package. That run rebuilt the kernel in
the primary checkout, with ELF SHA-256
`8684f8f7332adbaca21f944572692543b39216383133b07a8f1048bbe242ed80`, so the
two builds of this pin are not bit-identical. The native corpus was not rerun
at this pin. No cohort assertion, deadline or poweroff requirement changed.

The previous pin `d27b665aa`, with XSH `748dc69e5`, added four lanes to
`c505c5dc6`:
- TCP telemetry for inet_diag (LAP-60): `struct tcp_info` at Linux's size,
  `INET_DIAG_CONG`, the cgroup attribute and the armed timer. smoltcp 0.11.0
  is vendored at `asterinas/vendor/smoltcp` with counters and estimator
  accessors; its state machine is unchanged. `pacing_rate` is computed as
  Linux `tcp_update_pacing_rate` does, without enforcing pacing. TCP sockets
  negotiate timestamps, as Linux does by default. Fields the stack does not
  track are zero.
- the process exit status reported to a tracer for a leader ended by another
  thread's fatal signal (LAP-61), which made `strace -f yes | head -n 2` hang;
- AF_UNIX sock_diag (LAP-62), so `ss -x` lists Unix sockets. Asterinas does
  not account socket buffer memory: a connected stream's write queue reports
  queued payload bytes, a datagram socket's write queue is empty and the
  meminfo allocation counters are zero.
- `settimeofday`, `CLOCK_TAI`, and Linux `clock_was_set` behaviour (LAP-54): a
  step through `clock_settime`, `settimeofday` or `adjtimex` `ADJ_SETOFFSET`
  re-evaluates absolute realtime and TAI timers of `clock_nanosleep`, POSIX
  timers and timerfd, and cancels timerfds armed with
  `TFD_TIMER_CANCEL_ON_SET`.

Its kernel ELF SHA-256 was
`0f35d8551a84256e5a3fcd962cecdb1df2e363358733bc565ad5d1fd30b3c2e4`.
Each lane has a C witness that passes on Linux and on this kernel as root and
UID 1000 and fails on `c505c5dc6`: `network/tcp_diag_telemetry`,
`process/ptrace/traced_group_exit`, `network/unix_diag`,
`time/settimeofday_step` and `time/realtime_step`. The Laputa Linux reference
kernel is built without `CONFIG_UNIX_DIAG`, so the `unix_diag` control ran on
the Linux 7.2.9 host, as root in a container and as UID 1000. The two time
witnesses join the `clock-abi` cohort. Lane evidence is at
`.work/tmp/lane-evidence-20261116/`.

On 2026-11-16 the maintained replay with `d27b665aa` passed every cohort on both
backends, including all ten recovery rounds and the clock `pause` case:
`LAPUTA_RECOVERY_REPEATS=10 .out/host/x86_64/xsh infra/asterinas/qualify.xsh -- all --backend both`.
`.out/host/x86_64/xsh infra/asterinas/qualify.xsh -- published-inputs --backend asterinas` confirms that both pins are
published and match the lock and the gitlink. The Linux reference used the
retained legacy-ACPI kernel, supplied through `LAPUTA_LINUX_KERNEL_PACKAGE`;
the published reduced-hardware-only ACPI kernel cannot qualify this QEMU
profile. Evidence is at `.work/tmp/pin-d27b665aa-maintained/`; the previous
pin's runs are at `.work/tmp/pin-c505c5dc6-maintained/`. No cohort assertion,
deadline or poweroff requirement changed. A worktree replay needs
`make asterinas-fetch` and the operator's
`packages/ca-certificates/files/trust-update-key` first.

The full native corpus at `d27b665aa` ran on 2026-11-16 as eight parallel
two-vCPU, 4 GiB guests, from a fixture built from XSH `748dc69e5`
verification products. Every one of the 15,675 discovered IDs ran: 15,670
passed, 5 failed and 300 were skipped, with none unexecuted or unknown. The
five failures were per-test timeouts under the parallel load (`wc` and
`factor` parallel logs, `vdir` terminal quoting, `sensors` option rejection
and the `lscpu` fixture), and all five pass when run alone in one guest on the
same kernel and fixture. Every failure of the `c505c5dc6` corpus passes.
Evidence is at `.work/tmp/native-shard-748dc69e5-d27b665aa-s00/` through
`-s07/` and `.work/tmp/native-rerun5-748dc69e5-d27b665aa-s00/`, with the
fixture at `.work/tmp/native-fixture-748dc69e5/`.

The pin before it, `c505c5dc6`, with XSH `3913c9be3`, stopped epoll
modifications from growing an entry's poll handle without bound, which had
exhausted the kernel heap two thirds of the way through the native corpus. Its
eight-guest corpus passed 15,365 IDs, failed 10 and skipped 300; the failures
are fixed by `d27b665aa`'s kernel lanes and by XSH `6ab5843ea`, `58df39400`,
`c3c574aa1` and `f08174ef2`. Evidence is at
`.work/tmp/native-shard-3913c9be3-c505c5dc6-s00/` through `-s07/`.

The full native corpus at the previous pin `6cc3e6471` ran on 2026-11-15 from a fixture built from
XSH `d62ee5746` verification products, which the pinned Linux verification had
built. That suite's only two failures, `factor` parallel and `ln`
force-replace, passed when rerun alone. Discovery found 15,673 IDs. The guest
kernel is a standard build of `6cc3e6471` with ELF SHA-256
`6532fb69f87e635267866ab62d17bf3cd2d2c84a5abe55f3f5c994bc69b83563`. That hash
differs from the published-pin hash above, so the build is not bit-identical.
The first guest stopped after 12,663 s on a kernel heap failure, `Failed to
allocate a large slot` for a 4 MiB layout, fixed in `c505c5dc6`. By then it had 14,133
passes, 36 failures, 302 skips and 1,202 unexecuted IDs. A fresh guest ran
exactly those 1,202 IDs: 1,198 passed, none failed and 4 were skipped. The
combined accounting is 15,331 passed, 36 failed, 306 skipped, and no
unexecuted or unknown IDs.

Compared with the previous pin's run, `native-full-d304ba2dd-9ebef8747`, no
previously passing ID fails. Sixty-five previously failing IDs now pass, and
the ten new failures were all unexecuted in that run. All 36 failures reproduce
in a third guest that runs only them. They fall into these groups:

- `RENAME_EXCHANGE` (`mv` exchange) and inotify (`tail`).
- Absent `/sys/kernel/profiling` and `/proc/modules` (`wc`, `cp`, `head`,
  `tail`, `linux.modules`, embedded sealing).
- Hard-link error precedence (`ln` reports `EPERM` where Linux reports the
  existing name).
- `mountpoint` on real mounts.
- `cat` of a domain socket.
- `ls` allocation size.
- `ss` extended TCP info.
- `px` process path resolution.
- Ptrace-traced system-report checks.
- One gate test.
- Five `dd` FIFO cases whose helper executable is missing from the fixture.

This is not a full native-suite pass. Evidence is at
`.work/tmp/native-full-d62ee5746-6cc3e6471/`,
`.work/tmp/native-rest-d62ee5746-6cc3e6471/` and
`.work/tmp/native-fail36-d62ee5746-6cc3e6471/`, with the base fixture at
`.work/tmp/native-fixture-d62ee5746/`.

The maintained cohorts below were qualified at kernel `d59567c40` by
`.out/host/x86_64/xsh infra/asterinas/qualify.xsh -- all --backend both`, which runs every cohort
below on Asterinas/Firecracker and on the Linux reference and requires
identical state transcripts. On 2026-11-12, clean Laputa `33bffe43d` passed
the fresh published-input check and every cohort with
`LAPUTA_RECOVERY_REPEATS=10 .out/host/x86_64/xsh infra/asterinas/qualify.xsh -- all --backend both`,
including all ten paired boot, restart and carrier recovery rounds. The Linux
reference can still fail the clock `pause` case on a loaded host, because its
QEMU peer then holds the guest for 12 to 13.5 s against a 5 s margin.
The [roadmap](roadmap.md) owns the successor kernel
slices and the [TODO queue](../work/tickets) owns the remaining compatibility
obligations.

## Host CPU budget

Builds, qualification and VM runs share the host with other jobs. Run them
under [`cpu-slot`](https://github.com/joshuarli/usr/blob/main/docs/cpu-slot.md),
for example `cpu-slot run --cpus 16 -- make asterinas-build`. Firecracker and
QEMU inherit the granted CPUs, and `infra/asterinas/cpu_budget.xsh` passes them to
every `docker run` as `--cpuset-cpus`. A timeout or signal ends the whole job,
but a container outlives its `docker` client, so the scripts' own cancellation
removes their named containers.

## Maintained surface qualified at d59567c40

- Boot and numeric: the pinned PM root boots and passes the numeric native
  tests on both backends.
- Devices: block devices appear in the `block` class with `uevent`
  attributes, partitions, and device numbers that match Linux; the packaged
  `mdevd` and `mdevd-coldplug` coldplugged at boot and after a daemon restart. The XSH
  [device service](CORE-INFRASTRUCTURE.md#boot-device-policy) that replaced them passed the boot proof on
  Asterinas and the `device` cohort on both backends at `680d844df` on 2026-12-26; the other cohorts have not run with it.
- Clock: `clock_settime`, `adjtimex`, and `clock_adjtime` make CLOCK_REALTIME
  settable and steerable. `STA_INS` and `STA_DEL` schedule a leap second at
  the next UTC day boundary, which CLOCK_REALTIME repeats or skips and which
  moves the TAI offset as Linux does. `ntpd-rs` converges from positive and
  negative offsets, frequency error, pause and resume, and a jump, and its
  `leap_update` accepts the leap status it reports.
  Unsupported, because no packaged consumer needs them: `ADJ_OFFSET`,
  `ADJ_TICK` and the `adjtime` offset modes, and setting `STA_PLL`, `STA_FLL`
  or `STA_FREQHOLD`, all fail with `EINVAL`; transmit timestamps without
  `SOF_TIMESTAMPING_OPT_TSONLY` and hardware timestamps are absent (`ntpd-rs`
  clears those status bits and always requests `OPT_TSONLY`). While a
  frequency correction is active the vDSO falls back to the system call.
  Firecracker exposes no RTC, so a cold boot needs operator-set time, and
  Linux's rejection of steps over 1000 s is not modelled. Each becomes work
  when a consumer needs it, with a witness paired against Linux in
  `qualify.xsh -- clock-abi`.
- IPv4 state: netlink addresses, routes, rules, and route-netlink
  notifications, and the packaged `dhcpc` across acquire, renewal,
  reconfigure, NAK, restart, and carrier loss against a scripted server.
  Unresolved neighbors queue packets as Linux does. Links report their
  carrier, its transition counts and their frame counters, which `ifconfig`
  shows. Blackhole, unreachable, prohibit and throw routes install, survive
  link loss, and refuse lookups with Linux's errno. Local, broadcast, anycast
  and multicast routes install through a device with their type, scope and
  attributes, and the dump reports them as Linux does. `ip link set` brings a
  link up or down with `RTM_NEWLINK`, which matches Linux's lookup, errno
  and resulting state. Gateway variants, non-dump output route lookup and finite
  preferred/valid address lifetimes also match Linux: expiry removes the address
  and derived routes, and netmask changes retain the original deadlines.
- Logging: the packaged `syslogd` receives local datagrams with their sender
  credentials and reads `/dev/kmsg`, whose records, positioning and overrun
  follow Linux. The ring carries the kernel's own records down to info level,
  so `dmesg` shows them; `loglevel=` sets only what the console prints.
- Memory: allocation survives cross-CPU frame-pool fragmentation.
- Storage: a writable ext2 mount records the mount in the superblock, clears
  the clean-unmount flag and bumps the mount count before serving writes, and
  the final unmount flushes the volume and restores the state observed at
  mount, so an unchecked volume stays unchecked until an offline checker
  repairs it. `fsync` of file data and its directory survives a VMM kill, and
  a full volume reports `ENOSPC` without leaving the image inconsistent.
- Native suite: the final bundle's own `xsht test --list-json` discovers 15,649
  cases. The bounded 126-module A0 run has 1,330 passed, 29 failed, 49 skipped,
  14,241 unexecuted and zero unknown cases, with no interrupted batches. It
  preserves every original 1,281 pass and every later 1,326 pass by exact ID.
  All 29 failures belong to the original failed set. Four wget fixture cases
  were unexecuted in the later 25-failure receipt; they now fail because the
  minimal guest has no Perl. This is not a full native-suite pass.

Final receipts are retained under `.work/wt/final-asterinas/.work/tmp/`:
`published-inputs-d7.log`, `final-all-both-10.log`, `final-all-both-10.exit`,
`final-all-both-10.log.sha256`,
`a0-final/{original-accounting.log,slice5-accounting.log,final-preservation.json}`,
and `a0-final/results/accounting.json` (SHA-256
`e4ba100c6af14eb224972fbf70662a37a6f441ec8af98dbaf4eb96cf118b79dc`).
The standard bundle is `2ee696df0f743ecb67c408934d4091dd8ec1a747ec5b9db82bf6120e5e186dff`;
the corpus bundle is `1f409124d207e964689f312933b730a277206f95cb1718f95851a21b6f2a4930`.
Both use kernel ELF SHA-256
`7f5d46f1608ff5968eccaed8126ef2c1b8c0c12c1a96f6d66687f8608199c5a2`.
`final-ipv4-evidence/` retains the matching expiry, gateway and lookup
transcripts and both backends' raw logs.

IPv6 state remains deferred until a consumer needs it. Nonzero `RTA_IIF`
input-route queries are unsupported.

Known limits that no capability claims: a change to a link's name, hardware
address, MTU, queue length or link mode, or to any link flag other than
`IFF_UP`, fails with `EOPNOTSUPP`; traffic to the host's own non-loopback
address does not pass through `lo` or its counters; `MAP_POPULATE` is ignored,
which Linux permits; pipe ring buffers and large kernel heap allocations still
need contiguous frames; anonymous page faults cost about three times the Linux
reference.

The pinned kernel does not implement Landlock. `linux.run_confined` fails
closed there. PM therefore refuses a composition requesting a generated manual
index, which requires Landlock ABI 6. Roots without selected mandoc or manual
pages do not request that operation. See [the manual-index boundary](PM.md#root-composition).

The Asterinas backend uses the exact kernel, toolchain, Firecracker, and XSH
versions recorded in `infra/asterinas/inputs.lock`. Start on an x86-64 Linux
host with usable `/dev/kvm`; `infra/asterinas/preflight.xsh` lists the required
host tools:

```bash
make asterinas-preflight
make asterinas-fetch
make asterinas-build
```

`asterinas-preflight` only checks the host and input declarations.
`asterinas-fetch` fetches the pinned Asterinas and XSH source and the declared
build inputs. It checks the kernel out with plain `git clone` and `git
checkout` (the `checkout_kernel` helper in `infra/asterinas/setup_inputs.xsh`), so it does not need
`git submodule`, and the stamp that records fetched Cargo inputs depends on the
lock files' contents only, so a checkout elsewhere reuses a fetched cache. `asterinas-build` builds or reuses the Asterinas PVH kernel and
the Laputa generation, then publishes a content-addressed bundle. Changes in
the sibling XSH working tree do not affect this pinned build.

The Asterinas Cargo configuration uses the mycrates archive and native
registry. Its cached dependency set is bound to that configuration as well as
the kernel and toolchain lockfiles.

The XSH snapshot's source hash selects a Cargo target cache under
`.out/asterinas-firecracker/xsh-targets/`. `infra/asterinas/prepare-xsh.xsh` points the shared
`.out/xsh-target` link at that cache, so host tools and the seed use the same
compiled inputs. A change of snapshot selects a different cache even when
Git archive timestamps precede the old build. An existing directory is
preserved under `xsh-targets/legacy.*`.
`tests/system/asterinas_xsh_source.xsh` verifies that a source switch with
preserved timestamps changes the compiled program and that switching back
reuses the original binary.

The kernel, verified bundles, runtime disk copies, Firecracker configuration,
and logs live under `.out/asterinas-firecracker/`; fetched Asterinas and XSH
repositories under `.cache/asterinas/`. `asterinas-clean` runs `make distclean`
and removes the Asterinas dev image and the `xsh-test:<digest>` images Laputa
builds, one per `Dockerfile.test`, so the next build is cold. XSH's own
`xsh-test:latest` stays; tracked source checkouts stay. `asterinas-setup` builds the kernel and
boots a small kernel/VMM smoke guest.

Run the automated guest proof with:

```bash
make asterinas-test
```

The target uses PM to plan, build, and compose `baselayout`, `xsh`, `laputa-pm`,
and `xinit` into an immutable generation, creates and checks an ext2 image, and
boots that image as a Firecracker virtio block device. A small static initramfs
bootstrap mounts the device and pseudo-filesystems, chroots to the generated
root, and execs packaged `/init`; packaged xinit then runs as PID 1. Guest
checks exercise XSH, core commands, PM metadata, process behavior, and ext2
filesystem operations. Firecracker receives a writable per-run copy of the
verified bundle image. The serial log and result metadata remain under
`.out/asterinas-firecracker/`; test and interactive boot have separate
`test-console.log` and `boot-console.log` files.

The maintained viability root is minimal and runs selected tests as root.
It lacks the shell, Perl and compiler fixtures required by the full corpus.
Its `XSH_TEST` results establish bounded compatibility, rather than full native
qualification. Use the separate fixture below for that work.

Run one native XSH test module from the pinned XSH snapshot (paths are relative
to the XSH repository root) inside the guest with
`XSH_TEST=tests/xsh/stdlib/numeric.xsh`. A module under `core/tests`,
`dev/tests`, or `showcase/tests` can be selected the same way. Use
`XSH_TEST=core/tests/test-awk.xsh::test_awk_matrix_arrays_and_functions` to
run one exact test. Separate several selections with spaces to run them in
one guest, for example `XSH_TEST="core/tests/test-b2sum.xsh core/tests/test-base32.xsh"`;
the run budget is 300 s per selection, up to the 3000 s full-suite budget. Use `XSH_TEST=all` to run the full
native suite in a 2-vCPU guest configured by the pinned `xsht-config.ini`, including `core/tests`,
`dev/tests`, `tests`, and `showcase/tests`. The test source tree is staged from
the locked Git archive through a PM generation overlay; its digest is included
in the immutable bundle manifest. The selection is not part of the generation or
bundle: the host writes it into the disposable root copy before boot, so
changing the selection reuses the built bundle. Guest test runs use 4 GiB of
memory; the base viability proof uses 1 GiB. The selected tests run under the
packaged `xsht` without fail-fast, so one failure does not hide later cases, and
stream their results to the guest console. A failed selection is reported after
every selection has run. The host requires the guest success marker. To test a different
XSH source revision, update the XSH commit pin in `infra/asterinas/inputs.lock`
first.

### Full native qualification fixture

`infra/asterinas/build-native-fixture.xsh` creates a separate 8 GiB ext2 image
from an immutable `Dockerfile.test` image, a clean XSH checkout and matching
verification products. The same interpreter is available at `/usr/bin/xsh` and
at the core scripts' shebang path, `/bin/xsh`. The fixture preserves Bash, Perl, the compiler and
helper environment. The fixture runs tests as UID and GID 1000, with cleared
supplementary groups and one test worker. Each test command enters a new session
through `setsid --wait`, which preserves its exit status. Root-only cases need
their own cohort. The fixture is not a PM generation or a maintained Laputa boot
proof.

Prepare the verification products in the pinned Linux container, then run:

```bash
.out/host/x86_64/xsh infra/asterinas/build-native-fixture.xsh -- \
  /absolute/path/to/xsh \
  /absolute/path/to/xsh/target/linux-test/x86_64-unknown-linux-musl/verification \
  "$(docker image inspect --format '{{.Id}}' xsh-test)" \
  "$PWD/.work/tmp/native-fixture"
```

TERM and INT remove the builder container and exit 143 and 130. An interrupted
or failed build leaves its hidden staging directory beside the output.

The output must not already exist. `fixture.json` identifies the image, XSH
commit, product hashes, init script and root-image hash. Keep the base image
read-only. Copy it into each run's private directory, make that copy writable,
and point a private Firecracker configuration at it. Never reuse the maintained
bundle's shared writable drive path for a native fixture.

The default `/etc/xsh-native.selection` contains `all`. For a bounded probe,
replace that file in the private image with exact IDs, one per line, using
`debugfs`. Read it back and compare it with the requested list before boot.
For one discovery pass over a batch, write `batch` on its own line in the
selection file and place a JSON array of distinct exact case IDs in
`/etc/xsh-native-batch.json`. Read back both files before boot. XSHT runs the
specified IDs together and writes one lifecycle event file for the batch.
The guest executes every selection, rejects empty selections and reports failure
if any test command fails or discovers no tests. Explicit IDs use required-ID
selection, so a skip makes that selection incomplete and the guest exits the
qualification with a failure marker. Per-test timeouts stay unchanged.
Each selection writes its XSHT lifecycle events to
`/work/.work/tmp/native/results/N.jsonl` on the private guest disk, numbered
from 1 in selection order. After shutdown, read a file with
`debugfs -R "cat /work/.work/tmp/native/results/1.jsonl" root.ext2`.
The events carry case IDs, outcomes, skip reasons and the runner exit status
even when a test writes binary data to the console. An interrupted file can
lack its final summary.

Pass `native-xsh` as the seventh argument to `infra/asterinas/run-test-vm.xsh`.
For a matched Linux guest, use `infra/asterinas/run-native-linux.xsh` with the
Linux reference kernel, initramfs, private disk, console path, QEMU log path and
timeout in seconds. It uses the existing QEMU supervisor with the explicit
`NativeXsh` proof contract. The default contract remains the maintained Laputa
proof. Each contract rejects the other contract's completion marker.

A matched Linux 7.2.9 and Asterinas `6c752b269` control shows why the launcher
must establish a session. The initramfs handoff leaves both guests' children in
process group and session zero. Both kernels then fail the same process-identity
and terminal-group assertions. The controls at
`.work/tmp/native-session-context-{linux,asterinas}/` retain those failures.
After the launcher change, both guests report positive process-group and session
IDs for unprivileged commands. All 97 selected process, scheduling, terminal and
`within` cases pass on both kernels, with no skips. Both I/O C controls and the
root and unprivileged memory and exec controls also pass. Evidence is at
`.work/tmp/native-session-established-{linux,asterinas}/`. Those probes use the
unchanged XSH products with `d9487ffc5`'s `within` test overlay. Their results do
not qualify the complete corpus.

The native protocol reports `XSH_NATIVE_CONTEXT`, `XSH_NATIVE_START` and
`XSH_NATIVE_RESULT`. Preserve those consoles, the requested selections and
`fixture.json` alongside the result. A passing bounded probe does not establish
full-corpus qualification or preserve an earlier bundle's pass set by itself.
If XSHT reports that its native process requires shutdown after failed
cancellation, the runner fails and reaps the VMM immediately. Record the
interrupted ID before accounting. The fatal report is not a completed test.

On 2026-11-12, XSH `9ba05675c` with the pinned test image and kernel
`d59567c40` runs the eleven formerly shared minimal-guest failures in this
fixture. All eleven pass on Linux. Asterinas passes ten and fails the taskset
affinity case: a later query observes mask `3` after setting mask `1`.
Kernel `81e2541ce` fixes this defect by copying the caller's affinity into cloned
user tasks. Its new regression fails fork and thread inheritance on `d59567c40`
while exec passes. The patched developer kernel passes all three paths and all
eleven native cases. The clean standard build of the published pin also passes
those fourteen probes. Its kernel ELF SHA-256 is
`dd5db1b9405497fd36905d69f75f13849fc9f20cee24ed9f7837adb9dbc826ee`.
The synthetic C witness IDs are separate from the 15,649 native IDs.

Full native execution stopped in
`.work/tmp/native-full-81e2541ce-9ba05675c/`, whose `run.json` fixes the kernel,
fixture and product identities. The private VM has two CPUs, 4 GiB RAM and the
unprivileged test principal above. It completed 1,034 passes, six failures and
five skips; 14,604 IDs remain unexecuted, with no unknown IDs. The btop headless
syscall-trace case exceeded its original 120-second deadline and failed bounded
cancellation after six more seconds. XSHT required process shutdown; the VMM
was then stopped and reaped.

All six completed failures reproduce independently. Four arise from tmpfs
ignoring root mode and ownership options, leaving `mode=1777` scratch mounts
root-owned and 0755. Published kernel `8a4449950` fixes those attributes and keeps
the internal ramfs, devtmpfs and memfd roots unchanged. Its new C regression
fails on `81e2541ce` and passes on Linux and the patched developer kernel. That
kernel passes the four affected native IDs and two independent native tmpfs
permission probes. Two du failures instead assume file allocation equals its
logical length. XSH `0b919a035` corrects those expectations and passes both IDs
in the patched guest. Developer evidence is in
`.work/tmp/tmpfs-root-options-after/`. The clean standard build passes the mount
regression, existing memfd and devtmpfs regressions, all six du cases, the four
permission failures and both synthetic permission probes. Evidence is in
`.work/tmp/tmpfs-clean-pin-proof/`. Its kernel ELF SHA-256 is
`b1e91aa376f23149d1aea6b9de9f5c095dcab31c0bc3d2d2b9eec1b05d0e6a79`.
Synthetic probe IDs remain separate from the 15,649-ID corpus.

Later XSH test and dd repairs need separate coverage because the full-run
fixture remains frozen at `9ba05675c`. Full native completion and maintained
cohort replay on the new pin remain open. Always copy a read-only base into a
fresh writable disk for each probe; a failed guest may not have synced its disk.

Published kernel `ba0383234` fixes the tracing deadlock. `PTRACE_TRACEME` held
the child parent lock while Yama's unprivileged ancestry check reacquired it.
The fix retains the parent thread reference and drops the lock before the
unchanged permission checks. The new unprivileged fork, exec and syscall-trace
regression fails on `8a4449950` and passes on Linux and the patched kernel.
The clean standard build passes that regression and both btop syscall-trace
cases at `.work/tmp/ptrace-clean-pin-proof/`. Its kernel ELF SHA-256 is
`d82a2bd4a409a383b251ac2dda2793a16d35c8384d0212a6f96d88878c918e43`.

The full run at `.work/tmp/native-full-ba0383234-3f4687802/` passes both btop
tracing cases, then stops at a cp fixture cleanup failure. Its accounting has
1,371 passes, three failures, twenty skips and 14,255 unexecuted IDs. Cat fails
to reject copying onto its output. Chgrp and chown incorrectly allow changing
ownership to root as an unprivileged user.

Published successor `f296506e6` validates ownership changes against filesystem
credentials and `CAP_CHOWN`, before either requested ID changes. A per-inode
lock serializes ownership checks and mutations. Its 54-case regression covers
six syscall routes and passes on Linux, fails on `ba0383234`, and passes on the
repaired kernel on tmpfs and ext2. Both native ownership modules pass. The cp
parent-metadata case also completes cleanup.

Published kernel `5303dc23a` additionally returns `EINVAL` for non-symlink
`readlink` requests. The old default `EISDIR` aborts musl canonicalization through
procfs and prevents cat from identifying its output. Its syscall regression
fails before the repair and passes afterward. All 22 cat, readlink and realpath
native cases pass. The supporting commit message incorrectly says 25.

The clean standard build passes both syscall regressions and 48 native cases,
with three expected privilege skips. Published-input and host checks pass.
Evidence is at the main checkout's `.work/tmp/ownership-readlink-clean-proof/`.
The kernel ELF SHA-256 is
`779f0e4f8e93b7d7dc00b965eeb3e24de37e88e10dc44e6a9eee2c9e07567d73`.
The wider cp module still fails its POSIX ACL xattr fixture. These focused
results do not establish full native or maintained-cohort qualification.

Published successors `c90062aad`, `0eab8a612` and `025f4ae4f` repair regular-file
size limits, devpts ownership and terminal speeds, and ext2 data and hole seeks.
Their Linux syscall controls pass and their before-repair Asterinas controls
fail. The grouped clean standard build at `025f4ae4f` passes all six syscall
regression programs and 99 native cases, with four expected skips. This includes
the original terabyte sparse-copy test with its unchanged ten-second deadline.
Evidence is at the main checkout's `.work/tmp/tty-sparse-clean-proof/`. The kernel
ELF SHA-256 is `7f6f1b2f076d3c2bbe8869fd532042feba263e5ca0d62ad5bf17a26f2cd42b43`.

Published successors `2d11b04b2`, `3c0a59719` and `73e357850` repair anonymous-pipe
ownership, ptrace syscall-register edits and exec from an untraced worker.
Pipe and pipe2 now assign filesystem credentials, so an unprivileged caller can
reopen its own pipe through procfs. Syscall tracing uses the retained syscall
number and honors replacement, skipping and return edits. Thread exec removes
the replaced leader's stale tracing attachment while preserving any attachment
on the executing thread. Linux controls pass and old-kernel controls fail.
All six affected install, mktemp, mv and btop native cases pass unchanged.

The clean standard build at `73e357850` passes all nine syscall regression
programs and 105 native cases, with four expected skips. Published-input and
host checks pass. Evidence is at the main checkout's
`.work/tmp/pipe-ptrace-exec-clean-proof/`. Its kernel ELF SHA-256 is
`189b76a16d3e601c101312c465e80ff9db53e85a4d412621b4bc05c190fccf2a`.
This qualification preserves the full-suite failures and final-pin replay gate.

Published successor `c7a1c3113` makes `getcwd` and directory reads reject a
removed directory with `ENOENT`. Open directory descriptors remain valid;
libc iteration reports an empty directory. The syscall regression passes on
Linux and on both Asterinas tmpfs and ext2, while the old-kernel control fails.
The clean standard build passes all ten syscall regression programs and
109 native cases, with four expected skips. Evidence is at the main checkout's
`.work/tmp/removed-dir-clean-proof/`; its kernel ELF SHA-256 is
`28f1ede8a6b22d084c81bfb89c9385b3fc72257bc67beac0b1cac5c647796279`.
The fresh published-input check passes. Host harness inputs are unchanged.
The wider ls probe still fails two ACL cases; those failures remain open.

Published successor `b7f403c92` adds `SigBlk`, `SigIgn` and `SigCgt` to process
and task status. Blocked masks belong to the selected thread; ignored and caught
dispositions are shared by the process. All 64 signal bits are represented.
The Linux-matched regression covers distinct thread masks, realtime handlers
and exec inheritance. The old kernel fails because `SigBlk` is missing.
The clean main build passes eleven syscall regression programs and 148 native
cases, with four expected skips, including all 39 env cases. The fresh
published-input check passes. Evidence is at `.work/tmp/proc-signal-main-proof/`;
its kernel ELF SHA-256 is
`7843e1289d3bce0e0c6797cd06d02c3a3423cd4fe3b283898d30b57a5e10431f`.
Pending-mask fields and wait-channel reporting are separate open interfaces.

Published successor `6da5de581` honors `MSG_DONTWAIT` on UDP receives without
changing the shared descriptor flags. Empty recv, recvfrom and recvmsg calls
return `EAGAIN`; queued data, peek and truncation retain their behavior.
The Linux control passes and the old-kernel control blocks until interrupted.
The original native case now completes normally. The clean main build passes
twelve syscall regression programs and 149 native cases, with four expected
skips. Published-input checks pass. Evidence is at
`.work/tmp/udp-dontwait-main-proof/`; its kernel ELF SHA-256 is
`b49a33aa0d235ce2907c2169f55ddef7accac3a3bca043c598309b7c1f4106e5`.

Native accounting retains a case as failed when its timeout exhausts bounded
cancellation without a normal result line. Later results for the same ID retain
their chronological order; a terminated runner leaves later IDs unexecuted.

The earlier remaining-ID run ends with a kernel heap panic. A fresh isolated
sparse-copy test times out. Combined accounting retains 709 passes, 22 failures,
32 skips and 13,496 unexecuted IDs. Those outcomes remain failures of that pin.
The subsequent OpenSSL-enabled run at
`.work/tmp/native-remaining-5303dc23a-7b8809107/` stops after the UDP timeout
exhausts cancellation. It records 11,619 passes, 247 failures, 237 skips and
1,393 unexecuted IDs. Those failures retain their original kernel identity.
The continuation at `.work/tmp/native-remaining-dontwait-7b8809107/` on
`6da5de581` finishes with 1,360 passes, fourteen failures, twenty skips and no
unexecuted or unknown IDs among its 1,394 selections. The four discovery runs
together observe all 15,649 IDs. Their different kernel revisions retain their
own outcomes. Full native qualification, ACL support and other failures remain open.

Published successor `5d129f207` initializes inherited groups and directory setgid
bits before publishing children on ramfs and ext2. Executable setgid creation
requires group membership or `CAP_FSETID`. Unix sockets honor the caller's umask.
Chmod requires filesystem ownership or `CAP_FOWNER` and checks setgid eligibility.
Supplementary membership selects group permissions even when other permissions
would allow access. Linux controls pass. Old-kernel controls expose each repair.
An independent read-only review finds no supported introduced or worsened defect.

The clean standard build passes thirteen syscall regression programs and 186
native cases, with four existing skips. Fresh published-input checks pass.
Evidence is at `.work/tmp/setgid-permission-standard-proof/`. Its kernel ELF
SHA-256 is `c32118aaf9b01e666db41e44b236e5334835b112053dce34fde1bee9d36dc43c`.
The main checkout produces a different ELF, which is qualified separately at
`.work/tmp/setgid-permission-main-proof/`. Thirteen syscall regression programs
and 220 native cases pass, with no failures and four existing skips. That run
adds the 34 dev target tests through a separately identified two-file overlay
from XSH `6d7df355b`. Both source files match their disk readbacks. The main ELF
SHA-256 is `21fd72dc0b1dd57ea4a83ca6d78eb7727d4b2933df3c2ebc606b097f0a350426`.
These groups do not establish full native qualification or final-pin maintained replay.

Published successor `a361c90fe` reports `Cpus_allowed` and `Cpus_allowed_list`
from one task-affinity snapshot. The process status alias reports its leader.
The Linux control passes. The old kernel fails the extended inheritance control
and the original native affinity check because both fields are absent.
The clean standard artifact passes that control, the signal-mask regression and
seventeen native affinity and taskset cases, with no failures or skips.
Evidence is at `.work/tmp/proc-affinity-standard-proof/`. Its ELF SHA-256 is
`e5c7f6abf9956f1af10ddb143ad5db59a14900539c98007d4f2c400e2d85f980`.
That run overlays XSH `d85490822`'s corrected taskset test. Pinned util-linux
2.42.4 prints `0,1` for two CPUs. The earlier expectation of `0-1` was wrong.
The original before and first after aggregates retain their failed status.
The main artifact also passes both C regressions and all seventeen native cases.
Evidence is at `.work/tmp/proc-affinity-main-proof/`, with the same verified
single-file test overlay. Its ELF SHA-256 is
`2ebb506a1f58f893da10a9f118122341beab8e14f162048b88bd30e1ebdc446d`.

Published successor `e6ab1b621` returns `ENXIO` when `/dev/tty` has no
controlling terminal. Other terminal ioctl errors retain their meanings.
The new C regression verifies absent, attached and detached terminal states.
The pinned Linux control and normal PTY regression Makefile route pass.
The old kernel fails that control and the original native errno check.
The clean standard artifact passes both terminal C regressions and the native
case, with no skips. Evidence is at `.work/tmp/tty-open-standard-proof/`.
Its ELF SHA-256 is `3be52c97babef7c19492c731ff3ec99dc563decbf74543657e942e471279db28`.
Fresh published-input checks pass. The main artifact also passes both C
regressions and the native case at `.work/tmp/tty-open-main-proof/`.
Its ELF SHA-256 is `63ccdd995e3afa76f78c1571c7fe77320e42433b51e6333d30fe399f281770c4`.
Published successor `5a88ea44f` validates I/O-priority classes before target
lookup and stores the Linux unsigned-short representation, retaining hint bits.
Realtime selection requires effective `CAP_SYS_ADMIN` or `CAP_SYS_NICE`.
Changing a target whose real UID matches neither caller UID requires
`CAP_SYS_NICE`; `CAP_SYS_ADMIN` alone does not grant that authority.
The C control checks caller real/effective UID combinations, foreign target
ownership, isolated capabilities, priority round-trips and unchanged values on
rejection. It passes on pinned Linux. The old kernel fails the C control and
the original native unprivileged realtime case.

The clean standard and main artifacts each pass that C control and the native
case, with no skips. Standard evidence is at
`.work/tmp/ioprio-permissions-standard-proof/`, with ELF SHA-256
`83a615bf60191ddac3fb642c7f6c9e43911edbede961e49288383a45639035dd`.
Main evidence is at `.work/tmp/ioprio-permissions-main-proof/`, with ELF SHA-256
`9fd792ddd8be9161765bd70d0d9eb1cece7f9b06fe3ba52bd9bb324b7bba440c`.
Published-input checks pass. Group/user I/O-priority selectors, inheritance and
physical I/O scheduling are outside this repair.

Published successor `eac3a0b19` adds group and user I/O-priority selections across
all selected threads. Aggregate reads use the best effective priority, including
CPU-policy defaults; single-thread reads retain the raw stored value. Every bulk
write checks its target's real UID or capability authority. Linux 7.2's user-zero
read/write distinction is preserved. CPU nice now has one authoritative thread
scheduling value; `getpriority`, scheduler attributes, procfs and fork consume it.
CPU-priority writes authenticate ownership and enforce the nice limit or
`CAP_SYS_NICE` before changing that state.

The extended Linux C control passes. Before controls reject missing selectors,
stale nice after a scheduler change, and an unprivileged foreign-target update.
The finite concurrent-setter control passes; it is not a proof of every schedule.
Independent review finds the permission and duplicated-state findings resolved.
Both clean standard and main artifacts pass both I/O C regressions and all eleven
native scheduling cases, without skips. Standard evidence is at
`.work/tmp/ioprio-selectors-standard-proof/`, with ELF SHA-256
`f5a7bae573200498a2f5bd9859581fa58c1893c151888ca03fe570ee92c0be99`.
Main evidence is at `.work/tmp/ioprio-selectors-main-proof/`, with ELF SHA-256
`dcc0071b0418d8dd3d7d839b47b5f3a3e391c712e376fdfb839d2b238640251b`.
Published-input checks pass. Existing CPU-priority selector limitations, I/O
priority inheritance and physical I/O scheduling remain outside this repair.
Full native and maintained replay remain open.

Published successor `915cb64e6` exposes `/proc/PID/statm` and its task alias
from actual mapped-byte and anonymous/file resident-page counters. All seven
fields use pages, including executable extent and private writable mappings;
the Linux legacy fields remain zero. `stat`, `status` and `statm` share the
constant-cost memory readout. Only `statm` scans mappings for layout fields.
`status` now reports virtual size in kB. RSS remains a concurrent sample.

The static C control passes as root and UID 1000 on pinned Linux. The old kernel
fails its absent-file check and the native process-statistics assertion.
Both clean standard and main artifacts pass the root and unprivileged control,
both prior I/O regressions and all 36 native process cases, without skips.
Independent review finds no supported defect. Standard evidence is at
`.work/tmp/proc-statm-standard-proof/`, with ELF SHA-256
`a062dfae8724e25cde3030a2c40622c7748d85e55cc6b7abc07b824732c436de`.
Main evidence is at `.work/tmp/proc-statm-main-proof/`, with ELF SHA-256
`4fc5f4140827c611d950ecb83c34d328e7caae9f2e02f980c8294629428a42a1`.
Published-input checks pass. These samples do not establish atomic accounting
under arbitrary concurrent mapping changes. Full native qualification remains
open.

Published successor `6c752b269` rejects parent `setpgid` calls after a child's
successful exec with `EACCES`, including idempotent changes. Different-session
`EPERM` retains precedence. Failed exec, pre-exec parent changes and self changes
remain allowed. Exec history starts fresh on fork and is published under the
process-table lock before vfork wakeup or close-on-exec pipe completion.

The new static C regression passes as root and UID 1000 on pinned Linux.
The old kernel fails both controls and the original native process-group case.
Independent review finds no supported defect. Both clean standard and main
artifacts pass those controls, both earlier I/O controls, both memory controls
and all 48 selected native process and scheduling cases, with no skips.
Standard evidence is at `.work/tmp/setpgid-exec-standard-proof/`, with ELF
SHA-256 `ca13afcb0c1da9253827d382437384724a7d154586e44b97bfb227a60fb6cbb3`.
Main evidence is at `.work/tmp/setpgid-exec-main-proof/`, with ELF SHA-256
`f921f7f2b3e8bd50c5a3ffbd9cfbe8933aa42e782bd332874bb9afc5324d338b`.
Published-input checks pass. A separate replay of the earlier fourteen failures
now passes six and fails eight. That diagnostic retains its failed status at
`.work/tmp/native-fourteen-replay-6c752b269/`; it is not a full-suite result.

Published successor `3bd79cfbf` adds `/proc/PID/task/TID/children`. Each child
relation retains its parent thread in the existing process-wide child map.
Thread exit transfers those relations to a surviving sibling; final process
exit transfers them to the reaper. Waiting remains process-wide. Thread identity
survives nonleader exec. The process-level `/proc/PID/children` alias remains
absent, matching Linux. The existing process-level parent-death-signal limitation
is unchanged.

The static C regression passes as root and UID 1000 on pinned Linux. It checks
thread-specific ownership, zombie retention, reap, thread exit, `CLONE_PARENT`,
subreaper transfer and nonleader exec. The old kernel fails both controls and
the original native logger-reaping case. Independent review finds no supported
defect. Both clean standard and main artifacts pass both new C controls, the six
retained C control executions and all 98 selected native cases, without skips.
These probes use the established-session launcher and XSH `d9487ffc5`'s `within`
test overlay. Standard evidence is at
`.work/tmp/proc-task-children-standard-proof/`, with ELF SHA-256
`febfc33b98bc0cdc54e31ac6f1cd67c6f1676e6a3a31547b437c338df477a027`.
Main evidence is at `.work/tmp/proc-task-children-main-proof/`, with ELF SHA-256
`84d9e01c4805f3b9ffd72861042c5a5298c605df09242777dd673bb86f57052a`.
Published-input checks pass. The updated fourteen-case diagnostic at
`.work/tmp/native-fourteen-replay-d9487ffc5-3bd79cfbf/` passes ten and fails four.
Both netlink cases and both procfs-sampling cases remain unresolved. Its failed
status is retained. Full native qualification and final-pin maintained replay
remain open.

Published successor `9160b9644` adds real `NETLINK_GENERIC` sockets through the
existing netlink transport. Its registered `nlctrl` family answers lookup by
name or ID and complete family dumps, including sequence numbers, ACKs and
errors. The advertised operations match the implementation; dynamic families,
multicast notifications and `GETPOLICY` remain unsupported.

The static C regression passes as root and UID 1000 on pinned Linux. It covers
both socket kinds, port isolation and reuse, multipart dumps, partial dump flags,
large attributes, control ACKs and malformed requests. Independent review found
an oversized family-name policy defect. Four exact requests fail on the earlier
candidate and pass after the correction, matching Linux's `ERANGE` responses.
The correction passes a second independent review. Both clean standard and main
builds pass both generic controls, eight retained C executions and all 104 native
cases without skips. Published-input checks pass for both builds.
Standard evidence is at `.work/tmp/netlink-generic-standard-proof/`, with ELF
SHA-256 `a0cda85bc8bdf6938faa5c89b5081ed287bf84c28c7fff3562ace9680e364569`.
Main evidence is at `.work/tmp/netlink-generic-main-proof/`, with ELF SHA-256
`1892db781fb02978a0e5c2f45dc12a9d0b3f2f05f0c5dd0a3952665f171e6221`.
Socket diagnostics and procfs sampling still need repairs. Full native
qualification and final-pin maintained replay remain open.

Published successor `85ca4bf3c` records successful removal on each retained
dentry, so readlink displays the deleted suffix even when the inode still has
another hard link. Recreating the name leaves the old descriptor deleted.
Rename replacement marks the overwritten name and preserves the moving source;
exchange leaves both participants linked. It also releases the replaced tmpfs
inode's links, including both links of an empty directory.

The static C regression passes pinned Linux root and UID 1000 controls. It checks
raw filenames, surviving hard links, recreated names, same- and cross-directory
replacement, failed no-replace operations, removed directories and inode identity.
The guest runs the common profile on ext2 and the full exchange profile on tmpfs,
both as root and UID 1000. Ext2's existing `RENAME_EXCHANGE` rejection remains;
the successful-exchange control runs on the filesystem that implements it.
The old kernel fails all four deleted-path controls. The first candidate fixes
names but fails tmpfs link counts; the corrected candidate passes the complete
matrix. Independent review finds no supported defect. Both clean standard and
main builds pass all fourteen C executions and all 104 native cases without
skips. Published-input checks pass. Standard evidence is at
`.work/tmp/deleted-paths-standard-proof/`, with ELF SHA-256
`efd13ebbb5fce1e0255d7b4f169f47cbd0ce2e2e56af44261b113ff7722c1179`.
Main evidence is at `.work/tmp/deleted-paths-main-proof/`, with ELF SHA-256
`cfa6896db7e0c4a274cbee31f31a6960e0c9afe4e29e57f14e22ba981ff3f6e1`.
Anonymous temporary-file display and full Linux path-display conformance remain
outside this focused proof.

Published `5fda05945` implements actual dumpability state. Fork copies it;
`CLONE_VM` shares it. Valid `prctl` changes persist, while invalid requests,
failed identity changes and no-op setters preserve it. Identity changes and
privileged or unreadable exec reset it. Credential updates are prepared privately
so the shared reset precedes publication; matching writer and reader fences
preserve that order across peers with separate process mutexes. Exec also
preserves the required keep-capabilities reset.

Foreign inspection uses dumpability and capability policy. Filesystem-credential
checks use the caller's effective capabilities; real-credential checks use its
permitted capabilities. The target's permitted set must be covered unless the
caller has `SYS_PTRACE`. The static C regression passes pinned Linux root and
UID 1000 controls, including state inheritance, exec, identity changes, access
denial, capability-subset rejection and privileged bypass. The earlier candidate
fails the capability-subset counterexample. Independent review of the complete
change and the publication-order correction finds no supported defect. This
does not establish universal race freedom or core-file generation.

Published successor `1b74449a5` exposes `/proc/PID/{cwd,root}` and task aliases
through that policy. It retains actual target paths, including raw filenames,
renamed and removed directories, and chroot roots. Lookup runs before the write
guard in chdir, chroot and pivot_root; pivot also resolves both inputs before
taking the process table lock. Self links therefore complete without reentering
those locks. Independent review finds no supported defect. The root and UID
1000 C controls cover these paths, authorization, zombie/reap behavior and a
private-namespace pivot control. Earlier failed runs retain their failed status.

Both compatible repairs are qualified together on clean standard and main
builds: all eighteen C executions and all 105 native cases pass without skips,
and both published-input checks pass. Standard evidence is at
`.work/tmp/proc-fs-links-standard-proof/`, with ELF SHA-256
`cc13a52c4358fbf0aab95d8bb59befbc9d56e7f56c61da39f0bb2dae11efc40e`.
Main evidence is at `.work/tmp/proc-fs-links-main-proof/`, with ELF SHA-256
`242169ba4c45e8ca82cdbd444d045e4ad59fc75dbe1dc7c0a20eff7e0bfe1c96`.
The original descriptor native test now passes. The updated fourteen-case
diagnostic at `.work/tmp/native-fourteen-replay-d9487ffc5-1b74449a5/` has twelve
passes and two failures: TCP socket diagnostics and host sampling. Its UID 1000
observation finds `/proc/vmstat` and `/proc/diskstats` unavailable. Full native
qualification and final-pin maintained replay remain open.

Published `a30c08b31` and `23e5f4c70` implement `/proc/vmstat` and
`/proc/diskstats` from actual block I/O. The former counts initial BIO submission
once, then converts accumulated sectors to KiB. The latter tracks merged
requests, partition attribution, completion, outstanding I/O and elapsed time.
Rejected submissions still count globally, matching Linux's submission boundary.
All eight block kernel tests pass, including exact read/write units, queue
rejection, error completion, timing and cross-partition merges.

Published `30b366286` and `4a479c421` add resident `Cached` and `Shmem` fields.
Physical frame metadata owns the count. Aliases do not add pages, and truncation
does not release a frame still held elsewhere. Tmpfs, memfd and shared anonymous
mappings use shared accounting, including differently named tmpfs-backed mounts.
`Buffers` and `SReclaimable` report zero because there is no retained block-device
buffer cache or slab reclaim mechanism. The corrected final-frame ownership
kernel test passes. Its initial eager-RCU-release assumption fails; an attempted
RCU wait is aborted in the minimal test runner. Neither earlier result counts
as qualification. Independent review finds no supported production defect.

Both clean standard and main artifacts pass twenty-two C executions and all 108
selected native cases without skips, including the original host-sampling case.
Both published-input checks pass. Standard evidence is at
`.work/tmp/meminfo-counters-standard-proof/`, with ELF SHA-256
`c5f3c0c3d15889085a450c82601ba7be78b69dd1026cf5af36888112e1cf3bd9`.
Main evidence is at `.work/tmp/meminfo-counters-main-proof/`, with ELF SHA-256
`c69d54541c724426c44e91bdd42d0e00c5d818c1915926a0eeda996ae307671f`.
Main pins this successor in `dc7afeb4`. These guest runs include XSH
`6c0dc4e3f`'s deadline-test correction: cancellation can precede HTTP transmission,
while both real connections remain mandatory. Its Linux controls pass twenty
cases and reject the no-request mutation. The latest fourteen-case diagnostic at
`.work/tmp/native-fourteen-replay-6c0dc4e3f-4a479c421/` passes thirteen and fails
TCP socket diagnostics. Full native qualification and final-pin maintained
replay remain open.

The maintained replay at `ba0383234` passes both backends and ten recovery rounds.
It retains its own XSH pin and does not qualify this successor kernel. Final-pin
maintained replay remains open.

To run a kernel regression witness against the built bundle and against the
Linux reference with the same memory, run
`.out/host/x86_64/xsh infra/asterinas/run-witness.xsh -- asterinas|linux SOURCE.c DIR` on a C file
under `asterinas/test/initramfs/src/regression`. The runner compiles it
statically in the pinned development image, places it in the disposable root
copy, and requires the guest's witness start and finish markers. A kernel panic,
heap allocation error, or nonzero witness exit fails the run.

Run the kernel unit tests of one pinned-source crate with
`.out/host/x86_64/xsh infra/asterinas/run-ktest.xsh -- CRATE`, where `CRATE` is
`ostd`, `osdk/deps/frame-allocator` or `kernel/core` (the kernel crate itself).
The runner boots the OSDK test kernel in QEMU with KVM and two CPUs, and fails
unless every test passes. It needs a prior `make asterinas-build` for the OSDK
install. The kernel crate links `aster-cmdline`, which leaves the serial console
off unless the command line has `earlycon`, so the workspace `OSDK.toml` passes
`earlycon` to test kernels; without it the kernel crate's tests run silent and
the runner rejects them.

To run a guest case (a script and its helper programs) on either backend, run
`.out/host/x86_64/xsh infra/asterinas/run-guest-case.xsh -- asterinas|linux CASE_DIR MODE RESULT_DIR`.
A case that reuses a file kept elsewhere in the repository lists its
repository-relative path, one per line, in the case's `shared-sources`; the runner
copies each listed file into the staged case. The runner compiles each `.c` file in
the staged case, places the files under
`/usr/lib/asterinas/case`, and requires the guest's case start and finish
markers. `ASTERINAS_EXTRA_PACKAGES="ntpd-rs"` adds packages to the generation
for a build. With `LAPUTA_GUEST_NETWORK=tap` an Asterinas case runs inside a disposable
container network namespace with an owned TAP device `tap0` (192.0.2.1/24) wired to a
virtio-net device `eth0`; nothing on the host network changes. The Linux reference
guest gets the same TAP and a `virtio-net-pci` device when `LAPUTA_GUEST_NETWORK=tap`
(QEMU runs in an equivalent container). `ntpd-rs` also needs the operator-provisioned, git-ignored
`packages/ca-certificates/files/trust-update-key`; a worktree build must copy it
from the main checkout, because worktrees do not carry ignored files.

Run the IPv4 state operations cohort with
`.out/host/x86_64/xsh infra/asterinas/qualify.xsh -- network-state --backend both [--case NAME]`.
It builds and runs each netlink witness of the cohort on both backends, then runs
the `guest/asterinas/network-state` case in each mode (`loopback`, `link`,
`netlink-link`, `address`, `route`, `events`, `packet` and `ioctl-config`) against a
TAP-backed `eth0` and requires the two `NET_` transcripts to be identical. `link`
changes link state with `SIOCSIFFLAGS` and `netlink-link` with the packaged
`ip link set`, which sends `RTM_NEWLINK`. `route_types` installs local, broadcast,
anycast and multicast routes through `lo`, compares each route's type, scope,
protocol, table, flags and attribute order with Linux's, and compares the errno
of a scope that is too wide, a missing device, an unknown device and an unknown
type. Its gateway matrix compares those four types at global, link, host and
nowhere scope, with an explicit, inferred or missing interface. Local routes
refuse gateways. Broadcast and anycast routes accept gateways at link scope,
and multicast routes accept them at global and link scope.

`route_lookup` compares IPv4 output queries without a dump, including source,
output interface, mark, uid, and `RTM_F_FIB_MATCH`. The witness checks each
route type, rejection errno, attribute order, explicit-interface direct paths,
and missing or down devices. Broadcast sources fail with `ENETUNREACH`.
`RTM_F_FIB_MATCH` requires a stored route even when an explicit interface
permits a direct output path. Cache length, error and expiration are compared.
Cache use counts and ages are per-query state and are omitted from the
transcript. Nonzero `RTA_IIF` input-route queries remain unsupported.

`addr_config` compares finite preferred and valid IPv4 lifetimes. Deprecation
emits `RTM_NEWADDR`, and expiration emits `RTM_DELADDR`, removes derived routes
and prevents a new bind. Removing an address cancels its old expiry, and a
netmask change preserves its remaining lifetime and deprecated state.
Interface address labels such as `lo:expiry` resolve to their base device for
ifreq ioctls. As on Linux, infinite validity makes an address permanent and
reports both lifetimes as forever. A zero preferred lifetime still sets the
deprecated flag. Invalid lifetime pairs fail with `EINVAL`.

`events` also compares the route-netlink notifications. `ioctl-config` configures the address and netmask with
`SIOCSIFADDR` and `SIOCSIFNETMASK` through XSH's guarded `linux.ioctl`, and adds and
removes the gateway and network routes with `SIOCADDRT` and `SIOCDELRT` through the
case's `ioctl-route-probe` C helper (the guard's catalogue admits only ifreq-shaped
requests, so it cannot carry a `struct rtentry`). Besides the resulting address and
route dumps, it compares the errno of each failure: `ENODEV` for an unknown interface,
`EINVAL` for a non-`AF_INET` ifreq and a non-contiguous netmask, `EEXIST` for a
duplicate route, `ESRCH` for deleting a route that does not exist, and
`EAFNOSUPPORT` for a route destination that is not IPv4. Two normalizations apply:
the Linux reference has a `sit0` link, which the case omits, and IPv6 is outside the
cohort (the reference kernel has no IPv6 policy routing and adds link-local addresses),
so IPv6 address, route and rule lines are not compared.
The cohort uses whichever bundle `make asterinas-build` last selected.

Run the DHCP cohort with `.out/host/x86_64/xsh infra/asterinas/qualify.xsh -- network --backend both [--case NAME]`.
It runs the `proc_boot_id` and `udp_device` witnesses, then each mode of `guest/asterinas/dhcp`
(`lease-acquire`, `lifecycle`, `renewal`, `reconfigure`, `nak`, `restart`, `carrier`, `tcp`,
`reject-routes`, `syslog`) against the same
TAP-backed `eth0`. The container end of the TAP runs the XSH pin's scripted DHCP server
(and, for `tcp`, a C payload server) from the case's `peer.sh`; the guest runs the packaged `dhcpc`.
`carrier` also compares, at every step of its link cycles, `IFLA_CARRIER`, the carrier
change, up and down counts, the size and error and carrier counters of `IFLA_STATS64`
and `IFLA_STATS` on `lo` and `eth0`, whether `eth0` counted frames in both directions, and
the `TX errors` line of the packaged `ifconfig eth0`. Frame counts themselves differ between
the kernels and are not compared. `reject-routes` installs one foreign route of each type,
keeps them across a link cycle while `dhcpc` rebinds, connects UDP sockets through them
(`EINVAL`, `EHOSTUNREACH`, `EACCES`, and a throw that falls through to the `default`
table), and compares the errno of each invalid request and of the removals. `syslog`
compares `/dev/kmsg` records, priorities, escaping, the 1024-byte write limit, short-buffer,
end-of-ring, seek and overrun errors, then runs the packaged `syslogd --kmsg /dev/kmsg`
with the case's `syslog-client` C program and one kernel-ring record, and compares the
records it writes apart from times, sequence numbers and process ids.
The `NET_` transcripts of the two kernels must match. A mode takes 40 to 80 s per backend.

Run the login server cohort with
`.out/host/x86_64/xsh infra/asterinas/qualify.xsh -- ssh-login --backend both [--case NAME]`.
The bundle must hold the `oxish` and `oxish-client` packages. The `guest/asterinas/ssh-login`
case starts the packaged `oxish-server --mode login` as root and connects to it with the
packaged `ssh` over loopback TCP. `login` requires that the server refuses an accounts file others can
write and an accounts file that names root; that an unknown key and a `root` login are refused;
that a command runs with the `laputa` account's exact uid, gid and supplementary groups and cannot
regain root or read the host key; that an exit status and a fatal signal reach the client; and
that a terminal session gets its own `/dev/pts` device as controlling terminal, the client's
window size, a later window change and the login shell's exit status. The two `SSH_` transcripts
must match. The other modes are negative controls that must fail on their own check on both
backends: `root-allowed` starts the server with `--allow-root-login`, `groups-dropped` gives it a
group file without `tty`, and `window-frozen` never resizes the terminal.

Run the ext2 storage cohort with
`.out/host/x86_64/xsh infra/asterinas/qualify.xsh -- storage --backend both [--case dirty|full|unclean|corrupt]`.
It creates disposable 4096-byte-block ext2 images and runs the
`regression/storage/qualify` witness on both backends. `dirty` writes and
fsyncs a known payload, then the VMM is killed while the guest extends a churn
file; `full` fills the volume until `write` returns `ENOSPC` and unmounts;
`unclean` syncs the payload and is killed without an unmount, leaving a
consistent volume whose clean flag is clear; `corrupt` cleanly prepares a
payload image, then replaces the primary group descriptor's inode-bitmap
pointer on a disposable copy and requires both guests to refuse a writable
mount without changing the image. The host classifies every image with
`e2fsck -fn`, then `e2fsck -fy` on a fresh copy when the first pass reports
errors: exit 0 is clean, 1 or 2 is repaired, and anything else is
unrecoverable. A dirty image that is unrecoverable fails the cohort, as does a
corrupt image that e2fsck calls clean. Every clean or repaired result is
booted again on the same backend, which re-reads the payload hash and mode,
writes one verification file, and unmounts; the host then requires a clean
`e2fsck -fn`, the same clean-unmount flag the image had at mount, and an
incremented mount count. The two backends must produce identical `STORAGE_`
guest transcripts. Two fields are normalized because the Linux reference
mounts through the ext4 driver's ext2 mode: the exact `STORAGE_FULL_DONE` byte
count, since a write that cannot cover its whole range is rolled back by the
Asterinas ext2 driver but completed partially by ext4, and the
`STORAGE_CORRUPT_REFUSED` errno, where ext4 returns `EUCLEAN` and Asterinas
returns `EIO` before its descriptor-range check. Both backends still have to
report `ENOSPC`, refuse the corrupt mount, leave the corrupt image byte for
byte unchanged, and pass the same classification.

The remaining cohorts run the same way. `device` runs the baseline boot proof, whose
guest repairs a disk node twice from synthetic add events and again after a restart of the device service, the `device/block_uevent`, `device/kmsg` and `fs/sync/writeback` witnesses and
the modes of `guest/asterinas/device`: `sysfs`, `add` and `nodes` compare the device paths,
uevent data, synthetic add events and scanned node ownership of two disks, their partitions
and the memory devices with the Linux reference (the case ships `data-disk.sh`, which makes the
second disk both guests attach), and `missing` is a negative control that must fail with a
missing add event on both backends. `clock-abi` runs the `time/clock_adjust` witness. `clock` runs the
`network/udp_ancillary` witness and the `guest/asterinas/clock` case in the modes
`behind`, `ahead`, `frequency`, `pause` and `jump` (the last two on a TAP-backed network
with an outside peer). `recovery` repeats the boot proof and the DHCP `restart` and
`carrier` modes `LAPUTA_RECOVERY_REPEATS` times (3 by default; set 10 when a change touches boot, DHCP or the recovery path). `all` runs `baseline`,
`device`, `clock-abi`, `clock`, `network-state`, `network`, `ssh-login`, `storage` and `recovery` serially and
exits nonzero if any cohort failed. The wrapper exports `ASTERINAS_EXTRA_PACKAGES="ntpd-rs oxish oxish-client"`
unless the caller sets it, because the clock and login server cases need those packages in the
generation and a bundle built without them would replace the current one. A cohort names each case it passes
and fails when it ran none.

Account for the cost of the paired boot and numeric guests with
`.out/host/x86_64/xsh infra/asterinas/qualify.xsh -- resources --backend both [--case boot|numeric]`. It runs the
baseline case on each backend while sampling the VMM process (`firecracker` or `qemu-system-x86_64`)
every 50 ms, and prints one `resources:` line per backend and case: the kernel, initramfs and root
image sizes in bytes (Asterinas from the selected bundle, the Linux reference from its package;
the root is the same ext2 image, apparent and allocated), the guest memory read from the VMM's own
command line or configuration, the VMM's peak resident set (`VmHWM`) and, between a successful
`perf-gate-ready` and a successful `perf-gate-ready -1`, the VMM's user and system CPU time (all
threads, including guest execution, until the VMM exits after the guest powers off). Sizes and memory are
measured on every run. When either gate check fails the CPU time is printed as `cpu=deferred`
and the cohort ends with `perf gate deferred: host busy`; a run is never repeated until a gate
passes. The cohort fails when it observes no VMM process.

`run-guest-case.xsh` and `run-witness.xsh` accept a run only when the case or witness marker
is present, the exit status is zero, the complete guest marker set is present and the guest
powers off, on both backends. The viability profile runs its boot proof as a `sysinit` entry and ends the
inittab with a `poweroff` entry that exits at once, so xinit powers the guest off when the proof
has finished. The proof keeps the console it inherits. As the `poweroff` entry it ran on its own terminal
session, and one of 19 carrier runs on the Linux reference ended with the proof's output cut off mid-line and
the guest powered off before the completion marker; the cause was not established, and the `sysinit` form
is the one that every earlier run used. Linux powers off through ACPI
(the reference kernel package must be built from a Linux recipe that keeps the legacy ACPI power
path, or its guest halts with QEMU still running), and Asterinas writes QEMU's debug-exit device,
then the ACPI soft-off of the q35 machine and then the keyboard controller's reset, which ends a
Firecracker VM. After the completion marker the runner gives the VMM `LAPUTA_POWEROFF_POLLS`
polls of 0.2 s (300 by default) for Firecracker and 60 s for QEMU to exit with status zero, and
rejects a VMM that stays up, exits with another status or reports a kernel failure meanwhile.
A guest that stalls before the marker is rejected after its timeout. SIGTERM or SIGINT to a
runner, to `qualify-cohort.xsh` or to `qualify.xsh`, including one nested inside another,
stops the owned guests, removes the owned container (named `laputa-asterinas-case-PID`, with
its TAP and peer processes) and removes the cohort's results. A runner gives its child
`LAPUTA_CANCEL_GRACE_SECONDS` (20 by default) to stop after SIGTERM before it kills it, and
passes three seconds less to the child's own runners, so an outer runner never kills one that is
still cleaning up. A cohort runs its backends one after the other.

Check that the pins are public with `.out/host/x86_64/xsh infra/asterinas/qualify.xsh -- published-inputs --backend asterinas`.
It fetches the kernel commit and the XSH commit named in `infra/asterinas/inputs.lock` from the lock's
repositories into fresh bare caches under `.work/tmp`, requires each fetch to return exactly the locked
commit, and compares the kernel commit with the `asterinas` gitlink and the kernel's dev image version
with the lock's. A repository that answers but does not hold the commit fails, so a kernel commit that
exists only locally is red until the fork publishes it. The caches are removed on exit.

To account for many modules, run
`.out/host/x86_64/xsh infra/asterinas/native-batches.xsh -- asterinas MODULES BATCH_SIZE BUDGET_SECONDS DIR`
(or `linux`) on a list of test modules or exact test IDs, then
`.out/host/x86_64/xsh infra/asterinas/account-native.xsh -- DISCOVERED_IDS.json DIR [--baseline ACCOUNTING.json]`.
Each batch boots one guest from the built bundle. A guest that dies mid-batch
returns its in-flight module to the pending list once and records it as
interrupted if it dies alone. Modules left when the budget ends are written to
`unstarted.txt`; the accounting counts their cases and those of interrupted
modules as unexecuted. An interrupted exact selection excludes only that ID;
other completed IDs in the same module retain their results. The accounting exits nonzero when it finds no results, a
result for an undiscovered case, or a baseline case that no longer passes.
Its successful exit establishes accounting and pass preservation. Full native
qualification additionally requires no failed, unexecuted, unknown or
interrupted cases, with every skip assigned to its fixture or platform owner.
Run the accounting regression checks independently with
`.out/host/x86_64/xsht test tests/system/asterinas_native_accounting.xsh`; the host checks also run them.
To compare against the original A0 pass set, use
`.out/host/x86_64/xsh infra/asterinas/account-native.xsh -- DISCOVERED_IDS.json DIR --baseline infra/asterinas/a0-baseline.json`.
Discover the identities from the corpus the bundle carries: extract
`git archive HEAD` of the XSH snapshot under
`.out/asterinas-firecracker/xsh-snapshots/` and run `xsht test --list-json`
there. A list discovered from an older XSH lacks the pin's newer cases, so the
accounting reports them as unknown and fails.

Native cases carry fixed timeouts that the guest must meet on a shared host. The
`test-bb-awk` cases need about 1.9 s on Asterinas and 1.5 s on the Linux reference
against a 5 s limit, and a loaded host stretches both by 2 to 2.5 times, so a busy
fan-out reports `process timed out` for cases that are not hung. Each batch console
log prints the duration of every case: a run whose passing awk cases take more than
about 3 s ran on a loaded host, and its timeouts are not evidence of a kernel
defect.

For the paired boot and numeric pilot, provide a Laputa x86_64 Linux package
archive with built-in virtio and ext2 support:

```bash
LAPUTA_LINUX_KERNEL_PACKAGE=/absolute/path/to/linux-package.tar.gz \
  .out/host/x86_64/xsh infra/asterinas/qualify.xsh -- baseline --backend both
```

The runner copies the same verified PM root to each guest. Linux uses a
disposable initramfs that initializes loopback. `--backend linux` or
`--backend asterinas` selects one guest. `--case boot` or `--case numeric`
selects one case. The default Linux package path is
`.out/asterinas-firecracker/linux-package.tar.gz`. The pilot does not account
for the full native suite; the cohorts above each qualify only the cases they list.

Laputa keeps its Asterinas compatibility work in the `asterinas/` submodule,
which points at the pinned fork in `infra/asterinas/inputs.lock`. Missing
syscalls required by Laputa, XSH, or a selected guest test belong in that fork
with kernel regression coverage; do not work around them in userspace or skip
the exposing test. For a fingerprinted build of uncommitted local kernel edits,
run `ASTERINAS_LOCAL=1 make asterinas-test`. Commit a kernel change and update
the lock and submodule gitlink together before using the clean pinned workflow.

For an interactive session, run:

```bash
make asterinas-boot
```

The shell uses the pinned XSH commit. Type `laputa-exit` in the guest to stop
Firecracker; Ctrl-C interrupts xshi. `asterinas-shell` and `asterinas-viability` are legacy aliases
for `asterinas-boot` and `asterinas-test`.



## TCP socket diagnostics

Published `c3d0e614a` and `9ebef8747` implement the base TCP
`NETLINK_SOCK_DIAG` interface for IPv4 and IPv6. Dumps and exact tuple/cookie
queries expose actual transport state, endpoints, queues, file inode and owner.
A connection retains its cookie after the file closes and remains visible in
closing states and TIME_WAIT. Accepted sockets receive their real file identity;
`fchown` updates the reported owner. Collection borrows the transport tables in
the packet path's lock order; it retains no background socket references that
could delay refused-connect notification.

Dumps keep one bounded packet and a table cursor, refill after consumption, and
leave the cursor unchanged on peek. Their queue reservation is released at
completion. A structural table change marks the final response interrupted.
Unknown protocols terminate a dump with `NLMSG_DONE(-ENOENT)`; malformed and
unsupported requests report errors. Timer, retransmission and optional memory
or TCP_INFO telemetry remain unavailable. This is a base diagnostic subset,
not complete socket-diagnostic coverage.

The regression checks Linux root and UID 1000, both address families, queued
data, half-close, orphan and TIME_WAIT lifetime, ownership, cookies and protocol
replies. Its 700-listener case reproduces `ENOBUFS` before pagination and passes
afterward; peeking and eight completed empty dumps exercise cursor and capacity
release. Independent review found the overflow; a second review of its repair
found no demonstrated defect. The reviews did not rerun runtime tests.

Both clean normal artifacts pass twenty-four C executions and 110 native cases,
with no skips. Standard evidence is
`.work/tmp/tcp-sock-diag-standard-proof/`, with ELF SHA-256
`e496447eeca2b59589072eaa46bc13ea3caac5c03481a33d2a8023587de404c9`.
Main evidence is `.work/tmp/tcp-sock-diag-main-proof/`, with ELF SHA-256
`81b3152b3a9faff06c7d6c335581aa97435ca40eccf024f36337a8a3167570f2`.
Both published-input checks pass. The earlier fourteen-case diagnostic at
`.work/tmp/native-fourteen-replay-6c0dc4e3f-9ebef8747/` passes all fourteen cases
and the twenty-four C executions, without skips. These focused results do not
qualify the full native suite. The separate current-pin maintained replay passes
both backends and all ten recovery rounds, as recorded above.
