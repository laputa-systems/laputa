# Laputa Installer

A compact aarch64 or x86_64 hybrid ISO, written directly by XSH, that installs
the composed generation of one profile ([QEMU](QEMU.md)) and is exercised under
QEMU. The generation is the profile build's own: its `rootfs.ext4` image and
receipt are the payload, the installer writes that image to the root partition and
grows it, and the installed system's configuration is the profile overlay. The
installer plans no system of its own. `INSTALLER_PROFILE` selects the profile:
`qemu-tinyland-ghostty` on x86_64 and `qemu-maintained` on aarch64.

The installer's own root (the environment that runs `setup-laputa`) comes from
the local mirror, like `make root`'s, so build and publish its packages first
(`make build`, `make mirror`, `make publish` for `baselayout xsh xinit
laputa-fs laputa-net e2fsprogs`). The profile build needs no mirror.

## Boot model

- The image carries an ESP with `EFI/BOOT/BOOTAA64.EFI` or `BOOTX64.EFI`, but
  the harness boots the packaged kernel directly with `-kernel`/`-append`. UEFI
  fallback boot does not provide kernel `LoadOptions`, so standalone media boot
  needs a tiny EFI loader that passes them, a real bootloader, or a kernel
  default command line. There is no bootloader yet.
- The harness selects the installer root and the installed target by
  deterministic `PARTUUID=` (the installer root's is the ISO's embedded GPT
  root partition). Native `xinit` is `/init`; there is no early userspace shim.
- Root boot without an initramfs needs the kernel's built-in default cpio to
  seed `/dev/console`, `/dev/null`, and `/dev/root`. It is a kernel build
  input, not a QEMU `-initrd`.
- Both kernels carry a built-in command line naming
  `root=PARTLABEL=LAPUTA_ROOT`, the installed target's root. A bootloader's
  arguments append to it on x86_64 and replace it on aarch64. The installer
  root is `LAPUTA_INSTALLER_ROOT`, so the built-in line does not boot the media.
- The installer boots the profile's own kernel (`vmlinuz` of the profile bundle);
  `LAPUTA_INSTALLER_KERNEL_SOURCE` overrides only the booted kernel file.
- The installed system is the profile's generation: its contents come only from
  PM packages and the profile overlay, and its receipt
  `/var/lib/laputa/generation.json` is the one the profile build wrote. The
  filesystem is receipt-identical, not byte-identical, to `rootfs.ext4`:
  `resize2fs` rewrites its metadata when it grows the image. Only the image
  builder runs on the host's XSH (`XSH_HOST`).

## Entry points

`ARCH` defaults to the host's and `MIRROR_URL` to the loopback mirror. The
manual harness is aarch64-only and receives `MIRROR_URL` as
`LAPUTA_REPO_URL`. Variables are read in `build-installer-common.xsh`,
`build-installer-image.xsh`, `installer-qemu-test.xsh`, and
`installer-qemu-manual.xsh`.

- `make installer-profile` builds `INSTALLER_PROFILE` through `laputa build`; the
  other installer targets depend on it, and a warm profile build is a no-op.
- `make installer-image` builds the CI ISO at
  `target/laputa-installer-ARCH/laputa-installer-ARCH.iso` and extracts the
  matching kernel for direct boot.
- `make installer-qemu-test` boots the ISO with a blank virtio disk sized from
  the profile's root image plus 256 MiB of growth (`LAPUTA_INSTALLER_GROWTH_MB`)
  and waits for `LAPUTA_INSTALLER_CI_OK`. It then requires one successful
  `LAPUTA_INSTALL_PHASE` line per phase, requires the receipt the installer read
  back from the installed root to equal the SHA-256 of the profile's
  `generation.json`, runs the packaged `e2fsck -fn` on the grown root
  partition, and boots the installed disk through `system/qemu.xsh` with the
  profile's proof flag until the profile's ready marker. The boot is on a
  `snapshot=on` drive, so the installed disk is left as installed. It ends with a
  `LAPUTA_INSTALLER_TIMING {json}` line (image build, install, boot to ready).
  x86_64 runs under KVM. Logs: `target/laputa-installer-ARCH-qemu/qemu-installer.log`
  and the profile console log `console.log` beside it.
