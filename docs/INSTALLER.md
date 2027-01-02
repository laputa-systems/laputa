# Laputa Installer

XSH builds a hybrid ISO from the [profile generations](QEMU.md). The x86_64
image offers both Server and Desktop. aarch64 images carry one profile, and
`INSTALLER_PROFILE=NAME` builds such an image for x86_64 too.

**A new generation starts once.** Until it is confirmed, every reset returns to the
generation that was confirmed last, even when the new kernel dies before userspace. On
x86_64 a panic, and [most hangs](#reset-without-anyone-at-the-machine), reset the machine
by themselves.

The generation is the profile build's own: the root filesystem inside
its `disk.img` and its receipt are the payload, the installer writes that
filesystem to the root partition and grows it, and the installed system's
configuration is the profile overlay. aarch64 images carry `qemu-maintained`.

## One offline image for Server and Desktop

Run `make installer-image ARCH=x86_64` with the
installer packages available in the local repository described below. This builds
both generations and writes
`target/laputa-installer-x86_64/laputa-installer-x86_64.iso`. The installer
boots the Server kernel and opens an interactive console on this medium.
It needs no network after assembly.

| Setup choice | Generation | Payload partition |
| --- | --- | --- |
| `server` | `qemu-maintained` | `LAPUTA_SERVER` |
| `desktop` | `qemu-workstation` | `LAPUTA_DESKTOP` |

Run `setup-laputa`, choose the profile and select the target disk. To
preselect a profile pass `--profile server` or `--profile desktop`.
Unattended setup requires an explicit profile on combined media. Check
the target device before using `--disk`. A blank disk can be written
immediately. A Desktop install with 4 GiB of RAM can exceed 24 GiB once
both root slots, swap and state are included. Setup checks capacity before
asking for account details and again before partitioning the target.

The live root is read-only. Temporary trees for `/etc`, `/home`, `/root`,
`/var`, `/mnt` and `/tmp` live in tmpfs. The payloads must resolve to
distinct partitions of the boot medium. Setup rechecks their identity
after the prompts and excludes the entire medium from target selection.

The Server partition carries a full compressed release pack; Desktop carries
a delta against that Server release. Both inputs are on the medium. Setup
verifies the required packs before partitioning, reconstructs the chosen
release on the target state filesystem, and verifies every written root byte
before growth. Single-profile media still carry a raw root filesystem.

The image built on 2027-01-02 is 696,256,000 bytes (664 MiB). Both offline installs pass from it
under KVM, and so do the five fault runs. To repeat the proof, with the installer packages in the
local repository:

- Image and size:
  `make installer-image ARCH=x86_64`, then
  `make installer-census` for each profile's logical, allocated, file and
  duplicate bytes, the largest packages and files, and the bytes the two profiles share.
- Offline installs:
  `make installer-qemu-test ARCH=x86_64 INSTALLER_CHOICE=server`
  and
  `make installer-qemu-test ARCH=x86_64`, which installs Desktop.
- Interrupted installs: the Desktop test with `LAPUTA_INSTALLER_TARGET_FAULT` set to
  `disconnect`, `power-cut` or `power-cut-reconstruction`. After a power cut, the firmware must
  find nothing to start on the disk, an unattended install must refuse it and leave it unchanged,
  and one with `--erase` must complete.
- Corrupted payload and recovery: the Desktop test with `LAPUTA_INSTALLER_MEDIUM_FAULT` set to
  `1` or `read-error`. Packed media reject corruption before partitioning, leaving the target
  untouched for a normal offline install afterwards.

The installer's own root (the environment that runs `setup-laputa`) comes from
the local repository, like `make root`'s, so build and publish its packages first
(`make build`, `make publish` for `baselayout xsh xinit
laputa-fs laputa-net e2fsprogs xfsprogs`). The profile build needs no repository.

### Size and time

`build-installer-image.xsh` refuses a combined image above 768 MiB. The next target is 512 MiB.

These are the times of five runs of each offline install test, on 2027-01-02, under KVM on a
shared x86_64 host with 32 cores. They are in seconds, as minimum / median / maximum.

| Step | Desktop | Server |
| --- | --- | --- |
| Install, from the start of the installer guest | 22.8 / 27.3 / 56.5 | 9.0 / 11.6 / 40.8 |
| First start from the disk | 31.1 / 34.0 / 36.7 | 15.5 / 22.3 / 55.7 |
| Second start | 25.5 / 34.0 / 52.5 | 13.7 / 15.9 / 29.1 |
| Start of the rescue system | 13.4 / 20.7 / 22.6 | 5.9 / 7.9 / 14.3 |

Other work on the host causes most of the spread: its load was between 3 and 57. One earlier
USB to SATA run took 299 s to reach the Desktop. Use medians of several runs to compare two
images, and do not make a limit from these numbers. An installation on a laptop still has to be
measured.

## Boot model

The [boot chain](BOOT.md) follows an installed disk from firmware to its desktop. This section
covers how the installer's media and disks boot.

- Every x86_64 boot the proof runs is a firmware boot: OVMF loads
  `EFI/BOOT/BOOTX64.EFI` from an ESP, with no `-kernel` or `-append`. The
  ISO's hybrid GPT carries the installer ESP (`LAPUTA_INSTALLER_ESP`), and
  `write_disk` gives the profile's `disk.img` an ESP (`LAPUTA_ESP`) after
  its root. On x86_64 the installer bundles the target's loader at install
  time and writes it to the target's ESP; on aarch64 it copies the bare
  kernel. aarch64 still boots its kernel directly with `-kernel`/`-append`.
- UEFI fallback boot passes no `LoadOptions`, so the loader on each ESP is a
  bundle: the owned `laputa-efi-stub` package's `stubx64.efi` (about 3.5 KB of
  C) with the profile's kernel and a command line appended as `.linux` and
  `.cmdline` PE sections (`system/efi.xsh`). The stub loads the `.linux`
  image from memory and starts it with `.cmdline` as its `LoadOptions`.
