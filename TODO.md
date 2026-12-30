Prefix: LAP
Next: 241

Open work from package-manager development, the local bootstrap, and the
XSH/Laputa systems-foundation review. Priorities are assumed from impact;
verification gaps are marked unproven. [Roadmap](docs/roadmap.md) owns direction
and milestone sequencing; this file owns bounded implementation slices.

Apply the roadmap's design filter: keep policy in ordinary XSH, reuse narrow
host operations, and remove duplicated responsibilities rather than growing
parallel managers or frameworks. [XSH's queue](https://github.com/laputa-systems/xsh/blob/master/TODO.md)
owns shared substrate changes; peer IDs below identify coordination, not authority
to modify another checkout. Owning topic documents record qualified behavior
and its remaining limits.

### LAP-230 · P1 · Resolve missing glyphs in the experimental XTTY session

- **Area:** Workstation
- **Where:** `profiles/qemu-xtty.xsh`, `system/text_pixels.xsh`
- **Problem:** The personal terminal deliberately has no fallback. The 4 KiB and both 16 KiB ARM64 probes received LAPUTA! and rejected twelve identical Arabic boxes.
- **Recommendation:** Workstation uses XTTY with this known gap. Keep the existing multilingual test and personal font. Reopen a separate fallback build only on explicit owner direction.
- **Blocked by:** owner: decision:LAP-230/font
- **Acceptance:** Preserve the personal oracle and pass the existing multilingual, input and denial checks on both architectures, including both 16 KiB Aurora kernels.
- **Fix with:** none
- **Effort:** L

### LAP-231 · P1 · Adopt published ARM64 XSH with page-aware static startup

- **Area:** Bootstrap
- **Where:** `ci/xsh-release`, `infra/asterinas/inputs.lock`, `seed/xsh_seed.xsh`, `packages/xsh/PKGBUILD.xsh`
- **Problem:** [Crabc 68c0a7d5](https://github.com/joshuarli/crabc/releases/tag/release-68c0a7d5c889d92267567d6aec0bfbe660ef5e1c) ships the 16 KiB startup fix on both Linux targets. The host XSH release d3eddeef still pins d783a643. The guest consumes a separate locally built musl seed.
- **Recommendation:** Verify the [XSH candidate](https://github.com/laputa-systems/xsh/pull/1813) on all three kernels before requesting publication. Check the guest seed separately.
- **Blocked by:** owner: decision:LAP-231/xsh
- **Acceptance:** Verify immutable Crabc releases before relinking XSH. Pin the verified host release. Verify the guest release's applets, features, core archive and manifest before adoption. Boot a clean generation with no local substitution on 4 KiB and both Aurora kernels.
- **Fix with:** none
- **Effort:** L

### LAP-232 · P1 · Adopt the published ARM64 Linux player

- **Area:** Workstation
- **Where:** `packages/play/PKGBUILD.xsh`
- **Problem:** The recipe pins Play 0.43.6 for both architectures. The kiosk and sound proofs passed in an x86_64 guest. In an ARM64 guest the package and sound proofs passed; the kiosk proof stopped at Ghostty, because QEMU on macOS offers no OpenGL 4.3.
- **Recommendation:** Run `make profile-test` on an ARM64 Linux host with KVM and a virgl QEMU.
- **Blocked by:** hardware: an ARM64 Linux host with KVM
- **Acceptance:** Verify the new release and both architecture digests, ELF dependencies, FFmpeg ABI, playback, audio and recovery in clean guest builds.
- **Fix with:** none
- **Effort:** M

### LAP-240 · P1 · Adopt an XTTY that opens windows and starts where it was launched

- **Area:** Workstation
- **Where:** `packages/xtty/PKGBUILD.xsh`, `profiles/qemu-workstation/usr/lib/laputa/terminal.xsh`
- **Problem:** The pinned release b7679207 always starts in full screen, which hides the bar and its drive notices. A terminal opened from a folder starts in the home directory. [XTTY 25e73d12](https://github.com/laputa-systems/xtty/commit/25e73d1253f199e799e541c5b35470f39484c6c9) fixes both.
- **Recommendation:** Publish both Linux archives of that revision as a prerelease, then pin them with branch `feat/xtty-windowed`.
- **Blocked by:** owner: decision:LAP-240/xtty
- **Acceptance:** The Workstation drive and session drills pass with the published archives.
- **Fix with:** none
- **Effort:** S

### LAP-94 · P2 · Seed host-tools still installs build-base instead of the owned clang

- **Distribution Independence, Laputa PM owner.** [Static sysroot export](docs/PM.md#static-c-sysroot-export)
  is available independently of the seed. Run `xsht test tests/pm/pm_sdk.xsh` with
  the host tools from `make host-xsh`. Keep the current seed and locks while qualifying
  the exporter against independently bootstrapped packages.
  The [constructor check](tests/musl/README.md#static-pie-startup) failed on
  x86_64 with musl 1.2.6-16 and -20 despite PT_GNU_RELRO. With -21 and
  linux-headers 7.2.15-1, two exports matched and produced identical static
  PIEs in Alpine and Debian containers on one x86_64 host. The protected and
  unprotected probes passed. Repeat on native aarch64 before any cutover.
  For each release target, rebuild from pinned sources, compare two
  exports, pin the target and archive digest, and compile, link and run the
  consumer with only the selected SDK and owned tools. Require CRT, UAPI and
  compiler-rt coverage, working RELRO, no host header or library fallback and
  no ELF interpreter or dynamic dependencies. Keep the prior pins for rollback.
- **Area:** Build images / OT7
- **Where:** `seed/Dockerfile.host-tools:8`; `Dockerfile.package-tools` (the `test -x /usr/bin/cc` gate); `seed/images.lock`; `docs/DEVELOPMENT.md` "Rebuilding and repinning build images"
- **Problem:** `owned-tool-substitution` flags `build-base` in the host-tools Dockerfile as duplicating laputa-systems/llvm-prebuilt-musl. These are pinned bootstrap inputs: `seed/images.lock` records each published digest plus `dockerfile_sha256`, and package-tools refuses to build without `/usr/bin/cc`, which build-base currently supplies. Removing build-base without providing `cc` breaks the offline package-tools image, and changing the Dockerfile makes the lock stale until both architectures are rebuilt and repinned.
- **Recommendation:** Copy `/opt/laputa` from the pinned owned-tools image into host-tools (the doas-rs pattern), keep a `cc` symlink to the owned clang, and keep `e2fsprogs`, `util-linux` and the other Alpine tools. For x86_64 and aarch64, build both layouts with `xsh seed/images.xsh -- build --arch ARCH --seed-root PATH --sources PATH`, publish host-tools and package-tools to `oci.17166969.xyz/laputa-host-tools` and `oci.17166969.xyz/laputa-package-tools`, record the published digests and the new `dockerfile_sha256` in `seed/images.lock`, then recompute `package_key_ARCH` with `xsh seed/images.xsh -- key --arch ARCH`. Verify `repomod lint --rule owned-tool-substitution` is clean for laputa and that `make fetch`/`seed-smoke` still pass on both architectures. Publication was approved by the owner on 2026-11-26; the work was deferred then and laputa is out of the Owned-tools-first campaign scope until this ticket is done.
- **Fix with:** none
- **Effort:** L

### LAP-105 · P2 · musl's stub resolver poisoning assumptions are unmeasured on the pinned 7.x kernel

- **Area:** Security
- **Where:** `packages/upstream_pins.xsh:18` (Linux 7.2.15); `packages/musl/PKGBUILD.xsh:13` (1.2.6); musl `src/network/res_msend.c:123-153` (one unconnected UDP socket, ephemeral bind) and `src/network/res_mkquery.c:37` (clock-derived TxID); `packages/laputa-net/dhcp-eth0.xsh:13` (`/etc/resolv.conf` owner); `packages/crabtables/nftables.conf:5-10`; `system/qemu.xsh:253-255` (user networking); `guest/qemu-maintained-health.xsh` (sysctl recording); `guest/qemu-maintained-proof.xsh`
- **Problem:** The 2026-11-28 musl report shows `__res_msend_rc` sends every query from one unconnected UDP socket: it binds an ephemeral port and uses `sendto`, so a probe to the open port is answered while a probe to a closed port draws ICMP port-unreachable, and responses are checked against the server address only in user space. Linux 7.1 raised `net.ipv4.icmp_msgs_per_sec` and its burst to 10000 (commit 64db5933c7ad), which makes the port scan fit inside musl's 5 s lookup window; the Nankai testbed measured 20/20 successes in 3.1 s with the new defaults and 0/4 with the old. The maintained guest on Linux 7.2.15 now records `rp_filter=0`, `accept_local=0`, `route_localnet=0`, `icmp_msgs_per_sec=10000`, `icmp_msgs_burst=10000` and `ip_local_port_range=32768 60999`, so the kernel condition holds there too. Reachability remains unproven: the maintained qualification profile uses QEMU user networking with no `hostfwd`, which does not forward unsolicited packets to the guest, while a TAP or hardware deployment would expose the port to the LAN. The firewall accepts ICMP and established UDP. DNS cannot by itself authorize a snapshot generation or an SSH host, so the credible impact is availability and phishing, not authoritative compromise. The TxID is a deterministic function of `CLOCK_REALTIME` nanoseconds, so the experiment must measure the effective guess space rather than assume 16 random bits. No upstream fix exists; the thread ended with Felker asking for actual testing.
- **Recommendation:** The user-networking half is recorded: the maintained proof binds `10.0.2.15/24` from server `10.0.2.2` with the default route through `10.0.2.2`, which is QEMU slirp and has no `hostfwd`, so unsolicited LAN probes cannot reach the guest. The TAP/bridged half is blocked on this host. `CapEff` is 0, `ioctl(TUNSETIFF)` returns `Operation not permitted` even though `/dev/net/tun` exists, `unshare -n` returns `Operation not permitted`, and `ip_unprivileged_port_start=1024`; there is also no second host to probe from. On a host with `CAP_NET_ADMIN` or a second machine, create the TAP/bridge, probe the guest's ephemeral port while a lookup is pending, send a forged answer carrying the configured server address with a matching question and TxID from a different source port, and repeat with a wrong TxID; assert which responses the stub accepts and whether a wrong TxID ends the lookup. Keep DHCP renewal, resolver restart, NTS sync, SSH host-key verification and signed snapshot fetches passing. If an exposed path accepts forged answers, qualify one mitigation: an upstream connected-socket change, dropping the guest's outgoing ICMP port-unreachable replies, or a local resolver; test asymmetric routing and TAP before any global `rp_filter` change. Add no production DNS daemon from this finding alone.
- **Fix with:** security
- **Effort:** M

### LAP-210 · P2 · One wrong line in `/etc/sysctl.d` keeps a machine with `doas` from booting

- **Blocked by:** owner: decision:LAP-210/sysctl
- **Area:** Boot · settings
- **Where:** `packages/baselayout/files/rootfs/usr/lib/init/rc.boot` (`sysctl_result`, `require_safe_terminal_policy`); `linux.sysctl_load_dirs` in laputa-systems/xsh (`src/modules/linux/real/fs.rs`)
- **Problem:** `linux.sysctl_load_dirs` stops at the first line that fails, for example a key of a module that is not loaded, and does not name it. Where `doas` is installed, `rc.boot` then fails, so the kernel panics and the machine restarts every 30 seconds. On an installed disk both generations read the same `/etc`, so only the installer medium helps. Without `doas` the boot goes on, but the settings after that line are missing, such as the one that switches IPv6 off. Reproduced in an emulated machine built from the packages.
- **Recommendation:** (1) Let `sysctl_load_dirs` try every line and name each one that failed, as `mount_all` does. (2) Have the boot name them and go on. Of the shipped settings only `dev.tty.legacy_tiocsti` protects one user from another; the IPv6 settings of `laputa-net` keep an unfiltered machine off IPv6, so name them too. (3) Have the boot write `dev.tty.legacy_tiocsti = 0` itself after it has read the files, so that no other line can prevent it. (4) If the value is still not 0, switch off only `doas`, by binding `/dev/null` over `/usr/bin/doas`, say so on the console and go on without a root shell. A machine without `doas` boots with any value today. This loosens a rule that stops the boot, so it needs the owner's decision first.
- **Acceptance:** In an emulated machine with `doas`, a wrong line in `/etc/sysctl.d` is named and every other setting is applied. A line that sets `dev.tty.legacy_tiocsti` to 1 has no effect. Where the value can't be set to 0, the machine boots, says why, and `doas` ends with "Permission denied".
- **Fix with:** none
- **Effort:** S

### LAP-211 · P3 · A `/etc/doas.conf` that doesn't load leaves no way to open the Workstation's lock

- **Blocked by:** owner: decision:LAP-211/doas
- **Area:** Workstation · lock
- **Where:** `profiles/qemu-workstation/usr/lib/init/rc.d/01-workstation-lock.boot`, `unlock-check` in `profiles/qemu-workstation/usr/share/tinyland/desktop.conf`, `load_paths` in doas-rs
- **Problem:** Tinyland asks `doas` to check the password. `doas` loads no rules at all while `/etc/doas.conf` is missing, can be written by others, or has a line that doesn't parse. Then no password opens the lock, and nobody can become root to repair the file. With `lock-at-start yes`, which the installer writes with a password, a reboot doesn't help, and an earlier generation reads the same `/etc`. No other login exists. A changed or deleted rule in a file that loads no longer matters: the lock's rule is in `/etc/doas.d`. `tests/integration/lock_rule.xsh` shows both.
- **Recommendation:** At boot, keep a copy of the last policy that loads, and put it back when the current one doesn't. That can bring back a looser policy than the one a person was writing, so it needs the owner's decision. A root service that only checks a password would open the lock but leave nobody able to become root. An attempt must cost no less than it does now, and a failed check must never open the lock.
- **Acceptance:** With a missing or malformed `/etc/doas.conf`, the right password opens the lock after a restart, a wrong one doesn't, and the user can become root to repair the file.
- **Fix with:** security
- **Effort:** S

### LAP-112 · P2 · Package snapshots and trust releases depend on Ed25519 authorization

- **Area:** Security
- **Where:** `pm/repo_snapshot.xsh`, `trust/release.xsh`, `trust/update.xsh`, and `docs/CERTIFICATE-TRUST.md`.
- **Problem:** Package snapshot keys and signatures use fixed Ed25519 encodings and any provisioned key can authorize a snapshot. Certificate-trust releases use one independently provisioned Ed25519 key. Migrating TLS leaves both authorization paths on Ed25519. A practical compromise is unproven.
- **Recommendation:** Review independent provisioning, verifier-controlled cutover, rollback protection, and offline recovery before selecting the successor signature format and policy.
- **Fix with:** architect
- **Effort:** M
- **Design:** [Draft RFC](docs/rfc/LAP-112-signing-migration.md)

### LAP-164 · P2 · The proofs of an installed Workstation have not run since its image lost the qualification hooks

- **Area:** Workstation · qualification
- **Where:** `system/workstation_proof.xsh`, `guest/workstation-proof-setup.xsh`, `guest/workstation-proof-hook.xsh`, `system/qemu.xsh` (`with_proof_disk`)
- **Problem:** The Workstation image has no proof, probe or launcher in it any more, and its proofs come on [a disk of their own](docs/BOOT.md#qualification-programs). On December 25, 2026, at 764bc973, these passed on x86_64: `laputa test qemu-workstation`, `workstation_session`, `workstation_presentation`, `workstation_drives` and `make census-workstation`. All three ways to start a proof also work on an emulated installed disk, with a small program in place of the desktop's proof. The proofs of an installed Workstation have not run with a built image.
- **Recommendation:** With a built `qemu-workstation`, run `make wifi-workstation`, `installer-qemu-test` with `INSTALLER_PROFILE=qemu-workstation`, `workstation_installed`, and `workstation_guest`, which needs a second bundle with another kernel release. Run `laputa test qemu-tinyland-ghostty` too, whose image keeps its proof.
- **Acceptance:** All of these pass.
- **Fix with:** none
- **Effort:** S

### LAP-174 · P2 · xinit logging loses records during rotation and has limited inspection

- **Area:** xinit · Logging
- **Where:** `xinit/xinit.xsh` (log rotation, spawn and show_logs), `xinit/docs/INIT.md#logs`, `tests/integration/log_pressure.xsh`.
- **Problem:** Combined stdout/stderr goes directly to a file; copy-truncate can lose writes, unlink can strand output, and logs reads only the current file in full. No capture timestamp, stream attribution, or follow mode exists.
- **Recommendation:** Keep a bounded plain-file per-service log owned by xinit, without a new daemon, database or mandatory syslog. Establish a single writer/rotation boundary that permits rename-and-reopen without losing accepted records; reuse narrow XSH stream/event operations if necessary. Preserve arbitrary output bytes, define timestamp and stream metadata for records, handle partial lines and log pressure explicitly, and bound memory/backpressure so other services remain responsive. Add logs -f, -n N and --since DURATION covering retained rotations; define access permissions and compatibility/migration. Decide first who reads the pipes, because the file cannot keep a single writer while services hold it open themselves. (1) The scanner reads them: no extra process, but `unix.wait_pid1_event` waits on one descriptor, `spawn_process_group_log` opens the file and offers no separate stdout and stderr pipes, a slow disk stalls supervision, and a scanner restart closes every pipe. (2) One logger process per service: isolation and simple rotation, at the cost of one resident `xsh` per logged service. (3) One log process for all services: one resident process, but it needs the pipes handed over and kept open across its own restart. Timestamps and stream names also change the bytes in `current`, which `logs` and the guest proofs read raw today, so the format needs a migration rule.
- **Measured, December 26, 2026:** Option 2 is built, with docs and tests, on `feat/xinit-service-logger`, and merged with the xinit of e23cf9ef on `claude/lap-174-service-logger` (07372815, 98 xinit tests pass). It stays a branch, for two reasons. Memory: the Workstation has 8 longruns with a log, and after 4,800 lines and 4 seconds of rest their loggers hold 58.6 MB of private memory; one logger per service in a small script of its own holds 25.7 MB, and one process for all services (option 3) 3.4 MB. Blocking: with a logger stopped by `SIGSTOP`, a service writes 64 KiB more and then blocks on its next message. One logger per service holds up that service, one for all holds up every service. A pipe that refuses instead of blocking ends programs that can't bear a lost message. Since 414efd12 a service starts without its log when the disk is full, which was the urgent part. Whoever takes this up again should start from option 3 and first find an answer for a logger that hangs.
- **Acceptance:** Sequence-numbered concurrent stdout/stderr writers survive multiple rotations without missing or duplicated accepted records in the normal writable-filesystem case; follow crosses rotation, tail/since agree with retained records, and deletion/reopen, disk-full recovery, partial records and shutdown are covered. Existing log-pressure and lifecycle proofs remain green. Document any unavoidable loss and durability boundaries rather than promising lossless power-failure behavior.
- **Fix with:** architect, os-boundaries
- **Effort:** L

### LAP-179 · P1 · Extend execution census to real development and maintenance workloads

- **Area:** Workstation · Userspace audit
- **Where:** `qualification/execution-census/census.xsh`, `programs.json`, `system/execution_census.xsh`, `docs/EXECUTION-CENSUS.md`, installed Developer/Workstation proofs.
- **Problem:** The current census covers boot, idle, lock, terminal, browser, audio and hotplug, but explicitly excludes usr provisioning, agent worktrees, system upgrade and self-hosted XSH builds. Package and runtime minimization decisions therefore lack evidence for the owner's everyday workloads.
- **Recommendation:** Reuse the existing census and disposition schema; add independently selectable, deterministic scenarios for usr provisioning, a bounded offline coding-agent/worktree workflow, a self-hosted XSH build/test, and generation upgrade/rollback. Use pinned inputs and distinguish fixture-only processes, build-only tools, security boundaries and ordinary runtime dependencies. Keep traces bounded; no permanent tracing kernel or agent is required. Report installed-but-unobserved executables as candidates, never automatically remove them.
- **Acceptance:** Each scenario produces a reproducible report with execution counts/parents, ownership, resident process memory, and the installed-file inventory; unknown executions and lost events fail closed. Prove a deliberately unlisted executable is detected, maintain existing desktop coverage, and record cold/warm cost and any unqualified workloads. Use the results to propose removals with real workload evidence.
- **Fix with:** none
- **Effort:** M

### LAP-16 · P3 · Exercise sound and wireless device support

- **Area:** Tests
- **Where:** `system/qemu.xsh:1`, `packages/linux/files/config/aarch64/base-aarch64.fragment:1885`, `packages/linux/files/config/x86_64/base-x86_64.fragment:2092`
- **Problem:** The graphical proof covers neither sound nor wireless devices. WLAN has no hardware driver in the kernel fragments, and QEMU does not exercise the installed audio tools.
- **Recommendation:** When hardware work is admitted, qualify audio on the supported device path. The Workstation takes `wpa_supplicant` now (W7), and oxwifid stays a later candidate under the [roadmap decision](docs/roadmap.md#later). Confirm the owned oxwifid fork's license coverage and obtain an independent protocol and crypto audit before adoption. Qualify it on supported hardware for the station and access-point roles in place of the profile-selected `wpa_supplicant` and `hostapd`.
- **Fix with:** reference-parity
- **Effort:** M

### LAP-20 · P3 · Fork the Rust toolchain build to retire gnu-stubs

- **Area:** Dependencies
- **Where:** `packages/gnu-stubs/PKGBUILD.xsh`, `packages/cargo/PKGBUILD.xsh`
- **Problem:** Laputa-built Rust packages no longer load libgcc_s.so.1: the cc wrapper links LLVM's static libunwind.a for `-static-libgcc`. Play 0.43.2 links its GCC runtime statically. One consumer still needs gnu-stubs at run time: the prebuilt upstream `cargo`, `rustc`, `rustdoc`, `rust-lld`, `rust-analyzer-proc-macro-srv` and `libstd-*.so` from static.rust-lang.org import `_Unwind_*` from libgcc_s.so.1, and Laputa cannot relink them. Builds also take gnu-stubs' empty crtbeginS.o and crtendS.o from cargo's closure.
- **Recommendation:** Fork the Rust toolchain build under laputa-systems and build cargo, rustc and the musl std from source against Laputa's musl with the `llvm-libunwind` std feature, so nothing imports libgcc_s. Retire libgcc_s.so.1 and the crt stubs once no recipe or prebuilt input needs them. Acceptance: No package's installed ELF files carry a libgcc_s NEEDED entry or a GCC runtime import, the PM ELF check reports no gnu-stubs provider, and Rust packages still build and pass their proofs with the source-built toolchain. Parked: The prebuilt `cargo`, `rustdoc`, `librustc_driver`, `libstd`, `rust-lld` and helper tools import libgcc_s; `rustc` does not. A source-built `cargo` needs an OpenSSL-compatible TLS library for curl, libgit2 and libssh2, and Laputa ships none: the routes are curl's rustls backend (needs `rustls-ffi`, which the rust source does not vendor, and drops ssh git), AWS-LC through `openssl-sys`, or a `cargo` without network TLS. Each adds work or a native dependency the owner does not want now, so gnu-stubs stays. The prebuilt 1.99.0 works as stage0 and Laputa's LLVM 23.1.5 as the external LLVM. The cargo proof skips its runtime check when `libgcc_s.so.1` is absent, so it must become a real run once gnu-stubs leaves its closure.
- **Fix with:** reference-parity, dead-code-archaeology
- **Effort:** L

### LAP-83 · P3 · Guest drills copy the seed's musl rustflags and XSH features

- **Area:** Build
- **Where:** `guest/qemu-developer-proof.xsh` (`STATIC_MUSL`, `FEATURES`) and `tests/integration/fixtures/successor_guest.xsh` (`STATIC_MUSL`); `seed/xsh_seed.xsh` (`xsh_seed_clang_rustflags`, `xsh_seed_features`)
- **Problem:** The seed builds, with Docker and with installed tools, take their flags and features from `seed/xsh_seed.xsh`. The two scripts that run in a guest without a checkout still write their own copy of the `__isoc23_*` aliases, and the Developer drill has its own feature list (no ssh, with `xsht/native-tests`). A seed flag change does not reach them.
- **Recommendation:** Give both scripts the flags from the host, through the drill's kernel words or the inputs disk, and state the feature difference where the Developer drill is defined; rerun both drills.
- **Fix with:** single-source-of-truth
- **Effort:** S

### LAP-86 · P3 · Asterinas rejects malformed trailing netlink attributes that Linux ignores

- **Area:** Asterinas fork · netlink
- **Where:** `asterinas/kernel/core/src/net/socket/netlink/message/attr/mod.rs` (`AttrValidation::LegacyChange`), `asterinas/test/initramfs/src/regression/network/rtnl_ack.c:114`
- **Problem:** A legacy (non-strict) `RTM_NEWADDR` whose last attribute overruns the message gets `EINVAL` on Asterinas. Linux parses these requests with `NL_VALIDATE_LIBERAL`, warns about the leftover bytes and applies the attributes before them. The fork chose the stricter answer in `12249b0fe` and marked the `rtnl_ack` case Asterinas-only. Upstream's 2026 netlink framework had moved Asterinas to the Linux behavior; the 2026-11-21 rebase restored the fork's divergence with `LegacyChange` so the witness keeps passing.
- **Recommendation:** Once the Linux backend can run again, record Linux's reply for the three malformed-attribute requests in `rtnl_ack` on both backends. If Linux acknowledges them, drop `LegacyChange`, change the case to expect the Linux reply (deleting the address it creates), and run it on both backends. Acceptance: `qualify.sh all --backend both` passes `network/rtnl_ack` with the malformed-attribute case run on both backends and the same result on each.
- **Fix with:** reference-parity
- **Effort:** S

### LAP-96 · P3 · Three upstream musl correctness fixes are unapplied in 1.2.6

- **Area:** Security
- **Where:** `packages/musl/PKGBUILD.xsh` (`ver = "1.2.6"`); musl `src/passwd/getspnam_r.c` (`xatol`), `src/stdio/getdelim.c:74`, `src/time/__tz.c:262-322` (`scan_trans`); musl list threads of 2026-11-23 (getdelim), 2026-11-25 (shadow overflow), 2026-11-26 (single-transition TZif)
- **Problem:** (1) The shadow parser accumulates numeric aging fields into a signed long without overflow checks: undefined behaviour and wrong values on oversized fields. doas-rs reads only `sp_pwdp`, so no authentication impact is shown. (2) `getdelim` compares high-bit delimiters (128-255) wrongly on its unbuffered path where `char` is signed. (3) For TZif files with exactly one transition, `scan_trans` takes the last-transition branch before the pre-transition branch, so timestamps before the transition get the footer rule instead of the initial type (RFC 9636). Real zones have this shape, for example Africa/Abidjan and America/Anguilla. All three patches were still under list review when filed.
- **Recommendation:** When each patch is final upstream, backport it beside the existing musl backports with a regression in the musl package proof: `fgetspent` on valid, empty, maximal, overflowing and malformed fields; a buffered-versus-unbuffered `getdelim` comparison with a high-bit delimiter; `localtime_r` before, at and after the transition for every single-transition file in the packaged tzdata tree against an independent reference, with multi-transition zones as controls. Qualify on both architectures as for the musl proof.
- **Fix with:** none
- **Effort:** M

### LAP-102 · P3 · Complete libc floating-point qualification

- **Area:** Tests
- **Where:** `tests/musl/qualify.c`, `tests/musl/decimal-corpus.txt`; musl `src/internal/floatscan.c`
- **Problem:** The independent binary32 and binary64 round-to-nearest decimal corpus covers 1,451 selected cases, not binary80 or binary128 and not all inputs. The separate strict semantics check reports two distinct gaps in the packaged libc: inexact hexadecimal subnormal conversions omit `ERANGE`, and directed rounding of tiny decimal inputs can return zero with the wrong sign. On native aarch64, some inexact decimal subnormals omit `ERANGE`, tiny directed conversions return the wrong magnitude, and directed overflow returns infinity instead of the largest finite value. The upstream decimal underflow errno fix does not address hexadecimal inputs. The exact normal-boundary errno policy depends on the choice of tininess detection. POSIX and ISO C differ on underflow errno.
- **Recommendation:** Qualify the corpus and strict rounding and errno cases on both native architectures with `tests/musl/README.md`. Resolve the hexadecimal underflow errno, directed-rounding signed-zero, and additional aarch64 rounding and errno failures independently. Investigate compiler-rt binary128 helpers as a possible contributor before assigning their cause. Retain both checks and libc-test. Extend independent coverage to binary80 and binary128 only with an independent oracle, and classify normal-boundary errno against the chosen contract. Upstream notes the separate hexadecimal gap in [the decimal fix](https://github.com/ifduyue/musl/commit/6426a515e042f32cb9f1d82ec9d0905e0c500d6c). Generate a small pinned MPFR corpus for binary80 and binary128 across all four rounding modes. Include midpoints, subnormals, signed zero, and overflow. Compare result bits separately from errno. Use TestFloat or SoftFloat for the binary128 arithmetic used by the conversion paths and verify the test links the packaged compiler-runtime archive.
- **Fix with:** none
- **Effort:** M

### LAP-104 · P3 · Four Wayland recipes duplicate the DTD, scanner and Meson patch machinery

- **Area:** Build
- **Where:** `packages/wayland-libs-client/PKGBUILD.xsh:63-204` and `:207-219`; `packages/wayland-libs-server/PKGBUILD.xsh:63-204` and `:207-219`; `packages/wayland-libs-cursor/PKGBUILD.xsh:63-179` and `:181-194`; `packages/wayland-dev/PKGBUILD.xsh:143-229` and `:231-291`
- **Problem:** `write_embedded_dtd`, `patch_python_generator` and `build_wayland` are copied per recipe instead of owned once. Client and server are byte-identical, cursor's `patch_python_generator` takes no native scanner and omits the cross-build Meson replacement, and dev inlines `build_wayland` in its own proc. The copies have already diverged on dependencies: `wayland-libs-server` is the only libs recipe with expat in `deps`, while upstream libwayland-server links ffi, rt and epoll and only the scanner links expat. Every Wayland bump, cross-build fix and new protocol consumer (dma-buf, explicit sync) must be repeated four times, and the duplicated code hides exactly this kind of drift.
- **Recommendation:** Move the three procs into one shared package module imported by the four recipes, following the `packages/upstream_pins.xsh` precedent, and keep each recipe's filetree and payload trimming. Settle the drift while moving: rebuild one libs package and read DT_NEEDED to decide whether the scanner needs target expat as `mkdeps_target` or nothing rather than a runtime `deps` edge, and check cursor's build.ninja-only rewrite on a cross build. Accept identical installed manifests, identical generated protocol output for the packaged protocol XML, and an unchanged runtime dependency closure.
- **Fix with:** deduplicate
- **Effort:** M

### LAP-107 · P3 · regcomp dereferences a failed allocation instead of returning REG_ESPACE

- **Area:** Security
- **Where:** `packages/musl/PKGBUILD.xsh:13` (1.2.6), `:49-140` (existing patches); musl `src/regex/regcomp.c:1051` (`tre_ast_new_union` result unchecked), `:1067` (passed to `marksub`), `:759` (`node->submatch_id` dereference), and the unchecked `tre_ast_new_catenation` call above; musl list 2026-11-29 messages 5-14
- **Problem:** A failed `tre_ast_new_union` leaves `nunion` NULL, `marksub` dereferences it at `node->submatch_id`, and `regcomp` terminates the process instead of returning `REG_ESPACE`; Felker also flagged the unchecked `tre_ast_new_catenation` one line above, which can misparse silently. The pinned 1.2.6 carries eight local patches (regcomp integer-overflow, GB18030 iconv decoder, floatscan wrap, resolv zero attempts, timer create thread, fnmatch ranges, decimal underflow errno, and regcomp stack) and is affected. Szabolcs Nagy posted `0001-regex-fix-missing-alloc-failure-checks-in-regcomp.patch` to the list on 2026-11-29 20:07, but it is not in 1.2.6 and its merge was not confirmable. This is a second `regcomp` crash path, distinct from LAP-91's stack exhaustion: it needs allocation failure rather than a long pattern, and no maintained service is shown to compile an attacker-controlled regex. Felker asked that no LLM-generated patch be sent to the list, so only the maintainer patch is in scope.
- **Recommendation:** Wait for the list patch to merge, then backport it as a checksum-bound patch beside the existing eight. Add a deterministic allocation-failure regression to the musl proof: in a child process with a bounded address space, compile a pattern sized to exhaust the remaining heap and assert `REG_ESPACE` and no signal, then verify ordinary alternation and grouping still compile and match. Run it on x86_64 and aarch64 like the other musl regressions, and keep the long-literal cases separate.
- **Fix with:** security
- **Effort:** M

### LAP-113 · P3 · musl formatted output has upstream correctness reports

- **Area:** Libc
- **Where:** `packages/musl/PKGBUILD.xsh`. See the musl reports on [floating-point output](https://www.openwall.com/lists/musl/2026/12/03/3) and [positional precision](https://www.openwall.com/lists/musl/2026/12/03/1).
- **Problem:** The upstream reports cover a floating-point precision overflow, uninitialized positional precision state in narrow and wide output, and rejection of wide pointer output. The current pin predates the reports. Reachability in a maintained-profile consumer is unproven.
- **Recommendation:** Review finalized upstream fixes together in the next libc maintenance batch. Verify defined overflow handling in a bounded child process, ordinary floating-point output, positional precision, and wide pointer output on both architectures. Reprioritize the overflow if a maintained-profile consumer makes it reachable.
- **Fix with:** none
- **Effort:** M

### LAP-116 · P3 · musl 1.2.6 nftw can leak a directory descriptor when the callback stops the walk

- **Area:** Packages, musl
- **Where:** packages/musl/PKGBUILD.xsh (1.2.6, eight local patches, none touching src/misc/nftw.c)
- **Problem:** A report on the musl list (2026-12-03, confirmed 2026-12-04) shows `nftw()` returning without closing the directory it opened when the callback returns nonzero; the ancestor-cycle path returns early the same way. The packaged source has that pattern. No direct `nftw` caller was found in the distribution's own sources; third-party packages were not searched, and no upstream fix or CVE exists yet. Unverified on the packaged libc.
- **Recommendation:** Watch for the upstream fix and carry it as a checksum-bound patch when it lands. Add a bounded regression against the packaged libc on both architectures: in a child with a low descriptor limit, stop a walk through a nonzero callback repeatedly and require the callback's value back and an unchanged descriptor count; add a cycle fixture if the second path is confirmed.
- **Fix with:** none
- **Effort:** S

### LAP-119 · P3 · Qualify direct PCM for Play

- **Area:** Desktop audio
- **Where:** [LAP-51](docs/rfc/LAP-51-c-free-userspace.md#keep-lower-confidence-projects-bounded), [native census](docs/NATIVE-CENSUS.md#providers)
- **Problem:** Play currently uses alsa-lib. Laputa and Asterinas need a shared definition of the PCM and control operations Play actually uses.
- **Recommendation:** Start the [Play backend change](https://github.com/joshuarli/play/blob/main/TODO.md#play-72--p3--qualify-direct-linux-pcm-output) on Linux. Qualify the narrow PCM/control ioctl subset on QEMU virtio-snd with the WAV audiodev output as the independent oracle, then run the same path on the same virtual device in Asterinas LC-51. Exclude `asound_uapi_raw`, `alsa-utils-minimal`, and `alsa-ucm-conf` from the direct-audio profile. The last two remain optional packages. Defer mixing until concurrent applications need it.
- **Fix with:** reference-parity
- **Effort:** M

### LAP-121 · P3 · Qualify rootless installer root population with mke2fs

- **Area:** Installer storage
- **Where:** [Installer components](docs/INSTALLER.md#components), `packages/e2fsprogs/PKGBUILD.xsh`
- **Problem:** The XSH formatter writes a journal-less ext2-style root and its checker only validates the superblock. The retained e2fsprogs recipe currently packages `e2fsck`.
- **Recommendation:** Qualify e2fsprogs' [`mke2fs -d`](https://man7.org/linux/man-pages/man8/mke2fs.8.html) on a regular image file populated rootlessly from the staged installer tree. Fix the hash seed, UUID, and filesystem and staged-tree timestamps for identical inputs. Verify reproducible images, root metadata, offline `e2fsck`, and installed boot, and check that the pinned tool builds and runs on macOS as well as Linux. Evaluate [ferrosys](https://github.com/gregordinary/ferrosys/tree/3733706b300414bf74384391df0aec77467a106b) only for disposable test images, using e2fsprogs as the independent oracle. Production roots use the qualified e2fsprogs path.
- **Fix with:** reference-parity
- **Effort:** M

### LAP-126 · P3 · Installer QA covers only the happy path

- **Area:** Installer
- **Where:** `installer-qemu-test.xsh`, `system/qemu.xsh`; reference scenarios in omacom/omarchy-iso `test/integration.d/` (corrupt-image, boot, factory-reset, snapshot, try, slow-medium) and `test/upgrade-test` at 06a3ed48
- **Problem:** The installer proof checks one successful install and an SSH smoke. The scenarios below were run by hand on 2026-12-27, with the real `setup-laputa` on emulated machines, and the faults they showed are fixed. No test of this repo repeats them, so those paths can break again unnoticed. Omarchy's ISO tests cover some of them with scenarios Laputa can reuse without its mechanisms (systemd, btrfs, xorriso, OCR).
- **Recommendation:** Add them to the overlay harness, on the image that `installer-qemu-test` installs. That needs the profile's packages built through Docker, and KVM. (1) A medium with a flipped byte, and one with an unreadable sector through QEMU's `blkdebug`: the install stops and leaves no valid partition table, because the hash runs beside the write. (2) A target that refuses one sector, in the root slot, the ESP and state: the install stops. (3) A target served by `qemu-nbd` that is killed during each phase: the install stops and doesn't hang. (4) A power cut during the image copy: the firmware starts nothing from the disk, `--auto` refuses it and `--auto --erase` installs. (5) Two updates and two rollbacks after an install, with files saved, edited and deleted in between. (6) State with a zeroed superblock, a damaged AGI block or a damaged log: the rescue shell opens, `xfs_repair -L` repairs it and every file is back. Assert on xinit state and serial markers.
- **Fix with:** none
- **Effort:** M

### LAP-131 · P3 · The installer ISO has no El Torito boot record

- **Area:** Installer
- **Where:** build-installer-image.xsh (ISO layout); system/iso writer
- **Problem:** The ISO boots only as a hybrid GPT disk through its ESP partition. Firmware that boots optical media through El Torito, and tools that write the ISO to a CD or present it as one (some BMC virtual media), find no boot record.
- **Recommendation:** A boot record alone is not enough. Linux doesn't read a partition table on a CD drive, and Laputa's kernel has no driver for one (`BLK_DEV_SR`, `ISO9660_FS`), so it would wait forever for its root partition. First decide how the installer gets its root from such a medium, for example from an archive in the ESP that firmware reads. Then add an El Torito UEFI boot catalog entry pointing at the existing ESP image and boot the ISO as a CD-ROM in installer-qemu-test.
- **Fix with:** none
- **Effort:** S

### LAP-132 · P3 · SMBIOS cmdline extras are unauthenticated and must be gated before Secure Boot

- **Area:** Boot security
- **Where:** packages/laputa-efi-stub/files/stub.c (append_extras)
- **Problem:** The stub appends LAPUTA_NAME=value words from SMBIOS type 11 OEM strings. The filter keeps them off root=/init=, but anything with access to firmware OEM strings (a hypervisor, or vendor DMI tools from root on bare metal) can still set LAPUTA_* switches that persist across reinstall. Under Secure Boot this would be an unmeasured input to a signed loader.
- **Recommendation:** Before enabling Secure Boot, drop SMBIOS extras when Secure Boot is on (or measure them into a TPM PCR), and list the LAPUTA_* words that are allowed on production boots.
- **Fix with:** none
- **Effort:** S

### LAP-141 · P3 · The desktop session takes most of profile-ready's boot time

- **Area:** Boot
- **Where:** `guest/qemu-tinyland-ghostty-proof.xsh` (session phase after the last service is ready); `bench/scenario.xsh` (`phases.json`); `bench/anchors.tsv:10`
- **Problem:** The phase breakdown from LAP-139, on a busy Threadripper (load 14 to 20), put profile-ready at 23.5 s: firmware 0.46 s, kernel to first userspace 7.56 s, service ready 1.04 s and the desktop session 14.45 s, against a 7 s target.
- **Recommendation:** Rerun `make bench TIER=scenario WORKLOADS=profile-ready` on a quiet host to confirm the split, then cut the largest phase first. Use the `LAPUTA_TINYLAND_T` ticks inside the session to see where its 14 s go before changing anything.
- **Fix with:** make-it-fast
- **Effort:** M

### LAP-144 · P3 · The DHCP VM pause and wall scenarios have not run since their guest was repaired

- **Area:** xinit tests
- **Where:** xinit/tests/fixtures/dhcp_vm_host.xsh (`SCENARIO=pause|wall`)
- **Problem:** The clock guest used to import a module that only `xsht` can load, so both scenarios stopped before they began. It now loads under plain `xsh`, which a test checks, but neither scenario has run on a real guest since. `docs/QEMU.md` reports both as requalified at XSH `b6b5e5a1d`, although the guest already imported that module there, so its record needs the same run. laputa #86 moved the host side to `vm.xsh`, and its QMP `stop` and `cont` calls are proven by `set_link` only.
- **Recommendation:** Run `pause` and `wall` on a host with KVM, inside an admitted bench leaf.
- **Fix with:** root-cause
- **Effort:** S

### LAP-148 · P3 · Permission tests are skipped in the Developer guest, which runs as root

- **Area:** Self-hosting · test isolation
- **Where:** the root-bypass skips in `make test-system`
- **Problem:** Root ignores file modes, so some `test-system` cases that expect a refusal skip themselves and never run in the guest. The usr test with the same cause now fails its write in a way root cannot bypass ([usr #288](https://github.com/joshuarli/usr/pull/288)).
- **Recommendation:** Run the guest suites as a non-root user with a writable work tree.
- **Fix with:** test-audit
- **Effort:** S

### LAP-149 · P3 · The musl recipe downloads from musl.libc.org, which does not answer

- **Area:** Packages
- **Where:** packages/musl/PKGBUILD.xsh:33
- **Problem:** On 2026-12-22 `musl.libc.org` was unreachable, so an aarch64 seed build on a host without a cached source failed. Buildlib consumers already fetch the same musl 1.2.6 archive (same sha256) from `https://distfiles.alpinelinux.org/distfiles/v3.24/`.
- **Recommendation:** Switch the source URL with the next musl version or patch change. The URL enters the package fingerprint (pm/fingerprint.xsh:195), so changing it alone rebuilds every package.
- **Fix with:** none
- **Effort:** S

### LAP-157 · P3 · What Tinyland's remaining millisecond of CPU per frame goes to is unmeasured

- **Area:** Desktop
- **Where:** Tinyland `tinyland/src/shm.rs` (`read_rows`), `tinyland/src/server.rs` (`blit_clipped`), `tinyland/src/output.rs` (`queue_present`); `tests/integration/workstation_presentation.xsh`
- **Problem:** With the scanout buffers kept mapped, Tinyland spends 1.0 to 1.5 ms of CPU per 1280x800 frame in the Workstation guest. That is reading client buffers, composing and copying to the scanout, all on the CPU; the split is unmeasured. A commit with full damage is read into a newly allocated buffer. Input-to-frame latency is mostly the wait for the next flip and the client's drawing, so this cost does not dominate it.
- **Recommendation:** Profile one scenario of the measurement in the guest before changing the composition, and reuse the read buffer first if allocation shows up.
- **Fix with:** make-it-fast
- **Effort:** S

### LAP-161 · P3 · A kernel message can still cut into an installer phase report

- **Area:** Installer · proof harness
- **Where:** `installer/phase.xsh` (`phase_write_text`, `phase_parse`), `system/installer_proof.xsh` (`installer_phase_reports`)
- **Problem:** The installer writes its `LAPUTA_INSTALL_PHASE` lines to the serial console the kernel also prints on. On 2026-12-23 `clocksource: Marking clocksource tsc unstable` followed a report's JSON before its newline, and `installer-qemu-test` failed after a complete install. The parser now ignores text after the object. A message inside the object still loses the report and fails the run; that has not been seen, and a rerun would pass.
- **Recommendation:** Send the reports through `/dev/kmsg`, which the kernel prints as whole lines, or give them a virtio console of their own. Check the console loglevel and the `printk.devkmsg` rate limit first, and prove it with `make installer-qemu-test`.
- **Fix with:** none
- **Effort:** S

### LAP-165 · P3 · xsh-infra can't administer a Workstation installed with a password

- **Area:** Workstation · privilege
- **Where:** `installer/desktop_account.xsh` (`DOAS_POLICY`); xsh-infra's Laputa commands and its `doctor`, which run `doas -n`
- **Problem:** `doas` asks for the desktop user's password there, so `doas -n` ends with status 1 and `doas: Authentication failed`. xsh-infra would report that as a failed `privilege` check and change nothing. No one meets this today, because the Workstation has no SSH server. usr's `agent-admit` is not affected: without its cgroup tree it runs the command directly.
- **Recommendation:** When a Workstation gets remote administration, give it an operator account with its own rule, as the maintained profile does with `xinit-admin`, instead of a free rule for `laputa`.
- **Fix with:** none
- **Effort:** S

### LAP-170 · P3 · The guest XSH drill skips 126 util-linux reference tests

- **Area:** Test images
- **Where:** the test-oracle disk and its offline lock; the skip counts in the self-hosting guide; XSH `dev/images.lock`
- **Problem:** XSH's core suite compares its tools with util-linux reference binaries. The guest has none, so 126 tests are skipped there. XSH has accepted a test-only reference root since laputa-systems/xsh#1232, but nothing in Laputa supplies one. The counts were taken at XSH 50bcdcc5.
- **Recommendation:** Add the final layer of XSH's pinned reference image (`sha256:f83f6813c93c2ff8e234d74993e3671d180c0c2d631a4c2347a818af0d06451a`, 2,431,184 bytes) to the offline lock. Stage `mountpoint`, `namei`, `lsipc`, `lsmem` and `lslocks` on the test-oracle disk, not on `PATH` and not in the Developer image. They are dynamic musl binaries, so the disk must also hold the loader from the locked `musl-1.2.6-r3.apk`. All five ran against that loader outside a guest. Accept when the guest drill reports the named tests as passed. The 120 private-namespace skips are a separate matter.
- **Fix with:** none
- **Effort:** M

### LAP-173 · P3 · Asterinas looks up exFAT names case-sensitively

- **Area:** Asterinas fork · exFAT
- **Where:** `asterinas/kernel/core/src/fs/fs_impls/exfat/inode.rs` (`lookup` at line 1687, `create` at 1589, `rename` at 1732); `asterinas/kernel/core/src/fs/vfs/path/dentry.rs`; `asterinas/test/initramfs/src/regression/fs/exfat/open_create_case.c`
- **Problem:** exFAT names are case-insensitive on Linux. In Asterinas `create` and `rename` compare them that way, but `lookup` compares exact bytes. With `FOO` in a directory, `open("foo")` fails with `ENOENT` and `open("foo", O_CREAT)` with `EEXIST`; Linux opens `FOO` both times. Only the Workstation mounts exFAT, for USB drives, and it runs Linux. Found on 2026-12-24 by reading the source; the `EEXIST` was seen in the fork's regression suite.
- **Recommendation:** Make lookup case-insensitive. The dentry cache is keyed by exact name, so changing only the `lookup` call would give one file two cached names, and removing one would leave the other behind; decide how exFAT names share an entry first. Accept when the regression opens an existing file by another case with and without `O_CREAT`, gets `ENOENT` for both names after an unlink through either, still gets `EEXIST` with `O_EXCL`, and behaves the same on Linux.
- **Fix with:** reference-parity
- **Effort:** M

### LAP-181 · P3 · Expose and qualify Wake-on-LAN configuration

- **Area:** Networking · Physical hardware
- **Where:** XSH `core/ethtool.xsh` and its tests, Laputa `packages/xsh/PKGBUILD.xsh`, `packages/laputa-net` and Workstation network policy.
- **Problem:** XSH has an ethtool applet, but it is not in Laputa's declared /usr/bin applet set. The old requirement to configure Wake-on-LAN has no documented installed-system path. Laputa's kernel has no driver for a physical network card yet, so nothing can use the setting today.
- **Recommendation:** Wait for the first such driver. Then check the pinned applet's actual Wake-on-LAN get/set coverage; expose it through the existing applet packaging only when useful and coordinate any missing reusable operation with XSH. Add explicit per-interface opt-in policy applied at the correct device lifecycle boundary, not a general ifup shell-hook framework. Handle unsupported adapters cleanly and avoid changing defaults.
- **Acceptance:** Validate query/configuration and failure paths against existing XSH tests and an installed guest; show persistence/reapplication after interface recreation or reboot. Where a physical NIC supports it, qualify actual wake from the intended power state with the supported firmware/driver and record evidence. Do not claim simulated configuration proves physical wake.
- **Fix with:** none
- **Effort:** M

### LAP-182 · P3 · Qualify a small typed service-event stream for system diagnostics

- **Area:** xinit · Observability
- **Where:** `xinit/xinit.xsh`, `packages/laputa-diagnostics`, `system/diagnostics.xsh`, existing XSH trace surfaces and fleet stats SDK; LAP-174 owns service output capture.
- **Problem:** Human-oriented logs and status snapshots do not provide one simple queryable timeline of service state transitions, readiness, restart and boot failure. Existing diagnostics, XSH traces and execution census already offer pieces; a new telemetry platform would duplicate them.
- **Recommendation:** Pilot a bounded, versioned typed event record for xinit lifecycle transitions, using existing diagnostic persistence and XSH facilities. Include boot/session identity, service, transition/reason, monotonic ordering and optional wall time; keep command secrets out. Keep this distinct from stdout/stderr logs. Demonstrate local inspection and an optional consumer/export adapter compatible with the existing stats direction, without making network telemetry, a database, OTel or an eBPF daemon a boot dependency. Coordinate rather than implement a parallel stats SDK.
- **Acceptance:** Replay startup, readiness timeout, crash/backoff, operator restart and shutdown in a disposable guest; correlate event order and reasons with scanner state and retained diagnostics across reboot, bound disk use, and show tracing failure cannot prevent normal service operation. Document event schema, ordering/durability limits and a concrete debugging query. Expand beyond the pilot only on evidence.
- **Fix with:** architect
- **Effort:** M

### LAP-201 · P3 · A script killed by a signal under doas can still read as an ordinary failure

- **Area:** xinfra · transport
- **Where:** `escalated_command` in `xinfra/lib/infra/shell.xsh`, `capture_result` and `exec_ssh` in `xinfra/lib/infra/transport.xsh`, `output` in `xinfra/lib/infra/mutate.xsh`
- **Problem:** A `doas` built with PAM waits for the command and turns a death by signal into exit 128 plus the signal, so xinfra reports the step as failed without effect when its outcome is unknown. Seen with Ubuntu's doas 6.8.2. Alpine's build and a death by signal over SSH have not been tried.
- **Recommendation:** Run the case on the Alpine fixture, as the plain and as the escalated login. If Alpine's `doas` also hides the signal, decide how an escalated script reports it, because its own exit status can be above 128 too.
- **Acceptance:** A fixture test kills the script over SSH for both logins and gets an abnormal end.
- **Fix with:** os-boundaries
- **Effort:** S

### LAP-225 · P2 · Ctrl keys don't reach the editor and tmux, and Git finds no editor

- **Blocked by:** owner: decision:LAP-225/ghostty
- **Area:** Workstation · Terminal
- **Where:** `packages/ghostty-custom/PKGBUILD.xsh`; `profiles/qemu-workstation/usr/lib/laputa/tinyland-interactive.xsh`; joshuarli/ghostty `src/apprt/wayland/seat.zig`
- **Problem:** The terminal sends `ESC [19;5u` for Ctrl+S and `ESC [17;5u` for Ctrl+Q, where programs expect one control character. `e` takes neither, so a file can't be saved and the editor can only be ended with its window. Ctrl+C stops no program and Ctrl+B doesn't reach tmux, for the same reason. `git commit` without `-m` stops with `cannot run vi`, because Git's own editor isn't installed and the session names no other. Seen with ghostty-custom 1.4.1-6 and e 0.1.13 on 2026-12-27.
- **Recommendation:** Repair the control characters in Ghostty and pin that release, then set `EDITOR: "e"` in the session. Not before: Git would open an editor that nobody can leave.
- **Acceptance:** In the Workstation, Ctrl+C ends `sleep 60`, Ctrl+B and `c` open a window in tmux, `git commit` opens `e`, Ctrl+S and Ctrl+Q save and leave it, and the commit has the text.
- **Fix with:** none
- **Effort:** S

### LAP-222 · P2 · Buttons for a file on the browser's own pages end the browser

- **Area:** Workstation · Browser
- **Where:** `packages/chromium/PKGBUILD.xsh`; `docs/BROWSER.md` "Limits"; laputa-systems/chromium-build
- **Problem:** `Import bookmarks` and `Export bookmarks` in the bookmark manager, `Load unpacked` on the extensions page and `Select file` for importing passwords end the whole browser with a segmentation fault, and every tab with it. Seen with Chromium 156.0.8078.79 r3 on 2026-12-27. `AllowFileSelectionDialogs` doesn't help there. A web page can't do it: its file field and `showOpenFilePicker`, `showSaveFilePicker` and `showDirectoryPicker` only fail. Probably the browser gets no chooser object where these pages expect one; the code was not read.
- **Recommendation:** Give chromium-build a chooser that answers every request as cancelled where there is no toolkit. If LAP-221 gets a real one, that repairs this too. Policies would take more away than these buttons: editing bookmarks, extensions under development, saved passwords (not tried).
- **Acceptance:** The Workstation's session proof presses `Export bookmarks` and the browser stays.
- **Fix with:** none
- **Effort:** S

### LAP-221 · P3 · The browser can't pick a file or a place to save

- **Area:** Workstation · Browser
- **Where:** `packages/chromium/PKGBUILD.xsh`; `docs/BROWSER.md` "Limits"
- **Problem:** Nothing answers when Chromium wants to show a file chooser, so a person can't attach a file to a mail or a form on a web page, open a local file with Ctrl+O, or save a picture from its menu. The page's button does nothing and says nothing. Chromium takes a chooser from GTK, Qt or a desktop portal over D-Bus, and the profile has none of them on purpose.
- **Recommendation:** Decide first whether the Workstation needs uploads. If it does, the small way is a chooser in chromium-build that starts a program of the desktop, such as a list in the style of `tinyland-launcher`, and reads the chosen paths from it.
- **Acceptance:** A file picked with the keyboard arrives in a page's file field in the Workstation's session proof, and Escape leaves the page as it was.
- **Fix with:** none
- **Effort:** M

### LAP-226 · P3 · The launcher can't turn the Workstation off, and the power button does nothing

- **Blocked by:** owner: decision:LAP-226/launcher, owner: decision:LAP-226/button
- **Area:** Workstation · Desktop
- **Where:** `profiles/qemu-workstation/usr/share/applications`; `packages/baselayout/files/rootfs/etc/doas.conf` and `installer/desktop_account.xsh`; tinyland `docs/desktop.md`
- **Problem:** `doas poweroff` and `doas reboot` are the only ways down, and both are typed in a terminal. The launcher has no entry. No program reads the power button, so a press does nothing and holding it cuts the power.
- **Recommendation:** Decide first, then build. An entry that opens a terminal and asks for the password needs no new rule, but takes several steps. One without a password needs a free `doas` rule, as `drives` and `wifi` have, and something against a mistaken Enter, because no window is asked about unsaved work. The button needs a program that reads its input device as root, and a choice between power-off, lock and nothing.
- **Acceptance:** What was decided works in the Workstation, a mistaken key doesn't end the session, and the filesystems are clean afterwards.
- **Fix with:** none
- **Effort:** M

### LAP-219 · P3 · Choose a browser pointer theme

- **Area:** Workstation · Browser
- **Where:** [Pointer-theme branch](https://github.com/laputa-systems/laputa/tree/68641c641a8984ed97599574e38b670d22cc1b84)
- **Problem:** The browser needs a pointer theme. A prepared branch packages Hackneyed and has not been integrated.
- **Recommendation:** Follow decision:LAP-219/pointer.
- **Blocked by:** owner: decision:LAP-219/pointer
- **Acceptance:** The selected theme is packaged and the browser and session checks pass on the integrated image.
- **Fix with:** none
- **Effort:** S

### LAP-227 · P3 · Nothing in the Workstation makes an SSH key

- **Area:** Workstation · Developer tools
- **Where:** `packages/oxish/PKGBUILD.xsh`, `packages/oxish-client/PKGBUILD.xsh`
- **Problem:** The generator is in the server package, which the Workstation and Developer profiles do not install. The existing [ticket branch](https://github.com/laputa-systems/laputa/blob/f8293334e899e60bbdf8118c0030b701675d5849/TODO.md) reserves this ID.
- **Recommendation:** Follow decision:LAP-227/keygen.
- **Blocked by:** owner: decision:LAP-227/keygen
- **Acceptance:** The installed generator makes the user's key for the Git-over-SSH drill and the server still makes its host key on first boot.
- **Fix with:** none
- **Effort:** M

### LAP-228 · P2 · Nothing keeps the Workstation's clock right

- **Area:** Workstation · Time
- **Where:** `profiles/qemu-workstation.xsh`, `packages/ntpd-rs`, `docs/BOOT.md`
- **Problem:** The Workstation has no automatic clock correction. The existing [ticket branch](https://github.com/laputa-systems/laputa/blob/f8293334e899e60bbdf8118c0030b701675d5849/TODO.md) reserves this ID.
- **Recommendation:** Follow decision:LAP-228/time.
- **Blocked by:** owner: decision:LAP-228/time
- **Acceptance:** Qualify the chosen behavior in a controlled guest, including offline startup, restart and clock recovery, before changing default network behavior.
- **Fix with:** none
- **Effort:** M

### LAP-229 · P3 · Decide which XSH command links the Workstation exposes

- **Area:** Workstation · Commands
- **Where:** `docs/PM.md`, [commands branch](https://github.com/laputa-systems/laputa/tree/5fb28225791b18bbbbd30f7895640072825a192a)
- **Problem:** A prepared branch adds 134 links, while the package policy adds links only when needed. It has not been tested in a composed image.
- **Recommendation:** Follow decision:LAP-229/links.
- **Blocked by:** owner: decision:LAP-229/links
- **Acceptance:** The selected links work in a composed image and the applicable profile tests pass.
- **Fix with:** none
- **Effort:** S

### LAP-218 · P1 · The screen stays black after an S3 suspend with virtio-gpu

- **Area:** Workstation · W10 suspend
- **Where:** W10's suspend check in QEMU (`docs/roadmap.md`), the kernel pin in `packages/upstream_pins.xsh`, the QEMU command line of the Workstation's guest tests
- **Problem:** Tinyland, its programs and the keyboard go on after the wakeup, but the output stays black until the virtual terminal is switched away and back. QEMU forgets the guest's pictures when suspend resets the emulated card, and the guest's kernel logs `response 0x1203` (invalid resource) for each frame. Seen with Alpine's Linux 7.3.11 and QEMU 8.2.2: `echo mem > /sys/power/state`, then `system_wakeup` over QMP. Laputa's own kernel was not tried. Upstream's virtio-gpu has suspend hooks since 7.3, so the pinned 7.2.15 has none, but also there they make the pictures again only after hibernation. For S3 its authors rely on a card that is not reset: a `virtio-gpu-pci` on a PCIe port with `x-pcie-pm-no-soft-reset=true`, which QEMU has since 9.1. Nothing here says that a physical card has this fault.
- **Recommendation:** W10 decides between three ways. Give the emulated card that option, with a kernel from 7.3 on; it was not tried here. Or have the check switch the terminal once after the wakeup. Or have Tinyland open the display again after a wakeup, which a physical card may not need.
- **Acceptance:** W10's check suspends and wakes the Workstation in QEMU, and a picture taken from outside the guest shows the desktop with a change made after the wakeup.
- **Fix with:** os-boundaries
- **Effort:** S

### LAP-98 · P4 · pkgconf compiles libpkgconf twice with no known library consumer

- **Area:** Build
- **Where:** `packages/pkgconf/PKGBUILD.xsh:177-310`, `packages/pkgconf/proof.xsh`
- **Problem:** The recipe builds the 21 libpkgconf sources once shared and once static, installs both libraries plus headers and .pc metadata, and links four tools (pkgconf, bomtool, spdxtool, pccritic). A search of Laputa sources found no direct libpkgconf consumer beyond the recipe and its ABI proof, so the SDK and the duplicate compile may be dead build work. Build time only; the maintained profiles exclude pkgconf.
- **Recommendation:** Inventory libpkgconf and extra-tool consumers across fetched sources and native dependencies. If there are none, compare a full-featured CLI-only build (not `Makefile.lite`, which changes sysroot and static-link semantics) against the current recipe on compile count, CPU time and output bytes, gated by the existing sysroot, private-dependency and static-link proof plus representative Mesa, Wayland and HarfBuzz builds. Consider importing upstream pkgconf fixture tests into the proof.
- **Fix with:** none
- **Effort:** S

### LAP-168 · P4 · XSH can mount and unmount by path only

- **Area:** Workstation · USB drives
- **Where:** `profiles/qemu-workstation/usr/lib/laputa/usb_drives.xsh` (`target_of`, `mount_volume`, `eject_drive`); `linux.mount` and `linux.umount` in laputa-systems/xsh
- **Problem:** The root step holds descriptors of `/run/media` and the drive's device, but `linux.mount` and `linux.umount` take paths, so it names both again. That is safe while only root can write to `/run` and `/run/media`, which the step checks. A mount point under a directory that a user can write to would not be.
- **Recommendation:** When something needs such a mount point, give XSH a mount that takes a directory descriptor, with `fsopen`, `fsmount` and `move_mount`, and use it here too. Nothing needs it today.
- **Fix with:** none
- **Effort:** S

### LAP-202 · P4 · Remove the browser's crash handler once Chromium is built without it

- **Area:** Workstation · browser
- **Where:** `packages/chromium/PKGBUILD.xsh` (`elf_paths`); `qualification/execution-census/programs.json`
- **Problem:** `chrome_crashpad_handler` stays resident with the browser and nothing reads its dumps. The pinned release [does not run without it](docs/BROWSER.md#crash-handler).
- **Recommendation:** When chromium-build's CHB-37 is released, pin that release and drop the file and its census row.
- **Acceptance:** `make census-workstation` neither runs nor finds the handler, and `make terminal-workstation` and the browser proof pass.
- **Fix with:** delete
- **Effort:** S
