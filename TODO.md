Prefix: LAP
Next: 196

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

### LAP-178 · P1 · Document the complete installed boot chain in BOOT.md

- **Area:** Architecture · Boot · Operator documentation
- **Where:** new `docs/BOOT.md`; `packages/baselayout/files/rootfs/etc/inittab`, `usr/lib/init/rc.boot` and `rc.shutdown` under that root, `xinit/xinit.xsh`, profile overlays, installed EFI loader and installer, package-owned service modules, account files and session launchers.
- **Problem:** Boot knowledge is dispersed across INIT, SUPERVISION, INSTALLER, CORE-INFRASTRUCTURE, TINYLAND and profile-specific source. There is no single source-grounded serial walkthrough of the actual files, procs, commands and process/credential boundaries from PID 1 to a usable login/session. Existing proof-only boot hooks can obscure the normal installed path.
- **Recommendation:** Write one canonical BOOT.md, linked from the README and relevant topic docs. Start at the installed UEFI/kernel handoff, follow /init through xinit's inittab interpretation and rc.boot in execution order, enumerate the mounts, device setup, fstab/swap, clock, sysctl and hook phases, then show the scanner's actual dependency graph, readiness, supervision and failure behavior. Continue through mdevd/coldplug/seatd, network policy, account/environment/credential changes and the actual shell or desktop entry. Include short real source excerpts with paths and proc names; label parallel branches and profile differences rather than inventing a serial order for concurrent services. Cover the base/minimal fixture, Maintained remote administration and installed Workstation; distinguish Developer, installer, rescue and qualification-only paths when relevant. Record deliberate userspace decisions (XSH applets, doas/su, no systemd/D-Bus/Polkit/logind) and explain what is absent versus merely optional. Link to existing authoritative contracts instead of duplicating their full contents. Do not redesign boot to write the document.
- **Acceptance:** Every illustrated step resolves to the current source and the composed installed profile, with concrete command lines and paths. Compare the normal Workstation chain with execution-census evidence and the installed guest proof; account for extra proof processes separately (LAP-164). State where a profile does not offer an interactive shell rather than assuming login. A reader can follow power-on to a usable session and identify who owns each transition, what blocks it, and where to inspect a failure. Record the inspected revision, update links, and keep the document maintainable with a small source/manifest consistency check where useful.
- **Fix with:** none
- **Effort:** M

### LAP-185 · P1 · One failing boot oneshot makes the xinit scanner exit and restart the whole session

- **Area:** Boot · xinit
- **Where:** `xinit/xinit.xsh:1391-1397,1896,1918,2446` (scanner), `194-223,637-639` (PID 1); line 2 of `packages/baselayout/files/rootfs/etc/inittab`
- **Problem:** `spawn_service` returns an error when a oneshot exits nonzero, and `?` carries it through `reconcile_one`, `reconcile_all` and `scan_units`, so the scanner exits. Reproduced: a scanner with one failing oneshot ends with exit 3. By source, PID 1 then sweeps the session and starts the scanner again, which runs the same oneshot again, so one bad unit takes down healthy services in a loop. The PID 1 part was not run in a guest.
- **Recommendation:** Record the failure in that unit's status, block only its dependents, and keep scanning. Apply the existing restart policy to oneshots that ask for a retry.
- **Acceptance:** A scanner test with one failing oneshot and one healthy service keeps the healthy service's PID, reports the failed unit and does not exit. A guest run boots with a failing oneshot and reaches login.
- **Fix with:** lifecycle-concurrency
- **Effort:** M

### LAP-91 · P2 · musl regcomp overflows the C stack on long literal patterns