- `make installer-qemu-manual` is aarch64-only regardless of `ARCH`. It builds a
  non-CI image under `target/laputa-installer/` and starts QEMU with stdio
  serial and no monitor, so `^C` interrupts QEMU. In the guest run
  `setup-laputa` (`setup-laputa --ci` for a CI-sized disk). The target sets the
  XSH module path and passes `MIRROR_URL` and `INSTALLER_PROFILE` to the image
  builder. The aarch64 installer packages must be published to the running
  mirror, and `e2fsprogs` is enabled for aarch64 but unqualified there, so the aarch64
  installer is pending macOS qualification.

## Components

- `installer/` holds `setup-laputa.xsh`, the console and phase reporting
  (`phase.xsh`), the payload manifest (`payload.xsh`), the background medium
  hash (`verify-medium.xsh`), and the autoinstall and static-network boot hooks.
  Disk discovery, swap metadata, and IPv4 setup are native XSH; there are no
  installer C helpers. `/etc/laputa-installer/ci` enables the CI hook.
  `build-installer-image.xsh` installs these files into the installer root and
  adds a serial `xshi` respawn entry to `/etc/inittab`. The installer programs
  live in `/usr/lib/laputa-installer` behind a `/usr/bin/setup-laputa` wrapper.
- `laputa-fs` provides `mkfs.vfat`, `mkfs.ext4`, and `fsck.ext4`
  (`packages/laputa-fs/files/`). `mkfs.vfat` writes the tiny FAT16 ESP.
  `mkfs.ext4` is XSH, supports only the installer profile, and writes a
  journal-less ext2-style 4K-block root the kernel ext4 driver mounts; the image
  builders use it for the installer root and for every profile root. It
  normalizes ownership to root and mtimes to a fixed timestamp so image builds
  are reproducible. `fsck.ext4` only checks the superblock.
- `e2fsprogs` provides `e2fsck` and `resize2fs`. The installer runs `resize2fs`
  on the written image, offline, to fill the root partition. Repair is `e2fsck`,
  on a detached or read-only volume.

`installer/package_roots_host.xsh` plans the installer and image-tools roots
against the mirror on the host, requires every node to be an exact mirror
artifact, imports them into a fresh store under the work tree's `packages/`,
and composes both roots from that one plan. Composition is file extraction on
the host; no container writes into the work tree. The installer root is
`baselayout xsh xinit laputa-fs laputa-net e2fsprogs` with their closure, and the
tools root is `xsh laputa-fs`. Installer files are overlaid after composition.
`LAPUTA_INSTALLER_JOBS` sets import concurrency (default 4).

`build-installer-image.xsh` assembles the image from those roots and the
profile bundle (`target/laputa/PROFILE/current`): sparse files via
`Path.truncate`, the EFI fallback kernel, the payload manifest, and an installer
root sized from its contents (override with `LAPUTA_INSTALLER_ROOT_MB`;
`installer/rootfs_size.xsh` accounts for per-group metadata) formatted through
`laputa-fs`. It writes the hybrid ISO/GPT with XSH byte APIs: the ISO9660 view
exposes the selected kernel, and the GPT view two partitions, the installer ext4
root and `LAPUTA_PAYLOAD`, which holds the profile's `rootfs.ext4` unchanged and
unwrapped, with no archive step. The manifest in the installer root
(`/usr/share/laputa-installer/payload.json`) records the profile, the image's
size and SHA-256, and the SHA-256 of the profile's `generation.json`.

## Install flow

`setup-laputa`:

