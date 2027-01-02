# Core Infrastructure

Laputa targets `aarch64-linux-musl` and `x86_64-linux-musl`. Each host builds
and proves its own architecture natively: Docker runs on the host's platform,
and QEMU boots the result with hardware acceleration (HVF on Apple Silicon
macOS, KVM on Linux).

## Platforms

Laputa applies the [XSH platform policy](https://github.com/laputa-systems/xsh/blob/master/docs/ARCHITECTURE.md#platform-policy): XSH targets the Linux ABI on
amd64 and arm64, with musl as its production baseline and Crabc as its
strategic native libc. Linux and Asterinas constitute its primary optimization
domain. Other platforms may be supported incidentally but must not constrain
Tier 1 architecture, performance or implementation decisions. For Laputa:

| Platform | Standing |
| --- | --- |
| Linux kernel, x86_64 and aarch64 guests and build hosts | Tier 1. Images, packages and performance decisions are qualified here. |
| Asterinas, x86_64 (aarch64 later) | Strategic Tier 1 target. Its cohorts run through `infra/asterinas/qualify.xsh`; a passing cohort qualifies that workload, not Asterinas as a Laputa platform. Missing syscalls are fixed in the pinned fork. |
| macOS arm64 build host | Tier 2. Docker and HVF build and boot aarch64 Laputa there; host timings are never authoritative and its gaps do not shape the Linux workflow. |
| musl | Installed libc and production baseline. |
| Crabc | Strategic libc, previewed on exact artifacts beside musl; it does not replace installed userspace until it qualifies. |
| glibc, other hosts and architectures | Out of scope. |

## Layout

| Path | Owns |
|---|---|
| `pm.xsh`, `pm/` | package manager CLI and modules |
| `packages/<name>/` | recipes (`PKGBUILD.xsh`), package proofs, package files |
| `system/`, `laputa.xsh` | typed profile CLI: Docker adapter, image construction, QEMU proof |
| `profiles/`, `guest/` | profile data and guest proof payload; QMP is native in Buildlib's `vm.xsh`, installed at `vmlib/vm.xsh` (`ci/vm-module.lock`), and recipes' C builds are its `c_build.xsh` and `confined_task.xsh` |
| `infra/asterinas/`, `guest/asterinas/` | pinned Asterinas/Firecracker backend, Laputa guest proof, and serial shell |
| `installer/`, `build-installer-*.xsh`, `installer-*.xsh` | aarch64 and x86_64 installer image and its QEMU harness (separate from the profile CLI) |
| `xinit/` | `xinit.xsh`, Laputa's pure-XSH PID 1 and service manager, with tests and docs |
| `tests/pm/fixtures/trust-server/` | Test-only HTTPS fixture and signer workspace |
| `seed/`, `Dockerfile.package-tools`, `bootstrap-llvm-seed.xsh` | local XSH seed build, the content-keyed host-tools and package-tools images, and the package world on the seed (`seed/world.xsh`) |
| `tests/pm/`, `tests/system/`, `tests/integration/` | native XSH tests; `*/fixtures/` are staged inputs, not tests |
| `docs/` | development, architecture, PM, VM workflows, testing, and deployment |
| `.out/`, `.cache/` | derived state and fetched inputs (gitignored; `docs/DEVELOPMENT.md` maps them) |

## Ownership

PM (`pm.xsh`, `pm/`, `packages/`) owns recipes, the typed `PackageCatalog`,
graph resolution, the `BuildPlan`, artifact storage, root composition, and
publication; [PM](PM.md) is its contract. `seed/` owns the local XSH seed, the
two Docker images, and the package world behind `make plan/build/publish/root`.
`system/` and `laputa.xsh` load typed `SystemProfile` definitions from `profiles/`;
`system/qemu.xsh` picks the QEMU target for the host. The installer composes its
roots from the local repository; see [installer](INSTALLER.md).

The boundary between PM and its consumers is narrow. The profile and the
installer pass package roots and output locations into `pm repo plan`, `pm repo
build`, and `pm root compose`, and use the resulting generation, kernel, and
image files. They never resolve a package closure themselves or install into a
mutable package world. A build may use declared host or target build
dependencies, but those tools never become runtime content without an explicit
runtime edge.

## Images and the seed

The package-tools image is published and pulled by the digest in
`seed/images.lock` (`make fetch`); repinning builds it from
`Dockerfile.package-tools` without network: the saved `laputa-host-tools` base (pinned Alpine and its
native build and image tools) plus the explicit LLVM seed. It holds no XSH;
containers mount the local seed from `.out/seed/<arch>/`, binaries and core
together.

## System images

The `GenerationReceipt` (`pm/types.xsh`) records the runtime-only closure.
`pm/generation.xsh` serializes it to `/var/lib/laputa/generation.json` using
`laputa-generation-1`, with the profile name and overlay fields flattened.
Its `state_format` names the shared state the generation expects; see
[installed state](INSTALLER.md#installed-state-and-generation-upgrades).
Use `read_generation_receipt` to recover the typed value. The separate package
root receipt uses `laputa-root-2` and includes generated manual-index entries.
The profile build constructs and
verifies the kernel, ext4 root filesystem, and GPT disk inside Linux, embeds the
root filesystem in `disk.img`, and publishes the verified kernel, disk, and
receipts as one immutable `builds/<system-key>/` directory without a duplicate
`rootfs.ext4`. `current` switches atomically to a complete bundle while its key
is held under a shared lease; unreferenced bundles are pruned after publication
under an exclusive lease and a fresh reference check, keeping shared-lock
consumers and pointer references. Pruning renames an entry to a `.prune-<key>`
sibling before deleting it so the next prune can finish an interrupted removal
without a half-empty published build. `laputa test` and
`laputa boot` first ensure that bundle, so QEMU always uses the kernel and
disk from the same current system. The graphical proof drives Tinyland and
Ghostty through QMP and requires a success marker plus a screenshot. Headless
profiles have their own guest-marker contracts; see [QEMU proof](QEMU.md) and
[self-hosting](SELF-HOSTING.md).

## Boot device policy

The kernel makes and removes every node in `/dev`, as root's own. `/usr/lib/laputa-devices`, in
the `baselayout` package, gives each one a group and a mode:

- `device_policy.xsh` holds the rules. The first rule that covers a device's subsystem and name
  decides, and a device that no rule covers is `root:root` mode `0660`. `null`, `zero`, `full`,
  `random` and `urandom` are `0666`, because unprivileged programs need them.
- `devices.xsh` applies one of three policies. They differ in who plays sound and who renders:

| Policy | Used by | Sound cards | GPU render nodes |
| --- | --- | --- | --- |
| `standard` | every system without the service | group `audio` | group `video` |
| `kiosk` | `qemu-tinyland-venus` | group `audio` | everyone |
| `desktop` | the other Tinyland profiles and the Workstation | group `laputa` | everyone |

One of two things runs it at boot:

- **The `devices` service** (the Tinyland profiles and the Workstation). It listens for the
  kernel's device messages first, then settles every device that sysfs lists, and only then
  reports that it is ready. A device that appears during that scan is announced as well, so none
  is missed. When the kernel drops messages, the service looks at every device again.
  The Workstation's own `devices` unit also names a program, which the service starts once it is
  ready and after a block device has come, one at a time: [`automount.xsh`](TINYLAND.md#mount-drives-by-themselves).
- **`rc.boot`** (every other system). It settles the devices once, after mounting devtmpfs and
  before `fstab` and the `rc.d` hooks. A device that is plugged in later keeps the kernel's mode.

The service takes only a device number from a message, and only from the kernel. It changes a
node only when that is the device it expects, and follows no link below `/dev`. One device that
fails is reported in the service's log and stops nothing else.

The device drill boots the built Workstation, plugs a USB drive and a USB sound card in and out,
and restarts, kills and misleads the service:

```sh
$XSH_HOST tests/integration/workstation_devices.xsh
```

A service that opens a device without being root must depend on `devices`. There are no
`/dev/disk` names: a disk is `/dev/sda1`, as the kernel names it.

## Implementation constraints

The typed system CLI replaces handwritten closures and mutable world roots. The
Docker adapter mounts the checkout read-only at `/src/laputa`, the seed at
`/bin/{xsh,xshi,xsht}` and `/usr/lib/xsh/core`, the artifact store at
`/artifacts`, and the Kbuild cache from `.out/cache/linux-kbuild`. Stage builds
on the container filesystem and copy only complete, atomic outputs to host
mounts. `system/qemu.xsh` owns machine, accelerator, console, block transport,
and display; profiles hold system intent. Module and XSH rules are in
[AGENTS.md](../AGENTS.md#hard-invariants).