- **Area:** Security
- **Where:** `packages/musl/PKGBUILD.xsh` (musl 1.2.6 `src/regex/regcomp.c`, TRE's recursive parse and position passes)
- **Problem:** `regcomp()` on a pattern of 200,000 literal `a` characters (`REG_EXTENDED|REG_NOSUB`) segfaults under an 8 MiB stack with unpatched musl 1.2.6; 100,000 and 150,000 compile, and 300,000 returns `REG_ESPACE`. Upstream commit 7813e911 (the regcomp integer-overflow fix) raises the stack limit, so with it 300,000 also segfaults. A program that compiles an untrusted regex can be crashed rather than handed an error. Reproduced on 2026-11-23 with static test programs linked against both builds; the recursing function was not identified, and both cases compile under `ulimit -s unlimited`.
- **Recommendation:** Find the recursing pass, bound its depth so oversized patterns fail with `REG_ESPACE`, and carry it as a checksum-bound patch in a `laputa-systems` musl fork with an upstream draft. Keep a child-process regression for each length above.
- **Fix with:** security, os-boundaries
- **Effort:** M

### LAP-92 · P2 · zlib-rs crashes or corrupts output on four paths zlib 1.4 handles safely

- **Area:** Security
- **Where:** `packages/zlib-rs/PKGBUILD.xsh`; `qualification/zlib-rs/differential.c` (known-divergence table); `docs/NATIVE-CENSUS.md` (zlib-rs differential); LAP-51 Track C
- **Problem:** Against the zlib 1.4 oracle, zlib-rs segfaults when `gzwrite` writes a large buffer into a full nonblocking pipe (the CVE-2026-85091 path), aborts on repeated `deflatePrime` with memLevel 1, returns stale window bytes from `inflateBack` on corrupt streams (23 of 600 random and 216 of 600 mutated inputs), and, after a stalled `gzwrite`, stops writing or leaves more bytes in the file than it accepted (80,000 bytes after accepting 60,000 with flushes). The differential records each as a known divergence, so it passes. No shipped profile links zlib-rs today, so this blocks Track C's replacement of C zlib rather than exposing a running system. Found 2026-11-23 by the zlib-rs qualification on x86_64.
- **Recommendation:** Fix each in a `laputa-systems` zlib-rs fork with an upstream draft, add the reproducing input to the differential as a required match, and remove its known-divergence entry. Track C must not ship zlib-rs while any of the four remain.
- **Fix with:** security
- **Effort:** M

### LAP-94 · P2 · Seed host-tools still installs build-base instead of the owned clang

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

### LAP-111 · P2 · Coldplug can wait for an event it never triggered

- **Area:** Desktop
- **Where:** LAP-51. `packages/mdevd-rs/PKGBUILD.xsh` now pins `b6e25475e2c4` (merging [mdevd-rs#38](https://github.com/laputa-systems/mdevd-rs/pull/38)) and `profiles/qemu-tinyland-venus/usr/lib/laputa/coldplug.xsh`.
- **Problem:** Prior pin `2c1543db81d1` could select a skipped directory entry as the completion target and count failed writes as triggers, risking synchronous coldplug timeouts before seatd and Tinyland startup. The upstream fix landed in `mdevd-rs#38` with unit coverage for enumeration permutations and failed writes, and the Laputa pin is updated; real-kernel and guest qualification remain pending.
- **Recommendation:** Run the component's real-kernel proof and `$XSH_HOST laputa.xsh -- test qemu-tinyland-venus` on a `/dev/dri`-capable host with the updated pin. Evaluate `SYNTH_UUID` separately with interleaved unrelated events. A correlated final event alone leaves preceding delivery and device state unverified.
- **Fix with:** none
- **Effort:** M

### LAP-112 · P2 · Package snapshots and trust releases depend on Ed25519 authorization

- **Area:** Security
- **Where:** `pm/repo_snapshot.xsh`, `trust/release.xsh`, `trust/update.xsh`, and `docs/CERTIFICATE-TRUST.md`.
- **Problem:** Package snapshot keys and signatures use fixed Ed25519 encodings and any provisioned key can authorize a snapshot. Certificate-trust releases use one independently provisioned Ed25519 key. Migrating TLS leaves both authorization paths on Ed25519. A practical compromise is unproven.
- **Recommendation:** Review independent provisioning, verifier-controlled cutover, rollback protection, and offline recovery before selecting the successor signature format and policy.
- **Fix with:** architect
- **Effort:** M
- **Design:** [Draft RFC](docs/rfc/LAP-112-signing-migration.md)

### LAP-142 · P2 · trust_update_killed_mid_transaction_recovers_cleanly fails intermittently

- **Area:** Tests · PM trust
- **Where:** `tests/pm/trust_update_cli.xsh` (`trust_update_killed_mid_transaction_recovers_cleanly`)
- **Problem:** Master run 50650071855 (b5dcc71c, 2026-12-20) failed it at kill point 5: `fs-read: .../trust-update-kill-5-1/var/lib/laputa/trust/generations/1/ca-certificates.crt: No such file or directory`, after a `BrokenPipeError: [Errno 32] Broken pipe` from the fixture. The rerun of the same commit passed. Either recovery can leave generation 1 without its bundle when the kill lands at that point, which is a real defect, or the fixture races its own kill.
- **Recommendation:** Reproduce by looping kill point 5, decide which side owns the missing file, and fix recovery or the fixture; keep the loop as a regression.
- **Fix with:** root-cause
- **Effort:** S

### LAP-150 · P2 · Three TLS client tests fail their handshake inside the Developer guest

- **Area:** Self-hosting · TLS
- **Where:** XSH `core/tests/test-curl.xsh` (`test_curl_tls_verification`, `test_curl_https_with_an_empty_trust_store_fails_unless_told_otherwise`) and `core/tests/test-wget.xsh` (`test_wget_tls_verification`), run by `tests/integration/developer_guest.xsh --tests`
- **Problem:** In the x86_64 Developer guest the two curl tests fail with `curl: (35) TLS connect error: handshake failure` and the wget test exits 5, with or without the oracle disk. The client and the loopback server are both XSH. The cause is not established.
- **Recommendation:** Run one test in the guest with the pinned XSH and compare the server's and client's TLS alerts with a passing host run of the same binary. Check the guest clock and trust store before changing TLS code, and file an XSH ticket if the binary is at fault.
- **Fix with:** root-cause
- **Effort:** S

### LAP-164 · P2 · The shipped Workstation image runs qualification hooks at every boot

- **Area:** Workstation · qualification
- **Where:** `system/container_build.xsh` (`container_prepare_overlay`); `system/guest_boot_probe.xsh`; `profiles/qemu-workstation/usr/lib/laputa/tinyland-proof-launch.xsh`
- **Problem:** The [execution census](docs/EXECUTION-CENSUS.md) shows two programs in every boot that serve only proofs, and the proof programs they start are in the image too. The image that is tested must not need them. The hooks for installed disks have moved to the [state partition of the proof's disk](docs/INSTALLER.md#install-flow).
- **Recommendation:** Guests booted directly from the image have no state disk, so these two need another way in. An initramfs that mounts the root and puts the hook over `/etc/rc.d` is one; ask the owner before starting it. The probe also writes the boot timing that the Ghostty, browser and maintained guest proofs read.
- **Fix with:** none
- **Effort:** M

### LAP-171 · P2 · xsh-infra skips a restart for good when a deploy stops before it

- **Area:** xsh-infra · convergence
- **Where:** `xinfra/lib/infra/engine.xsh` (`absorb`, `HostState.changed`); `xinfra/lib/infra/compare.xsh` (`any_changed`); `xinfra/docs/OPERATIONS.md` ("Applying again converges")
- **Problem:** Which resources changed is kept only in the memory of one `apply`. When a file changes and a later resource fails or the controller is interrupted before the service that names the file in `restart_on`, the next `apply` sees the file as unchanged, skips the restart and exits 0. The service keeps running with its old configuration. The same happens to a `command` with `run_on`. Seen at `cfa40704` with a local host: a file, a failing command and a command with `run_on` the file. First apply: `conf=changed gate=failed restart=blocked`, exit 3. After the cause was fixed: `conf=unchanged gate=changed restart=skipped`, exit 0.
- **Recommendation:** Before changing a resource that others name as a trigger, record on the host which triggered resources are owed a run, and remove each record after its run succeeds. Treat a recorded resource as triggered. Add the case above to `test-engine-semantics`, and correct the two sentences in `OPERATIONS.md` that promise a second apply converges, or make them true.
- **Fix with:** none
- **Effort:** M

### LAP-174 · P2 · xinit logging loses records during rotation and has limited inspection

- **Area:** xinit · Logging
- **Where:** `xinit/xinit.xsh` (log rotation, spawn and show_logs), `xinit/docs/INIT.md#logs`, `tests/integration/log_pressure.xsh`.
- **Problem:** Combined stdout/stderr goes directly to a file; copy-truncate can lose writes, unlink can strand output, and logs reads only the current file in full. No capture timestamp, stream attribution, or follow mode exists.
- **Recommendation:** Keep a bounded plain-file per-service log owned by xinit, without a new daemon, database or mandatory syslog. Establish a single writer/rotation boundary that permits rename-and-reopen without losing accepted records; reuse narrow XSH stream/event operations if necessary. Preserve arbitrary output bytes, define timestamp and stream metadata for records, handle partial lines and log pressure explicitly, and bound memory/backpressure so other services remain responsive. Add logs -f, -n N and --since DURATION covering retained rotations; define access permissions and compatibility/migration.
- **Acceptance:** Sequence-numbered concurrent stdout/stderr writers survive multiple rotations without missing or duplicated accepted records in the normal writable-filesystem case; follow crosses rotation, tail/since agree with retained records, and deletion/reopen, disk-full recovery, partial records and shutdown are covered. Existing log-pressure and lifecycle proofs remain green. Document any unavoidable loss and durability boundaries rather than promising lossless power-failure behavior.
- **Fix with:** architect, os-boundaries
- **Effort:** L

### LAP-177 · P2 · Make service execution identity native and declarative

- **Area:** xinit · Service authoring
- **Where:** `xinit/xinit.xsh`, `xinit/docs/INIT.md`, `profiles/qemu-tinyland-ghostty/usr/lib/laputa/tinyland-launch.xsh`; XSH-631 owns the shared Command credential boundary.
- **Problem:** There is no native equivalent of OpenRC command_user. Tinyland invokes su through its launcher; a simple unprivileged longrun should not need a wrapper for identity alone.
- **Recommendation:** Adopt the qualified XSH Command credential policy, exposing a concise declarative identity in service authoring without a duplicate xinit privilege implementation. Prefer direct typed argv, explicit environment/cwd, and opt-in supplementary-group behavior. Keep root defaults and existing service hooks intact. Replace identity-only wrappers, not launchers with genuine session preparation.
- **Acceptance:** In a disposable guest, run a representative longrun under a non-root account and verify its identity, groups, environment, restart, readiness, logs and descendant cleanup; unknown accounts fail without starting the service. The scanner retains its identity. Add a documented service example and preserve desktop boot.
- **Fix with:** architect, os-boundaries
- **Effort:** M

### LAP-179 · P2 · Extend execution census to real development and maintenance workloads

- **Area:** Workstation · Userspace audit
- **Where:** `qualification/execution-census/census.xsh`, `programs.json`, `system/execution_census.xsh`, `docs/EXECUTION-CENSUS.md`, installed Developer/Workstation proofs.
- **Problem:** The current census covers boot, idle, lock, terminal, browser, audio and hotplug, but explicitly excludes usr provisioning, agent worktrees, system upgrade and self-hosted XSH builds. Package and runtime minimization decisions therefore lack evidence for the owner's everyday workloads.
- **Recommendation:** Reuse the existing census and disposition schema; add independently selectable, deterministic scenarios for usr provisioning, a bounded offline coding-agent/worktree workflow, a self-hosted XSH build/test, and generation upgrade/rollback. Use pinned inputs and distinguish fixture-only processes, build-only tools, security boundaries and ordinary runtime dependencies. Keep traces bounded; no permanent tracing kernel or agent is required. Report installed-but-unobserved executables as candidates, never automatically remove them.
- **Acceptance:** Each scenario produces a reproducible report with execution counts/parents, ownership, resident process memory, and the installed-file inventory; unknown executions and lost events fail closed. Prove a deliberately unlisted executable is detected, maintain existing desktop coverage, and record cold/warm cost and any unqualified workloads. Use the results to propose removals with real workload evidence.
- **Fix with:** none
- **Effort:** M

### LAP-186 · P2 · timers run-now during a run starts a second attempt of the same job

- **Area:** Timers
- **Where:** `system/timers.xsh:1904,1944-1947,2026-2029`
- **Problem:** The scheduler stores the job's runtime before it sets `running = true`, so a request that arrives during a run sees an idle job and starts another. The overlap and the wrong status were reproduced. By source, on Linux the second start can also kill the first run's process group; that was not run.
- **Recommendation:** Store one state for a job, set it before the attempt starts, and derive `running` from it.
- **Acceptance:** A test requests `run-now` while a job runs and sees one process, a refusal or a queued request, and a status that stays `running` until the first attempt ends.
- **Fix with:** single-source-of-truth
- **Effort:** S

### LAP-187 · P2 · A rollback that is not confirmed loses the only known-good generation

- **Area:** Activation · rollback
- **Where:** `system/activation.xsh:345-363,375-381,551-568`
- **Problem:** Rolling back overwrites the record's fallback before the rolled-back generation is confirmed. If that boot also fails, the record no longer names a generation that worked. Reproduced at the record level with the module's own functions; not run as a boot.
- **Recommendation:** Keep the last confirmed generation in its own field that only confirmation can change, and make a pending rollback a distinct state. This changes the activation record format, so older records need a reader.
- **Acceptance:** Record tests cover activate, fail, roll back, fail again: the last confirmed generation is still selectable at every step. A record written by the current version still loads.
- **Fix with:** make-invalid-states-unrepresentable
- **Effort:** M

### LAP-188 · P2 · PID 1 returns on recoverable errors, and a failing shutdown hook skips unmount and sync

- **Area:** Boot · xinit · shutdown
- **Where:** `xinit/xinit.xsh:214-219,404-411,474-476,561,623-680`; `packages/baselayout/files/rootfs/usr/lib/init/rc.shutdown`
- **Problem:** Unproven at run time; read in source. Errors from ordinary steps in the PID 1 loop propagate out of the main procedure, and the kernel panics when PID 1 exits. On shutdown a failing pre-shutdown hook returns before the unmount, sync and finalize steps, so a hook error can cost unsynced data.
- **Recommendation:** Handle errors inside the loop, log them and continue. Make shutdown run every later step whatever a hook returned, and report the first failure at the end.
- **Acceptance:** Tests inject a failing hook and see terminate, sync and unmount still run in order; an injected error in the PID 1 loop is logged and the loop continues.
- **Fix with:** error-model
- **Effort:** M

### LAP-189 · P2 · The rustic recipe asks for a URL with literal braces

- **Area:** Packages
- **Where:** `packages/rustic/PKGBUILD.xsh:59`; the same pin is formatted correctly in the other Rust recipes
- **Problem:** The source is written `p"…{upstream_pins.rust_distribution_date}…"` without the `f`, so the URL holds the braces and not the date. It has been so since `3fd798e5`. Machines that already cached the same checksum for another package do not notice; a clean builder would fail to fetch it. Read in source; no download was tried. XSH's lint does not see this form yet.
- **Recommendation:** Write `fp"…"`, or take the source from the shared Rust toolchain helper if one exists.
- **Acceptance:** The evaluated recipe's source URL holds the pinned date and a fetch with an empty cache succeeds.
- **Fix with:** single-source-of-truth
- **Effort:** S

### LAP-190 · P2 · The production mirror is built with a different Rust nightly than the one that is tested

- **Area:** Mirror · release
- **Where:** `mirror/Dockerfile:36` (`nightly-2026-04-20`); `mirror/rust-toolchain.toml` (`nightly-2026-11-09`)
- **Problem:** The image that is deployed uses a compiler almost seven months older than the one developers and tests use. A compiler defect or a behavior change between them reaches production untested, and code that needs the newer nightly fails only when the image is built.
- **Recommendation:** Take the toolchain in the Dockerfile from `rust-toolchain.toml` and delete the second pin.
- **Acceptance:** The nightly date appears once in `mirror/`, and the image build reports the version in `rust-toolchain.toml`.
- **Fix with:** single-source-of-truth
- **Effort:** S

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

### LAP-93 · P3 · PM publication durability is proven only against process kill

- **Area:** Package manager
- **Where:** `docs/PM.md` (filesystem authority limits, lines 733–736 and 750–751); PM artifact publication and verification entry points; QEMU guest qualification harness
- **Problem:** The PM contract fsyncs staged files and directories, publishes with a no-replace rename and fsyncs the destination parent, but the evidence is `strace` ordering plus process-kill recovery, which proves atomic visibility, not that the store survives a failed write, a failed flush or lost volatile writes. A missed or misordered sync would pass every current test.
- **Recommendation:** For one artifact-publication transaction on a disposable ext4 store, inject write and flush failures with QEMU `blkdebug` (`write_aio`, `flush_to_os`, `flush_to_disk`) at each sync and rename boundary, and require that every recovered store holds either the complete verifiable artifact or no admitted artifact, keeps any prior valid artifact and lets interrupted staging be reclaimed. `blkdebug` proves error handling only, not ordering under lost volatile writes, so the negative control that drops one required sync must be detected through Linux `dm-log-writes` replay, which follows the error-injection pass. Extend to activation records and the trust floor only after both pass. Both stay host-side; nothing enters the installed generation.
- **Fix with:** none
- **Effort:** M

### LAP-96 · P3 · Three upstream musl correctness fixes are unapplied in 1.2.6

- **Area:** Security
- **Where:** `packages/musl/PKGBUILD.xsh` (`ver = "1.2.6"`); musl `src/passwd/getspnam_r.c` (`xatol`), `src/stdio/getdelim.c:74`, `src/time/__tz.c:262-322` (`scan_trans`); musl list threads of 2026-11-23 (getdelim), 2026-11-25 (shadow overflow), 2026-11-26 (single-transition TZif)
- **Problem:** (1) The shadow parser accumulates numeric aging fields into a signed long without overflow checks: undefined behaviour and wrong values on oversized fields. doas-rs reads only `sp_pwdp`, so no authentication impact is shown. (2) `getdelim` compares high-bit delimiters (128-255) wrongly on its unbuffered path where `char` is signed. (3) For TZif files with exactly one transition, `scan_trans` takes the last-transition branch before the pre-transition branch, so timestamps before the transition get the footer rule instead of the initial type (RFC 9636). Real zones have this shape, for example Africa/Abidjan and America/Anguilla. All three patches were still under list review when filed.
- **Recommendation:** When each patch is final upstream, backport it beside the existing musl backports with a regression in the musl package proof: `fgetspent` on valid, empty, maximal, overflowing and malformed fields; a buffered-versus-unbuffered `getdelim` comparison with a high-bit delimiter; `localtime_r` before, at and after the transition for every single-transition file in the packaged tzdata tree against an independent reference, with multi-transition zones as controls. Qualify on both architectures as for the musl proof.
- **Fix with:** none
- **Effort:** M

### LAP-97 · P3 · Builds are not tested against directory enumeration order

- **Area:** Package manager
- **Where:** `pm/catalog.xsh`, `pm/fingerprint.xsh`, `pm/payload_archive.xsh`, `docs/SELF-HOSTING.md`
- **Problem:** PM sorts in its catalog and fingerprint paths, but nothing shows that package generators, compiler input inventories or archive construction are independent of filesystem readdir order. A hidden order dependency would make artifacts differ between hosts from identical inputs without any check noticing.
- **Recommendation:** In the existing independent-rebuild qualification, build one small C package and one XSH-generated package twice from identical pinned inputs under disorderfs, once sorted and once reverse-sorted, with separate output stores. First confirm the enumeration actually differs, then require equal artifact identity, payload digest and archive bytes. Include a deliberately order-dependent generator as a negative control that must be detected. disorderfs stays host-side test tooling only.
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
- **Problem:** A failed `tre_ast_new_union` leaves `nunion` NULL, `marksub` dereferences it at `node->submatch_id`, and `regcomp` terminates the process instead of returning `REG_ESPACE`; Felker also flagged the unchecked `tre_ast_new_catenation` one line above, which can misparse silently. The pinned 1.2.6 carries seven local patches (regcomp integer-overflow, GB18030 iconv decoder, floatscan wrap, resolv zero attempts, timer create thread, fnmatch ranges, and decimal underflow errno) and is affected. Szabolcs Nagy posted `0001-regex-fix-missing-alloc-failure-checks-in-regcomp.patch` to the list on 2026-11-29 20:07, but it is not in 1.2.6 and its merge was not confirmable. This is a second `regcomp` crash path, distinct from LAP-91's stack exhaustion: it needs allocation failure rather than a long pattern, and no maintained service is shown to compile an attacker-controlled regex. Felker asked that no LLM-generated patch be sent to the list, so only the maintainer patch is in scope.
- **Recommendation:** Wait for the list patch to merge, then backport it as a checksum-bound patch beside the existing seven. Add a deterministic allocation-failure regression to the musl proof: in a child process with a bounded address space, compile a pattern sized to exhaust the remaining heap and assert `REG_ESPACE` and no signal, then verify ordinary alternation and grouping still compile and match. Run it on x86_64 and aarch64 like the other musl regressions, and keep LAP-91's stack-depth case separate.
- **Fix with:** security
- **Effort:** M

### LAP-113 · P3 · musl formatted output has upstream correctness reports

- **Area:** Libc
- **Where:** `packages/musl/PKGBUILD.xsh`. See the musl reports on [floating-point output](https://www.openwall.com/lists/musl/2026/12/03/3) and [positional precision](https://www.openwall.com/lists/musl/2026/12/03/1).
- **Problem:** The upstream reports cover a floating-point precision overflow, uninitialized positional precision state in narrow and wide output, and rejection of wide pointer output. The current pin predates the reports. Reachability in a maintained-profile consumer is unproven.
- **Recommendation:** Review finalized upstream fixes together in the next libc maintenance batch. Verify defined overflow handling in a bounded child process, ordinary floating-point output, positional precision, and wide pointer output on both architectures. Reprioritize the overflow if a maintained-profile consumer makes it reachable.
- **Fix with:** none
- **Effort:** M

### LAP-115 · P3 · Backup retries can run into the scrub window; only calendar spacing separates them

- **Area:** System, backup, timers
- **Where:** profiles/qemu-maintained/etc/laputa/timers/jobs.d/backup.json and backup-scrub.json; system/backup.xsh entry points; `test_shipped_scrub_job_reads_data_outside_the_quiesced_backup_window`
- **Problem:** The backup starts at 03:47 UTC with a 60 minute timeout and two retries 5 minutes apart, so it can run until about 06:57. The scrub starts at 05:17. `overlap: "skip"` is per job, and missed-run coalescing and manual runs also ignore the calendar. The test proves only that the scrub starts after one backup attempt's timeout. rustic tolerates concurrent readers and writers through delayed pack deletion, so this is not a known corruption path; the cost is a scrub that reads a repository mid-backup, fails its own unchanged-snapshot check or reports transient errors, and a documented separation that nothing enforces.
- **Recommendation:** Take one `fs.lock()` on a per-repository lock file in the `run`, `scrub` and `init` entry points and hold it across the repository operation, including the child process. Give the scrub a declared bound: wait up to it, then exit with an explicit busy outcome that the receipt and log record. No new scheduler or lock tool. Test with a backup retry still active when the scrub is due: the scrub waits or reports busy, succeeds after release, and a cancelled holder releases the lock without leaving a child that outlives it. Keep the corruption drill passing.
- **Fix with:** none
- **Effort:** S

### LAP-116 · P3 · musl 1.2.6 nftw can leak a directory descriptor when the callback stops the walk

- **Area:** Packages, musl
- **Where:** packages/musl/PKGBUILD.xsh (1.2.6, seven local patches, none touching src/misc/nftw.c)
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
- **Problem:** The installer proof checks one successful install and an SSH smoke. Nothing tests a corrupted medium, a second boot, generation upgrade and rollback, or recovery through the rescue guest, so those paths can break unnoticed. Omarchy's ISO tests cover each of them with scenarios Laputa can reuse without its mechanisms (systemd, btrfs, xorriso, OCR).
- **Recommendation:** On the overlay harness, add four scenarios: a flipped byte in the root image must fail medium verification and leave the target disk unchanged (find the offset from `system/image.xsh`, compare with `qemu-img compare`); a second boot reaches ready; activating a new pm generation and rolling back restores the previous receipt; and the rescue guest recovers an unbootable root. Assert on xinit state and serial markers.
- **Fix with:** none
- **Effort:** M

### LAP-131 · P3 · The installer ISO has no El Torito boot record

- **Area:** Installer
- **Where:** build-installer-image.xsh (ISO layout); system/iso writer
- **Problem:** The ISO boots only as a hybrid GPT disk through its ESP partition. Firmware that boots optical media through El Torito, and tools that write the ISO to a CD or present it as one (some BMC virtual media), find no boot record.
- **Recommendation:** Add an El Torito UEFI boot catalog entry pointing at the existing ESP image and boot the ISO as a CD-ROM in installer-qemu-test.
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

### LAP-145 · P3 · The Developer guest's DHCP lease sometimes never binds on a run that follows another VM run

- **Area:** Networking · VM drills
- **Where:** `guest/qemu-developer-proof.xsh` (`wait_for_lease` polls `/run/dhcpc/eth0.status` for `bound` for 90 s); `tests/integration/developer_guest.xsh`
- **Problem:** About one in ten Developer drill boots ended with `LAPUTA_DEVELOPER_FAILED dhcp lease never bound`: after 90 s the client was still in `no_link` although the interface had carrier. The cause is in XSH core. `dhcpc` read the interface before it subscribed to link events and never read it again without one. virtio-net raises carrier from a work item the first time the interface is opened, so on a booting guest the carrier can come up in between, and its event is lost. Rebinding virtio-net before each client start reproduced it in 36 of 150 starts at the pinned XSH and in 0 of 150 with the fix.
- **Recommendation:** The fix is on XSH branch `fix/dhcp-link-race` (`c1fb31193`). Once it is released, move `XSH_COMMIT` in `infra/asterinas/inputs.lock` and the `packages/xsh` seed to it, then close this ticket after a run of back-to-back Developer boots without `no_link`.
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

### LAP-166 · P3 · The Workstation's clock shows UTC because nothing sets a time zone

- **Area:** Workstation · session
- **Where:** `profiles/qemu-workstation.xsh`; `packages/tzdata`; `installer/`; `launcher/src/bar/status.rs` in laputa-systems/tinyland
- **Problem:** The image has neither `tzdata` nor `/etc/localtime`, and no setting names a zone. So the status bar shows "UTC" beside the time, and programs in the session take local time for UTC.
- **Recommendation:** Add `tzdata` to the profile, let the installer ask for a zone and link `/etc/localtime` to it on the state side, and have the bar read that file. Decide what [timers](docs/TIMERS.md) do with it: their schedules are in UTC today.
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

### LAP-175 · P3 · Notify readiness still polls every 100 ms

- **Area:** xinit · Boot latency
- **Where:** `xinit/xinit.xsh` scanner event loop and `xinit/docs/SUPERVISION.md#backoff-without-blocking`; XSH-632 owns the shared event primitive.
- **Problem:** Notify-fd readiness is checked on a 100 ms cadence even though the scanner already has a signal/child/control/deadline wait boundary.
- **Recommendation:** Adopt the qualified XSH descriptor-ready event API; wake directly for notify data or closure, remove the periodic poll for notify-only services, retain bounded polling for programmable ready hooks, and preserve the single scanner and monotonic budgets.
- **Acceptance:** Extend existing lifecycle replays with simultaneous notifications, closure, timeouts, crashes and control requests. Measure notification-to-dependent-start latency and idle wakeups before/after in the same guest, showing no fixed readiness-poll delay or periodic notify-only wakeup; preserve shutdown and dependency semantics.
- **Fix with:** os-boundaries
- **Effort:** S

### LAP-176 · P3 · Qualify complete service-tree ownership beyond process groups

- **Area:** xinit · Lifecycle correctness
- **Where:** `xinit/xinit.xsh` (session/group cleanup and cgroup resource handling), `xinit/docs/INIT.md#scanner-and-control`, `xinit/tests/fixtures/signal_storm.xsh`.
- **Problem:** Documented session cleanup does not cover descendants that leave their original session. Current CPU cgroup policy is optional; full service-tree ownership is not qualified.
- **Recommendation:** Evaluate one per-service cgroup v2 ownership model on Linux, reusing existing cgroup support and shared XSH operations. Establish membership before service execution, preserve CPU limits and readiness, and reap descendants on stop, leader crash, scanner replacement and shutdown. Explicitly qualify delegation, unavailable controllers and Asterinas behavior; retain the current group model only where its documented limits are acceptable, with no silent backend fallback.
- **Acceptance:** Disposable Linux guest fixtures include descendants creating independent sessions and process groups, scanner interruption, repeated restart and foreign services. Require no surviving owned tasks, no disturbance to foreign services, and no leaked service cgroups. Record capability/platform limits and keep existing lifecycle proofs passing. No general sandbox framework or systemd-style scope expansion.
- **Fix with:** architect, os-boundaries
- **Effort:** L

### LAP-180 · P3 · Add opt-in USB automount using existing drive policy

- **Area:** Workstation · Removable storage
- **Where:** `profiles/qemu-workstation/usr/lib/laputa/usb_drives.xsh`, `drives-root.xsh`, mdevd/coldplug integration; `docs/TINYLAND.md#usb-drives`.
- **Problem:** The existing drives command safely mounts and ejects volumes on request, but does not automatically mount a newly connected supported USB volume.
- **Recommendation:** Add an explicit opt-in Workstation policy using the existing device event path and drive validation/mount implementation. Prefer a short event-triggered reconciliation over a separate resident mntd. Keep manual mounting as the default; never automatically mount system disks, swap, unsupported or ambiguous devices. Preserve existing mount restrictions, safe eject, identity checks and failure reporting. Reuse the existing privilege boundary and account for boot enumeration, event duplication and removal races.
- **Acceptance:** In disposable guests, demonstrate opt-in versus default-off behavior, duplicate insertion events, multiple partitions, unsupported volumes, rapid removal, manual eject without immediate remount, and recovery from mount failure. Preserve all existing drive tests and prove no extra always-running daemon is necessary. Physical hardware remains a separate qualification.
- **Fix with:** none
- **Effort:** M

### LAP-181 · P3 · Expose and qualify Wake-on-LAN configuration

- **Area:** Networking · Physical hardware
- **Where:** XSH `core/ethtool.xsh` and its tests, Laputa `packages/xsh/PKGBUILD.xsh`, `packages/laputa-net` and Workstation network policy.
- **Problem:** XSH has an ethtool applet, but it is not in Laputa's declared /usr/bin applet set. The old requirement to configure Wake-on-LAN has no documented installed-system path.
- **Recommendation:** Check the pinned applet's actual Wake-on-LAN get/set coverage; expose it through the existing applet packaging only when useful and coordinate any missing reusable operation with XSH. Add explicit per-interface opt-in policy applied at the correct device lifecycle boundary, not a general ifup shell-hook framework. Handle unsupported adapters cleanly and avoid changing defaults.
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

### LAP-183 · P3 · Nothing says quickly whether this machine can build with the network off

- **Area:** Package manager · offline builds
- **Where:** `pm_cli_sources_fetch` in `pm/cli.xsh`; `fetch_source_item` and `cargo_crate_fetch_items` in `pm/sources.xsh`; the `fetch` target of the `Makefile`; `xsh_seed_require_registry` in `seed/xsh_seed.xsh`
- **Problem:** Pins move with every merge, and stored inputs only with `make fetch`. On 2026-12-25 a store that had been complete for the previous pins lacked, for the new ones, 18 pinned sources (155,658,323 bytes: 16 files on GitHub for `buildlib`, `chromium`, `e`, `epsh`, `fastermod`, `fz`, `gh`, `oxish`, `tinyland` and the `inih` of `xfsprogs`; `xfsprogs` on kernel.org; `userspace-rcu` on lttng.org), 6 crates of `tinyland` and 23 of XSH's dependencies. After `make fetch` (13 s) the seed and the canonical image built with no network. Without a network `pm sources fetch --all` took 247 s to say so, because it retries each dead URL for 22 s, and it could not name the 6 crates, because their lockfile was itself missing. `make seed` only says that the crate registry does not match.
- **Recommendation:** Give `pm sources fetch` a mode that reads the store alone, lists every missing source and each lockfile whose crates it therefore cannot list, and exits nonzero; let `make` check XSH's crates in the same step. Then run `make fetch` on prepared machines when master's pins move. Whether our own registries should also serve these files is the owner's decision under the fleet's outage drill.
- **Fix with:** none
- **Effort:** S

### LAP-184 · P3 · A benchmark scenario test fails on its network mock

- **Area:** Tests · benchmarks
- **Where:** `tests/bench/scenario-test.xsh` (`test_scenario_publish_oracle`), run by `tests/bench/support-test.sh`
- **Problem:** The test stops with "mock result for `net.request` must match Result[Record, Error]". It fails the same way with XSH `be6de066` and `93f6b993`. `make test` does not run it, so nothing reported it.
- **Recommendation:** Give the mock a result of the type `net.request` returns now, and run `tests/bench/` from `make test`.
- **Fix with:** root-cause
- **Effort:** S

### LAP-191 · P3 · make mirror-frontend installs pnpm without a digest the repository checks

- **Area:** Mirror · supply chain
- **Where:** `Makefile:97-98,598-600`
- **Problem:** The recipe installs pnpm by version from npm, so the tool that builds the deployed frontend is trusted on the registry's word. Other downloads in the repository are checked against a digest.
- **Recommendation:** Fetch the pinned pnpm archive and verify its SHA-256 or SHA-512 from the repository before it runs.
- **Acceptance:** The target fails when the digest does not match and succeeds with the pinned archive.
- **Fix with:** security
- **Effort:** S

### LAP-192 · P3 · Two publishers of one bundle key can share a staging directory

- **Area:** Build store · concurrency
- **Where:** `system/container_output.xsh:69-94`; `system/build_store.xsh:82-89`
- **Problem:** Unproven: read in source, not raced. The staging path depends only on the bundle key and the publishers hold a shared lock, so two concurrent builds of one key can clear or mix each other's staged files before publication.
- **Recommendation:** Give each publisher its own staging directory and keep the no-replace publish that `pm/confined.xsh` already uses.
- **Acceptance:** A test runs two publishers of one key together; both end in success or already-present and the published bundle verifies.
- **Fix with:** durable-state
- **Effort:** S

### LAP-193 · P3 · An interrupted store GC or an unsynced proof cache can block a package key

- **Area:** Package store · crash recovery
- **Where:** `pm/store.xsh:656-689`; `pm/execute.xsh:219-240,307-341`
- **Problem:** Unproven: read in source, no crash was injected. Garbage collection can stop between its steps and leave a key that is neither present nor absent, and a proof file is published without a sync, so a power loss can leave it empty. Later builds of that key then fail until someone repairs the store.
- **Recommendation:** Treat an incomplete key or an unreadable proof as absent and rebuild it, and sync a proof before it is published.
- **Acceptance:** Tests stop GC between each step and truncate a proof file; the next build of that key succeeds.
- **Fix with:** durable-state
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

### LAP-194 · P4 · xinfra reports every mkdir failure as another deploy holding the lock

- **Area:** xinfra · operability
- **Where:** `acquire_lock` in `xinfra/lib/infra/scripts.xsh:366-377,844-870`
- **Problem:** The lock is a directory, and any failure to create it is reported as contention. On a full disk, a read-only filesystem or a permission error the operator is told to wait for a deploy that does not exist.
- **Recommendation:** Report contention only when the lock directory exists, and otherwise pass the error on.
- **Acceptance:** A test with an unwritable lock parent reports the permission error and not contention.
- **Fix with:** error-model
- **Effort:** S

### LAP-195 · P4 · Storage::presign_put has no callers

- **Area:** Mirror · dead code
- **Where:** `mirror/src/s3.rs:481-486`
- **Problem:** The method can sign upload URLs but nothing calls it, so it widens what the storage type offers without a consumer.
- **Recommendation:** Delete it with anything only it uses.
- **Acceptance:** `presign_put` no longer appears in `mirror/` and the mirror builds.
- **Fix with:** delete
- **Effort:** S

