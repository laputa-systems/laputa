# Roadmap

This is the single plan for this repository: all current and future work, and the handoff for resuming it. Campaigns are sections below, and their items interleave in **Sequence**. "Resume the roadmap" means continue from **Status**.

## Status

### Golden Path — Laputa Installation & Bring-up

P0, 2026-12-31. [LAP-264](../work/tickets/LAP-264.json) consolidates the
[existing installer](INSTALLER.md) and [Workstation install gate](#install-gate).
Prioritize this over additional laptops and experimental desktop components.
The sole physical laptop is the Dell XPS 13 9343. Exclude X200 and Penryn
from Laputa acceptance. Keep usr's Alpine policy independent.

Keep the owner hands-off until a final candidate is ready. Exercise the exact
candidate headlessly, then hand over one checksummed ISO, USB instructions,
recovery steps and a short checklist of remaining physical tests. Include a
read-only live hardware check before disk selection. No physical write is
authorized by this campaign. Physical acceptance precedes production release.

- **GP-0** Reproduce the installation journey and measure controlled baselines.
  The December ARM64 HVF result (3.094 s install, 10.104 s ready phase,
  50.300 s full harness) and loaded x86 KVM result (14.1 s install) used
  different conditions. Neither establishes a laptop budget.
- **GP-1** Compose production Server and Desktop generations once. Verify a
  working remote login for Server and a usable local session and terminal
  for Desktop. Use those same generations in guests.
- **GP-2** Ship one offline image per architecture, `laputa-x86_64.iso` and
  `laputa-aarch64.iso`. Both interactive and unattended `setup-laputa` use
  one typed plan for profile, disk, identity, credentials and networking.
  Show the destructive changes and require explicit target-bound consent.
  Recheck disk identity and exclude the installer before writing. No network,
  resolution, compilation or manual mid-install restart is required.
- **GP-3** Keep profile differences in data, aiming for over 95% shared logic.
  Follow usr Alpine's task probes, apply operations and postconditions.
  Schedule independent work with CPU and storage limits, resource locks and
  durability barriers. Reconfiguration must preserve state and never replay
  partitioning. Reuse Buildlib VM supervision and the activation state machine.
- **GP-4** Prebuild boot artifacts. Measure duplicate reads and copying.
  Evaluate shared compressed chunks against complete images with equivalent
  authentication, flushed target readback and recovery guarantees.
- **GP-5** Run plan, disk safety and cached installed tests on relevant PRs.
  Installer changes require fresh offline installs of both profiles, corrupt
  media and write failures ([LAP-126](../work/tickets/LAP-126.json)).
  Full qualification adds cuts at durability boundaries, reruns, identity
  persistence, upgrades, rollback and rescue. Repeat the [installed Workstation
  checks](../work/tickets/LAP-164.json) on the unified candidate.
- **GP-6** Qualify encryption, unlock and recovery, safe credential setup and
  redacted logs. Keep secrets out of images, receipts and command lines.
- **GP-7** Exercise UEFI USB boot, AHCI SATA, disk-only reboot and offline
  operation under QEMU with a Broadwell CPU model and 4 and 8 GiB RAM.
  Replay input, simulated wireless, audio and suspend faults. Check candidate
  drivers and firmware for known variants before handoff. On the final USB
  verify actual PCI IDs, wireless variant, iGPU, display and brightness,
  touchpad, audio, battery, lid, suspend and firmware before installing.
- **GP-8** Automate candidate assembly, integrity and release gates. Collect
  median and p95 phase and confirmation-to-usable times, CPU time, peak RSS,
  bytes read and written, critical path, ISO size and first boot readiness.
  Interleave controlled runs on Threadripper. Compare Omarchy on identical
  hardware with equal encryption and durability only when available.

Provisional Server / Desktop goals in seconds are 5 / 15 for modern SSD
installation, 15 / 30 for XPS installation and 30 / 45 for XPS confirmation
to usable system. Set regression thresholds after measuring variation.

**Headless discovery probe, 2026-12-31.** Existing manual Workstation media
SHA-256 `aec1542bfd4dfb3a0403649ba62be7c237903743072cfa0685cab4d7083b664e`
booted under QEMU 11.1.4, q35 TCG, Broadwell-v2, two CPUs, 4 GiB, EDK2,
no NIC and xHCI USB storage with a disposable writable overlay. Attach a
blank 32 GiB disk as `ide-hd,bus=ide.0` on ICH9 AHCI, then repeat as
`virtio-blk-pci`. Compare `cat /proc/partitions` and `setup-laputa`.
Only VirtIO appeared as a blank target, because that media's kernel had no
ATA driver. With read-only USB it failed to mount its writable root.

Current media fixes both. `make installer-qemu-test` with
`LAPUTA_INSTALLER_TOPOLOGY=usb-sata` installs each profile from read-only USB
to AHCI SATA on that CPU model, then boots the disk alone to the profile's
ready marker. See [installer proof](INSTALLER.md). TCG lacks PCID, TSC
deadline and INVPCID, so physical performance and hardware stay untested.

### Xnet distribution, 2026-12-31

[Decision LAP-263/xnet](../work/decisions/lap-263-xnet.json) applies to both
generation pins in #296 and #300. The owner selected Apache-2.0 for the
first-party node and adapter. Keep distribution gated on both installed
license and notice checks under [LAP-263](../work/tickets/LAP-263.json).
The earlier rollback receipt predates
the system XSH change and cannot qualify revised images.

### Handoff, 2026-12-30

Final wind-down. `master` is `d394e9a9` (`Merge pull request #378 from
laputa-systems/chore/crabc-release`). This record lands together with #338.
#287 is closed: `c2770173` made the same change on `master`. #296 and #300 stay
open; the review on #296 lists what they need first.

**The work and its pull requests:**

| PR | Branch | Head | Work |
|---|---|---|---|
| #338 | `feat/asterinas-consumer` | `7c314c13` | Asterinas consumer proofs for xvmm's six `L-X86:CONSUMER/asterinas-*` ids: `tests/system/fixtures/asterinas_guest.xsh` (staged initramfs: PID 1 trampoline sets `XSH_MODULE_PATH`, guest mounts a 64 MiB ext2 store at `/var/lib/laputa/trust`), `tests/system/asterinas_trust_guest.xsh` (persistent barrier reuse, power-cut journal-fsync recovery, restore isolation), `tests/system/asterinas_barrier.xsh` (8 key-change tests), `tests/system/asterinas_parent_death.xsh` + fixture. `system/firecracker*.xsh` and Linux test ids unchanged. |
| #300 | `feat/xnet-rollback` (stacked on #296) | `64c2ae9a` | Installed generation rollback drill enabler for xnet `N6-F-UNIT-002`: `guest/installed-generation-proof.xsh` takes `LAPUTA_GENERATION_BUNDLE_DISK` and `LAPUTA_GENERATION_PROOF` as an ordered list of plain actions (`status`, `activate`, `confirm`, `rollback`, `report`); pins xnet `285fb1c` (rel 2) for generation two; `docs/XNET.md` documents the words. Retarget to `master` once #296 merges. |
| #296 | `feat/xnet-stage2` | `9fbe0313` | `xnet` package, xinit unit, narrow firewall admission, profile roots, architecture-filtered profile roots, Git/SSH client in maintained. |
| #287 | `fix/syslog-confine-etc-group` | `2b43cfeb` | Syslog confinement reads `/etc/group`. |

**Evidence and receipts (durable outside `.work/`):**

- xnet `N6-F-UNIT-002` installed-VM rollback drill passed on x86_64 KVM: xnet
  `lane-rollback` commit `5a3af68` records
  `dev/n6/consumers/receipts/laputa-vm-rollback.txt` (qemu-workstation:
  `rollback_pass=73 rollback_fail=0 host_pass=7 host_fail=0`, six boots
  activate → unconfirmed candidate → `FELL_BACK` → activate → `confirm,rollback`
  → `confirm`, ends `drill_ok=1`) and
  `laputa-vm-rollback-maintained.txt` (qemu-maintained). The receipt names the
  installed disks and gen-2 bundle ext4 digests; PR #300 carries the table.
- The built rollback artifacts stay in threadripper
  `~/repos/laputa-systems/laputa/.work/tmp/xnet-rollback/artifacts/`
  (`SHA256SUMS`, `drill.xsh`, the two receipt logs) so the xnet receipt can be
  re-run; they are `.work/` scratch and reproducible from PR #300 and #296.
- Asterinas consumer tests pass on threadripper x86_64 KVM with Firecracker
  v1.19.0 (`xsht test --jobs 1 --keep-temp --exact-id`): persistent barrier
  14.5s, power-cut recovery 7.2s, restore isolation 7.3s, parent death 5.3s,
  eight barrier-key tests. Markers and the retained temp layout are documented
  in the PR #338 body; the trust guest calls `fs.sync()` before printing
  `CUT <phase>` because Asterinas ext2 fsync does not flush just-written inode
  content before the host kills the VMM.

**Next step / how to resume:**

1. Settle the review on #296, merge it, then retarget #300 to `master`. Nothing
   else in Laputa depends on them.
2. xnet side: merge `lane-rollback` (`5a3af68`) to make `N6-F-UNIT-002`
   `passing`; re-run the drill from PR #300's bundle images and published
   columns if re-proving is needed.
3. xvmm side (captain `ba3d351e` has the full list): add its reviewed epoch
   pinning Laputa `7c314c13`, wire the six `L-X86:CONSUMER/asterinas-*` trials
   to the PR #338 ids and backends, and run the sandbox x86_64 cases. The only
   environment couplings are `/files/{asterinas.elf,laputa-initramfs.cpio.gz}`
   fallback and writing test temp dirs under `TMPDIR` (tmpfs `/tmp`).
4. Retired host: `m1-max` holds no Laputa state and is not a Laputa host.
   `sentry` and `threadripper` remain the working hosts; threadripper holds
   the xnet receipt artifacts above and the `feat/asterinas-consumer`,
   `feat/xnet-rollback`, `feat/xnet-stage2` worktrees.
### Handoff, 2026-12-30: installer build window

The owner stopped the agent fleet at 23:15Z. This snapshot records the laputa
installer build-window thread's results, open items and how to resume. Main
`origin/master` at this handoff is `d394e9a9`.

**Shipped.** The logger fix is on master as `c2770173`, so #287 is closed.
laputa#282
(`CONFIG_WIREGUARD=y` in both architecture fragments) is on master and was
verified in the built kernel. Branch `fix/syslog-confine-etc-group` at
`2b43cfeb56209fbd7570b47492734da08fcf371b` (PR #287, based on `4b677fcc`)
is the version the proof below used. It fixes the maintained
profile's logger service: its `confine.read` must include `/etc/group` because
`sock.publish` calls `unix.id()`, which resolves supplementary group names via
`getgrgid_r` and reads `/etc/group`. Without it `syslogd` fails with
`cannot publish /run/syslog/log: Permission denied` and `installer-qemu-test`
fails with `LAPUTA_MAINTAINED_PROOF_FAILED logger never reached running`
(`logger=dead/5`).

**Build proof (2026-12-28, sentry HVF).** On `4b677fcc` plus `2b43cfeb`,
`make installer-qemu-test INSTALLER_PROFILE=qemu-maintained ARCH=aarch64`
passed under QEMU 11.2/HVF: all install phases ok, `LAPUTA_INSTALLER_CI_OK`,
`LAPUTA_INSTALLED_STATE_OK {"ready_ms":10104,"rescue_ms":2682,"restarted_ms":9566}`,
`LAPUTA_INSTALLER_TIMING {"boot":"kernel","build_ms":8779,"install_ms":3094,"ready_ms":10104,"rescue_ms":2682,"restarted_ms":9566,"total_ms":50300,"receipt_sha256":"7bff07c22c800ba32a97a775a73081fb36271f7068f947e1216a1d10ae3d5073"}`.
Artifacts were: installed disk `target/laputa-installer-aarch64-qemu/laputa-target.img`
3,076,521,984 B sha256 `b6f26d63609438127d9f0cf2b97b11002a2612222ff5bb6eb9e04084e511cc92`;
kernel `target/laputa/qemu-maintained/current/vmlinuz` 14,522,880 B sha256
`4768feaea294c7124ccb5dd97161991f49e24ad3a8088c185396353eb24c013e`;
installer ISO 451,937,792 B sha256 `0a16e3222d14358a3361b01cca87df9940789389654a6927c373b0941409b174`;
profile `disk.img` sha256 `f19a7c057742e57400e1a3f1adaa9946097fda74e92f5dd059083e0754fff25c`;
receipt `generation.json` sha256 `7bff07c22c800ba32a97a775a73081fb36271f7068f947e1216a1d10ae3d5073`.
The installed guest booted kernel 7.2.15, logged `wireguard: WireGuard 1.0.0
loaded. See www.wireguard.com for information.` and exposed
`/sys/module/wireguard` (`version=1.0.0`, built-in; `CONFIG_MODULES` and
`CONFIG_IKCONFIG`/`/proc/config.gz` are off). The logger ran with
`/run/syslog/log` published. Detailed log tails are in PR #287; the target
artifacts were removed by the 2026-12-29 cleanup of sentry build outputs and
must be rebuilt.

**Open.** xnet's installed-VM qualification (N6-F-UNIT-003) has no installed disk on sentry
now (`target/laputa-installer-aarch64-qemu/laputa-target.img` was removed
with the other build outputs), so rebuild before handoff. On QEMU 11.2
`virt,accel=hvf` with the root disk attached first and the proof disk second,
the proof disk enumerates as `/dev/vda` and the installed disk as `/dev/vdb`
(`virtio0=[vda] 537MB`, `virtio1=[vdb] 3.08GB`); use `LAPUTA_PROOF_DISK=/dev/vda`
or attach the proof disk first. m1-max was retired: its Laputa checkouts, xsh
checkout, home caches and four Colima `laputa-*` images were removed. Dirty
worktree diffs saved before removal are at
`/Users/josh/m1-max-laputa-worktree-diffs.txt` on sentry (52 KB: diffs for
`images-p029`, `mac-arm-kiosk`, `mac-xtty-local`; all other m1-max worktrees
were clean and every HEAD was already on origin); keep them if those lanes
are revived.

**Cleanup (2026-12-30).** This thread's owned sentry scratch was removed:
17 files under `.work/tmp` (build logs `01`–`14`, `pkgs.txt`, `pr-body.md`,
`m1-max-laputa-worktree-diffs.txt`; 383,846 B total) after confirming no open
handle or consumer process. `.out`, `target` and `.cache` were already absent.
Other lanes' `.work/wt/*`, `.work/worker-bridge`, the other `.work/tmp`
entries, host caches and all threadripper storage (`.work` 223G, `.out` 2.1G,
`target` 1.6G, `.cache` 1.4G; active lanes) were preserved. Sentry
`/dev/disk3s5` available 243,588,376 -> 254,079,868 KiB (own removal ~375 KiB;
the rest is concurrent lane activity); threadripper `/` 206,408,332 ->
207,622,732 KiB (nothing removed by this lane).

**Next step / how to resume.**

1. Rebuild the aarch64 maintained image on sentry. Copy the operator-provisioned
   public trust key to `packages/ca-certificates/files/trust-update-key`
   (32-byte Ed25519 public key, git-ignored; sha256
   `81c9fca6fa236a65bd4b7c917a1fe1520b6df012b1a2f94c78dd8cb52efa1cab` in the
   threadripper checkout). Set
   `DOCKER_HOST=unix://$HOME/.local/share/ctrs/run/docker.sock`,
   `XSH_BIN_DIR=$PWD/.out/host/aarch64`; run `make host-xsh fetch seed`, then build and publish the targeted closure
   `PKGS="baselayout ca-certificates xsh laputa-pm xinit oxish crabtables laputa-net laputa-net-ipv6 ntpd-rs laputa-syslog laputa-diagnostics laputa-timers laputa-backup rustic xinfra e2fsprogs xfsprogs linux laputa-fs"`
   (`laputa-efi-stub` is x86_64-only and must be omitted), run
   `make installer-profile INSTALLER_PROFILE=qemu-maintained ARCH=aarch64`
   and `make installer-qemu-test INSTALLER_PROFILE=qemu-maintained ARCH=aarch64`,
   using the local file repository.
2. Send xnet's captain (`4cc64065-aa62-4035-827b-3a228dba2a48`) the rebuilt
   installed disk path, kernel, digests and the `/dev/vda` proof-disk order
   above; the installed disk keeps the CI hooks and
   `LAPUTA_PROOF_DISK=/dev/vda LAPUTA_PROOF_PROGRAM=xnet-drill.xsh` runs the
   drill as root.

### Desktop candidates, 2026-12-29

Workstation uses XTTY for hardware trials. The owner accepted the known
missing glyphs and the single font. XTTY profiles accept them in the
multilingual rows; Ghostty profiles do not. Use [qemu-xtty](QEMU.md#experimental-xtty-session) for isolated
testing on x86_64 and 4 KiB ARM64. The standalone Ghostty kiosk retains
OpenGL. The producer of the Chromium package is archived, so its pinned
release is the last one. Keep that Workstation and its browser proofs for
PDF, DevTools and lifecycle checks until Manganese passes the same ones.

Compose the same desktop for both architectures in Laputa. Integrate
native Manganese with Vanadium, Play, View and img as their contracts
qualify. Retain Tinyland, the shared Wayland client, XSH, xinit and ALSA. Verify Forge and Crabc provenance with each producer.
Before promotion require clean immutable release inputs, the full session
corpus, and independent ARM64 runs at 4 KiB and 16 KiB. Apple BSP testing
provides the two Aurora kernels and owns the hardware-specific gates.

### Linux displacement, 2026-12-28

The owner restarted [Asterinas development](https://github.com/laputa-systems/asterinas/blob/main/docs/roadmap.md#linux-displacement-for-laputa-2026-12-28).
Laputa owns the [kernel requirements and product proofs](ASTERINAS.md#kernel-closure).
Qualify server, virtual desktop, physical desktop and virtualization host
separately. Keep Linux as the reference and shipping backend until each
product can build, install, update, run and recover on Asterinas.

Start with the paired recovery and native XSH runs at the current pin.
Expand the manifest with observed syscall flags, ioctl contracts, device
paths and package inputs for each scenario. Keep missing fixtures visible.
Add Forge and Buildlib, git-build and Kache, Tinyland and Ghostty alongside
the independent kernel tests. Require a named machine for physical evidence
and xvmm guest lifecycle tests for host evidence.

XFS v5 is the sole general-purpose persistent filesystem target. Retire
ext4 as a product target and keep ext2 for bootstrap while the XFS writer
is experimental. Replace the boot and corpus images only after writable
XFS, real reflink, virtio durability and recovery qualify. Remove ext2 once
the XFS images pass both suites, installation and rollback. Preserve rescue
and recovery for previously installed generations.

### Workstation restart, 2026-12-27

The owner resumed fleet work after the stop recorded below. **A primary delivery milestone is one installed,
integrated Workstation image.** Start `integrate/desktop-restart` at master
`f1a37786a443d437cb257bfb8677fd944e0c871d` and merge `integrate/desktop-27`
at `4dc408ecfec19e020cfacbb9b1fcda809ddf338a`. The earlier handoff omitted the following work.
The desktop branch already includes these commits. Merge it once.

| Branch | Commit | Work included |
|---|---|---|
| `feat/xsh-audio` | `0d997c6130409d366a003903c1e1a7434914c08d` | One XSH service replaces `amixer`, `aplay`, `alsactl` and `alsaloop` in the desktop session (U2 and U7) |
| `feat/xsh-seat` | `e4b400be1db409c5f8bc975b5592a275c6cb1cd5` | XSH seat service replaces `seatd` (U4) |
| `feat/xsh-doas` | `83c388bfe5e83b8f0e7866fc96d5460871fd321f` | XSH client and root service replace setuid `doas` (U5) |
| `feat/confine-audio` | `d49227125019a07b4a1cbc384fb6c08c0bd0c59c` | Audio confinement, seat revocation, caller cgroup checks and wired client memory savings |
| `integrate/xsh-workstation` | `3348c9f83fa3dd631333452601c54169c21086c6` | Tinyland integration, installer persistence and unlock independent of administrator policy |

Earlier boots exceeded the **155 MiB (158,720 KiB)** idle PSS limit. The wired client change brought
159,399 KiB down to 153,421 KiB. At `4dc408ec`, generation `e1ddf02c87d4` passed the firmware install
and privilege drills on x86_64 and recorded 155,583 KiB, 13 idle processes and 28 threads.
Qualify the merged generation before accepting the replacements.

- Repeat the [LAP-164 checks](../work/tickets/LAP-164.json) and the installed `workstation_doas` drill on the release candidate.
  Keep the [install gate](#install-gate) in force before any real installation.
- Obtain independent security reviews of seat handoff and revocation and of privilege escalation,
  including caller identity, cgroups, terminal isolation, refusals, cancellation and lockout.
- Repeat the [audio proof](AUDIO.md#proof) with two boots, mixing, capture, mute, volume restoration,
  restart and USB hotplug. Require zero underruns during the proof and under load.
- Compare before and after with [`make census-workstation`](EXECUTION-CENSUS.md), verify the unknown-program
  probe fails, then repeat a clean boot. Check idle PSS, the wired lease and the complete trace from init.
  Verify all six native programs and their packages are absent from the Workstation runtime closure.
  Keep the audio drill's reference player separate from that closure.

**Parallel Workstation work.** The following assignments supersede the corresponding questions in
the handoff. Keep each test independent of the production image.

- Tinyland owns CU1 and Laputa owns the DC integration. Run a real Wayland client on a software
  output, observe pixels, supply input from XSH, verify the client's state independently and
  check shutdown. Qualify the pinned cua-driver separately. Keep interactive use gated.
- The station team owns LAP-16. Preserve the event and cancellation work from
  `feat/station-events` at `73014536cf4664999561195c5d5e8e572c85cf66`, included in
  `integrate/station-27` at `9f07492b9ef1661598e468d103768e52fa15629b`. The open-network
  path rejects protected networks. Demonstrate WPA2-PSK with the incumbent stopped in
  the simulated guest before changing defaults. Physical radio testing remains separate.
- LAP-218 and LAP-179 are P1. Verify visible output after S3 without switching virtual
  terminals. Bind the installed package inventory, execution trace and memory comparison
  to the same image revision. Keep physical suspend qualification open.
- For LAP-174 keep one shared logger experimental. Require lossless rotation in normal use.
  During a stall, bound buffering, account for dropped records and show independent forward
  progress by each service through interruption and recovery. Keep LAP-182's typed lifecycle
  events independent of stdout and stderr.
- [Remote desktop QA](TINYLAND.md#remote-launcher-check) covers the packaged
  launcher, Files and image viewer. Extend the guest file and picker
  [census](EXECUTION-CENSUS.md) to mounted-volume removal and Player dispatch. Preserve
  opt-in automount. U6 covers these graphical clients and needs shared typed
  Wayland calls for XSH.
  Test open, save, upload and cancellation through a narrow browser adapter. Keep
  Ghostty's owner-only submission rule. Test authenticated time
  sync with a controlled guest fixture before changing any default network behavior.

### Handoff, 2026-12-27

The owner stopped the agent fleet's work earlier this day. This snapshot records the queue at that stop.
"Read" means that a second Claude session read the whole change and found no fault; no
person has reviewed it. No physical machine and no arm64 machine has run any of it.

**Workstation on December 26.** The bar shows local
time, links in the terminal open in the browser, downloads are saved and open, a copied picture outlives its program,
`ssh HOST` and tmux work in a fresh terminal, and `doas poweroff` and `doas reboot` leave a clean disk. Tested in QEMU
without KVM; the whole session check passed except `wifi-services-wait`, which fails there for want of speed.

**Open work, in the order to take it:**

1. **Two tickets and three lines of documentation.** Branch `docs/workstation-ssh-key` at
   f8293334e899e60bbdf8118c0030b701675d5849, not read, text only. It files LAP-227 (nothing in the Workstation makes an SSH key) and
   LAP-228 (nothing corrects its clock), and moves the next ticket number to 229.
2. **Lines of `/etc/fstab` at boot.** Pull request 230, a draft at 0122c9aa887abf2430e8e66ff4a422649ff2e4f3; the same work with a newer master is
   branch `claude/boot-fstab-refresh` at 726bdc56f0a3e03e2066a2bfd17a0088b2287cb0. Read. The boot names every line that it could not mount, takes labels
   and UUIDs, and waits up to 10 seconds for a late disk.
   - It goes in together with a new XSH pin, never before one: `rc.boot` calls what XSH pull request 1704 added
     (156c51eba2). The pin is still d3eddeef, and XSH's `release-12ec751e` lacks 1704.
   - Next step, once a release holds 156c51eba2: put its commit into `infra/asterinas/inputs.lock` and its three
     checksums into `ci/xsh-release.sums`, in one change with 726bdc56. Commit bfdb7a99 shows how. If XSH pull request
     1740 is merged first, take the release after it.
   - Tested in QEMU with labels, UUIDs, late and missing disks and broken lines. Not tested with the final pin. Tags for NFS, CIFS,
     FUSE, NTFS and exFAT are named, not mounted.
3. **A pointer theme for the browser (LAP-219).** Branch `feat/pointer-theme` at 68641c641a8984ed97599574e38b670d22cc1b84. Read. It packages
   Hackneyed, and waits for the first choice below. Then take master in and set `Next` in `work/tickets/` to the
   higher number. The browser showed every pointer shape in an image, and the session check gave the same results as before.
4. **Commands of XSH as links on the Workstation.** Branch `claude/workstation-commands` at 5fb28225791b18bbbbd30f7895640072825a192a. Read. It adds
   134 links and a test that names a new command without one. It conflicts with master in `tests/system/profile.xsh`
   only, where both add a test. Compose an image before the merge: so far only a root with stand-in packages was made.
5. **musl fixes.** Pull request 236, a draft at 8d8213b3fd3530aaad7134a9e39ab220c61e0942, held on purpose: LAP-96, 107, 113, 116 and 149. It changes the
   keys of 69 of 110 packages on x86_64, among them the compiler, Rust, Chromium and the kernel. First plan a full rebuild, compare
   all six patches with musl's master again (two are our own, one had no answer from a maintainer), and run the
   package's build and proof on both architectures, where they have run on neither.
6. **A logger for each service (LAP-174).** Branch `claude/lap-174-service-logger` at 07372815e0ffc959dc1170dec5616835aee3ee88, no pull request. Leave it: with 8
   services, one logger each takes 58.6 MB and one for all 3.4 MB, and in both designs a hanging logger blocks its
   services. If it is taken up again, use one process and answer the hanging logger first.

Branch `test/slow-emulation-waits` at 25c34cbce61845e40a61dd682ce953675bfed65f is a help for testing and nothing to merge: longer waits in the guest's
proofs, for a machine without KVM.

**Installed Workstation, January 1.** All five [LAP-164 checks](../work/tickets/LAP-164.json)
passed on Linux x86-64. The firmware install reached the desktop, rescue and restart.
The installed disk kept its state across seven boots, including an upgrade to
`7.2.15-lap164b` and rollback to `7.2.15`. The compatibility profile passed
with its pinned Ghostty release. The [physical install gate](#install-gate) remains open.

The drive check passed, its password part too, in a hand-made image.
An automatic safety check stopped the LAP-105 session before it produced a
result. Who may run it remains open under decision:LAP-105/lane.

**Workstation owner gates**

- Browser pointer theme — decision:LAP-219/pointer. The Hackneyed package is prepared and resembles Tinyland's arrow.
- Ghostty submission and testing — decision:LAP-225/ghostty. Ctrl and Alt failures prevent saving in `e` and
  using the tmux prefix. The Wayland patch was uncompiled at handoff. Ghostty's own submission rules still apply.
- Authenticated clock sources — decision:LAP-228/time. The maintained profile supplies the reference configuration.
- Invalid boot settings — decision:LAP-210/sysctl and decision:LAP-211/doas.
- Shutdown through the launcher and the physical button — decision:LAP-226/launcher and decision:LAP-226/button.
- Selection of the 134 proposed command links — decision:LAP-229/links. [PM](PM.md) scopes links to demonstrated need.
- Packaging the SSH key generator — decision:LAP-227/keygen.

Choices about windows, input and displays are in
[Tinyland's roadmap](https://github.com/laputa-systems/tinyland/blob/main/docs/roadmap.md#status).

**Owner direction, 2026-12-26: an XSH userspace.** Replace the native programs that exist only for Laputa with XSH in this
repository, and delete each old program from the runtime closure. U1, device management, landed in #221, and U2 and U7
with one [sound service](AUDIO.md). U4 and U5 passed the virtual x86-64 Workstation
checks in the [XSH userspace campaign](#campaign-xsh-userspace).

**Owner direction, 2026-12-22: Laputa Workstation, tier 1.** Make Laputa the
owner's everyday computer in place of macOS. Everything a VM can prove comes
first; the first install on a real machine waits until the
[install gate](#install-gate) passes. This replaces the hold on desktop scope
in the 2026-12-17 and 2026-12-19 directions below. Their stabilization work and
the self-hosting campaign continue. Plan:
[Campaign: Laputa Workstation](#campaign-laputa-workstation).

**Owner direction, 2026-12-17: system stabilization over desktop expansion.**
Fix system defects, prove the lifecycle and qualify the integrated system before
any further discretionary desktop work. Finish desktop slices already in flight;
open no new desktop scope. Under [continuous foundational delivery](https://github.com/laputa-systems/stuff/blob/main/docs/roadmap.md#campaign-continuous-foundational-delivery-approved-2026-12-17),
Laputa moves toward incremental qualification: rebuild and test changed package
closures, reuse unchanged content-addressed artifacts, and keep full lifecycle
proofs as a separate, slower gate. Laputa is a canary for XSH, Crabc and
Asterinas candidates.

**Owner amendment, 2026-12-19: Laputa Workstation installation and QA.** The
2026-12-17 direction stands, with one narrow exception: installation,
canonical-generation integration and QA speed are in scope now. The goal is
one content-addressed generation that the installer deploys, the fast test
guest boots, and the installed system runs. Concretely: the installer installs
the canonical Tinyland profile; the ISO boots through UEFI firmware without
QEMU kernel injection; and the harness runs most checks on a cached installed
disk with disposable overlays, asserting over structured serial events and
Tinyland IPC, with screenshots kept as failure evidence only. A full
ISO-to-desktop install runs only for installer changes. Measure warm-path
times on threadripper before adopting any budget as a gate. Omarchy
(omacom/omarchy, omarchy-iso; MIT) is a design and test-scenario reference,
not a code dependency: Hyprland, Quickshell, systemd and pacman stay out.
Omarchy-derived desktop UX stays behind stabilization. Real hardware stays out
of scope until the full QEMU installation contract passes.
LAP-123 (the installer deploys the composed generation) and LAP-124 (UEFI boot)
have landed. Two lanes follow, and they meet at the installer proof:

- **VM harness:** Buildlib's `vm.xsh` supervises the profile and installer guests.
  The shared module owns supervision, overlays, QMP and cleanup under the
  [fleet contract](https://github.com/laputa-systems/stuff/blob/main/docs/vm-foundation.md).
  Laputa owns the machine shape, the base-disk key and promotion rule, and every
  installation, generation, graphical and lifecycle assertion.
- **Boot media:** Installed disks have state, two root slots, and generation activation
  ([installer](INSTALLER.md#installed-state-and-generation-upgrades)). LAP-140
  moves the proof's QMP query into buildlib's `vm.xsh`.

**Owner amendment, 2026-12-27: agent-operated desktop and headless QA.** Add
cua-driver qualification, headless computer-use testing and an eventual
XSH-native, Skydive-like desktop experience to explicit workstation scope.
The headless QA and compatibility foundation can proceed independently under
the December 19 QA exception; interactive agent UX is staged behind system
stabilization and permission/physical-device qualification. No unrelated
desktop expansion or change to SH1 priorities. See
[agent-operated Laputa desktop](#campaign-agent-operated-laputa-desktop) and
[Tinyland CU0–CU5](https://github.com/laputa-systems/tinyland/blob/main/docs/roadmap.md#campaign-agent-operated-desktop-and-headless-computer-use).

**Owner direction, 2026-12-21: Laputa self-hosting fleet OS, tier 1.** The
[fleet campaign](https://github.com/laputa-systems/stuff/blob/main/docs/roadmap.md#campaign-laputa-self-hosting-fleet-os-approved-2026-12-21-tier-1)
makes Laputa the system the fleet is developed in: Server and Developer
profiles composed from the canonical generation, SH1 (XSH built and tested
inside Laputa) next, and a Laputa Server image on Google Cloud later. It
extends the Maintained VM tracks rather than starting new ones. Here it adds
LAP-143, the IPv6 lane under R2: slice 1 (SLAAC, router-advertised resolvers,
the ICMPv6 firewall, in `laputa-net-ipv6`) landed in #81; slice 2 (DHCPv6, an
XSH-native `dhcp6-eth0`) passed on Google Cloud on 2026-12-24, which closed LAP-143. The
2026-12-17 stabilization direction stands, and this is system scope, not
desktop scope.

**SH1 first slice, 2026-12-21: the Developer guest builds XSH.** The `qemu-developer`
profile adds `git`, `jaq`, `buildlib` and the `nightly-2026-11-09` `rust-nightly`
toolchain to the compiler closure, each pinned by immutable release and digest, with no
interpreter. `tests/integration/developer_guest.xsh` boots it through Buildlib's `vm.xsh`; the
guest clones XSH `50bcdcc5` over HTTPS, builds `xsh` and `xsht` with installed tools only (1,067 s,
`--jobs 1`, 5.5 GiB guest, 458 MiB lowest `MemAvailable`), and `xsht test core/tests/test-uu-sort-`
passes 179 of 186 before two test oracles are added and 186 of 186 after: a `gzip` package built from pinned GNU 1.15 source (two `--compress-program` tests) and a POSIX `/bin/sh` with `ulimit` (five fd-limit tests; the guest's `sh` was the disabled `xshi` stub). The shell is the owned `epsh`, built from source at the ish#112 merge commit (ish#111 added its `ulimit`) with its locked crates (an ish release with `epsh` assets is the owner's to dispatch, so the recipe will move to that asset then). No stable Rust release builds XSH, so the profile installs `rust-nightly`. The full suite does not pass (at least 264 failures, then an `xsht` abort after 350 s)
for the same missing oracles plus `perl`, `dnsmasq` and the util-linux references (the oracle table is in SELF-HOSTING). The open slice work
is the remaining oracles (the owner decides between packaging and the CI image) and the aarch64 recipes' native proof; `epsh` builds natively with the x86_64 nightly only. Commands and measurements are in
[self-hosting](SELF-HOSTING.md#build-and-test-xsh-in-the-developer-guest).

**SH1 second slice, 2026-12-21: the Developer guest clones and tests Laputa, Buildlib and usr.** The profile adds a
`make` 4.4.1 package and links the XSH core applets into `/usr/bin`. With installed tools only, the guest builds
the test-only trust fixture with its own nightly and cargo (no Docker), runs Laputa's `make test-pm` (416 passed), `test-system`
(465 passed, 4 failed), `test-xinit` (38 passed, 1 failed) and `test-linux` (54 passed), and Buildlib's XSH targets
(85 passed, 0 failed). The gaps are `bash`, `unzip` and `python3` (LAP-147), tests that assume a non-root user
(LAP-148). On 2026-12-22 the XSH pin, snapshot and target scripts that `make test-ci` ran with bash became XSH, and the guest runs `make ci-pins`; the remaining `bash` is the Asterinas backend's 17 scripts and the three tests that drive them, to be ported in four slices (LAP-147). usr's launcher now runs in the guest on the epsh pinned at the ish#112 merge. The measurements and gap list are in
[self-hosting](SELF-HOSTING.md#clone-and-test-laputa-buildlib-and-usr-in-the-developer-guest).

**Pins, confined kernel, one XSH program and offline build, 2026-12-25.** XSH is pinned at `93f6b993` and Buildlib at
release `ef0be031`. The package manager builds the x86_64 kernel with its tasks confined
([how](DEVELOPMENT.md#local-bootstrap)): 3,497 of 3,501 tasks ran confined, and four confined and four ordinary
builds from the same Kbuild cache gave one byte-identical package. Three alternating pairs took 214, 189 and 210 s
confined and 198, 187 and 214 s ordinary, on a host with a load of 38 to 95, so the added time (12 s between the
medians) is not separable from noise. The canonical profile's QEMU proof passes with that kernel. Confinement stays off
by default, because a build then needs a host with Landlock ABI 6 — decision:LAP-250/confinement.
`xshi` is a link to `xsh` in the seed, the package and the build root (XSH-639), which takes the canonical disk image
from 688,914,432 to 612,368,384 bytes. With the network off, the seed and the canonical image build from what
`make fetch` stored; a machine whose last fetch is older than its pins cannot build, and `make fetch-check` says so.
The drill did not cover testing XSH or staging a release.

**Owner steering, 2026-12-21 (P1): Firecracker restore density.** Restoring 4, 8, 16 and 32
guests at once from one barrier snapshot finishes the trust-journal preparation phase in about
75 to 90 ms per guest against 700 to 970 ms cold, with 290 MiB of Pss for 32 against 5087 MiB; the
largest size ran inside a 12 GiB bench leaf, so admission stopped nothing. The pin is Firecracker
v1.19.0, one binary with Buildlib's bench. QEMU stays for full-system tests, and Firecracker is
promoted per workload on end-to-end gains. Done 2026-12-21: the Asterinas bundle is rebuilt and
requalified at the new pin, and a persistent barrier store (`LAPUTA_FC_BARRIER_STORE`, opt-in) cuts
repeated restore-suite invocations to about 60% of their wall time and CPU, so it is recommended for
local loops and left off in CI. Open: run restores from a parallel launcher before taking a restore
makespan as a floor. Results and commands:
[Testing](TESTING.md#firecracker-pin-and-restore-density-2026-12-21),
[bundle](TESTING.md#asterinas-bundle-rebuilt-at-the-v1190-pin-2026-12-21) and
[persistent barriers](TESTING.md#persistent-barrier-snapshots-2026-12-21).

LAP-139 measures boot phases and can land at any point. Headless compositor
and Wayland conformance tests stay in Tinyland; Laputa adds no second headless
harness. Proofs need a world rebuild first: on 2026-12-19, 36
of the profile's 52 plan nodes were missing from the store at current keys,
and `.out/mirror` dated from November 14.

**Owner priority, 2026-12-16: integrated strategic workload.** Reuse R10 and existing native guest gates to qualify one isolated Laputa lifecycle with Forge-built, Crabc-linked XSH on Asterinas. Pin and prove exact component artifacts, no backend fallback, equivalent workload behavior, and rebuild/stage/confirm/rollback; measure cold and warm development-loop costs through Buildlib/Kache separately. Keep independent component checks and existing production approvals. This is an integration milestone, not a new OS feature campaign.

- active: LAP-51 desktop, Tracks C, D and F; Venus needs dma-buf and recovery qualification.
- Last integrated revision: `2c1a87600d9ce4a924f30156e4f39e72afa47bb5` (post-stabilization benchmark repair); the exact XSH `ae9c0c31f4c6bb02a31f8cc1cf58c8aaac578176` seed and warm-rebuild baseline are recorded in [Testing](TESTING.md#post-stabilization-seed-baseline-2026-12-04). The stabilization commits ran their owning gates, not a whole-integration suite. The earlier `300a59cd` zlib qualification likewise does not establish whole-integration green status.
- Parked: Ghostty's libxkbcommon and OpenGL qualification until Ghostty returns to scope; zlib-rs promotion until its missing ABI is resolved.
- Track F's Venus guest [presents dma-bufs](QEMU.md#venus-profile-experimental) since 2026-12-23, without `MESA_VK_WSI_DEBUG=sw`. Next slice: compare its frame times with the shared-memory path on a `/dev/dri`-capable host.
- Near-term desktop work includes the [Play direct PCM spike](../work/tickets/LAP-119.json), starting on Linux.
- aarch64 guest and macOS runs are deferred pending the appropriate environment and scope.
- Stabilization checkpoint (2026-12-04): consumer parity fails closed on reference failures (LAP-85); `need` waits for readiness (LAP-89); root control authorization ignores the test opt-in (LAP-80); the rescue guest decides through `system.rescue` (LAP-81); the lifecycle storm oracle runs against the root:`xinit-admin` control plane again and covers provider restarts, stops during backoff and shutdown in backoff (LAP-100); backups have a separate data scrub and corruption drill (LAP-106); Make reads the seed's XSH build constants and checks the mirror toolchain (LAP-83, self-hosting copy open); benchmark admission requires the intended XSH commit, and the benchmark container selects the seed proof runner explicitly. Open: LAP-104 needs a world rebuild at current package keys for its package proof.

## Charter

Installing on real hardware waits for the Workstation
[install gate](#install-gate). Preparing for it is in scope: drivers, firmware
packages and VM stand-ins for devices. External XSH repairs are outside the current scope.
Existing paused campaigns are not resumed. Linux performance qualification needs
quiet-host readiness checks before and after each accepted timing window.
Native aarch64 runtime qualification remains open; manual cross-build evidence
is bounded in [the font contract](FONT-STACK.md).

## Sequence

| ID | Campaign | Owned files | Prerequisites | Acceptance command |
|---|---|---|---|---|
| LAP-267–270 | [CMake elimination](#campaign-cmake-elimination) | PM recipes and native census | Pinned sources | `make test-system`, package proofs and cold builds on x86-64 and ARM64 |
| LAP-272–275 | [Closure order](#closure-order) | Profiles, PM build views, toolchain recipes and vendored generator output | LAP-264 image measurements | The checks in each ticket, and the Developer and Workstation size report |
| LAP-271 | [Mesa-free operation](#mesa-free-operation-and-xgpu) | Experimental Tinyland profile | Graphics dependency census | Installed guest with no Mesa and matched pixel and performance results |
| W1 (LAP-128, LAP-130) | Laputa Workstation | `installer/`, `system/efi.xsh`, `packages/baselayout/` | aarch64 installer proof (#105) | `make installer-qemu-test`, plus the state, upgrade, rollback and power-cut checks this lane adds |
| W2, W4 | Laputa Workstation | Tinyland upstream | none | `make test` in Tinyland, then a guest with two applications |
| W3 | Laputa Workstation | `packages/` browser recipe; its profile and guest proof | none | A guest proof this lane adds |
| LAP-51 F | Owned desktop | Tinyland upstream; `packages/mesa-venus/`, `system/`, `guest/` | Venus pilot; upstream Tinyland change first | `$XSH_HOST laputa.xsh -- test qemu-tinyland-venus`, plus recovery and measured comparison; the new dma-buf gate command is not yet defined. |
| LAP-51 C | Owned desktop | zlib-rs fork; `qualification/zlib-rs/`, `packages/zlib-rs/` | Resolve the missing ABI before promotion | `xsh qualification/zlib-rs/run.xsh -- ARCH` on x86_64 and aarch64; the current fork commit has passed on aarch64. |
| LAP-51 D | Owned desktop | Play upstream; shared provider recipes | Qualified shared font baseline | Differential and final-pixel gates in [native census](NATIVE-CENSUS.md#replacement-gates); exact command not yet defined. |
| R6, R1–R5, R7, R10 | Maintained VM | `system/`, `installer/`, `xinit/`, `pm/`, `tests/` | See track dependencies below | `xsh tests/integration/g2_lifecycle.xsh --xsh PATH/TO/xsh --bundle target/laputa/qemu-maintained/current`; see [QEMU](QEMU.md) for prerequisites and coverage. |

## Campaign: Owned desktop

### Goal and state

Build a Rust/XSH/Zig-owned desktop on Linux with maintained native media,
graphics and Linux exceptions. The owner started LAP-51 on 2026-11-22.
The active pilots are zlib-rs, Play text and Venus; none changes a production default.

### Decisions

The owner approved [shared Crabc within installed generations](rfc/LAP-51-c-free-userspace.md#track-e-share-crabc-within-each-installed-generation)
on 2026-12-28. Obtain reproducible, digest-pinned dynamic sysroots for both
Linux architectures. Qualify Tinyland and desktop XSH first, keep the recovery
path static and switch the loader and applications together. Measurements
track regressions. Musl remains in use while consumers qualify. Tinyland,
ntpd-rs and crabtables link the shared runtime. The kiosk, clock and firewall
proofs pass with them on x86-64. Desktop XSH follows; the seat and `doas`
services are XSH programs and link nothing.

Play's text uses one distribution library after the HarfRust and Skrifa/Swash
differential qualifies; Ghostty joins when back in scope. Keep
`libwayland-client.so.0` while Mesa's Wayland platform consumes it.

Qualify [direct PCM for Play](../work/tickets/LAP-119.json)
on Linux first with QEMU virtio-snd and the WAV audiodev output as the
independent oracle. Run the same device and PCM/control subset under
[Asterinas LC-51](https://github.com/laputa-systems/asterinas/blob/main/docs/roadmap.md#sequence)
next. Keep `alsa-utils-minimal` and `alsa-ucm-conf` optional and outside the
direct-audio profile. Add a mixer only when concurrent applications need one.

### Baseline

The Rust compositor with its native seat client, the XSH [seat service](SEAT.md), KBVM
and shared rust-fontconfig discovery are integrated. See [Tinyland](TINYLAND.md)
and [font stack](FONT-STACK.md). LAP-52 followed the shared native stack and Play
SRT/native-text work and preceded LAP-51. The x86_64 Venus pilot presents Play
through host RADV without software Vulkan; the control passes. Its shared-memory
WSI copies each frame on the CPU. Mesa needs a Vulkan 1.3 renderer instance to
avoid the virglrenderer 1.3.0 `vkQueueSubmit2` crash; retain this workaround
until another host driver establishes the contract. See [QEMU](QEMU.md).

The zlib 1.4 oracle reveals nine differences, none of them a crash;
zlib-rs also lacks `gzprintf` and `gzvprintf`. See the
[census](NATIVE-CENSUS.md#zlib-gate-evidence-zlib-rs) and [backlog](../work/tickets).

### Acceptance

The next Venus slice validates formats, modifiers and ownership, imports and
presents Play dma-buf frames, rejects malformed buffers without losing the
session, and falls back to `wl_shm` when unsupported. Then compare frame latency,
CPU, memory and host cost against the software path. Keyboard and compositor
recovery remain unqualified. Candidate replacement gates require differential
correctness, hostile-input failure parity, closure and readiness-qualified
performance as specified in [native census](NATIVE-CENSUS.md#replacement-gates).
Use Smithay 0.7's capability lists, import validation and recoverable buffer
creation failures as design references, without importing Smithay.

Venus import keeps Tinyland's invariant that scanout never references
client-writable memory: the guest presents through a separate 2D virtio-gpu
device (`system/qemu.xsh`), so first qualify cross-device dma-buf import into
the existing compositor-owned double buffers. A successful import does not
establish zero-copy presentation; evaluate GPU-assisted transfer or another
scanout design only afterwards. `poll()` on the dma-buf observes implicit
fences, while `DMA_BUF_IOCTL_SYNC` only maintains CPU cache coherency. Adopt
`linux-drm-syncobj-v1` only if the tested client and renderer need explicit
synchronization; its releases need not follow acquire or commit order. The
single-threaded compositor must never wait synchronously on a client fence.
The gate adds a delayed producer fence, rapid buffer replacement, client
disconnect with work outstanding, unsupported modifiers, and a second client
that keeps receiving service while the first is stalled; WLCS stays the
protocol oracle but does not cover these cases.

Track D's reference must match the candidate: HarfRust 0.16.1 targets
HarfBuzz 15.2.0 (2026-11-19), while the package ships 15.0.0 and Play's
recorded differential used 14.2.1, so upstream shaping corrections can read
as Rust regressions. Upgrade `packages/harfbuzz/` to 15.2.0 with the existing
`HB_MINI` reductions, revalidating the hardcoded `libharfbuzz.so.0.61500.0`
filename and CMake `VERSION` rather than only `ver` and the hash, then rerun
the differential. Its recorded run covers 10 of 16 shaping runs; the six
without covering fonts (including Devanagari, Thai and CJK) and the five
bitmap-strike color-emoji cases stay incomplete until covering fonts and a
comparable paint path exist. HarfBuzz's own suite run with
`HB_SHAPER_LIST=harfrust meson test -C build` is a host-side oracle; it shares
lineage with HarfRust, so keep external fixtures and the final-pixel gate.

### Needs environment

Use the Linux host and a quiet measurement window. aarch64 guest and macOS
execution are deferred; a second host driver is needed to assess the Vulkan
instance workaround.

### Execution boundary and non-goals

Ghostty, Chromium, FFmpeg and GPU-driver rewrites are out of scope. Retain
Linux and Mesa. Do not resume allocator work. Shared component changes
land upstream first. Hardware enablement is deferred.

### Reference

[LAP-51 design](rfc/LAP-51-c-free-userspace.md), [font stack](FONT-STACK.md),
[native census](NATIVE-CENSUS.md), and [ticket backlog](../work/tickets).

## Campaign: Laputa Workstation

### Workstation goal

One person's everyday computer: a terminal, a browser, media and fleet
development on Linux and musl, with XSH for configuration and automation.
Tinyland is the compositor, ALSA the audio interface, and the whole system is a
generation that can be rolled back. No systemd, D-Bus, X11, PulseAudio or
PipeWire.

Workstation is the Developer closure plus the desktop, built from the same
canonical generation. It is not a separate distribution.

### Workstation decisions

- **VM first.** A feature is ready for the install when a VM proves it, using a
  stand-in device where the real one is missing. Record what the stand-in
  cannot show.
- **Tinyland owns windows, input and focus.** XSH supplies configuration and
  policy, and takes no part in a frame or an input event. Add neither wlroots
  nor Smithay.
- **Touchpad code is ours.** libinput is a test oracle on recorded traces, not a
  runtime dependency.
- **Package the released browser.** [chromium-build](https://github.com/laputa-systems/chromium-build/releases)
  published a musl desktop Chromium, the workstation profile of Hydrogen. It is
  archived: the pinned release gets no updates, and Manganese replaces it. It brings
  no graphics stack: [Laputa's Mesa](BROWSER.md#pinned-release) is the only one.
  Never run the browser without its sandbox.
- **Audio starts with ALSA's own sharing.** Add an owned audio service only when
  a real application fails without one.
- **D-Bus-shaped needs get narrow adapters**, and only when an application in
  the campaign needs one.
- **Performance targets wait for measurements.** The proposals are 3 s from
  kernel entry to a usable desktop, 200 MiB idle without the browser, and 2 s to
  resume. None is a gate yet.
- **Off the critical path:** Crabc in place of musl, Asterinas on a laptop,
  removing all C, rewrites of Mesa or the browser, and laptops other than the
  reference one.

### Workstation stages

Stages run in parallel where their files are separate.

**Next milestone: one Workstation system.** One installed VM runs Tinyland in
desktop mode, Ghostty, the browser, the Developer closure and usr, and keeps its state
across upgrades. Build it in this order:

1. **Done 2026-12-23.** The [`qemu-workstation` profile](TINYLAND.md#workstation-desktop)
   composes the Developer closure, the desktop and the browser, and starts Tinyland
   in desktop mode. Installed on a disk, it keeps the user's files, a compiled
   program, the browser's stored data and the volume across an upgrade and a rollback. Later
   stages add to this profile instead of starting another.
2. **Done 2026-12-23.** One command [measures presentation](TINYLAND.md#measure-presentation)
   in that system: input-to-frame latency, frame times and compositor CPU while
   typing, scrolling, moving and resizing windows and switching workspaces. Run it
   before and after W6 adds a bar, animations or other decoration. Venus
   [presents dma-bufs](QEMU.md#venus-profile-experimental) without
   `MESA_VK_WSI_DEBUG=sw`, and the browser [composites on
   the GPU](BROWSER.md#profile-and-session).
3. **Done 2026-12-23.** The installer puts state on [XFS with reflinks](INSTALLER.md#state-filesystem),
   and a fresh installed system runs [usr's setup and checks](TINYLAND.md#set-up-usr-on-an-installed-system).
   The image carries [the commands usr uses](TINYLAND.md#use-the-interactive-tools), `ssh`
   among them.

**The browser is Hydrogen's desktop build.** Its bundle holds 21 shared libraries,
including ALSA; the PDF viewer and DevTools are built in. It has no file chooser and no
screen reader support yet. Keep Laputa's browser proof independent of the build that
supplies the binary.

| Stage | Work | VM proof |
|---|---|---|
| W1 Installed system | LAP-128, LAP-130, then LAP-126: persistent state, kernel upgrade, rollback, failure recovery | An installed disk keeps its state, boots a new kernel, rolls back, and still boots after an interrupted upgrade. A new generation starts once until it is confirmed, so an upgrade that dies before userspace falls back at the next reset; a panic and [most hangs](INSTALLER.md#reset-without-anyone-at-the-machine) cause that reset themselves |
| W1 Installed Developer system | `qemu-developer` through the same installer, with no graphical dependency | [`developer_guest.xsh --installed`](SELF-HOSTING.md#build-xsh-on-an-installed-developer-disk): the unprivileged user builds XSH on the installed disk, and a reboot, an upgrade and a rollback keep the checkout and build cache |
| W2 Windows | Tinyland: tiling, monocle, floating and fullscreen; nine workspaces; key bindings; a typed control socket. The kiosk mode stays for bctl | Headless layout and protocol tests, then two applications in a guest where closing one leaves the session running |
| W3 Browser | Package the released browser and add it to a profile | It renders, takes keyboard and pointer input, plays audio, and shows its sandbox active in a guest |
| W4 Touchpad | Two-finger scroll, tap, multi-finger click, palm and typing rejection, pinch, and swipes that follow the fingers | Recorded and synthetic touch traces give the expected events, compared with libinput |
| W5 Audio | Several applications at once, capture, volume keys, saved levels, hotplug | [`audio_guest.xsh`](AUDIO.md#proof): two players are mixed in the WAV that QEMU records; a USB audio device is added and removed |
| W6 Session | Autologin, lock, clipboard, launcher, status bar, screenshots, notifications, USB drives mounted and ejected safely | Each works in a guest, including pulling a virtual USB drive during a write. [`workstation_session.xsh`](TINYLAND.md#start-copy-capture-and-lock) covers clipboard, screenshots, launcher, status bar, notifications and lock, and [`workstation_drives.xsh`](TINYLAND.md#usb-drives) USB drives. Complete on x86_64 in guests; no physical drive or display was used |
| W7 Network | Wi-Fi with reconnection, wired and wireless changeover, Tailscale | Simulated radios (`mac80211_hwsim`) join, lose and rejoin an access point; boot never waits for the network. [`make wifi-workstation`](TINYLAND.md#wi-fi) covers all of it on x86_64, with [one lookup question left](#changeover-and-boot); Tailscale is open |
| W8 usr | `usr` provisions Laputa as it does Alpine | [`usr_guest.xsh`](TINYLAND.md#set-up-usr-on-an-installed-system): a fresh install runs usr's setup as uid 1000 and passes its own checks, and a second run changes nothing |
| W9 Boot | LAP-139 and LAP-141: measure the critical path, then shorten it | Before and after timings on a quiet host |
| W10 Hardware readiness | Suspend, battery, lid and backlight handling, full-disk encryption, a USB stick that boots, firmware for the reference laptop | S3 suspend and simulated power devices in QEMU; the installer boots from an emulated USB stick |

### Install gate

The first install on a real machine waits for all of these in one VM build:

1. The USB installer image boots through UEFI, installs, and reboots into the
   desktop with no manual step.
2. The system upgrades its kernel, rolls back, and recovers from an upgrade cut
   off by power loss. A new kernel that dies before userspace returns to the
   confirmed generation by itself (LAP-154). A rescue path works without the main
   system.
3. Terminal, browser, audio, clipboard, windows, touchpad replay, USB drives,
   simulated Wi-Fi and suspend pass in that build.
4. usr provisions it, and a session inside it builds and tests XSH.
5. Kernel drivers and firmware for the reference laptop are included, checked
   against its hardware list.
6. A soak runs the desktop, browser and suspend cycles for a day without a lost
   session.

What only the laptop can show stays open: touchpad feel, the real GPU, Wi-Fi
firmware, battery life, suspend, and heat. After that comes daily use, for 30
days in a row.

### Changeover and boot

`make wifi-workstation` proves both: new connections move to Wi-Fi when the cable is pulled and
back when it returns, and the desktop starts as soon without an adapter, a DHCP server or the access
point as with a cable. One thing is open:

- **Name lookups.** `dhcpc` keeps the resolver of a pulled cable in `/etc/resolv.conf`, before the
  one of Wi-Fi. musl asks all of them at once, but a program that asks them in order, as
  Chromium may, waits for the dead one first. The fix would be in `dhcpc`: withdraw the
  contribution when the carrier is lost.

### Execution closure

Run only what the Workstation needs, and remove the rest on evidence.
`make census-workstation` ([execution census](EXECUTION-CENSUS.md)) records what
the system executes and keeps resident, and fails on a program that
`qualification/execution-census/programs.json` does not list. It is not part of
the install gate and does not delay it.

Measured 2026-12-23 on a settled idle desktop with one terminal: 13 processes,
25 threads and about 140 MiB PSS, without the kernel. Ghostty holds 61 MiB of it.
With the browser open on an empty page: 25 processes, 119 threads and about 445 MiB,
of which Chromium's ten processes hold 315 MiB.

Wi-Fi, measured 2026-12-24 on a machine without an adapter: two more idle processes and
3.7 MiB more private memory (119.0 to 122.7 MiB; PSS 141.4 to 146.1 MiB). `when-link.xsh` holds
2.8 MiB of it and `wpa_supplicant` 0.8 MiB. The wired DHCP client holds 16.3 MiB.

With the seat and `doas` services in XSH and XTTY as the terminal, measured 2026-12-30: 15 processes, 38 threads and
113.2 MiB PSS. The seat service holds 7.2 MiB and the `doas` service 5.9 MiB.

Next: cover usr's setup and a system upgrade.
Rows marked `removal-candidate` are the queue. Each removal needs the owner's
approval and a census before and after.

### Workstation needs

The reference laptop is not chosen. W10 needs its model for drivers and
firmware; no other stage does.

## Campaign: XSH userspace

### XSH userspace goal

Owner direction, 2026-12-26: every userspace component that exists only for Laputa is written in XSH in this
repository, unless there is a demonstrated technical reason against it. Being security-sensitive is not such a reason.
The target for an ordinary desktop session is five families of native programs: Tinyland's compositor, Ghostty, the
browser, the Wi-Fi supplicant and Tailscale. Everything else runs in XSH. Families are not processes, and compilers and
tools that a person starts for development don't count.

### XSH userspace decisions

- **A port is done when the old program is gone.** The [execution census](EXECUTION-CENSUS.md) no longer lists it, and
  the package that shipped it is out of the profile's closure. An XSH wrapper around the old binary doesn't count.
- **Typed operations belong to XSH, policy belongs here.** XSH gains narrow kernel, socket, sound and Wayland operations,
  each with its own tests. Rules about owners, modes, sessions and permissions live in this repository.
- **Port what Laputa uses, not what the old program offers.** The device rules become typed XSH data; the mdev
  configuration language, its regular expressions and its commands are not ported.
- **The old program is the oracle.** Its pinned release and its adversarial tests decide equivalence until the port is
  accepted. Then the repository is archived, or the crate removed from Tinyland, and the pinned release stays for tests.
- **Nothing setuid runs XSH.** Privilege escalation becomes a small root service under `xinit` that identifies its caller
  from the kernel's socket credentials. It and the seat service each need an independent security review before the old
  program goes.
- **Memory is part of acceptance.** An XSH service held 2.8 to 16.3 MiB on 2026-12-24, where `mdevd` and `seatd` were small
  native programs. Each port records the idle desktop's PSS before and after. The idle total, 141 MiB on 2026-12-24, may
  reach 155 MiB over the whole campaign; a port that would pass that waits for a smaller XSH runtime.
- **The compositor stays in Rust,** and real-time audio moves last, only if measured underruns stay at zero.

### XSH userspace stages

| ID | Programs that go | Needs first | Proof beyond the census |
|---|---|---|---|
| U1 | `mdevd`, `mdevd-coldplug` (done) | nothing | Lost events, coldplug races, removal, hostile names and links, and a device plugged into the running guest |
| U2 | `amixer`, `aplay`, `alsactl` (done) | nothing | Volume keys, levels kept over a reboot, and the USB sound card scenario |
| U3 | `less` and `epsh` in the desktop session (done); `chrome_crashpad_handler` | removal of the Chromium package: its archived producer makes no release without Crashpad (LAP-202) | [`make terminal-workstation`](TINYLAND.md#terminal-and-pager); the browser proof |
| U4 | `seatd` (virtual x86-64) | [seat review and installed proof](reviews/workstation-seat.md) | Input and display revocation, handoff and broker recovery under the [seat contract](SEAT.md#who-may-ask) |
| U5 | `doas` (virtual x86-64) | [privilege review and installed proof](reviews/workstation-doas.md) | Refusals, lockout, terminal handling and cancellation under the [service contract](DOAS.md) |
| U6 | `tinyland-launcher`, `tinyland-bar`, `view`, `see` | typed Wayland client operations in XSH with shared-memory buffers, input and text; native image decoding through img | Graphical and behavioral parity, installed integration, startup time and memory against the pinned Rust programs, and retirement as specified below |
| U7 | `alsaloop` (done) | U2 | No underruns over the audio proof and under load |

The [U4 and U5 integration](https://github.com/laputa-systems/laputa/pull/286)
uses the same image and installed disk identified in the two reports above.
`make census-workstation` checked the wired DHCP lease and listed 39 programs.
Idle PSS was 115,243 KiB against a limit of 158,720 KiB. Neither incumbent was
installed. The separate privilege drill exercised the on-demand client.

At `82d2ededaad44a4d5e1b660f553d0ff239177dca` the installed seat check ran
`xsh qualification/execution-census/seat_drill.xsh -- target/laputa-installer-x86_64-manual/target.img`.
The old input and display handles returned `ENODEV` and `EINVAL`. The replacement
client acquired display control, then the broker and compositor restarted.
The drill took 23,270 ms. The reports describe the limits of these checks.
ARM64, physical device loss, audio, fonts and the [install gate](#install-gate)
retain their own qualification requirements.

### U6: graphical desktop clients

Write the launcher, bar, status and notification presentation, file manager,
picker and image viewer behavior and UI in XSH. Future settings and desktop
accessories, including network, volume, battery and screenshots, use the same
XSH client foundation. Keep the compositor native and the audio work in U2
and U7. Image decoding and codecs remain native: expose img's display
operations to XSH rather than reimplementing them. Keep application policy and
integration here; put reusable typed Wayland and image operations in their
owning producers. Tinyland's typed `tinyland.xsh.tlr` drives and observes a
remote session for tests; it is not a Wayland client library.

Start with the launcher: provide the smallest shared typed Wayland operations
needed to connect, present shared-memory pixels, handle keyboard and pointer
input and release resources. Extend the existing
[`remote-workstation`](TINYLAND.md#remote-launcher-check) scenario to run the
XSH launcher against the pinned Rust launcher: verify rendered pixels,
filtering, click and keyboard launch, Escape, focus loss, lock and socket
cleanup, with independent launch receipts. Then run the installed guest
session checks and compare startup time and idle PSS on equivalent images and
the same workload. This first slice does not retire the Rust launcher until its
full installed behavior and census gates pass.

For each replacement, retain the pinned Rust program as the oracle until its
installed guest checks and adversarial cases pass. The bar must preserve
workspace and title, network, volume, battery and clock updates, notification
replacement and expiry, lock and fullscreen visibility, and idle wakeups.
For Files and `see`, verify navigation, mounted-volume removal, safe file
operations, image opening and dispatch to Player, thumbnails and viewer
controls. Preserve img's supported formats, orientation, color handling and
resource bounds. For all picker modes, verify selection and cancellation,
including non-UTF-8 names: success returns absolute path bytes terminated by
NUL, cancellation returns empty output, and callers discard errors or partial
records and recheck paths when opening. Exercise open, save, upload and cancel
through the browser adapter. Preserve opt-in automount.

Compare pixels, input and observable results with the pinned programs, and
measure startup and memory under the same conditions. Run the existing remote
and installed checks against the replacement, extending file and picker coverage
to include cleanup and failure cases; retain physical display and device gates separately.
Only after each replacement passes, remove its old runtime binary and package
from the profile closure, verify the [execution census](EXECUTION-CENSUS.md)
and installed image, and retire the corresponding upstream crate or executable
when no supported consumer needs it. A wrapper around the old program is not a
port. The native image and codec dependencies remain accounted for in the
[native census](NATIVE-CENSUS.md).

### Other installed software

Tracked here so that it isn't lost; none of it is started, and each needs its own case first: `ntpd-rs`, `gzip`, `jaq`,
`make`, `tmux`, `gh`, `fz`, `pkgconf`, `m4`, `flex`, `bison`, `git`, `e2fsprogs` and `xfsprogs`. The storage
tools need the strictest correctness proof, and `git` is the largest.

## Closure order

Five closures answer different questions. Measure each on its own; removing a
dependency from one says nothing about the others.

| Closure | Question | Where it is tracked |
| --- | --- | --- |
| Runtime | What does the installed system need to run? | Profiles, [execution census](EXECUTION-CENSUS.md) |
| Construction | What does a build of it execute? | PM graph, [native census](NATIVE-CENSUS.md#build-dependencies) |
| Bootstrap | What built those tools? | [LLVM boundary L3](#llvm-independence), producer pins |
| Maintenance | What does the next upstream version need? | [LAP-274](../work/tickets/LAP-274.json) |
| Qualification | What independent tools show that it is correct? | [Oracle disk](SELF-HOSTING.md), isolated references |

Keep GNU tools, LLVM and musl in the qualification closure after production
stops using them. It is isolated, and no profile installs it.

**The Developer profile holds what a person runs.** Recipe tools belong in the
recipe's build root. The target is Base plus Git, Buildlib, one Rust toolchain,
one C toolchain and its headers. Every other tool needs an exit:

| Tool | Leaves when |
| --- | --- |
| Gluon, pkgconf, m4, Flex, Bison | [LAP-272](../work/tickets/LAP-272.json): recipes already declare them |
| GNU Make | The repositories' Makefile entry points are gone; no package uses it |
| jaq, gzip, epsh | XSH covers their remaining callers |
| rustc and Cargo | Forge and Freight qualify (LLVM boundary L2) |
| Clang, LLD and musl | The C compiler decision under L3, XLD and Crabc |

Measured at `b9e94903` from x86-64 package payloads, without the kernel: the
Developer closure is about 1,513 MB unpacked. Rust is 790 MB, LLVM 480 MB and
CMake 102 MB. Every other recipe tool together is about 8 MB. Removing small
generators makes the system simpler but hardly smaller; only the toolchains
move the image size. The Workstation includes this closure, so steps 1 and 2
also serve the [Golden Path](#golden-path--laputa-installation--bring-up).

1. [LAP-272](../work/tickets/LAP-272.json) takes recipe tools out of the
   profile and the ambient `/usr` out of native builds. It needs no replacement
   software, and it exposes undeclared inputs before later steps rely on the graph.
2. [LAP-273](../work/tickets/LAP-273.json) builds with one Rust distribution
   instead of two and drops its unused files.
3. [CMake](#campaign-cmake-elimination) and the LLVM and Mesa boundaries
   continue as planned. Extend the census to the producers of every imported
   binary: a build that never runs LLVM can still install LLVM's output.
4. [LAP-274](../work/tickets/LAP-274.json) makes regeneration reproducible,
   Linux first. Do not port Mesa's generators before LAP-271 decides its future.
5. [LAP-275](../work/tickets/LAP-275.json) moves pkg-config metadata into Gluon and PM.
6. Rust without LLVM (L2), then the full bootstrap (L3). Inventory the C and C++
   that remains after the steps above before choosing a compiler for it.

None of this goes ahead of LAP-264. Steps 1 and 2 may run beside it because they
shrink its images; take their measurements with the installer lane.

**No new work:** Docker, Alpine, musl, Tailscale, ext4, desktop libraries and the
container path already have owners. CPU microcode and device firmware stay as
pinned vendor inputs, outside the source-built claim. A native debugger waits for
a question that `perf` and the XSH system call tracer cannot answer.

## Campaign: cmake-elimination

The release criterion is a cold build of Laputa on both Linux musl architectures with
**zero CMake executions**. Count host tools, target libraries, Cargo build scripts,
generated configuration, bootstrap seeds and the producers of imported archives.
An SDK can ship discovery metadata to external consumers. Producing that data must
require neither a CMake executable nor a graph previously generated by one.

- **M0** — [LAP-267](../work/tickets/LAP-267.json) tracks the [native census](NATIVE-CENSUS.md).
  Compare dependency identities on both targets. Keep declared paths, tool presence
  and observed executions separate. A missing trace leaves the corresponding gate open.
- **M1** — [LAP-268](../work/tickets/LAP-268.json) starts with Vulkan-Headers, zlib,
  utf8proc, Expat and libpng. XSH installs source data and configures the pinned sources.
  Use Buildlib for native compilation, archiving and linking.
- **M2** — [LAP-269](../work/tickets/LAP-269.json) covers FreeType, HarfBuzz, libevent,
  Vulkan-Loader and the launcher’s img codec builds. Use Gluon for compatible upstream
  Meson projects. Exercise the resulting libraries in Tinyland, Mesa, XTTY and Play.
- **M3** — [LAP-270](../work/tickets/LAP-270.json) removes LLVM consumers in the order
  given under [LLVM independence](#llvm-independence). The pinned prebuilt producer
  stays as the transition. Port a part of LLVM's build to Buildlib only for a product
  that still has a named consumer, and qualify host TableGen, generated headers, target
  configuration and archive order against an isolated upstream build.
- **M4** — The package, the bootstrap stop line and the census allowance are gone, and
  a test fails when a recipe needs CMake. Retire the upstream producer only after
  the fleet shows zero consumers and preserves recovery artifacts.

For each conversion, compare installed paths and modes, configured headers, features,
symbol versions, SONAMEs, hardening and optimization. Run package and functional proofs,
change an input to exercise incremental rebuilding, then reproduce from an empty store
with confined processes and no network. Neither a cache hit nor a prebuilt toolchain
proves its own source build. Keep upstream implementations intact and avoid introducing
another interpreter or build engine.

### LLVM independence

Measure these boundaries separately against the exact generation and producer pins.

| Boundary | Required evidence |
| --- | --- |
| L0 · Runtime tools | The ordinary Server and Desktop images contain no LLVM toolchain. Account separately for the optional development tools. |
| L1 · Runtime code | Package provenance, link maps and binary inspection rule out embedded LLVM, including Mesa software rendering and JIT code. Exercise the desktop and recovery paths without loading a fallback. |
| L2 · Rust | Forge builds the compiler, host tools, build scripts, procedural macros, standard library and target units with no LLVM backend installed. Verify the compiler, Crabc runtime, linker and utilities actually used. A fallback flag alone cannot prove this. |
| L3 · Bootstrap | Rebuild and self-host the entire system with LLVM physically absent. Account for Clang, LLD, archive and object tools, compiler runtimes, native C/C++ and Zig inputs, kernel, EFI and the initial seed. |

Remove consumers before rebuilding products. The package graph on 2027-01-02
(`census.xsh -- dependencies llvm-toolchain`, see the [native census](NATIVE-CENSUS.md#build-dependencies))
shows what each product is for:

| Order | LLVM product | Consumers | How the dependency ends |
| --- | --- | --- | --- |
| 1 | Libraries and `llvm-config` (development archive) | `mesa` alone, for llvmpipe and lavapipe | Play on the host's Vulkan device or through a CPU path, then build Mesa without LLVM. [LAP-271](../work/tickets/LAP-271.json) owns the applications. |
| 2 | `clang` and `lld` for target code | The remaining C recipes, the kernel, the EFI stub, musl and `gnu-stubs` | Each recipe leaves with its package, or moves to another qualified compiler. |
| 3 | `llvm-ar`, `llvm-nm`, `llvm-objcopy`, `llvm-strip` and related tools | The package manager's strip step, the kernel build and C recipes | An owned object tool, when one covers the formats and flags in use. |
| 4 | The code generator inside `rustc` | Every Rust package | Boundary L2 above: a compiler built without the LLVM backend. |

Only the first row needs LLVM's libraries, so a port of LLVM's own CMake build would
serve one recipe. Start L1 with it. The [Mesa measurements](NATIVE-CENSUS.md)
cover whole libraries and partial code attribution. Measure the replacement in an
installed generation before claiming savings. Inventory remaining native sources
before choosing any new compiler.

### Mesa-free operation and xgpu

[LAP-271](../work/tickets/LAP-271.json) starts a bounded investigation for the
Laputa desktop. Keep the current Workstation qualified while testing an independent
CPU-rendered baseline. The scope of [LAP-51](rfc/LAP-51-c-free-userspace.md) remains
unchanged. Use existing applications and Tinyland’s presentation path first.

| Stage | Evidence for advancement |
| --- | --- |
| M0 | Trace package, link and runtime dependencies for every graphics consumer, including late loading and software fallbacks. Identify the APIs each application needs and separate guest from host rendering. |
| M1 | Boot an installed Mesa-free guest. Compare Tinyland DRM scanout and damaged regions, XTTY text, view and img pixels with the qualified desktop. Exercise resizing, device loss and recovery. |
| M2 | Play presents decoded buffers without Mesa. Verify playback, audio sync, seeking and recovery. |
| M3 | For workloads that need acceleration, qualify a narrow Rust Venus guest path with explicit resource lifetimes, synchronization and Wayland presentation. Record the host renderer separately. |
| M4 | Qualify Manganese on installed images, including required web graphics, compatibility and fallback behavior. Retain independent browser references. |
| M5 | Qualify one physical GPU family at a time. Evaluate AGX first with the Mac project. Hardware acceptance requires device evidence. |

Every stage needs a composed-system dependency census, a negative check for silent
Mesa loading, pixel comparisons and frame-time, CPU and memory measurements.
Venus and Aurora built with LLVM disabled still count as Mesa. Use Forge, Buildlib
and Crabc for new Rust components, with actual build and runtime provenance. Keep
`xgpu` as a working name until an application demonstrates a shared interface.
The trial covers the named consumers and grants no authority for a hardware rewrite,
new repository or production switch.

## Campaign: Maintained VM

### Goal and state

Make Laputa a small, reproducible, XSH-managed operating system that can remain
useful unattended: a VM should survive service crashes, network loss, interrupted
updates, and virtual-disk damage, with an inspectable recovery path.

After the native userland package integration is qualified, the next step change is the [remotely maintainable VM](#g2-the-remotely-maintainable-vm):
install, administer, update, recover, and eventually rebuild Laputa through XSH.
SSH is the control path connecting those workflows, not an isolated additional
command. Installed-generation activation is the centerpiece that turns composed
images into an operating system that can be maintained in place.

The next investment is lifecycle correctness, not a larger command catalog.
Preserve the existing PM, typed profiles, xinit, and XSH boundaries rather than
introducing a second package manager, service manager, or deployment framework.

### Decisions: make complexity unnecessary

Laputa is the operational proving ground for XSH, not merely a collection of
Rust replacements. XSH aims to make systems work as immediate as shell scripting
while keeping behavior explicit and checkable. The useful measure is how many
independent assumptions and intermediate protocols a workflow no longer needs,
not how many commands or codecs are present.

Follow [XSH's design principles](https://github.com/laputa-systems/xsh/blob/master/docs/DESIGN.md):
a small specified language core; a minimal trustworthy systems substrate; an
expansive userspace built predominantly in XSH. Laputa supplies demanding real
consumers for those boundaries. Keep service, network, build and activation
policy in ordinary XSH; improve reusable host operations when a consumer exposes
a gap. Do not move whole commands into Rust merely to call the result native.
Established external protocol/storage engines remain appropriate where they
reduce risk rather than duplicate machinery.

Prefer architectural subtraction without removing useful capability: one owner
per invariant, typed data/OS observations instead of render-and-reparse paths,
shared libraries instead of command-specific runtime features, and fewer hidden
conversions or mandatory intermediate representations. Preserve independent
verifier and trust-boundary checks; shared definitions do not replace them.
Every substantial slice
should identify its consumer, what machinery disappears, the boundary that
changes, its failure proof and its dependency/runtime cost. This is a design
filter, not a mandate for another framework or repository-wide rewrite.

Conceptual coherence and expressive coverage do not establish implementation
economy or operational trust. Checked effects are not OS authority enforcement;
path validation is not filesystem confinement; atomic publication is not crash
durability; formal semantics are not native-adapter conformance. Require the
corresponding host/guest evidence and state its limits. Keep the language core
and substrate increasingly predictable while userspace grows above them.

Maintain shared native components in their independent upstream repositories.
Tinyland owns the compositor and shared wire protocol. Land shared changes upstream,
then update checksum-pinned recipe inputs and qualify the installed artifacts.
Keep distribution policy, package proofs, and guest integration here. Do not
restore vendored implementation trees or consumer-only patches. XSH remains
the separate substrate and toolchain boundary.

The most direct feedback loop is to build XSH inside Laputa, use it to produce a
successor system, and reduce discovered failures to ordinary regression tests.
R10 connects the existing bounded self-hosting workflow to normal activation;
R1/R2/R4/R5/R6 remain the operational consumers that give its abstractions
purpose. Keep one XSH-owned path for planning, rebuilding, staging, confirming,
and rolling back. Fold duplicated shell or Python control flow, receipt parsing,
and state transitions into that path as parity is proved. Keep a separate helper
only at a real boundary such as bootstrap acquisition, QEMU/KVM, or a filesystem
operation XSH cannot safely perform yet. For each slice, name what goes away and
verify that isolation, signed receipts, locks, and rollback still hold. Do not add
a second orchestrator or move a whole policy command into a native helper. No new language feature is justified solely by this roadmap, and no
paused XSH campaign is resumed by it.

### Execution boundary and non-goals

This document owns direction, sequencing, and acceptance milestones.
[work/tickets](../work/tickets) owns bounded defects and follow-ups; the topic documents linked
below own current behavior. A roadmap entry is planned work, not a claim of
implementation or permission to launch every workstream. Before implementation,
recheck the source, choose a bounded slice, and record its acceptance evidence in
the owning topic or campaign. Do not duplicate the TODO queue here.

The original planning baseline was reread after the documentation refactor at
`44572a718e3067e9d03e6646036e67f04c4ac5b2` on 2026-10-25. The systems-foundation
follow-up used Laputa `85c175515312` and XSH `9d893e0075d2`. The remote-lifecycle
planning update incorporates the in-tree direction and the subsequently recorded
DHCP/syslog, signed-snapshot, and self-hosting work. None of these documentation
reviews reran build or guest proofs. Historical defects are not automatically
current defects; the owning topic documents and exact-artifact evidence decide
what remains. G2's integrated scenario passes for the recorded Linux x86_64/KVM
scope; the gaps listed with its status stay planned, not passed.

**Supported direction:** Linux guests under QEMU on aarch64 and x86_64, plus the
pinned x86_64 Asterinas/Firecracker backend. Linux aarch64 guest qualification
is deferred pending a macOS aarch64 host via Docker; Linux x86_64 remains the
active proof target. Keep the existing graphical VM
reference working while developing the headless operational path. A feature
proved on Linux is not automatically proved on Asterinas or another architecture.
Native build hosts are test infrastructure, not a bare-metal Laputa target.
A macOS administration client is a separate host-side qualification, not evidence
that the Linux aarch64 guest or the G0 XSH candidate has been qualified there.

**Real hardware is out of scope for this campaign.** The
[Workstation campaign](#campaign-laputa-workstation) owns it, behind its install
gate. Here, do not add physical-device enablement,
Wi-Fi or Bluetooth integration, firmware collections, physical GPU/audio/storage
qualification, laptop power management, `zzz` integration, physical suspend or
hibernation, bare-metal installers, or physical firmware/Secure Boot/TPM work.
Existing packages and hardware-related TODO entries do not authorize that work;
in particular, LAP-15 and the hardware/wireless portion of LAP-16 are deferred.
No hardware enablement is a prerequisite for this roadmap.

VM pause/resume, guest clock discontinuities, virtual NIC link changes,
virtio-device behavior, guest reboot, and disposable virtual-disk failure tests
remain in scope. Recovery and rollback may use the existing direct-kernel VM
launch paths; they do not require an EFI loader or a new bootloader campaign.
Keep D-Bus, systemd, logind/elogind, and polkit out of this direction. Runtime
identity, supervision, and remote administration use the existing XSH/Laputa
owners, not a new message bus or resident fleet-management service.

### Baseline: foundations are not missing

| Area | Existing foundation | Remaining boundary |
|---|---|---|
| Native userland | Tinyland has pinned upstream package inputs. The [seat](SEAT.md) and [doas](DOAS.md) candidates use XSH. ntpd-rs remains in-tree. | Qualify the exact packaged chain, normal boot ownership, and regression coverage. See [tinyland](TINYLAND.md). |
| Packages and images | Typed plans, immutable artifacts, runtime-only generations, atomic publication of host-side system bundles | Installed-system activation, boot success, rollback, and state ownership are not the same as composing a generation. See [PM](PM.md) and [core infrastructure](CORE-INFRASTRUCTURE.md). |
| Services | xinit scanning, readiness, restart backoff, control, and rotating stdout/stderr | Keep normal boot, tested recovery, and supervisor ownership aligned. See [init](../xinit/docs/INIT.md) and [supervision](../xinit/docs/SUPERVISION.md). |
| Remote administration | Packaged OxiSH login server (ssh-build `oxish` archive) and an installer/SSH proof | Typed XSH remote execution, persistent identity, first-boot provisioning, and one inspect/stage/recover workflow remain the next integration milestone. |
| Storage | Native image/installer filesystem tools | Installer `mkfs.ext4` is journal-less and `fsck.ext4` does not repair. See [installer](INSTALLER.md). |
| Networking and logging | XSH records supervised DHCPv4 and syslog (XSH-53/54) as implemented; Laputa has network policy, xinit, OxiSH, Tailscale, and firewall (`crabtables`/`nfcrt`) foundations | Adopt matching XSH products, roll out the services, and qualify leases/resolver ownership, time, and persistent logs in the installed image. See [XSH roadmap](https://github.com/laputa-systems/xsh/blob/master/docs/ROADMAP%2Emd). |
| Trust | Signed repository snapshots with mandatory durable acceptance, guest HTTP/reboot proof, signed certificate releases and intermediate distrust in XSH and Tailscale | Provision production repository keys through image/first boot; upstream prebuilt uv lacks intermediate distrust. See [PM](PM.md#snapshot-authentication) and [certificate trust](CERTIFICATE-TRUST.md). |
| Self-hosting | An installed Developer or Workstation disk builds, activates, confirms and rolls back its own successor (Linux x86_64, QEMU) | Shrink the declared bootstrap inputs and qualify a second target without overstating bootstrap closure or production admission. See [self-hosting](SELF-HOSTING.md). |
| Verification | Package tests, installer/SSH and graphical QEMU proofs, pinned Asterinas guest tests | Existing smoke proofs do not establish long-lived operation, recovery, or platform parity. See [testing](TESTING.md), [QEMU](QEMU.md), and [Asterinas](ASTERINAS.md). |

The baseline is deliberately narrow. A package name, successful `--version`,
content-addressed artifact, or boot marker is not evidence that the corresponding
operational capability is complete. XSH-53/54 are outside the frozen XSH G0
candidate; selecting newer services requires matching binaries/core scripts and
renewed consumer qualification, not borrowing the older candidate's results.

### Track dependencies

P0 means required before trusting a long-lived installed VM; P1 strengthens the
operational and self-hosting foundation; P2 is optional expansion. Priority is not
execution order: service ownership and focused tests unblock several P0 tracks.
Track IDs remain stable for existing TODO and topic references. Their numeric
order is not the execution sequence below.

| Track | Priority | Outcome |
|---|---|---|
| R1 | P1, foundation | One supervised boot service graph with honest readiness and failure behavior |
| R2 | P0 | Roll out persistent VM networking/syslog and qualify disciplined time |
| R3 | P0 | Repairable virtual disks and an independent rescue path |
| R4 | P0 | Operationalize authenticated repository/trust delivery with explicit freshness policy |
| R5 | P0, centerpiece | Installed-system generation activation and bounded rollback |
| R6 | P1, start alongside R1/R2 | SSH-native administration and first-boot identity for a safe long-lived VM profile |
| R7 | P1 | Persistent diagnostics and proved restore; schedule backups/maintenance afterward |
| R8 | P2, deferred expansion | A qualified opt-in Linux OCI execution profile, after the operational baseline |
| R9 | P2, consumer-driven | Selective existing tools, not additional ports or catalog growth for its own sake |
| R10 | P1, later routine workflow | An installed system builds and activates its own successor |
| R11 | Deferred to the end | Typed on-demand activation and per-user agents in xinit |
| R12 | Moved 2026-12-22 | [Laputa Workstation](#campaign-laputa-workstation), which runs alongside these tracks |

The owner-selected work order is:

1. Establish typed remote XSH administration and first-boot provisioning (R6),
   using the qualified xinit graph (R1) rather than a second control plane.
2. Roll out existing DHCPv4/syslog and integrate time discipline (R2/R7). Bring
   up a reachable VM without requiring the whole update system first.
3. Join authenticated admission (R4), an independent rescue route (R3), and
   reboot-based generation activation/fallback (R5).
4. Prove persistent diagnostics and a manual restore to a blank disk (R7),
   then automate backups and maintenance. Diagnostic capture starts earlier;
   the final restore test must not be postponed behind a scheduler.
5. Keep the installed successor drill (R10) passing, and shrink its declared
   bootstrap inputs.
6. Only after G2 and G4: typed activation (R11).

Bounded slices can overlap. Design R4 alongside R2's clock-bootstrap policy;
R5 depends on R3's rescue path and R4's authenticated inputs. R10 can continue
independently, but must not delay a useful remote/operational baseline or be
presented as a substitute for production trust, state ownership, and fallback.
Defer broad OCI work, additional utility ports,
and firmware-boot work unless a concrete G2 workflow requires them. R11
is last; it starts only after G2 and G4 pass.

Run disjoint kernel development and witness work in parallel. One coordinator
owns shared kernel interfaces, integration and pin movement. Serialize pin
changes and reserve quiet hosts for qualification. G2 retains first claim
on host capacity. The
qualified surface and known limits are in [Asterinas](ASTERINAS.md); the
remaining compatibility obligations are LAP-54 and LAP-55. In order:

1. **Accepted:** harness and tooling build the kernel crate's own unit tests on this host,
   make the cargo-input stamp independent of absolute paths, fetch the kernel
   without `git submodule`, and power the guest off so acceptance no longer
   trusts the completion marker alone.
2. **Accepted:** the nine Asterinas-only native failures (btop, chrt, cp,
   cpio, dd, date) pass on kernel `d4c2e3877`. Linux-paired regressions cover
   clock ticks, clock resolution, scheduler policy and execution, file-copy
   behavior, and sparse-file accounting. The other A2 clock obligations remain
   open.
3. One ICMP error slice: ICMP receive, `IP_RECVERR`, and asynchronous socket
   errors, which together serve the Asterinas-only `tracepath` and
   `traceroute` cases, EHOSTUNREACH for the unresolved-neighbor queue, and the
   matching A3/A5 debt. **Integrated and published.** The
   slice is rebased onto the LAP-54 monotonic slew at `dc4b3fffd` (44 commits
   on `434e2d626`; the rebase had no conflicts and the diff from the former
   candidate `2252e24b6` is exactly the slew change), now the fork's `main`. It
   includes the limited-broadcast DHCP fix (stop addressing those packets to a
   gateway after route selection) and the paired wildcard-bind UDP test.
   `676c828a0`, which only keeps unlisted and unrun echo and IPv6 UDP sources,
   is not part of it. Laputa's lock and gitlink name `dc4b3fffd`, and the XSH
   pin is unchanged. `qualify.sh all --backend both` on that kernel passed
   baseline, device, clock ABI, network-state (16 cases) and network (10
   cases), and failed only on the two recorded issues: the Linux-only clock
   `pause` case, and `carrier` in recovery rounds 1 and 4 of 10, whose only
   transcript difference was the `dhcpc` status-3 traceback on Asterinas.
   Quiet-host A0 accounting over the 125 A0 modules kept every original pass:
   1,326 passed, 25 failed (all already in A0's failed set), 49 skipped, no
   module interrupted or unstarted. Three interleaved resource pairs against
   the `434e2d626` kernel on a ready host put the candidate's median CPU at
   +0.08 s for boot (6.70 s against 6.62 s, inside the baseline's 0.18 s
   spread) and −0.21 s for numeric (13.92 s against 14.13 s); the kernel grew
   from 154.3 MB to 160.2 MB and the root image is unchanged.
   `qualify.sh published-inputs` passes. The `carrier` traceback was XSH's:
   a shutdown abort that reached `dhcpc` inside a net wait surfaced as a
   status-3 script failure. XSH `16a886d00` lets it cross the wait as an
   abort, and with XSH `d520fbcc5` on kernel `57aec8665`, `qualify.sh all
   --backend both` passed every cohort and all ten recovery rounds.
4. Linux page-fault cost and `MAP_POPULATE` are active performance work after
   compatibility. Any improvement needs at least five interleaved baseline
   and candidate runs, completed-work checks, and successful readiness checks.

The native slice passed `qualify.sh all --backend both`, including ten recovery
rounds, at Laputa `819896e` and kernel `d4c2e3877`. All nine exact native cases
also passed on that final kernel. Later build-job and kache plumbing preserves
the qualified kernel product.

Quiet-host accounting retained all 1,281 original A0 passes: 1,323 cases passed,
25 failed, 49 were skipped, and 13,858 of 15,255 discovered cases were
unexecuted. All 125 selected modules completed; a fail-dominant scan found no
original pass failed, and every observed failure was already in A0's failed
set. This establishes preservation of that pass set, not a full native-suite
pass. The kernel fork's `main` is published at `d4c2e3877`; the fresh
published-inputs check fetched that kernel and XSH `73f8be2a4` and matched the
lock and gitlink.

Each subsequent slice passes `qualify.sh all --backend both` and loses no A0 pass
in a quiet-host accounting run.

### G2: The remotely maintainable VM

**Status: steps 1-6 pass on Linux x86_64/KVM under the no-root model for one
prebuilt `qemu-maintained` generation.** `tests/integration/g2_lifecycle.xsh`
provisions a unique host key and key-only credentials on a fresh state disk,
installs A and boots the independent rescue root, inspects services, lease,
resolver and diagnostics over verified native SSH, restarts supervised services
as the non-root operator through xinit's `xinit-admin` control plane, and
survives a link loss, stages B while chaining the existing recovery and SSH
disconnect drills, falls back to A after two bounded B startup failures with
identity and state preserved, health-confirms and commits a repaired C, reads
its boot history across a reboot, and restores C's state onto a blank disk
through the R7 drill before verifying the restored host key,
operator-readable identity files, staged home sentinel, committed generation
and boot history over the same verified SSH path. No UID 0 administrator is
provisioned; the restored `/etc/shadow` is compared as image bytes on the host,
not read as root, and the booted guest asserts it is mode `0600` owned by
`root`. Open: natural T1/T2 lease renewal, physical power loss, Linux
aarch64, Asterinas, a macOS client, signed release authenticity, and clean
PID 1 poweroff, which the no-root shutdown path does not exercise.

This is the organizing product milestone, not a new manager,
new test framework, or a claim that every R1-R7 capability has shipped. The unit
of delivery is one installed VM that can be maintained through its full lifecycle.
Reuse the current image builder, PM receipts, xinit, launcher, and guest harness.

The integrated acceptance scenario is:

1. Install a fresh headless VM from trusted inputs. Provision its unique host
   identity and operator access without shared default credentials. Keep secrets
   out of public images and provide an independent local rescue path.
2. Connect from a separate administration machine through XSH's verified SSH
   path. Inspect the running generation, services, lease/resolver state, clock
   status, and redacted diagnostics. Exercise lease renewal, daemon restart,
   and temporary network loss without inventing success from process liveness.
3. Build or fetch authenticated generation B while A remains usable. Verify and
   durably stage the exact kernel/root/configuration bundle, retain A, and record
   a queryable pending operation. Disconnect during a mutation: reconnect and
   inspect its outcome, never blindly replay it.
4. Reboot into B and inject a startup failure. The existing host launcher must
   select an admissible known-good A after bounded failed attempts without
   losing mutable state. A guest that never boots cannot perform its own fallback.
5. Stage a repaired candidate, boot it, verify its running receipt and declared
   local/service health, and only then commit it. Inspect the failure and
   activation history across reboots; Internet reachability alone is not health.
6. Restore the selected mutable state onto a blank virtual disk using backup
   plus trusted artifacts, without relying on the original VM. Boot and verify
   the restored system and its explicit identity/trust policy.

Keep configuration, secrets, application data, machine identity, and persistent
trust/revocation floors outside ordinary binary-generation rollback. Migrations
that prevent fallback must be declared before activation. Restoring the same
machine and cloning a new one have different host-key/identity requirements.

The first integrated result may be Linux x86_64. Qualify the administration host,
guest architecture, and backend independently; record macOS-client, Linux
aarch64, and Asterinas gaps explicitly. Passing this scenario establishes only
its stated scope, not arbitrary power-loss durability, all hardware, or a fully
self-hosted world. Detailed state machines remain with the existing topic owners.

### R1: Make xinit the service lifecycle owner

Use one long-lived scanner for the selected boot graph, launched and supervised
by PID 1. Keep early mounts and host-independent setup in boot hooks; move
persistent daemons out of bespoke foreground/background boot scripts. Keep the
inittab engine and service scanner's distinct responsibilities documented rather
than merging them solely for code reuse.

Audit `packages/baselayout/files/rootfs/etc/inittab`, the installer's generated
inittab, profile boot hooks, and installed service modules together. Preserve
completed ownership fixes and make the normal startup path the failure-test
path. Prevent duplicate instances and conflicting scanner ownership when paths
converge. Scripted recovery alone is not proof that installed supervision owns
and performs the same recovery.

Preserve strict service normalization and graph validation already covered by
xinit's tests. Recheck readiness separately from process liveness: a named
facility without a provider must not masquerade as a satisfied critical
dependency. Keep local network configuration distinct from Internet reachability;
do not block rescue/login forever waiting for external services. Longruns must
remain foreground processes. Do not add blanket dependency restart cascades.

Give service configuration one authoritative typed model, with shape validation,
semantic checks and execution preconditions kept distinct. Reuse existing
redacted inspection and read-only planning. Executable service modules remain
trusted code, not inert data. A codec migration must not create a second service
schema, and SSH inspection must call the same local service owner.

**Acceptance:** a real VM boots the selected graph once; killing a daemon
exercises backoff and recovery; killing/restarting the scanner has a defined
cleanup/recovery path without duplicate children; malformed config and failed
readiness produce explicit status. Reboot stops owned services before filesystem
shutdown. Existing xinit proofs and the graphical reference remain valid.

**Status: lifecycle contract proven and shipped inittabs converged.**
`tests/integration/xinit_lifecycle.xsh` boots an x86_64/KVM guest with this
checkout's xinit as PID 1, the production `rc.boot` and `rc.shutdown`, and one
`xinit scan` entry. It proves one graph start, a delayed restart without a
dependency cascade, a SIGTERM scanner restart with one worker per unit, explicit
status for a malformed module and a readiness timeout, and a pre-shutdown hook
that sees no owned workers while the root is still writable. The proof found
`rc.shutdown` running a command named `hook` instead of each hook. The baselayout
and installer inittabs each start one `xinit scan boot`, which starts the device service,
the SSH server and networking from their boot-target modules; `mdev.supervise` is
gone, and the guest proof reads the scanner line from baselayout. PID 1 starts each respawn
entry in its own session and sweeps that session when the leader exits, so a
SIGKILLed scanner's workers, including one spawned just before the kill, stop
before the scanner restarts and no service runs twice ([init](../xinit/docs/INIT.md)). The guest proof also gives one slow worker a helper process group that no record names; it stays single across both scanner restarts and is gone before reboot, while the record-based xinit leaked three. On 2026-11-15 at Laputa `428a4360`, with a seed built from XSH `efecae07c`,
`make profile-test` passed the graphical reference (`qemu-tinyland-ghostty`). A
rebuilt `make installer-qemu-test` image installs a target whose inittab starts
`xinit scan boot`; the installer and target reached their CI markers, and over
SSH `xinit status oxish` reported `oxish running` and `xsh --help` succeeded.
The installer uses the file repository and a seed that includes the locked
XSH commit (LAP-58).

### R2: Persistent VM networking and time

#### Network lifecycle

Roll out the existing XSH-53/54 foreground services, rather than starting another
DHCP or logging implementation. Both
are implemented in XSH. Laputa owns package/profile
selection and xinit service configuration. Keep protocol/policy in ordinary XSH
and only reusable missing OS mechanisms in the substrate.

Select a matching XSH binary/core-script set and requalify the installed
ifup/ifdown/client path. Demonstrate renewal, rebinding, expiry, NAK handling,
restart with saved leases, link loss, and virtual NIC reappearance. Remove
expired owned addresses/routes and reconcile state after VM pause/resume. Start
with one supported virtual Ethernet path. Add explicit IPv6 policy and tests for
SLAAC/router advertisements and resolver information before claiming dual-stack
support; add DHCPv6 only where the selected profile requires it. Wi-Fi remains
excluded and IPv6 is not an entry fee for the first IPv4 remote-management slice.
Give resolver configuration one owner, atomic updates, and per-interface state.
Define how DHCP, static settings, and Tailscale coexist, including the supported
split-DNS boundary; do not let independent writers race on `resolv.conf`.
Keep name resolution separate from optional DNS caching/recursive service work.
Audit hook execution for the intended XSH/no-ambient-shell contract.

Use the network path as a shared-library consumer: observe actual state, compute
a typed plan, apply with preconditions, then re-observe. Preserve foreign resources,
including Tailscale/operator state; detect lost notifications and stale snapshots.
Partial application requires reconciliation, not a promise of generic rollback.
The typed-plan path is qualified for IPv4 and IPv6 on an installed KVM guest
(`packages/laputa-net/README.md`); retire further blockers only with the
corresponding installed-system evidence.

Do not install a parallel network manager to paper over a failure. Reduce a
rollout defect to a regression in the owning XSH or Laputa layer. DHCP/syslog
must remain separately supervised foreground processes, not loops inside PID 1.

**Acceptance:** use a controlled local DHCP/DNS server with short leases in VM
fixtures. Exercise renew/rebind, NAK/expiry, changed DNS/routes, daemon restart,
link loss, and pause/resume without duplicate or stale configuration. Confirm
that SSH administration recovers through the declared network behavior. Boot and
local rescue still work offline. Qualify IPv4 and IPv6 separately and report
unsupported modes explicitly.

**Status: IPv4 lifecycle, SSH recovery through the declared network, and an
explicit IPv6 policy are proven on Linux x86_64/KVM.** `tests/integration/dhcp_lifecycle.xsh`
boots the built `qemu-maintained`
image against a scripted DHCPv4/DNS server with short leases and passes initial
bind, renewal with changed DNS and routes, rebind, NAK, a replacement lease,
expiry, daemon restart with INIT-REBOOT from the saved lease, link loss, NIC
reappearance after a PCI remove and rescan, pause and resume, a steady-state
sample with no duplicate or stale configuration, and an offline boot that stays
locally administrable. The run found two XSH client defects, fixed upstream: a
negative wait after a slow re-acquisition and a re-created NIC left down.

`tests/integration/ssh_network_recovery.xsh` reaches the same guest over XSH's
native SSH client on the address the scripted server declares (`192.0.2.100/24`
on the tap), not over the control channel, with a pinned OxiSH host key. It
proves a verified session, then a fresh verified connection after each
disruption: link loss, lease expiry and re-acquisition, a supervised DHCP client
restart that keeps the saved address, and NIC reappearance on a new ifindex. The
guest's own `xinit status dhcp-eth0` over that SSH session names the declared
address both times.

The maintained profile treats IPv6 as explicit policy (LAP-143 slice 1).
laputa-net alone keeps IPv6 off, so the installer root, which has no firewall,
stays as it was. The `laputa-net-ipv6` package requires crabtables and
laputa-net, and its `/usr/lib/sysctl.d/30-ipv6-autoconf.conf`, applied after
laputa-net's `20-ipv6.conf`, turns IPv6 on: forwarding stays off, and `default` accepts router
advertisements, autoconfigures and takes the advertised MTU, so a NIC that
appears later gets the same policy. Ownership has one writer per fact: the
kernel owns SLAAC addresses, the advertised default route and the IPv6 MTU;
the `ra-eth0` service listens for the RDNSS and DNSSL options the kernel
forwards over route netlink and contributes them as `eth0.ra` to the
`lib.dhcp_dns` coordinator, which stays the only writer of
`/etc/resolv.conf`; `dhcp-eth0` owns IPv4 alone. The `ra-eth0` status names
`ipv6=autoconfigured`, `ipv6=waiting` or `ipv6=unexpected` with the policy,
address, route, MTU and resolver counts. Crabtables admits ICMPv6 errors and
echo, router and neighbour discovery only at hop limit 255, and MLD queries only
from link-local sources; everything else inbound is dropped in both families.
Tailscale no longer disables IPv6; `tailscaled` owns `tailscale0`, and
MagicDNS against the coordinator is the open split-DNS boundary.
`tests/integration/ipv6_slaac.xsh` proves this in an IPv6-only QEMU guest and
reports IPv4 separately ([TESTING](TESTING.md#run-the-ipv6-slaac-proof)).

Slice 2 adds a stateful DHCPv6 client written in XSH, `dhcp6-eth0` in
laputa-net-ipv6, rather than packaging dhcpcd or odhcp6c, which are parallel
network managers with shell hooks. It owns one leased /128 with its kernel
lifetimes and the `eth0.dhcp6` resolver contribution; the kernel keeps the default
route. Crabtables admits UDP 547 to 546 from link-local sources, and oxish listens
on `[::]` for both families. `tests/integration/dhcp6_lease.xsh` proves it on an
IPv6-only network, SSH included, and `tests/integration/dhcp_host_route.xsh` proves
the IPv4 shape of Google Cloud: a /32 lease, an off-prefix gateway through
classless routes, and MTU 1460 ([TESTING](TESTING.md#run-the-dhcpv6-lease-proof)).
Both passed on Google Cloud on 2026-12-24 ([what it gives](TESTING.md#run-the-cloud-image-proof)).

#### Time discipline and bootstrap

The in-tree `ntpd-rs` has a Graviola/rustcrypto package, on the shared Crabc, and an xinit service.
It runs as reserved UID/GID 123 with only `CAP_SYS_TIME`; initialization readiness
does not imply synchronization. The `qemu-maintained` profile enables it with an authenticated NTS-only configuration. Existing systems
must provision the reserved identity before enabling it. Check
the selected provider/features, musl targets, and required virtual CPU features
rather than assuming every VM CPU model can execute the binary.

Define service identity and minimum required privileges, persistent drift/state,
status reporting, initial step versus later slew policy, and recovery after VM
pause or clock jumps. The step policy is the `[synchronization]` table of
`ntp.toml`: `startup-step-panic-threshold` bounds the first step,
`single-step-panic-threshold` and `accumulated-step-panic-threshold` bound later
steps, and the daemon exits instead of exceeding them. Prove actual guest-clock discipline, not just daemon
startup or an NTS handshake. Never grant a test access to alter the build host's
clock; use disposable guests for clock-changing tests.

Disposable x86_64/KVM guests prove startup convergence from both clock directions,
the privilege boundary and supervised restart. External-backstep and QMP
pause/resume cases prove restart/source reselection; the backstep case does not
prove convergence, and the loopback oracle pauses with the guest. A controlled
NTS guest verifies CA/name and `ntske/1`, records rejection of tampered replies,
converges against the raw-clock oracle and restarts under supervision. Its
standalone runner passes end to end. Test-only chrony 4.9 agrees on startup
stepping in both offset directions and readiness before synchronization.
This comparison does not establish slew, NTS interoperability or reboot-policy parity.
The package now persists a bounded steady frequency correction and uncertainty,
excluding phase slew. A controlled 100 ppm source proves learning and restoration
across daemon restart and a fresh kernel boot on the same state disk. Restoration
is checked against the kernel frequency before any peer is available and while
stratum remains 16. The retained frequency shell runner passes both boots end to end on x86_64/KVM.
The final artifact also passes the authenticated NTS control.
The private state directory must belong to UID/GID 123 with mode 0700; invalid
state or a conflicting writer stops the daemon. This is oscillator calibration,
not a UTC floor or a power-loss durability proof.
An x86_64/KVM guest also selected the authenticated external `time.cloudflare.com` NTS source before and after supervised restart. This does not independently measure clock accuracy. aarch64 runtime qualification remains open. See the
[retained guest checks](TESTING.md#run-the-disposable-ntp-guest).

Qualify elapsed-time consumers alongside clock discipline. LAP-27 and XSH-35
separate supervisor deadlines from wall timestamps with explicit units/origins;
a mechanical `time.now()` to `time.monotonic()` replacement is not sufficient.
Correcting wall time must not break restart, readiness or shutdown budgets.

Time bootstrap is part of R4: TLS/NTS verification and release expiry cannot
assume an already trustworthy wall clock. Document initial clock assumptions,
any persisted lower bound, cold-boot/offline behavior, and explicit operator
recovery. An unauthenticated NTP result or a virtual RTC is not authenticated
time; do not silently disable TLS verification or accept expired metadata.
Repository snapshots and trust releases require v2 signed `issued-at` metadata.
Their durable floors retain the greatest authenticated publication time, never
a local wall-clock observation. Verification still requires trustworthy current
time from an RTC or operator at bootstrap; the update path never sets the clock.
Legacy metadata and observed-clock state fail closed and require trusted
reprovisioning that preserves generation floors. See [snapshot policy](PM.md)
and [trust policy](CERTIFICATE-TRUST.md). The packaged unauthenticated pool is
not an authenticated time source; the packaged default is now NTS-only.
The maintained profile runs `ntpd-rs` against `time.cloudflare.com`, `nts.netnod.se`
and `nts.time.nl` (three independent operators; two must agree). The owner asked for
PTB as the third operator, but a guest saw its NTS-KE succeed and every NTS poll go
unanswered, so NLnet Labs' `nts.time.nl` took its place. The cold-boot policy is
unchanged: a trustworthy RTC or operator-set time is still required, and the daemon
does not weaken TLS verification. The firewall output chain drops TCP 4460 and UDP 123
from every user except UID 123; it does not restrict the daemon's own egress, because
an NTS-KE server may name another NTP port.
Persisted guest state alone cannot prevent a hostile hypervisor from rolling
back both clock and disk; do not promise that threat model is covered.

**Acceptance:** controlled NTP/NTS peers, bad/absent peers, persisted restart,
a skewed cold boot, and pause/resume produce bounded, observable outcomes.
Record synchronization state separately from service readiness. Exercise the
chosen trust/expiry behavior at incorrect initial times as well as after sync.

### R3: Repairable storage and VM rescue

Do not promote the current superblock-only `fsck.ext4` into a recovery guarantee.
For persistent Linux VM disks, prefer packaging established filesystem tooling
such as `e2fsprogs` over inventing a general repairing checker in XSH. Retain the
native image creator only for its explicit, tested format. Do not silently
replace package-owned command paths or describe a journal-less image as journaled.

The [installer root](INSTALLER.md#components) is currently journal-less and
its XSH checker validates only the superblock.
[LAP-121](../work/tickets/LAP-121.json)
prefers rootless `mke2fs -d` from the retained e2fsprogs suite. Qualify image
reproducibility and the macOS host build and run before adoption. Ferrosys
is limited to disposable test images with e2fsprogs as the oracle.

Define root versus mutable-state layout, supported filesystem features, offline
check/repair behavior, and when a failed check leaves the volume read-only.
Never automatically repair a mounted writable filesystem. The Asterinas backend
currently uses ext2: qualify its format and recovery path independently rather
than imposing Linux ext4 features it has not proved.

Provide an independent rescue guest/image able to inspect and repair or restore
a detached virtual disk even when that disk's XSH, PID 1, or package manager is
broken. Use serial access and the existing VM launcher; physical media boot and
new firmware support are not required. Keep rescue independent of the normal
VM's network, package manager, and ability to launch an SSH server.

**Acceptance:** on disposable copies, exercise dirty shutdown, controlled
metadata corruption, filesystem-full conditions, and unrecoverable damage.
Distinguish clean, repaired, and unrecoverable results; verify known file hashes
and metadata after recoverable cases. Boot the rescue environment independently
and restore an unusable virtual disk. Journaling is not a backup policy.

`e2fsprogs` builds `e2fsck` without a shell, and `system/rescue.xsh` classifies
a detached repair. A Linux x86_64/KVM rescue guest boots with a read-only root
and no network, repairs controlled free-block accounting damage, and verifies
the recovered payload hash. The rescue guest also works after both installed
generation images fail to execute PID 1. Further journaled-ext4 fixtures survive
SIGKILL of QEMU during writes and after filesystem exhaustion. Offline journal
replay preserves the synced payload and permissions in both cases. Independent
rescue also restores a known missing `/init` symlink on a disposable copy; the
host publishes it as a new generation and proves a healthy boot and fallback.
A separate raw ext4 publication fixture recovers the old record after a staged
write, an old complete record after an unsynced rename, and the new record after
a directory fsync. QEMU is killed at each point before a recovery boot. These VM
checks do not establish physical host-storage power-loss durability. On
Asterinas, `qualify.sh storage --backend both` pairs every case with Linux:
a VMM kill during writes keeps the fsynced payload, a full volume reports
`ENOSPC` without damage, an unclean volume is flagged for checking because a
writable mount now clears the clean flag and counts the mount (kernel
`2167b6eb3`), and a corrupted image is refused a writable mount and left
unchanged; host `e2fsck` classifies each image and every recoverable one boots
again with its payload hash and mode intact.
See the
[detached rescue proof](INSTALLER.md#detached-rescue-guest-proof).

### R4: Authenticate repository and trust delivery

The signed repository-snapshot boundary already exists in `pm/repo_snapshot.xsh`
and the verified remote-index path; [PM snapshot authentication](PM.md#snapshot-authentication)
owns the exact format and behavior. Do not restart this as a new signing protocol
or describe production clients as simply trusting an unsigned index.

Finish operational integration: provision the verification-key set through a
trusted image/first-boot channel, retain accepted generation/time state across
reboots, exercise rotation/revocation, and qualify the production fetch path
inside the installed guest. The fetch has a real Linux x86_64/KVM HTTP/reboot
proof with fixture keys, and the installed maintained image fetches, rejects
tampering and rejects rollback across reboots with first-boot-provisioned keys
(`tests/integration/repo_snapshot_installed.xsh`). Keep parser/size limits, expiry, rollback/freeze
handling, and publication consistency explicit. Existing metadata is not a claim
of full TUF role/threshold support; evaluate any extension against established
update-metadata designs rather than adding ad-hoc cryptography.

Client trust must not depend solely on the mirror's HTTPS certificate, an SSH
connection, or the same mutable source delivering its first verification key.
A release copied over SSH must still pass the selected production admission
policy; staging a file locally must not silently turn it into an unsigned
local-development exception. Keep offline/local development workflows explicit.
Never fall back from failed production verification to unsigned content.
Coordinate expiry with R2's time policy and R6's durable provisioning.

The signed certificate-release path already includes the production key
provisioning ceremony, `--from`/`--url` acquisition, immutable candidate
composition, atomic activation with journal recovery, and installer seeding,
with guest evidence in [certificate trust](CERTIFICATE-TRUST.md). A package-only
fixture key rotation now passes end to end. Real TLS tests prove XSH and
source-built Tailscale enforce intermediate-key distrust while retaining the
remaining root bundle. uv deliberately uses upstream prebuilt binaries and
remains outside SPKI policy enforcement. Keep admission, insecure-mode
restrictions and restart semantics in [certificate trust](CERTIFICATE-TRUST.md).

**Acceptance:** tampered objects/indexes, stale/replayed metadata, interrupted
publication, and missing/incorrect clocks fail according to the explicit policy
without damaging the installed generation. Reboot preserves the accepted trust
floor. Trust updates additionally prove reboot replay and power-cut recovery
without rolling back distrust (see [certificate trust](CERTIFICATE-TRUST.md)).
Prove key rotation and recovery. A trust update changes new admissions;
already-running services are restarted by the operator, not by a cutover layer.
Missing owner-held keys remain an external prerequisite; never invent production
credentials or commit private keys to satisfy a test.

**Status: acceptance met on Linux x86_64/KVM.** Each clause maps to a passing
host or guest test in the [R4 acceptance matrix](CERTIFICATE-TRUST.md#r4-acceptance-matrix),
including a guest repository key rotation and revocation with recovery, a power
cut after each trust-journal fsync, and fail-closed verification clocks. Open:
the installed maintained-image drill was not rerun, there is no aarch64 or
Asterinas guest run, and one of four `trust_guest.xsh` runs on a loaded host
failed without a captured cause.

### R5: Activate installed generations and roll back safely

This is the centerpiece after the first useful remote-administration slice.
PM remains the plan/build/compose boundary. Put system selection and lifecycle
coordination at the system/installer boundary instead of adding mutable package
post-install scripts. The host-side atomic `current` bundle pointer is a useful
foundation, not evidence of guest activation or boot fallback.

Bind installer/profile overlays into the generation identity and retain an
honest installed receipt; the installer deploys the profile's composed
generation image and checks its receipt (`installer-qemu-test`). Separate immutable payload from `/etc` policy, secrets,
identities, and mutable application data. Define configuration conflicts and
state migrations before promising that switching binaries rolls back a machine.

Specify a small state machine: verified candidate, durably staged candidate,
pending boot, health-confirmed current generation, and retained known-good
fallback. Serialize concurrent activation and protect current/pending/fallback
objects from garbage collection. Select kernel, root, and any bootstrap inputs
as a matching bundle. Reboot-based activation is sufficient initially; arbitrary
live replacement of PID 1 and running binaries is not required.

Expose an inspectable plan and operation status through the existing system
boundary, used identically by local and remote XSH callers. An SSH disconnect
after staging or requesting reboot creates an uncertain caller outcome, not
permission to repeat the mutation. Reconnect and reconcile the recorded state.
A second remote-only deployment engine is out of scope.

For the direct-kernel VM workflow, the launcher owns boot selection, bounded
boot attempts, and fallback while the guest reports its identity and health.
Define this host/guest contract rather than pretending the guest selects a
kernel the host has already supplied. Confirm the running receipt and declared
local/critical-service health, including remote administration where the profile
promises it. External Internet availability must not be the sole boot-success
condition. An unbootable guest cannot be responsible for its own rollback.

Distinguish operator-authorized rollback to a retained generation from accepting
stale remote metadata. Persist trust/revocation and anti-rollback state outside
ordinary OS rollback, and refuse a fallback that would violate the current
security policy. Define recovery when no retained generation is admissible.
State migrations must be backward-compatible, explicitly reversible, or marked
as preventing automatic rollback; protect user data rather than faking success.
There are no migrations yet: every generation's receipt declares its state format, and
`laputa-generation` and the installer refuse another or a missing one before they write.

**Acceptance:** install A, stage and boot B, verify the running receipt, and
commit B only after the declared health check. Reject tampered B; recover from
an unbootable B; inject termination and remote disconnect at staging, selection,
and confirmation boundaries; exercise concurrent requests, full disks, and GC.
Every recoverable case selects a complete admissible bundle with preserved
mutable state. Rescue still works when neither normal generation boots. Linux
and Asterinas results are recorded separately; Linux aarch64 is deferred pending
a macOS aarch64 host via Docker.

`tests/integration/g2_lifecycle.xsh` drives the integrated install, stage, two
bounded startup failures, fallback with preserved state, and a health-confirmed
commit through the same host APIs on one KVM guest, chaining
`activation_recovery.xsh` and `activation_ssh.xsh`. After fallback the host record
keeps current, fallback and policy and names the failed generation with the
attempts it consumed, until the next stage or confirmation clears it; the
launcher selection and the guest boot markers carry the same identity.

`system/activation.xsh` records install, stage, pending boot, guest health
confirmation, and fallback after two attempts. Versioned activation records bind
health reports to a persistent pending-boot sequence. `system/activation.xsh`
publishes complete kernel/disk bundles atomically and verifies their receipts and
hashes before admission; the launcher verifies them before consuming an attempt.
The maintained guest keeps `/etc`, `/home`,
and `/var` on a separate private state disk and captures its immutable running
receipt before mounting that state.

Linux x86_64/KVM evidence now includes a distinct A-to-B root transition, a
PID-1-requested reboot, a matching running-generation/critical-service report,
and a host health commit of B with A retained. Identity survives on the separate
state disk. An earlier guest proof exercised two actual unbootable-B panics and
launcher fallback to healthy A. Host tests additionally cover termination at
both record fsync boundaries, concurrent staging and collection, full-filesystem
recovery, and reconciliation after losing a reply. Independent rescue boots
even when both generation images lack PID 1. A maintained guest additionally stages B through host APIs over pinned native
SSH. The client disconnects while the `activation.next` fsync is delayed, and
reconnect verifies state, hashes, duplicate-stage rejection and launcher selection.
The fixture rejects existing activation state and clears stale markers. This does
not establish physical power-loss behavior or add an installed activation command. Host admission policy
now pins complete generation identities, image hashes, and the supported shared
state contract. Its revision survives confirmation and fallback; revoked inputs
cannot be selected or confirmed. Incompatible state declarations are refused,
with no automatic migrations. Signed input delivery and TLS consumer distrust
remain the separate R4 boundaries.
See [maintained activation](QEMU.md#maintained-vm-activation) for the contracts.

#### Crabc userspace preview

Use the [P0 Crabc runtime slice](https://github.com/joshuarli/crabc/blob/main/docs/roadmap.md#consumer-owned-static-runtime-p0) once its static XSH artifact passes the paired Linux/Asterinas witnesses. Preview the exact artifact with the existing Laputa agent workload; keep current musl and rollback controls. Take the qualified XSH artifact with [Rustix using Crabc where practical](https://github.com/laputa-systems/xsh/blob/master/docs/roadmap.md#crabc-linked-xsh-on-asterinas); the raw Rustix build is a control. This preview leaves installed userspace and the base image unchanged.

#### Agent-first preview and promotion

Make an OS preview as cheap and disposable as a Git worktree. Reuse R6's
development profile, R5's activation machinery and R10's one-package rebuild
loop. Expose one typed XSH interface to humans and agents, locally and over
SSH. Do not add a second deployment engine or put an agent runtime in PID 1.

1. Preview one candidate in a disposable VM with a host-owned writable
   overlay, synthetic state and no production credentials. Change one XSH
   service, reject an unhealthy candidate without touching the maintained VM,
   then promote the exact tested generation with separate authorization.
   Use xinit to restart only the affected service when a reboot is unnecessary.
2. Give activation a durable operation ID and an expected current generation.
   After disconnect, the same ID returns the recorded outcome without repeating
   the mutation. In the first kernel-change demo, lose SSH during activation of
   a bad generation, have the host restore the known-good generation, then
   reconnect and reconcile the same operation.
3. Measure request-to-healthy and request-to-SSH-reconnect on the host-driven
   direct-kernel path first. Asterinas [can later add a signed `kexec` path](https://github.com/laputa-systems/asterinas/blob/main/docs/roadmap.md#laputa-agent-workload-and-fast-kernel-handoff)
   if it materially improves that loop. It does not preserve processes and
   must not replace host-owned fallback or block this milestone.

### R6: Separate disposable development from long-lived VM policy

Start this track alongside R1/R2: a secure, reachable first boot and useful SSH
administration are the first user-visible increment toward G2. Keep current
autologin/passwordless-doas conveniences in an explicitly selected development
profile, not as an implicit policy for unattended reachable VMs. Preserve that
convenient development profile; do not silently change its intended behavior.

#### First-boot identity and access

Use one small typed first-boot input for the selected hostname, operator account,
authorized public keys, network mode, repository trust provisioning, and optional
Tailscale enrollment. Validate it before mutation and make restart/reapplication
behavior explicit. Keep secrets in a separately provisioned, access-controlled
channel, never in public images, source, plans, or logs. No cloud-init clone or
plugin ecosystem is required.

Create or securely provision unique host keys and persistent machine identity;
do not regenerate them on every boot. Establish the administration client's
host-key trust through an explicit channel rather than silently accepting the
first network answer. Define rotation, failed/partial first boot, and the
identity distinction between restore and clone. Preserve an independent local
rescue route when provisioning or remote access fails.

The `crabtables` firewall package (pure-Rust `nfcrt`, loading `/etc/nftables.conf`) and the OxiSH login server already exist; the gap is policy and lifecycle
integration, not another firewall or login-server implementation. Apply a tested profile-owned
firewall before exposing listeners, handle failed ruleset updates atomically,
and define Tailscale coexistence without accidentally removing recovery access.
Use least-privilege service execution and explicit doas delegation where needed.
No shared default passwords, implicit root login, or globally writable session
state is justified by unattended setup.

#### SSH-native XSH administration

Coordinate with [XSH's remote-execution roadmap](https://github.com/laputa-systems/xsh/blob/master/docs/ROADMAP%2Emd#next-capability-ssh-native-remote-xsh).
XSH owns reusable typed execution, stream, host-key, and file-transfer boundaries;
Laputa owns a small administration library over the existing PM, xinit, network,
and system-report owners. Do not create a generic Ansible replacement, a second
service schema, or a mandatory resident fleet agent inside Laputa.

The transport is XSH's native Graviola/OxiSH-backed client
([Native SSH](https://github.com/laputa-systems/xsh/blob/master/docs/ssh.md)),
which never invokes an external `ssh`. The OpenSSL-less client in
[ssh-build](https://github.com/laputa-systems/ssh-build) is its test oracle, not
a production fallback. The client has landed in XSH (experimental) and
[remote administration](REMOTE-ADMIN.md) uses it for one headless VM. The
guest's login server is
the same OxiSH, built in [ssh-build](https://github.com/laputa-systems/ssh-build).

**Decision (SSHB-7): Laputa removes Dropbear and keeps no SSH implementation of its
own.** ssh-build is the SSH implementation, and Laputa consumes only its release
archive, which `packages/upstream_pins.xsh` pins by checksum. The `oxish` package installs
`oxish-server` (run as `oxish-server --mode login`, supervised by xinit as the
`oxish` service), its `oxish-session` helper and `oxish-keygen`. The `oxish-client` package
installs the client as `ssh`, with `oxish-sftp` and `oxish-scp`. First boot's `oxish-hostkey` oneshot makes the host key with
`oxish-keygen`. Login mode serves public-key logins for accounts listed in
`/etc/oxish/accounts`, which first boot derives from the operator and
`authorized-key` fields of its one document, and gives each the account's own
login shell, and serves the `sftp` subsystem as the account (OpenSSH `sftp` and
`scp`, and `oxish-sftp`/`oxish-scp`). It provides no forwarding, agent, X11 or
password login; those stay out of scope until a consumer needs them. The
guest drills that need the server passed on 2026-11-14 with ssh-build `release-ba4e5e2` ([Remote administration](REMOTE-ADMIN.md#qualification)).

[xsh-infra](../xinfra/docs/ARCHITECTURE.md)
is a separate pyinfra-inspired tool over the same client, for hosts without a
remote XSH runtime. Laputa does not depend on it, its OpenRC adapter does not
bring OpenRC into Laputa, and any Laputa service adapter it adds goes through
the existing xinit contract.

Use a fixed reviewed remote dispatcher with bounded versioned structured input,
not request values interpolated into shell source. `system/remote.xsh` and
`system/remote_guest.xsh` implement it for one x86_64 VM; see
[remote administration](REMOTE-ADMIN.md) for what the drill proves and omits. Preserve byte streams,
explicit remote status, deadlines, backpressure, and cleanup. Keep file staging
and digest verification separate from artifact authenticity. Unknown outcomes
must be inspectable and reconciled, not automatically replayed. A closed SSH
channel does not by itself prove a remote process or mutation stopped.

Read-only generation/service/network inspection and redacted support collection
should work without blanket root authority. Mutating operations use the same
local validation and privilege boundaries as console administration. Keep the
public API small until the one-VM consumer establishes what it actually needs.

Check the actual VM kernel configuration before claiming sandboxing. Historical
kernel audits found seccomp/namespaces gaps; recheck the selected configuration
rather than treating old findings as current evidence. Add only capabilities
required by selected services or R8, with explicit failure on unavailable
enforcement. Address service resource limits as needed; never treat ignored
fields or a macOS no-op as Linux enforcement.

**Acceptance:** a fresh long-lived VM reaches authenticated, host-key-verified
SSH without manual repair and without unintended autologin, shared credentials,
or listeners. From a separate machine, inspect the running generation/services,
run a controlled XSH operation, and stage a verified artifact. Test bad host keys,
reboot with stable identity, partial provisioning, network loss, and disconnect
after a mutation; preserve recovery access and do not duplicate side effects.
Selected privilege/isolation limits are verified inside the guest. Service
control from the non-root operator uses the `xinit-admin` group's supervisory
verbs (`start`, `stop`, `restart`, `reload`) and does not require doas or a root
login. The development profile remains convenient and visibly distinct.

`qemu-maintained` sets `development` false; the other profiles set it true and
keep their roots. First boot is validated before any write, OxiSH keeps one
ed25519 host key, and the `crabtables` package (the pure-Rust `nfcrt`, replacing the C nftables,
libnftnl and libmnl packages) installs the filter ruleset whose
oneshot fails closed when the file is absent. Linux x86_64/KVM guests boot and
reboot with stable operator files and host identity; missing or rejected
firewall rules keep the SSH server down. New operators use `/usr/bin/xsh-login`.
Native SSH also passes the interrupted activation-stage recovery drill described
in [maintained VM activation](QEMU.md#maintained-vm-activation). These checks do
not qualify macOS or aarch64 clients. XSH-55 owns the SSH client's wider matrix.

### R7: Backups, timers, and persistent diagnostics

**Backups.** `packages/rustic` pins v0.11.4. The retained manual restore drill
backs up `/etc /home /var`, reconstructs static state from the maintained image,
restores a blank disk and checks identity, supervised networking, repository
integrity and re-backup differences. It removes the first repository key and
proves that its password fails while the second key and exported masterkey each
recover access. A fresh receipt-bound guest passed this drill with a previously
extracted packaged rustic binary and restic 0.18.1; fresh rustic artifact metadata
was unavailable, so this does not establish a fresh package provenance check.
Five harness regressions cover stale and interleaved console output and missing
or failed proof markers. Remote backends, a packaged restic, and a production
key ceremony and target remain open. The existing `laputa-systems/fs`
copy/sync utility is not a substitute for retained backups. Encryption-key
recovery, retention, repository checking, application quiescence, and the state
that is restored versus reconstructed from package generations are defined in
[backup](BACKUP.md). Restoring a machine's identity is distinct from creating a
clone. The manual restore is the primary proof; the scheduled path does not
replace it. An actual blank-disk restore, not a
successful backup command, is the G2 acceptance result.

**Backups status: the scheduled path is delivered; the manual drill remains
primary.** `packages/laputa-backup` installs the runner and the xinit quiesce
hook. `qemu-maintained` ships a daily 03:47 UTC backup job, keep-last 3
retention, a pre-backup stop of `logger` and `dhcp-eth0`, a post-backup
`rustic check`, and a receipt beside the repository. The runner exits nonzero
on any failed step and the timer records the outcome under its bounded
retries. `tests/system/backup.xsh` covers the shipped job and configuration,
retention, receipt binding, and configuration boundaries.
`tests/integration/backup_schedule.xsh` on a rebuilt `qemu-maintained` image
proves the timer-driven backup, the quiesced snapshot boundary, the repository
check, keep-last pruning, a bounded failure in timer state, and a second boot
that restores the receipt's snapshot onto a blank disk and verifies identity
and the quiesced writer boundary. Open: remote backends, a packaged restic,
production key ceremony and target provisioning, and aarch64 guests.


**Timers.** Prefer a small supervised XSH scheduler using xinit to own jobs, not
a second init system or a mandatory new subsystem inside PID 1. Specify interval
versus calendar time, overlap policy, missed-run/coalescing behavior, persistence
across reboot, cancellation, bounded retries, and inspectable last/next results.
Handle wall-clock corrections and VM pause explicitly. Do not promise exactly-once
side effects across crashes; use idempotent jobs or explicit reconciliation.
Scheduling is a follow-up to working manual maintenance, not an entry fee for
remote inspection, diagnostics, or restore.

**Timers status: supervised scheduler proven on Linux x86_64/KVM; the
maintained profile schedules a daily backup and its pruning.** `packages/laputa-timers` installs one foreground
XSH scheduler as an xinit boot service, and `qemu-maintained` selects it. The
profile overlay ships two real calendar jobs, `daily-sync` (`/usr/bin/sync`
daily at 03:17 UTC) and `backup` (`/usr/lib/laputa/backup.xsh run` daily at
03:47 UTC) under `/etc/laputa/timers/jobs.d`. The backup job's quiescence,
retention, repository check, and receipt are in [backup](BACKUP.md). Job
definitions are generation
input; durable last/next state and cancellation markers are on the state disk;
the scheduler never writes a definition. Interval deadlines use the process
monotonic clock and calendar deadlines use UTC wall time. Each job chooses
`skip` or `queue` overlap and `coalesce` or `skip` missed runs; retries are
bounded; any number of missed occurrences produces at most one run; a wall step
re-evaluates calendar schedules and never moves an interval deadline;
cancellation terminates a running process group and survives reboot. The local
status (last/next, counters, invalid definitions) is the same data read through
the existing remote `run` operation. `tests/system/timers.xsh` covers the pure
decisions with an injected clock, including forward and backward wall steps and
bounded retries. `tests/integration/timers_guest.xsh` on a rebuilt
`qemu-maintained` image runs a three-second interval job, bounds a failing job
at three attempts, holds cancellation for two intervals and resumes, pauses the
VM through QMP, cold-boots the same state disk, restarts the scheduler through
xinit, and reads the status through the existing remote program; it exits 0.
The QMP pause froze every guest clock (`resume=steady`; 7.29 s of both wall and
boottime elapsed only across the post-pause window), so no guest time passed,
no occurrence was due, and no burst occurred. The cold boot's 13 missed
intervals coalesced into one catch-up with the calendar anchor unchanged.
`tests/integration/backup_schedule.xsh` adds the timer-driven backup, retention,
failure-state, and receipt-bound restore proof. Open:
aarch64 and Asterinas guests. Jobs must be idempotent;
exactly-once side effects across a crash are not promised. See
[timers](TIMERS.md) for the contract.

**Diagnostics.** Roll out the implemented XSH syslog service through xinit and
extend its existing log path rather than replacing it. Reuse XSH's system-report
collectors for bounded, redacted local/remote support bundles. Capture persistent
kernel/boot/service events, generation and boot identity, lease changes, and
activation/failure history with useful timestamps even before wall-clock sync.
Document copy-truncate and datagram loss semantics rather than promising lossless
logs. Bound storage, handle disk-full failure, and exclude secrets. No fleet
observability platform, journald imitation, or per-service logger architecture
is required. Basic diagnostics arrive before update-failure tests, not after G2.

**Diagnostics status: forced-reboot acceptance met on Linux x86_64/KVM.**
`packages/laputa-diagnostics` adds a boot oneshot that writes a bounded event
log, boot history, lease summary and redacted support bundle to
`/var/log/diagnostics` ([QEMU](QEMU.md#persistent-diagnostics)).
`tests/integration/diagnostics_reboot.xsh` forces a generation fallback and
checks that the store names the failed generation and its service history,
stays bounded through ENOSPC, and holds no seeded secret. The maintained profile
selects the package, whose collector reuses the XSH system-report collectors.

**Acceptance:** restore selected mutable state and a bootable system onto a blank
virtual disk from backup plus trusted artifacts, without relying on the original
VM. Test missed/overlapping jobs and clock changes without duplicate uncontrolled
runs when scheduling is introduced. After a forced reboot, diagnostics identify
the failed generation and service history, stay within retention bounds, and
exclude secrets.

### R8: Optional Linux OCI execution

After the operational baseline, evaluate `youki` as a Rust OCI runtime candidate.
First define a Linux guest kernel/userspace capability matrix for namespaces,
cgroups v2, seccomp, mounts, networking, and rootless UID/GID mappings where
rootless operation is actually promised. Prove one constrained OCI workload,
cleanup after failure, and resource/isolation enforcement before discussing a
container management stack. Do not equate an OCI runtime with Docker compatibility.

Keep this an opt-in VM profile. It must not enlarge the default runtime closure
or become a prerequisite for ordinary Laputa services. Asterinas OCI support is
not part of this milestone; separately scope any required kernel work under the
existing no-workaround rule.

### R9: Selectively package existing native tools

Evaluate `e`, `tm`, `fs`, and `srv` from the Laputa organization where an installed
VM workflow needs them. Add pinned recipes, runtime closures, behavior proofs,
and a deliberate profile selection; do not install everything by default or
silently replace existing providers. For example, qualify editor save fidelity
before making it the rescue/configuration editor, and keep diagnostic HTTP
serving opt-in rather than starting a listener automatically.

Treat `ntpd-rs` as R2's operational dependency, not optional catalog expansion.
Defer `zzz` and other physical power/device integration under the scope boundary.
Rust implementations are preferred where they fit, but reliability at storage,
security, and protocol boundaries outranks avoiding every non-Rust dependency.
Additional utility ports and desktop features do not hold G2 hostage.

### R10: Close the self-hosting loop

**Status: the Linux x86_64 loop passes on an installed disk under QEMU (SH2).**
[`installed_successor.xsh`](SELF-HOSTING.md) boots an installed Developer or Workstation disk;
its unprivileged user clones XSH and Laputa, changes one line of XSH, builds the
seed and the profile with the installed tools and no network, and activates the
bundle with `laputa-generation`. The successor's receipt and changed behaviour
are checked, it is confirmed, it builds the profile again to the same bytes,
and rollback returns to the first generation with `/home`, `/etc` and `/var`
intact. A successor that fails its health check falls back. The Bash, `jaq` and
Docker drivers this replaced are gone.

What remains is to bring in a change from the signed remote path of R4/R5
rather than from a local checkout, and to shrink the declared bootstrap inputs.
Keep the compiler in Rust; this is distribution self-hosting, not language
self-implementation.

The xsh package's seed products and package-tools' external host-tools base
remain declared bootstrap boundaries. The successor proof reuses every artifact
the change does not affect, the kernel included, and is not a claim of complete
source bootstrap, production remote admission, automatic promotion, or a fully self-hosted world. Do not make
a whole-world rebuild an entry fee for a useful one-package feedback loop.

Maintain the closed cohort's declared tools, libraries, sources, environment,
and writable paths, plus explicit seed exceptions. No network or ambient host
fallback should silently satisfy a missing input. Poison undeclared inputs and
test OS-enforced authority separately from output reproducibility. LAP-10 owns
independent rebuild comparisons; LAP-31 owns semantic executor invalidation.
Executor provenance alone cannot stop reuse after an interpreter change alters
recipe meaning. Retain the completed cohort/successor regressions while expanding
only the slice needed by the installed workflow.

**Acceptance:** one qualified installed target builds its replacement tools or
selected in-tree package, produces a successor using the normal PM, and activates
it through the normal system/launcher path. Verify the actual running receipt
and behavior, preserve the prior system and mutable state on failure, and name
remaining bootstrap inputs. Keep local development admission distinct from
production R4/R5 trust. Linux and Asterinas require separate evidence; Linux
aarch64 remains deferred pending a macOS aarch64 host via Docker.

### R11: Typed activation and per-user agents

Deferred until G2 and G4 pass. Earlier, a single trigger is admitted only when a
concrete G2 workflow needs it.

xinit already owns supervision, readiness, and restart. R11 adds the event side
of the launchd model to the same typed service model, not a second manager:

- **Socket activation:** xinit holds the listening socket and passes it to the
  service on first connection, so idle services need not run at boot.
- **Path, timer, and device triggers:** start a service when a path changes, a
  calendar or monotonic deadline passes, or the device service sees a device.
- **Per-user agents:** a user's own services, declared in their home directory
  and supervised without root, as systemd user units and launchd agents are.

Service descriptions stay ordinary typed XSH. A malformed trigger is a
`xsht check` failure, not a boot-time surprise. Each trigger needs one XSH
substrate primitive (descriptor passing, inotify, timerfd, pidfd, cgroup v2
control); add each primitive with its consumer, never as a speculative
collection. Checked effects remain distinct from OS authority enforcement.

**Acceptance:** an idle socket-activated service is absent until its first
connection and then serves it without a lost request; a timer and a device
trigger fire exactly once per event across an xinit restart; killing a service
stops all of its descendants; a user agent starts and stops without root.

### R12: A complete Wayland desktop on one reference laptop

Moved to [Campaign: Laputa Workstation](#campaign-laputa-workstation), which no
longer waits for R11. The boot-entry design below applies to its hardware stage.

Use [Sprout](https://github.com/edera-dev/sprout/tree/2e0c00c9d49c086969b3f76140cc36249fce465f)
(Apache-2.0) for standalone UEFI boot at R12. Keep boot entries, counters,
and EFI images on the FAT ESP. Sprout selects and loads the EFI image, counts
attempts, and falls back to an eligible entry when attempts run out. Use a
configuration that skips exhausted entries by default.
Laputa owns generation construction, signing policy, health assessment,
activation, and confirmation. Qualify selection, failed-attempt fallback,
and successful confirmation on the reference laptop. This is R12 work,
outside the VM lifecycle campaign.

### Acceptance: delivery gates and evidence

| Gate | Required result |
|---|---|
| G0: Qualified baseline | Record exact source/seed/kernel/profile inputs and runnable existing proofs. Preserve the upstream component regressions and recheck historical TODO gaps against current topic evidence. Linux aarch64 qualification remains separately reported; missing proof is not a pass. |
| G1: Reliable VM | R1-R3 work together with controlled network/time failure, daemon recovery, dirty-disk handling, independent rescue, and enough persistent diagnostics to explain failures. |
| G2: Remotely maintainable VM | Pass the integrated provision/SSH/inspect/stage/fail-B/recover-A/confirm/blank-disk-restore scenario above using R4-R7 and the G1 foundation. |
| G3: Optional expansion | R8/R9 are admitted only with a concrete workload, bounded runtime cost, and their own proof; they do not hold G1/G2 hostage. |
| G4: Self-hosted feedback loop | R10's installed successor drill passes on a named target; it can advance independently of optional expansion and does not waive G1/G2. |
| G5: Typed activation | Last. R11 passes its acceptance after G2 and G4 and delays no earlier gate. The reference laptop has its own [install gate](#install-gate). |

Use focused tests first and the existing [testing](TESTING.md) and
[development](DEVELOPMENT.md) entry points. Reserve `make verify` for an explicitly
requested full verification run. No full rebuild is required for roadmap-only
edits. Add targeted guest fixtures to the existing harness instead of a second
VM orchestration framework. Fault injection uses disposable guests and disks,
never host clocks, host disks, or production credentials.

Prefer failures that become small counterexamples: LAP-34 and XSH-40 connect one
real service lifecycle failure to a hermetic native replay before generalizing.
Missing observations must not fall through to the host. Process kills do not
simulate loss/reordering of storage writes; storage crash claims need separate
fault injection. The QMP helper was replaced only through a reusable bounded
XSH client with parity, not a language-only translation or a new VM framework.
LAP-33/XSH-37 qualify confined extraction/publication without equating lexical
path safety with authority. Existing production/test boundaries remain binding.

For every completed slice, record the source revision, target/backend, relevant
configuration and dependency closure, test commands/results, and remaining
limits. Linux aarch64, Linux x86_64, and Asterinas x86_64 have separate evidence;
Linux aarch64 evidence is deferred pending a macOS aarch64 host via Docker;
a build-only result is not a boot proof. Fix required Asterinas syscalls in the
pinned fork with regression tests, never hide a failure behind a userspace shim
or mark a skipped test as passed. A Linux-first delivery may land while the
Asterinas result remains explicitly unsupported or unverified.

Keep reproducibility and update visibility tied to LAP-10/LAP-11/LAP-12 instead
of creating parallel queues. Stable artifact keys alone do not prove byte-for-byte
rebuilds. When implementation changes a contract, update its owning topic document
and retire the corresponding roadmap gap; leave operational detail out of this
file. Broaden scope only by an explicit owner decision.

### Needs environment

Linux x86_64/KVM is the active guest proof target. Linux aarch64 qualification
needs a macOS aarch64 host via Docker; Asterinas has independent gates.

### Reference

See the [ticket backlog](../work/tickets), [QEMU](QEMU.md), [testing](TESTING.md),
and the topic documents linked in each track.

## Campaign: Agent-operated Laputa desktop

**Owner scope, 2026-12-27.** Make the workstation a real agent-operable
Wayland desktop, with headless execution as the default development/QA loop.
Qualify upstream computer use first, then implement a typed XSH-native
computer-use layer. The aspirational interactive experience is
[OpenAI Skydive](https://openai.com/index/meet-skydive/): continuous visual
observation, low-latency actions, human/agent collaboration and interruption,
optionally voice. This is an experience reference, not an API dependency
or a claim of model parity.

### Scope and architectural decisions

- Tinyland owns compositor state, observations, input routing, frame/damage
  generation and authorization primitives; its [CU0–CU5 campaign](https://github.com/laputa-systems/tinyland/blob/main/docs/roadmap.md#campaign-agent-operated-desktop-and-headless-computer-use)
  owns the shared protocol. Laputa owns package/profile integration, session
  lifecycle, permission UI, end-to-end fixtures, and native XSH policy.
  Buildlib owns reusable VM supervision; bctl owns its existing remote
  transport/host display adapter. usr owns agent tool registration and model
  orchestration; coordinate rather than creating another agent harness.
- Pin [cua-driver 0.87.0](https://github.com/trycua/cua/releases/tag/cua-driver-rs-v0.87.0)
  (prerelease commit `58fd2cf726de3cfae1cba29e0498a2fd97b2bdd1`) as a
  compatibility oracle, not a permanent workstation dependency. Build from
  reviewed pinned source with locked deps, Buildlib/kache and musl for amd64
  and arm64. Inventory licenses, native linkage and runtime closure. Run
  reference fixtures outside the shipped system as necessary. No systemd,
  D-Bus, X11/XWayland, PipeWire/portal daemon or glibc added to the canonical
  desktop to appease one tool. Missing AT-SPI-dependent semantics remain
  explicit gaps; independently qualify pixel/input and browser routes.
- Reuse Tinyland `--remote --desktop` for isolated unprivileged software-only
  sessions (no DRM, GPU, physical seat, monitor, or input device). Use an
  XSH host adapter for its existing frame/ack/input transport. Reuse existing
  canonical-generation packages and disposable overlays, not a parallel
  distribution. Where an app actually requires GPU/physical features, record
  that limitation and use the current QEMU/physical gates rather than fake
  success. Headless CI needs no model API or real account.
- Native XSH API should have typed session, window, frame and element handles;
  observation (windows, focus, geometry, frame/damage, events), actions
  (pointer, key/text, scroll/drag, focus, clipboard and app launch), waits
  (condition/present generation), cancellation and permission status. Use
  expected state/generation guards, deadlines, structured errors and a
  separately scoped browser/CDP path with exact window/tab binding.
  Pixel/keyboard fallback remains valid; prefer application-level semantic
  interfaces and typed native browser control when present. Do not claim a
  general accessibility tree without application/toolkit evidence.
- Native permission policy is explicit session/target/action grants, revocable
  and time-bounded. Default to disposable isolated agents; interactive sessions
  are opt-in. Capture and input are independent capabilities. Lock, logout,
  suspend, user takeover, agent failure and revocation cancel queued actions
  and release held input. No privileged device access, unrestricted CDP or
  arbitrary network-exposed control endpoint. Keep user-visible agent status,
  stop control, approval for consequential actions and local audit metadata;
  capture data is sensitive, excluded from routine telemetry.

### Dependency-driven execution

| Slice | Owner | Deliverable / promotion gate |
| --- | --- | --- |
| DC0 | Coordinator | Align Tinyland CU0 contract, canonical generation and fixture matrix, pin driver and reference environment; one writer for integration and package/profile pins. |
| DC1 | Headless QA lane | XSH runner over Tinyland remote-only desktop, with deterministic native fixture + terminal/launcher/bar smoke. Run on Linux amd64/arm64; verify state, pixels, input and cleanup independently; capture artifacts only on failure unless explicitly requested. |
| DC2 | Compatibility/package lane | Optional cua-driver source recipe/harness, native Wayland driver preflight, upstream catalog subset and native versus refused route matrix; same real fixtures in the reference compositor and Tinyland. Reuse upstream harness where useful. Gate on accepted CU2–CU4 interface, but build/reference work starts immediately. |
| DC3 | Installed desktop lane | Boot canonical generation with cached overlays under existing Buildlib VM supervision; execute the same behavioral scripts in software-output and existing virtio/physical paths as available; qualify Ghostty, browser, launcher, bar, clipboard, settings/lock and native popup workflows. Keep full ISO install for installer changes, and physical/DRM/VT as separate gates. |
| DC4 | XSH native SDK lane | Implement typed observe/act/wait/events client using frozen CU0 contract and reusable fixtures. Expose CLI and opt-in usr tool/MCP adapter; no Python/TS wrapper, no new repo or permanent daemon without measured need. Differentially check outcomes against cua-driver on common supported actions; test stale handles, races, cancellation, permission failures, reconnect and process cleanup. |
| DC5 | Live observation and interactive collaboration | Event-driven frame/damage subscription with bounded backpressure and resync; low-latency local action loop; separate human/agent cursor or annotation overlays excluded from model capture; test preemption, approval, pause, revoke and resume on physical device. Explore video encoding and voice/streaming model adapters only after this foundation is proven; no dependency on a proprietary model or endpoint. |

DC1, DC2 reference setup and DC4 contract-driven fixture work can proceed in
parallel after DC0; integrate small green slices with one owner for shared
contracts. DC3 starts with the first end-to-end headless slice; DC5 is
staged behind DC3/DC4, the upstream hardware gates and workstation stabilization.
No bespoke merge queue, new CI orchestration system or replacement compositor.

### Testing and evidence

Use a synthetic instrumented Wayland fixture and real Ghostty, launcher/bar
and Chromium-compatible browser builds, then expand toolkit coverage as
available. Include app launch/close, workspace/focus, text entry including
Unicode, keyboard shortcuts, mouse, scroll/drag, clipboard, menus/popups,
window resize, browser form and native dialog, and isolated parallel sessions.
Assert application state and independent compositor/pixel oracles, not
successful tool return codes alone. Exercise malformed/unauthorized actions,
stale frames and handles, target death, lock/suspend, human takeover,
interrupted drags, partial writes and backpressure.

Track cold/warm session readiness, p50/p95/p99 action-to-observable-state and
action-to-present, frame age, idle and active CPU/RSS, bytes/frame, dropped
frames, sessions per host and task success rate. Use Threadripper quiet-host
measurement and existing fleet perf gates; separate model time, app/render
time, IPC and transport. Proposed stretch targets pending reproducible
baseline: headless fixture session ready in under one second warm,
p95 local action-to-present below 50 ms for a simple 1280x800 fixture,
and human preemption within one compositor event-loop turn. No absolute
ratchet until measured. No model access required for regression tests;
optional offline/replayed or separately evaluated live agent trials with
objective task scoring. Record exact revisions, commands, hardware, skips,
unsupported features, and failure artifacts. Headless passes never imply
physical or background-toolkit qualification.

## Later

- LAP-86: resolve Asterinas netlink attribute compatibility.
- LAP-20: retire gnu-stubs when a source-built Rust toolchain is viable.
- LAP-83: derive the guest self-hosting build flags from the seed module.
- [LAP-16](../work/tickets/LAP-16.json) covers physical sound and Wi-Fi qualification.
  Until then the Workstation uses `wpa_supplicant`. The
  [XSH station](../work/tickets/laputa-station.json) is a separate campaign on
  simulated radios. An independent protocol and security review and physical
  trials come before it replaces the default. The
  [oxwifid experiment](https://github.com/laputa-systems/oxwifid/tree/3d31255b3c098488b678a9d991d8d963bd673b4c)
  stays unadopted: the fork lacks a license file, and its fuzz crate declares none.
- Bluetooth and USB follow the
  [Asterinas userspace driver direction](https://github.com/laputa-systems/asterinas/blob/main/docs/roadmap.md#userspace-device-drivers).
  Keep both deferred until that interface is qualified and Laputa has a
  concrete workload. Use neither BlueZ nor D-Bus for these integrations.