1. Lists disks with `linux.block_devices`, blank disks first.
2. In CI mode, takes the first disk with no partitions (QEMU's `vda`/`vdb`
   order is not assumed) and treats the install as complete if the
   deterministic target root `PARTUUID` already exists
   (`installer/disk_selection.xsh`). Otherwise it prompts unless `--disk` or
   `--auto` is given.
3. Writes a GPT with ESP, swap, and root via `linux.write_partition_table` and
   runs `linux.mkswap`. The root entry carries a placeholder PARTUUID, so a disk
   whose install is interrupted never answers to the target root. Then starts
   hashing the `LAPUTA_PAYLOAD` partition in the background against the
   manifest.
4. Formats the ESP in the background while it copies the payload image onto the
   root partition, then installs the fallback EFI kernel files on the ESP.
5. Grows the written filesystem to its partition with `resize2fs` (a failure is
   an install failure), mounts it read-only, and checks that
   `/var/lib/laputa/generation.json` is the receipt the manifest names.
6. Waits for the medium hash, which must match, then rewrites the GPT with the
   target root PARTUUID as its last step and asks for installer removal.

The installer writes nothing into the installed root: hostname, accounts,
inittab, trust state, and fstab are the generation's and its overlay's. Swap
activation and the ESP mount are not part of the generation yet; the installer
formats both partitions and leaves first-boot activation to the system.

Each phase prints one `LAPUTA_INSTALL_PHASE {json}` line on the serial console
when it finishes: `phase` (`partition`, `medium`, `esp`, `image`, `grow`,
`receipt`, `complete`), `status` (`ok` or `failed`), `ms`, and the `bytes`,
`sha256` and `expected` it measured (zero or empty when a phase has none). The
medium hash and the ESP format overlap the image write, so lines arrive in
completion order. A failure after the partition table is written zeroes both GPT headers, and the
target root PARTUUID is written only after every check passed, so the disk is
never mistaken for an installed target; the console reports it
when that cannot be done.

CI mode forces an 8M swap partition so the 128M disk fits. Normal mode uses 2x
detected memory and fails if the disk is too small for the payload image.

## Known limits

- Standalone firmware boot of the ISO is untested; the proof uses direct kernel
  boot. The proof runs on QEMU `pc` with KVM (x86_64). The aarch64 installer is
  pending macOS qualification: `e2fsprogs` is enabled for aarch64 but has not been
  planned or built, because that needs the arm64 seed, which this host cannot
  produce without emulation; see [verification limits](TESTING.md).
- The installer hashes the payload partition on the medium, not a readback of the
  target; the receipt check covers the written filesystem.
- Networking in the installer runs `ifup -a` when `/usr/bin/ifup` exists;
  otherwise the boot hook parses `/etc/network/interfaces` for static IPv4 only.
  The installed system's network comes from its generation.
- The CI test reads console markers written to `ttyAMA0` or `ttyS0`, whichever
  exists, so it does not depend on the kernel's default console. There is no
  richer guest-control protocol.

## Detached rescue guest proof

`tests/integration/rescue_guest.xsh` retains the proof. After `make build PKGS=e2fsprogs`,
it composes a rescue root from the packaged `baselayout`, `musl`, `xsh`, `xinit` and
`e2fsprogs` payloads and `guest/rescue-proof.xsh`, with no maintained-generation userspace.
It boots the maintained kernel three times with `system.rescue.rescue_plan`'s drives:
the read-only root image, one detached 32-MiB ext4 fixture, and no network device.
The guest checks that its root is read-only and that no network device exists before
it runs `e2fsck -f -p`. Status 0 (clean), 1 (a superblock free-block count made wrong, now
restored on disk) and 8 (zeroed superblock magic, left unchanged) are classified in the
guest through `system.rescue`'s `rescue_repair_argv` and `rescue_classify`, which the
proof copies into the rescue root, and the clean and repaired payloads must hash to the value below. Set
`LAPUTA_ARTIFACT_STORE` to the artifact `sha256` directory when it is not under the
checkout's `.out`. The fixtures are synthetic.