- The kernel's built-in command line names `root=PARTLABEL=LAPUTA_ROOT`, the
  installed target's root, and sets `XSH_LINUX_REAL=1 XSH_UNIX_REAL=1`. On
  x86_64 a loader's arguments append to it, and the last `root=` wins. The
  `disk.img` bundle carries the fixed image root identity
  `root=PARTUUID=<image_root_partuuid()>` (`system/image.xsh`), so it selects
  its own root beside an installed disk. Each installed x86_64 disk gets a fresh
  random version-4 root `PARTUUID` from the target's
  `/proc/sys/kernel/random/uuid`, and its loader is bundled at install time with
  `root=PARTUUID=<that PARTUUID> LAPUTA_INSTALLED_GENERATION=<generation id>`
  and the [words that reset a failed kernel](#reset-without-anyone-at-the-machine)
  (`system/installed_loader.xsh`). The ISO bundle carries the installer command
  line (`payload_installer_kernel_cmdline` in `installer/payload.xsh`), whose
  `root=PARTUUID=` names the ISO's embedded installer root. The installer
  root's label is `LAPUTA_INSTALLER_ROOT`, so the built-in line alone never
  boots the media. aarch64 has no EFI stub: its installed loader stays the bare
  kernel and the built-in `PARTLABEL=LAPUTA_ROOT` line still selects the root.
- The VM host adds kernel words through SMBIOS type 11 OEM strings. The stub
  appends the words of each string that starts with `laputa.cmdline-extra=`.
  `system/qemu.xsh` passes the profile proof flag and boot selection this
  way (`-smbios type=11,value=laputa.cmdline-extra=...`), so firmware boots
  keep the proofs that gate on `/proc/cmdline`.
- Native `xinit` is `/init`; there is no early userspace shim.
- Root boot without an initramfs needs the kernel's built-in default cpio to
  seed `/dev/console`, `/dev/null`, and `/dev/root`. It is a kernel build
  input, not a QEMU `-initrd`.
- A single-profile installer boots its own `vmlinuz` unless
  `LAPUTA_INSTALLER_KERNEL_SOURCE` overrides the booted file. Combined media
  reject that override. The installed ESP uses the chosen profile's kernel.
- The installed system is the profile's generation: its contents come only from
  PM packages and the profile overlay, and its receipt
  `/var/lib/laputa/generation.json` is the one the profile build wrote. The
  filesystem is receipt-identical, not byte-identical, to the root filesystem
  inside the profile's `disk.img`: `resize2fs` rewrites its metadata when it
  grows the image. Only the image
  builder runs on the host's XSH (`XSH_HOST`).

## Installed state and generation upgrades

### Disk layout

| GPT entry | Name | Holds |
| --- | --- | --- |
| 1 | `LAPUTA_ESP` | The live loader bundle, the previous one, the next one, and room to replace them |
| 2 | `LAPUTA_SWAP` | Swap |
| 3 | `LAPUTA_ROOT` | Root slot A: one generation's root filesystem |
| 4 | `LAPUTA_ROOT_B` | Root slot B, the same size, empty after an install |
| 5 | `LAPUTA_STATE` | `/etc`, `/home`, `/var` with the [kept folders](#files-saved-outside-the-state-trees), the generation images, and the activation record |

- **Two root slots.** A generation is a kernel and a root that must change together
  (R5). With one root partition, replacing the loader would change only the kernel,
  and replacing the root would overwrite the running system. With two, a loader
  bundle names one slot by that disk's own `root=PARTUUID=`, so one rename selects
  the matching kernel and root. Each slot gets a random PARTUUID at install.
- **State comes last** and takes the rest of the disk. No slot or generation change
  moves or formats it.
- **State keeps the maintained contract**, `laputa-maintained-state-1`: a `format`
  file and the `etc`, `home` and `var` trees that are bound over the root's. VM
  images keep their separate state disk. The installer seeds the trees from the
  generation it installs, then applies a first-boot document when given one.
- **Every generation declares its state format.** The image build writes
  `ACTIVATION_STATE_FORMAT` of its own checkout into the overlay metadata, which ends up as
  `state_format` in the generation receipt. `SHA256SUMS` covers the receipt, and the copy
  inside the root image must match it. The installer reads it from the medium and refuses
  another format before it touches a disk.
- **An early boot hook mounts it, not `fstab`.** `/etc` is itself on the state
  partition. A generation's `fstab` also can't name one disk's PARTUUID, and a label
  is ambiguous when two Laputa disks are attached. The hook finds the disk that
  holds the running root and takes the `LAPUTA_STATE` entry on that disk.

### State filesystem

State is XFS with reflinks, so a copy of a file or a worktree in a home directory
shares its blocks until one side changes. The kernel has XFS built in, without
quotas, realtime volumes, POSIX ACLs, online scrub or the V4 format.

- **One small package:** `xfsprogs` installs only `mkfs.xfs` and `xfs_repair`, and
  depends on musl alone. Its recipe links userspace-rcu, inih and libuuid statically
  from pinned sources. Its release must not be newer than the kernel, because a newer
  `mkfs.xfs` can enable features the kernel refuses. It doesn't recognize a foreign
  filesystem, so it always needs `-f`, which the installer passes.
- **At least 512 MiB:** `mkfs.xfs` refuses less than 300 MiB.
- **Writers must sync:** XFS doesn't write a new file out when it is renamed over an
  old one, as ext4 does. A program that replaces a file has to `fsync` it first.
- **No conversion:** a disk installed with ext4 state stops in the rescue shell. Back
  it up and install again.
- **Root slots stay ext4:** a slot is replaced whole, so reflinks gain it nothing.
- **`usr` checks the home directory, not `/`:** worktrees need reflinks where they
  live. `usr`'s Alpine host requires an XFS root as well; its Laputa host relies on
  the reflink probe of the home directory.
- **Encryption later:** the filesystem ends 32 MiB before the partition does, which
  leaves the space an in-place LUKS2 conversion needs for its header. Encryption
  also needs a way to unlock state before the hook mounts it. Neither is implemented.

### Files saved outside the state trees

**An update keeps `/etc`, `/home`, `/var`, `/root`, `/opt`, `/srv`, `/mnt` and `/usr/local`.**
The last five live in `/var/laputa-kept`, so the [daily backup](BACKUP.md) covers them, and
early boot binds each over its place once the state trees are mounted
(`system/kept_files.xsh`). They are mounted without set-user-ID rights and device files, as
`/home` is. A disk that is mounted inside one, such as a backup disk at `/mnt/backup`, isn't
visible below `/var/laputa-kept`, so the backup doesn't read its own repository. An image can't
ship files there, because the bind would hide them, and the image build refuses one that does.
VM images don't have these folders on their state disk.

Before it binds them, early boot looks into both root slots for files that a person saved there:
under a system without this, or in a boot that could not bind them. It copies them with their
owners, modes, links, times and extended attributes. It changes nothing in the slots.

- **Each file is copied once.** `/var/laputa-kept/.taken/GENERATION` lists what was copied from
  a slot and when each file last changed. A file that you then delete or edit stays that way.
  Only what changes later in the slot is looked at again.
- **The last change wins and nothing is lost.** When a file was changed in two systems, the one
  that changed last gets the place. The other goes to `/var/laputa-saved`, below the name of its
  generation or below `kept`, and the console names it.
- **A link is left alone.** When `/opt`, for example, is a link in a slot, nothing is copied from
  it, and the console names it. In the running slot it keeps leading where it did.
- **A cut copy starts again.** The files get their places only when all of them are on disk.
- **A long copy is announced** on the console. The watchdog is kept alive meanwhile. The boot
  of a new generation is counted before it, so a power cut during the copy starts the old
  generation again, and the next activation finishes the job.
- **Without room** the boot goes on, and `LAPUTA_STATE_NOTICE` says what is missing. The files stay
  in their slot, and the next boot tries again. Until the first copy succeeds, the folders are
  the slot's own.
- **After a rollback** to a generation without this, its own slot's folders are back as it left
  them. What you save there is copied at the next update.

**Everything else in the root belongs to one generation.** A change to a file under `/usr`, or a
folder of your own in `/`, stays in its slot when the next generation starts, and the update
after that overwrites the slot. So `activate` looks for such files first, in the running slot and
in the one it has to overwrite. When it finds any, it names them, changes nothing and stops. A
new folder is named once for all it holds. Files that early boot already copied don't count.
`rollback` does the same for a slot it has to overwrite. There are two ways on:

- Move the files to a folder that an update keeps.
- Add `--save-files`. It copies them to `/var/laputa-saved/GENERATION`, with owners, modes,
  links, times and extended attributes, and then goes on. `GENERATION` is the start of the
  name of the generation they came from. The new system doesn't put them back in place. A copy
  that fails is removed again, and the update stops. Delete the copies when you no longer need
  them. The backup covers them too, but not the files in their old places.

How it tells them apart: the image writer gives every inode the same change time
(`packages/laputa-fs/files/mkfs.ext4.xsh`), and the kernel gives an inode the current time
whenever its contents, name, owner or mode change. A shipped file that a person deleted isn't
named. Neither are `/.cache` and `/root/.cache`, which programs fill by themselves, nor what
lies in the slot's own `/etc`, `/home`, `/var`, `/dev`, `/proc`, `/run`, `/sys` and `/tmp`,
which are mounted over or hold nothing across a restart.

**The first update that brings this** is still run by the older program. Nothing is lost: the new
system finds the files in the old slot and puts them in their places at its first boot. An
older program that doesn't name files elsewhere, such as under `/usr`, says nothing about them.
They stay in the old slot until the next `activate`, which names them. Don't update twice with a
program that names nothing: after two updates the files are gone.

If the other slot can't be read, `activate` stops, because it can't know what is in there. Repair
it with `e2fsck`. If that fails, deleting its record in
`/run/laputa-state/generations/slots` gives up whatever it held.

### Damaged state

The hook mounts the partition, and the kernel replays the log that a power loss left.
Nothing repairs it automatically. If the partition is missing, holds no XFS, can't be
mounted, or has the wrong format file, the hook prints `LAPUTA_STATE_RESCUE` with the reason and the device, mounts no
state, starts no service, and opens a root shell on the console. If a mount can't be undone,
the console says which one. Leaving the shell
reboots. It never formats the partition or continues with empty state. The shell needs
no password: whoever holds an unencrypted disk can already read it.

`xfs_repair DEVICE` repairs an unmounted partition. It refuses one whose log still has
changes to replay. If mounting can't replay that log, `xfs_repair -L DEVICE` discards it
and loses the last changes.

A full state partition is not damage, and any user can fill it. Mounting writes nothing to
it: the running generation's receipts are bound over `/var/lib/laputa` from copies in
`/run`, and its package database from the root slot. If a mount point is missing and there
is no room to create it, the boot continues and prints `LAPUTA_STATE_NOTICE`.

### Activation

`system/activation.xsh` stays the only state machine. Its record and images live in
`generations/` on the state partition, where a slot change can't roll them back.
Only root can open that directory. `activate`, `rollback`, `confirm` and the
early boot hook each hold one exclusive lock on it from reading the record to their last
write, and a second command fails at once. The installer records the generation it installs as the first current one, with its
kernel and root image. A generation is identified by the digest of its receipt and its
kernel together. `laputa-generation` runs on the installed system:

1. `activate BUNDLE` takes a published profile bundle directory (`generation.json`,
   `vmlinuz`, `disk.img`), checks each file against the bundle's `SHA256SUMS`, publishes its kernel and root image, and admits it.
   First it refuses, before it writes anything, a bundle whose receipt declares another state
   format than the running system has, or none. No generation can convert the shared state,
   because the fallback could no longer read it. Then it stops when it finds
   [files saved outside the state trees](#files-saved-outside-the-state-trees).
2. It writes the root image to the slot that is not running, reads the device back and
   compares it with the image, grows the filesystem, runs `e2fsck -fn` on it, and checks
   the receipt there. It refuses if the live loader doesn't name the running slot.
3. It writes the candidate's loader as `NEXT.EFI`, records the generation as pending, and
   has the firmware start that file at the next boot only (below). `BOOTX64.EFI` keeps
   naming the confirmed generation.
4. `confirm`, run on the candidate, makes it current, keeps the old generation as the
   fallback, and replaces `BOOTX64.EFI` (below). The next boot after an unconfirmed
   candidate is the confirmed generation again.
5. `rollback` abandons a candidate, or has the firmware start the retained fallback of
   a confirmed generation once, without a new bundle. Only confirmation changes the
   confirmed current and retained fallback, so an unconfirmed rollback returns to the
   confirmed generation and keeps the fallback selectable for another attempt. A staged
   fallback needs `confirm`.
6. `status` prints the running generation, its slot, and the record.

The early boot hook settles every boot after it mounts state:

- **The candidate is running:** it records the boot. If it can't, for example because
  state is full, it prints `LAPUTA_GENERATION_UNCOUNTED` and reboots into the confirmed
  generation, because a candidate that can't be recorded can't be confirmed.
- **The confirmed generation is running while a candidate or rollback is pending:** the
  pending generation was not confirmed. The hook drops it, prints
  `LAPUTA_GENERATION_FELL_BACK` and says why: it ran and wasn't confirmed, never reached
  its early userspace, was never started by the firmware, or lost its boot entry. The boot
  continues, also when state takes no record.
- **The live loader names the running generation, but the record names another:** a
  `confirm` was cut. The hook replaces the loader, prints
  `LAPUTA_GENERATION_RESTORED` and reboots.

If that fails, it prints `LAPUTA_GENERATION_ERROR` and the boot continues. Running
`activate`, `rollback` or `confirm` again after an interruption finishes the operation.

### Updating over the network

`laputa-update` gets a release from static storage and hands it to the same activation:

- `check` shows the newest release that this machine can install.
- `install` downloads and rebuilds that release, and boots it once. `laputa-generation confirm` keeps it there.
- `verify` fails when the running generation reads a release head and can't use it. `confirm` runs it and warns, because such a generation can't replace itself.

It checks the activation record, saved files, firmware and free space before the download. Then it downloads one pack
made for the running generation, or the whole release when there is no such pack or the kept image is damaged. Run it
again after an interruption: it goes on with the part it has. A release that did not stay is offered again only when you name it.

`/etc/laputa/update.json` or `/usr/lib/laputa/update.json` holds the settings, and the first one that exists counts. Without
one, the machine follows no head and `laputa-update` says so:

- `head`: the name of the head to follow, such as `stable`
- `origins`: the copies of the store in order of preference, each with the URL prefixes `heads` and `objects`
- `roots`: the root public keys the machine trusts

What the client accepted and downloaded is in `generations/update/` on the state partition. The
[distribution design](rfc/LAP-256-distribution.md) describes the store, keys and packs.

### Starting a loader once

`system/boot_next.xsh` writes two UEFI variables through `efivarfs`: a boot entry
`Laputa candidate` for `\EFI\BOOT\NEXT.EFI` on this disk's ESP, and `BootNext`, which
names it. Firmware deletes `BootNext` before it starts the entry, so any reset after that
boots the default again. The entry stays outside `BootOrder`, so nothing else starts it.
Its number is 0080 or higher: EDK2 numbers the devices it finds with the lowest numbers
missing from `BootOrder` and overwrites an entry that has one.

What firmware does decides whether an activation is safe, never whether the machine boots:

| Firmware | Result |
| --- | --- |
| Keeps its variables (OVMF with a writable store) | The candidate starts once. No other boot entry is needed, so a disk booted by its removable-media path works. |
| Offers no variables (not started by UEFI) | `activate` is refused before it changes anything. |
| Accepts writes and loses them at power-off (OVMF with a read-only store) | It can't be told apart within one boot: writes read back correctly and even survive a warm reset. After a power-off the confirmed generation boots and reports the lost entry. Further activations are refused until an entry outlives a restart. |
| Ignores `BootNext` | The confirmed generation boots, reports it, and withdraws the request. |

### Reset without anyone at the machine

Every installed x86_64 loader carries two kernel words
(`system/installed_loader.xsh`):

- **`panic=30`** reboots 30 seconds after a panic, which leaves the message readable.
- **`softdog.soft_active_on_boot=1`** starts the kernel's software watchdog during boot. It
  resets the machine after 60 seconds unless userspace keeps it alive. It needs no device,
  and the word does nothing on a kernel without the driver.

Confirmed generations carry them too, because `confirm` renames the loader that was tested
instead of writing another. A confirmed generation that always panics therefore restarts in a
loop instead of stopping at the message.

The early boot hook starts `generation-watchdog.xsh` before it checks the state filesystem.
That program keeps the watchdog alive until state is mounted, and then for as long as the
running generation is unconfirmed. Once the generation is confirmed it stops the watchdog, so a
confirmed system that is only slow is never reset. If the program dies on an unconfirmed
generation, or the system stops running processes, the machine resets within 60 seconds.
Shutdown ends the program too, so an unconfirmed generation has the same time to shut down.

| Watchdog | Coverage | Outcome |
| --- | --- | --- |
| UEFI `SetWatchdogTimer`, armed by the stub | It stops at `ExitBootServices`, before the kernel proper runs. Firmware already arms it for five minutes when it starts a loader. | Rejected: adds nothing |
| A chipset driver (`iTCO_wdt`, `sp5100_tco`) | It survives a CPU that stops completely, but these drivers do not start the timer when they probe. The stub would need code for each chipset. | Rejected for now |
| `softdog`, started by the kernel | Everything after early kernel initialization while the boot CPU still takes timer interrupts. The `linux` recipe starts it before the device drivers; upstream starts it after most of them. | Chosen |

These hangs still wait for someone to reset the machine:

- in the kernel before `core_initcall`, which is before any device driver;
- a CPU stuck with interrupts off, if it is the one that runs the watchdog's timer, or
  hardware that stops completely;
- in the last step of a restart, after the kernel has stopped the watchdog;
- in a confirmed generation, once the hook has released the watchdog.

A candidate that runs but doesn't work is not a hang. It stays up until someone confirms it or
resets it. The rescue shell waits for its operator. An upgrade from a generation built before
these words existed starts the candidate without them.

### Loader replacement

All files are in `EFI/BOOT` on the ESP, which is mounted only for the operation.
`activate` and `rollback` write the new bundle to `NEXT.EFI`, sync it, and read it back.
`confirm` checks that `NEXT.EFI` is the running generation's loader, records the
confirmation, and then replaces the live loader:

1. Copy `BOOTX64.EFI` to a temporary name, sync it, and rename it to `PREVIOUS.EFI`.
2. Rename `NEXT.EFI` over `BOOTX64.EFI` and sync, holding the old file open.
3. Close the old file and unmount.

FAT has no journal. Renaming over a file normally frees its clusters at once, and the
freed clusters could reach the disk before the new directory entry does, leaving
`BOOTX64.EFI` pointing at nothing. An open file keeps its clusters until step 3. Every
sync is a `syncfs` and an `fsync`, because on FAT only `fsync` flushes the drive's cache. A
cut at any step therefore leaves the old loader or the new one, each complete, and
the slot it names intact. The ESP must hold four bundles for a moment, so the CI target ESP grows
from 16 to 48 MiB.

### Limits

- Some hangs [need a manual reset](#reset-without-anyone-at-the-machine).
- Every installed ESP has the same partition GUID. With two Laputa disks attached, the
  firmware can look for `NEXT.EFI` on the wrong one. It then boots its default.
- A cut while a loader is copied or written can leave unreferenced clusters on the ESP. The next
  replacement reuses the file names but not those clusters, and nothing runs `fsck.vfat`,
  so many cuts in a row could fill the ESP. Replacement then fails and the live loader stays.
- State needs room for the retained images and one more. The installer sizes it for four.
  `activate` compares the free space first, says how much is missing, and leaves 64 MiB for
  programs that are running.
- When the stored copy of the running generation is damaged, `activate` says so and goes on.
  A new generation that doesn't work still gives way to the old one, which is in its slot,
  but `confirm` then keeps no earlier generation for `rollback`.
- Activation is x86_64 only. The aarch64 installed loader is a bare kernel whose
  built-in line names `LAPUTA_ROOT`, so it can't select slot B. It gets the same
  layout and state partition.
- `/etc` belongs to the state partition, so a new generation's changed defaults in
  `/etc` don't reach an installed system. VM images have the same limit. The
  [Workstation desktop](TINYLAND.md#workstation-desktop) keeps its defaults in `/usr/share`
  for that reason.
- Bundles are trusted because root supplies them. `SHA256SUMS` finds damage, not
  tampering. Signed delivery is R4.

## Firmware boot decision

UEFI fallback boot runs `EFI/BOOT/BOOTX64.EFI` with no `LoadOptions`. The
installer media and the installed disk boot the same kernel but need different
roots, and the proofs need host-supplied kernel words. Three ways to give a
fallback-booted kernel its command line were compared:

| Option | Fit with the existing code | Outcome |
| --- | --- | --- |
| A second built-in command line: a kernel build per root | The ISO would stop booting the profile's own kernel, the `linux` package would encode the installer's PARTUUID, each build costs about 9 minutes (554 s in the world rebuild below), and the proof flag would need yet another kernel. | Rejected |
| A loader that reads the kernel and a command line file from the ESP and passes `LoadOptions` | The loader needs device paths, file I/O, and two ESP files kept in step. | Rejected |
| A UKI-style bundle: a stub with the kernel and command line as PE sections | One file per ESP. The command line is fixed when the image is built, beside the image it names. The stub is owned C built with the packaged `llvm-toolchain`. | Chosen |

The installed disk uses a bundle whose `.cmdline` names that disk's fresh root
`PARTUUID`, bundled at install time; it also lets SMBIOS extras reach the
kernel and the profile proof gate on `/proc/cmdline`. On aarch64 there is no
stub, so the installed loader remains the bare kernel and the built-in
`PARTLABEL=LAPUTA_ROOT` line selects the root. systemd-stub was not considered:
it is an external dependency many times the size of the stub.

Measured on 2026-12-19 on the shared x86_64 host (24 CPUs, heavily loaded),
inside an 8-CPU slot:

- The stub is 3,584 bytes. A bundle adds 4,096 bytes to the 9,831,424-byte
  kernel, so the 16 MiB CI target ESP fits it. The media ESP is 12 MiB.
- Bundling takes about 28 ms; writing a 12 MiB ESP with `mkfs.vfat` and
  `fat-put` about 2 s. The installer's `esp` phase took 1,595 ms.
- Boot to the profile ready marker, `disk.img`, three alternating rounds:
  direct kernel 29.7, 29.1, and 27.0 s; firmware 28.2, 29.3, and 29.3 s. The
  difference is within the host's noise.
- `make installer-qemu-test` took 97.4 s: image build 24.7 s, install 14.1 s,
  installed disk ready 30.0 s, and `disk.img` ready 27.4 s. The
  direct-kernel proof took 60 to 74 s on this host and did not boot
  `disk.img`; without that boot the firmware run took 70 s.

## Entry points

`ARCH` defaults to the host's and `REPO_URL` to `file://$HOME/.local/share/laputa/mirror`. The
installer QEMU harnesses take the host target and QEMU executable from
`vmlib.vm`'s `vm.host_target`/`vm.qemu_config`, build their command lines in
`system/qemu.xsh`, and supervise the installer guest with `vm.start`,
`vm.watch` and `vm.stop`; failures print the tails of the serial console and
QEMU logs. The manual harness is aarch64-only, requires an aarch64 host, and
receives `REPO_URL` as `LAPUTA_REPO_URL`. Variables are read in
`build-installer-common.xsh`, `build-installer-image.xsh`,
`installer-qemu-test.xsh`, `installer-generation-test.xsh`, `installer-update-test.xsh`, `installer-disk-test.xsh`,
and `installer-qemu-manual.xsh`.

- `make installer-profile` builds `INSTALLER_PROFILE` through `laputa build`; the
  other installer targets depend on it, and a warm profile build is a no-op.
- `make installer-image` builds the selected ISO at
  `target/laputa-installer-ARCH/laputa-installer-ARCH.iso` and extracts the
  matching kernel, which aarch64 boots directly.
- `make installer-qemu-test` boots the ISO with a blank virtio disk sized from
  the profile's root image plus 256 MiB of growth (`LAPUTA_INSTALLER_GROWTH_MB`)
  and waits for `LAPUTA_INSTALLER_CI_OK`. `LAPUTA_INSTALLED_MEMORY` overrides the profile's
  guest memory for the boots of the installed disk. It then requires one successful
  `LAPUTA_INSTALL_PHASE` line per phase, requires the receipt the installer read
  back from the installed root to equal the SHA-256 of the profile's
  `generation.json`, runs the packaged `e2fsck -fn` on the grown root
  partition and `xfs_repair` on a copy of the state partition, and boots the installed disk through `system/qemu.xsh` with the
  profile's proof flag (`system/installed_state_proof.xsh`):
  - The first boot writes a token to a file in `/etc`, `/home` and `/var`, each
    checked to be on the state partition. The unprivileged user then copies a file in its
    home directory with `cp --reflink=always`, and the copy must take no space until it changes. The boot runs to the profile's ready marker. A
    maintained guest then reboots through PID 1; a development guest loses power.
  - The second boot, of the same disk, must find the token in all three files. A
    maintained guest also runs to its success marker, which compares its identity
    files with the first boot's. Its first boot must unmount everything at shutdown, so
    between the two boots `xfs_repair` must find no log to replay.
  - The third boot, of a disk as installed, has a damaged primary superblock on the state
    partition. It must print `LAPUTA_STATE_RESCUE` and never the ready marker, evaluate
    an expression typed into the rescue shell, repair the partition with `xfs_repair`
    there, and reboot when the shell exits. The fourth boot must reach the ready marker.

  `qemu-maintained` and `qemu-developer` are installed with `tests/integration/fixtures/first-boot.document`,
  whose operator is the unprivileged user of the [installed Developer drill](SELF-HOSTING.md#build-xsh-on-an-installed-developer-disk).
  On x86_64 every boot
  is a firmware boot through OVMF (`edk2-x86_64-code.fd` and
  `edk2-i386-vars.fd` from QEMU's `share/qemu`), and the profile's `disk.img`
  boots the same way after the installed disk. It prints each QEMU command
  line (`installer qemu argv:`, `installed disk qemu argv:`, `profile disk qemu
  argv:`). The boots use overlays or `snapshot=on` drives, so the installed disk is
  left as installed. It ends with a `LAPUTA_INSTALLER_TIMING {json}` line:
  `boot` (`firmware` or `kernel`), `build_ms`, `install_ms`, `ready_ms`,
  `restarted_ms`, `rescue_ms`, `disk_ready_ms` (0 on a kernel boot), `total_ms`, and the SHA-256 of the installer image. x86_64 runs under KVM.
  The installer guest keeps `pc` under KVM and `-cpu max` through the
  installer shim in `system/qemu.xsh`; the installed disk and profile disk
  boot through the host target's `q35` with `-cpu host`. Logs:
  `target/laputa-installer-ARCH-qemu/qemu-installer.log` (serial console) and
  `qemu-installer-qemu.log` (QEMU diagnostics), plus the profile's
  `console.log` and `qemu.log` under `target/laputa/INSTALLER_PROFILE/`.
- `LAPUTA_INSTALLER_TOPOLOGY=usb-sata make installer-qemu-test ARCH=x86_64` installs from a
  read-only USB stick to an AHCI SATA disk without network, then boots that disk alone to the
  profile's ready marker. The guest is a two-processor Broadwell with 4 GiB under software emulation,
  so its times say nothing about a laptop. The reboot has a network that answers DHCP and reaches
  nothing outside. Give each run an empty `LAPUTA_INSTALLER_WORK`, because the proof refuses an
  existing target, and raise `LAPUTA_INSTALLER_QEMU_TIMEOUT` to 3600.
- `LAPUTA_INSTALLER_TARGET_FAULT=disconnect make installer-qemu-test` starts
  `qemu-nbd` on a private Unix socket with a fresh disposable disk. It uses
  read-only installation media and disables the guest network. The harness
  caps this disk at 32 MiB/s so it can interrupt a write between guest syncs.
  Once the root superblock matches the source and QMP shows the copy advancing,
  the harness stops the disk server. It requires a failed write on the target,
  one installer failure and no completed image phase. A timeout fails the test.
  `LAPUTA_INSTALLER_TARGET_DISCONNECT_OK` gives the serial log path. The test
  cannot verify partition-table cleanup while the disk is disconnected.
  Use `disconnect-esp` to interrupt boot file writes after image verification,
  `disconnect-grow` to interrupt root A expansion after boot file installation,
  or `disconnect-state` to interrupt state formatting or seeding after the
  receipt check. Each requires QMP write progress during that phase, a failed
  target write after disconnection and a guest write error in the selected
  partition. For growth, the serial log must end the completed phases at ESP.
  A partial serial line restarts the write observation. The default growth is
  256 MiB. Set `LAPUTA_INSTALLER_GROWTH_MB=8192` to exercise a larger target.
  The ESP check does not cover the earlier format that runs during image copy.
  Select one fault per run. The modes `esp`, `root` and `state` inject a write
  error while the disk stays connected.
- `make installer-generation-test SECOND_BUNDLE=DIR` (x86_64) proves activation on copies
  of the disk the last `installer-qemu-test` left (`system/installed_generation_proof.xsh`).
  DIR is a published bundle (`target/laputa/PROFILE/current`) of the same profile whose
  kernel release and root both differ. In the guest it activates that generation, boots
  and confirms it, rolls back, and confirms the first one, checking `uname -r`, the root
  device, and the state token on every boot. Each copy
  of the disk keeps its own firmware variables from one boot to the next. Further stages:
  - An unconfirmed candidate runs once, and the next boot is the confirmed generation. The
    same holds when the power goes as soon as that boot says it fell back.
  - A candidate whose kernel panics because its `/init` can't run is followed by the
    confirmed generation, which then activates a sound candidate. The proof makes that
    bundle from DIR by breaking `/init` in the image. The guest resets itself; the proof
    does not stop QEMU.
  - A candidate whose kernel hangs before userspace, on a disk that never answers, and one
    whose watchdog program is stopped, both reset themselves and are followed by the
    confirmed generation.
  - An unconfirmed candidate that works stays up for longer than the watchdog's 60 seconds.
  - Firmware whose variables are lost at power-off keeps the confirmed generation and
    refuses activations until it keeps an entry. A boot without UEFI firmware refuses one too.
  - A bundle that declares another state format is refused, and the first generation boots.
  - A file saved under `/usr/share` stops an activation, which names it. With `--save-files` it
    goes on, and the next generation finds the copy. Files saved in `/root` and
    `/usr/local/bin` are in their places there.
  - A candidate that starts on a full state filesystem falls back, and the first
    generation boots on that filesystem.
  - After a cut halfway through a slot write, or at either step of writing `NEXT.EFI`, the
    first generation boots and a second activation succeeds.
  - At every step of the replacement in `confirm` it stops the guest and kills QEMU.
    Before the rename the old generation boots, finishes the replacement and reboots into
    the new one; after it the new one boots (either, between the rename and its sync).

  Killing QEMU loses the guest's page cache, not the host's: it does not
  model a drive that loses or reorders writes it has acknowledged.
- `make installer-update-test` (x86_64) proves `laputa-update` on copies of the same installed disk
  (`system/installed_update_proof.xsh`). It publishes the installed release and two more to a store,
  made from the same build with another byte of white space in the receipt, and serves the store on
  loopback with `tests/system/fixtures/static_store.xsh`:
  - Power cuts in the middle of the download, at the start of the rebuild and halfway through the slot write each leave the
    first release, and a second `laputa-update install` reaches the second one.
  - After a cut as the firmware starts the candidate, the first release runs again, and naming the second one installs it.
  - An update by a delta downloads that pack and nothing else. The second release's own client then installs the third.
    The first client cannot install the third release, so the second one also shows the way through the release between.
  - A machine whose kept image is damaged downloads the whole release. The first address in its settings does not answer and
    the second has an expired head and no objects, so all of it comes from the third.
  - `laputa-update` names the reason and changes nothing for a head with another byte, an unknown root key, an expired head,
    an older head, no connection, damaged packs and a state partition without room. The machine can update afterwards.
  - A thief's head with the highest serial hides every update. A head with a new release key ends that. It offers the
    third release to the first client too, and the machine installs it.
  - No update takes 256 MiB of memory.
- `make installer-disk-test` is the cached installed-disk proof for x86_64
  firmware boots. It builds the installer ISO through the same shared
  `system/installer_proof.xsh` build and install checks as
  `installer-qemu-test`, then keys one base under
  `target/laputa-installer-ARCH-qemu/bases/<key>/` by the generation receipt,
  installer ISO and kernel SHA-256 values, and the target disk shape. A cold
  miss installs into a `.staging-*` directory beside the bases, converts the
  installed raw target to `base.qcow2`, seals it by booting an overlay of the
  staged base to the `LAPUTA_BOOT_MARKER` and `LAPUTA_BOOT_PROBE_READY`
  markers, requests PID 1 poweroff, and requires the clean `reboot: Power down`
  exit. Only then does it atomically rename staging to the base directory; an
  interrupted install or an uncleaned shutdown leaves no accepted base. The
  base and vars file are hashed against the manifest before and after the
  scenarios. The parent writes a plan and runs two scenario children at once,
  each on its own `qemu-img`-created qcow2 overlays through `vmlib.vm.overlay`
  and its own copy of the OVMF vars template: `boot` boots the installed base
  through OVMF to the profile ready marker, and `both` attaches the installed
  base and the profile's `disk.img` together and boots each first in turn. Each
  boot asserts the serial `LAPUTA_BOOT_MARKER` identity and mounted root device
  and argument, plus QMP `query-blockstats` read bytes and operations for the
  root disk (and the installed read above the secondary in `both`); screenshots
  are captured only on failure. The proof prints `LAPUTA_INSTALLER_BASE` with
  the unchanged base hashes and `LAPUTA_INSTALLER_TIMING` with `cold_ms` and
  `warm_ms`; no time gate is applied. Logs are under
  `target/laputa-installer-ARCH-qemu/scenarios/`. It reads the root device from the boot
  probe in the profile's image, so it refuses `qemu-workstation`, whose image has none.
- `make installer-qemu-manual` is aarch64-only and requires an aarch64 host
  regardless of `ARCH`. It builds a non-CI image under
  `target/laputa-installer/`, boots the kernel directly with the
  `payload_installer_kernel_cmdline` body (overridable by
  `LAPUTA_KERNEL_CMDLINE` or `LAPUTA_INSTALLER_KERNEL_CMDLINE`), and starts
  QEMU with stdio serial and no monitor, so `^C` interrupts QEMU. In the guest
  run `setup-laputa` (`setup-laputa --ci` for a CI-sized disk). The target sets
  the XSH module path and passes `REPO_URL` and `INSTALLER_PROFILE` to the image
  builder. The aarch64 installer packages must be published to the
  repository.

## Components

- `installer/` holds `setup-laputa.xsh`, the partition layout (`disk_layout.xsh`), the
  state seeding (`state_seed.xsh`), the desktop user's password (`desktop_account.xsh`), its time zone (`time_zone.xsh`), the console and phase reporting (`phase.xsh`), the payload manifest (`payload.xsh`), the background medium
  hash (`verify-medium.xsh`), and the autoinstall and static-network boot hooks.
  Disk discovery, swap metadata, and IPv4 setup are native XSH; there are no
  installer C helpers. `/etc/laputa-installer/ci` enables the CI hook.
  `build-installer-image.xsh` installs these files into the installer root,
  ships `system/efi.xsh`, `system/first_boot.xsh`, `system/installed_state.xsh`, their
  imports and the `installer/rootfs_size.xsh` both sizing paths use under
  `/usr/lib/laputa-installer` with `XSH_MODULE_PATH` naming that
  directory, and adds a serial `xshi` respawn entry to `/etc/inittab`. The
  installer programs live in `/usr/lib/laputa-installer` behind a
  `/usr/bin/setup-laputa` wrapper.
- `laputa-fs` provides `mkfs.vfat`, `mkfs.ext4`, and `fsck.ext4`
  (`packages/laputa-fs/files/`). `mkfs.vfat` writes the tiny FAT16 ESP.
  `mkfs.ext4` is XSH, supports only the installer profile, and writes a
  journal-less ext2-style 4K-block root the kernel ext4 driver mounts; the image
  builders use it for the installer root and for every profile root. It
  normalizes ownership to root and mtimes to a fixed timestamp so image builds
  are reproducible. `fsck.ext4` only checks the superblock.
- `e2fsprogs` provides `e2fsck` and `resize2fs`. The installer runs `resize2fs` on the
  written image, offline, to fill its root slot. Repair of a root slot is `e2fsck`, on a
  detached or read-only volume.
- `xfsprogs` provides `mkfs.xfs`, which formats state, and `xfs_repair`.

`installer/package_roots_host.xsh` plans the installer and image-tools roots
against the repository on the host, requires every node to be an exact repository
artifact, imports them into a fresh store under the work tree's `packages/`,
and composes both roots from that one plan. Composition is file extraction on
the host; no container writes into the work tree. The installer root is
`baselayout xsh xinit laputa-fs laputa-net e2fsprogs xfsprogs` with their closure, and the
tools root is `xsh laputa-fs`. Installer files are overlaid after composition.
`LAPUTA_INSTALLER_JOBS` sets import concurrency (default 4).

`build-installer-image.xsh` assembles the image from those roots and the
profile bundle (`target/laputa/PROFILE/current`): sparse files via
`Path.truncate`, the media's EFI fallback loader, the installer payload files
(the manifest plus, on x86_64, the EFI stub and kernel to bundle at install
time, or on aarch64 the bare installed loader), and an installer root sized
from its contents (override with `LAPUTA_INSTALLER_ROOT_MB`;
`installer/rootfs_size.xsh` accounts for per-group metadata) formatted through
`laputa-fs`. It writes the hybrid ISO/GPT with XSH byte APIs: the ISO9660 view
exposes the selected kernel. Single-profile GPT media contain the installer
ext4 root, `LAPUTA_PAYLOAD` holding the unchanged root filesystem, and, when
the profile carries `laputa-efi-stub`, the installer ESP. Combined x86_64
media instead contain `LAPUTA_SERVER` and `LAPUTA_DESKTOP` packs as above.
The `laputa-installer-payload-2` manifest in each payload directory records
the profile, image size and SHA-256, receipt SHA-256, and, for a pack, its
size and SHA-256 and the reconstructed kernel's size and SHA-256. The reader
rejects other manifest formats.

## Install flow

`setup-laputa`:

1. Resolves the selected generation, then lists disks and identifies blank
   targets, partitions, filesystems, the installer and devices in use.
2. Chooses the target. It never writes to the installer medium or a disk in use. `--auto`
   and `--ci` take the first blank disk and otherwise fail. A disk that holds anything is
   erased only with `--erase`, or after the operator types its device name at the prompt.
   `--auto --erase` without `--disk` takes a blank disk if there is one, otherwise the
   first disk it may erase. Right before writing the partition table it asks the kernel to
   reread the old one, which fails while anything has the disk open. CI mode treats the install as complete when a partition
   has the finished root name `PARTNAME=LAPUTA_ROOT` in its uevent
   (`installer/disk_selection.xsh`), so `LAPUTA_ROOT_INCOMPLETE` does not
   match.
3. For an image with a desktop, asks twice for the desktop user's password without showing
   it, until both answers are the same and not empty. If the image has time zones, then asks
   for one until the answer names one or is empty; a region alone lists its places. `--auto`
   and `--ci` ask nothing: the user has no password and the clock shows UTC.
4. Generates a fresh version-4 `PARTUUID` for each root slot and for state from the kernel's
   `/proc/sys/kernel/random/uuid`, rejecting the placeholder and the image root
   identity, then writes the five-partition GPT via
   `linux.write_partition_table` and runs `linux.mkswap`. The slot A entry carries
   a placeholder PARTUUID, so a disk whose install is interrupted never answers
   to the target root. For combined media, the required packs were already
   checked and are reconstructed on the formatted state partition. For raw
   media, it starts hashing the selected payload partition in the background.
5. Formats the ESP in the background while it copies the payload image onto the
   root partition. It flushes the root device, drops its cache and hashes exactly
   the image bytes read back from the target against the manifest before growing
   the filesystem or publishing the final GPT. It then writes the fallback EFI loader on the ESP: on x86_64 it
   bundles the payload's stub and kernel with `root=PARTUUID=<target PARTUUID>`
   and the generation id as `EFI/BOOT/BOOTX64.EFI`; on aarch64 it copies the bare kernel as
   `EFI/BOOT/BOOTAA64.EFI`.
6. Grows the written filesystem to its partition with `resize2fs` (a failure is
   an install failure), mounts it read-only, and checks that
   `/var/lib/laputa/generation.json` is the receipt the manifest names.
7. Formats the state partition with `mkfs.xfs` if it is not already mounted,
   copies the installed root's `/etc`, `/home` and `/var` into it, and applies the first-boot document (`system/first_boot.xsh`)
   when there is one: `--first-boot FILE`, or the one the medium was built with
   (`LAPUTA_INSTALLER_FIRST_BOOT`). On x86_64 it also retains the kernel and root image as
   the current generation. The document is parsed before any disk is touched. The hash of
   the desktop user's password goes into the copied `/etc/shadow`, and
   `lock-at-start yes` into `/etc/tinyland/desktop.conf`, so the installed desktop starts
   locked. The chosen time zone becomes the link [`/etc/localtime`](TINYLAND.md#start-copy-capture-and-lock). `/etc/doas.conf` then [asks for that password](TINYLAND.md#start-copy-capture-and-lock).
   `--ci` also copies the proofs' boot hooks from the CI medium into `/etc/rc.d`; no profile
   image and no other medium has them.
   The package database stays on the root slot, beside the files it describes.
8. Requires the medium hash to match, then rewrites the GPT with the
   same target root PARTUUID it bundled as its last step and asks for installer
   removal.

The installer writes nothing into the installed root: inittab, trust state, and fstab
are the generation's and its overlay's, and a first-boot document changes only state. Swap
activation and the ESP mount are not part of the generation yet; the installer
formats both partitions and leaves first-boot activation to the system.

Each phase prints one `LAPUTA_INSTALL_PHASE {json}` line on the serial console
when it finishes: `phase` (`partition`, `medium`, `esp`, `image`, `grow`,
`receipt`, `state`, `complete`), `status` (`ok` or `failed`), `ms`, and the `bytes`,
`sha256` and `expected` it measured (zero or empty when a phase has none). The
medium hash and the ESP format overlap the image write, so lines arrive in
completion order. A failure after the partition table is written zeroes both GPT headers, and the
fresh target root PARTUUID (the one bundled into the ESP loader) is written
only after every check passed, so the disk is never mistaken for an installed
target; the console reports it when that cannot be done.

CI mode forces an 8M swap partition and a 48M ESP to keep the disk small. Normal mode
uses 2x detected memory for swap. Each root slot takes an eighth of the space after
swap, but at least the payload image and 256 MiB and at most 16 GiB, and state takes
the rest. The installer refuses a disk whose state partition would be smaller than
four payload images and 512 MiB (`installer/disk_layout.xsh`).

## Known limits

- When saved files are copied, metadata on intermediate parent directories
  preserves ownership, mode and timestamps, but not extended attributes.
- Firmware qualification covers x86_64 OVMF. An earlier raw-format combined image
  was exercised under QEMU TCG with a Broadwell-v2 CPU, Q35, read-only
  USB storage, 4 GiB of RAM and offline AHCI disks. Disk-only boot and
  matching receipts do not establish desktop session readiness or physical
  laptop compatibility. The aarch64 proof boots its kernel directly.
  The ISO has no El Torito boot record, so it boots from a disk, not as optical
  media.
- Nothing mounts the installed ESP except `laputa-generation` and the early boot hook,
  while they replace or read the loader.
- The stub appends SMBIOS OEM strings to the command line unauthenticated.
  Secure Boot would need that path gated or removed.
- The aarch64 proof injects the installed disk's kernel and selects the root by
  its `LAPUTA_ROOT` label, as that kernel's built-in command line does. It does not
  boot the `BOOTAA64.EFI` the installer writes. The installed state layout has not been
  run on aarch64. See [verification limits](TESTING.md).
- The target readback covers the root image before it is grown. It does not prove
  the contents of the ESP or state after a power loss, or storage that acknowledges
  writes and reads but later loses them.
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