On 2026-10-29, a disposable Linux x86_64/KVM rescue image composed from the
maintained system image and packaged e2fsprogs ran an earlier three-disk version of
`guest/rescue-proof.xsh`.
Its root was read-only, its console was serial, and QEMU had no network device.
Three detached 32-MiB ext filesystems returned 0 (clean), 1 (a deliberately
incorrect superblock free-block count repaired), and 8 (destroyed superblock
magic, unrecoverable with preen). The repaired filesystem was then mounted
read-only and its payload SHA-256 matched
`9bb5b5c962e4845752dfcfb930bfcf351919828bd7713e220d48ad6df5c88081`.
The fixture payload is exactly `laputa rescue payload` followed by a newline.
No writable-mounted filesystem was repaired. The owned QEMU process was reaped.
This proves the detached rescue path for these fixtures, not arbitrary damage
recovery or the R3 acceptance milestone as a whole.

On 2026-10-30, a separate Linux x86_64/KVM proof published two verified
generation bundles whose disks deliberately lacked `/init`. The launcher
selected B twice and then fallback A. Each kernel mounted its root and panicked
because the requested PID 1 was absent. The independent rescue image still
booted with a read-only root and no network. Fresh detached fixtures returned
0, 1, and 8, and the repaired payload hash matched the value above. All four
owned QEMU processes were reaped. This demonstrates that rescue does not require
either installed generation's userspace to work. It does not restore missing
generation files or prove recovery from arbitrary disk damage.

A subsequent fixture, `guest/init-restore-proof.xsh`, repaired the known missing
`/init` symlink on a disposable copy of the broken generation. The rescue guest
mounted its detached `/dev/vdb1`, checked that its xinit hash matched the rescue
copy, restored `init -> usr/bin/xinit`, fsynced the directory, and unmounted it.
The host published the repaired copy under the new id `restored`, without
modifying either retained bundle. The launcher then booted that generation with
a private copy of the provisioned state disk. Its policy check, running receipt,
critical-service health report, and identity-preservation proof passed.

The host subsequently staged an unbootable B against `restored`. Two real B
kernel panics consumed the two attempts. The third launcher invocation selected
`restored`, which booted and passed its identity proof. All five QEMU processes
from restoration, the restored boot, and this fresh fallback run were reaped.
This is a repair of one known defect from trusted local fixture inputs; it is
not authenticated remote recovery or a general missing-file restoration tool.

The same host also qualified journaled ext4 storage on two fresh 32-MiB disks
with `guest/storage-recovery-proof.xsh` in an independent rescue image.
The fixture writes and fsyncs `payload` containing `laputa durable payload`
followed by a newline, with mode `0640`, and fsyncs its parent directory.
With `LAPUTA_STORAGE_WRITE=1`, it then repeatedly overwrites unsynced files.
The host kills the owned QEMU PID with SIGKILL after the serial marker
`LAPUTA_STORAGE_WRITING`. A second run adds `LAPUTA_STORAGE_FULL=1` and waits
for the fixture to encounter ENOSPC and emit `LAPUTA_STORAGE_FULL` before killing
QEMU. The volume under test is `/dev/vdb`; the independent system root is read-only
and networking is disabled.

For recovery, boot the same fixture without `LAPUTA_STORAGE_WRITE=1`.
It runs offline `e2fsck -f -p`, mounts the volume read-only, and requires the
payload contents and mode to match. Both runs replayed the journal and returned
e2fsck status 1, then emitted `LAPUTA_STORAGE_RECOVERED 1`. All four QEMU PIDs
were reaped. The fixture is not installed in maintained images. These results
establish the tested guest-power-loss cases, not loss of the host storage cache,
arbitrary write reordering, or recovery of unsynced writes.
