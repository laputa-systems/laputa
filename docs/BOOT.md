# Boot chain

This is the path from power-on to a usable session on an installed Workstation, in the order the
code runs it. Later sections give the differences for the other profiles. It was traced from the
source on top of revision `f4cb6e55`, with the scanner's per-unit failure handling.

Each excerpt is copied from the file named above it, and `tests/system/boot_doc.xsh` fails when
the two differ. The contracts stay in the documents linked from each step.

| Step | Owner | Waits for | If it fails, look at |
| --- | --- | --- | --- |
| 1. Loader | UEFI, `laputa-efi-stub` | nothing | firmware screen |
| 2. Kernel | `linux` package | root partition | serial console |
| 3. PID 1 | `xinit` | kernel | `xinit-failure:` on the console |
| 4. System setup | `rc.boot` and its hooks | each command in turn | console |
| 5. Installed state | `installed-state-boot.xsh` | state partition | `LAPUTA_STATE_` and `LAPUTA_GENERATION_` lines on the console |
| 6. Services | `xinit scan boot` | `rc.boot` to succeed | `xinit list`, `/var/log/SERVICE/current` |
| 7. Desktop | `tinyland` service | `seat`, `devices` | `xinit status tinyland`, `/var/log/tinyland/current` |

## 1. Firmware and loader

UEFI starts `EFI/BOOT/BOOTX64.EFI` from the `LAPUTA_ESP` partition. For one boot after an
activation, the firmware starts `NEXT.EFI` instead. Each file is `laputa-efi-stub` with a kernel
and its command line bundled inside. The installed line comes from `loader_cmdline`:

<!-- source: system/installed_loader.xsh -->
```xsh
  f"{root_word}{target.root_partuuid} {generation_word}{target.generation} {recovery_words}"
```

It names the root slot by `PARTUUID`, the generation, and `panic=30
softdog.soft_active_on_boot=1`. The stub appends the `LAPUTA_NAME=value` words that a virtual
machine host passes through SMBIOS, and drops all others.

See [the boot decision](INSTALLER.md#firmware-boot-decision),
[starting a loader once](INSTALLER.md#starting-a-loader-once) and
[reset without anyone at the machine](INSTALLER.md#reset-without-anyone-at-the-machine).

## 2. Kernel

The x86_64 kernel puts its built-in line before the loader's:

<!-- source: packages/linux/files/config/x86_64/base-x86_64.fragment -->
```text
CONFIG_CMDLINE="root=PARTLABEL=LAPUTA_ROOT rootwait rw console=ttyS0 loglevel=4 init=/init XSH_LINUX_REAL=1 XSH_UNIX_REAL=1"
```

The last `root=` wins, so the loader chooses the slot. No initramfs image is loaded: the kernel
mounts the root filesystem itself and runs `/init`. The kernel's software watchdog is
already counting; step 5 takes it over.

## 3. PID 1

The `xinit` package makes `/init` a link to `/usr/bin/xinit`, which is an XSH script. With no
arguments it calls `run_pid1` on `/etc/inittab`:

<!-- source: xinit/xinit.xsh -->
```xsh
  run_phase(entries, "sysinit")
  run_phase(entries, "wait")
  runtime = spawn_entries(entries, runtime, policy)?
```

The `baselayout` package supplies the base inittab:

<!-- source: packages/baselayout/files/rootfs/etc/inittab -->
```text
::sysinit:/usr/lib/init/rc.boot
::respawn:/usr/bin/xinit scan boot
::restart:/usr/bin/xinit /etc/inittab
::shutdown:/usr/lib/init/rc.shutdown
```

`sysinit` runs to completion before anything else starts. If it fails, PID 1 exits, the kernel
panics, and `panic=30` reboots the machine 30 seconds later. After that phase PID 1 logs a
failure and continues. It restarts the scanner whenever the scanner exits, after stopping what
the old one left running.

No shipped inittab starts a getty or a login prompt. See [the inittab contract](../xinit/docs/INIT.md#inittab).

## 4. System setup

`packages/baselayout/files/rootfs/usr/lib/init/rc.boot` is one XSH script. In order, it:

1. mounts `/proc`, `/sys`, `/run` (tmpfs), `/dev` (devtmpfs) and the cgroup v2 hierarchy at
   `/sys/fs/cgroup`, where xinit [owns each service's processes](../xinit/docs/INIT.md#process-ownership);
2. mounts `/dev/pts` and `/dev/shm`, and creates `/dev/ptmx` and the `/dev/fd`, `stdin`,
   `stdout` and `stderr` links;
3. runs `/usr/lib/init/rc.early.d/*.boot`, which is [step 5](#5-installed-state);
4. gives the device nodes their groups and modes, only where there is no `devices` service. The
   Workstation has that service, so groups and modes stay the kernel's until step 6;
5. mounts what `/etc/fstab` lists and activates its swap entries;
6. brings up `lo`;
7. sets the clock from `/etc/xsh-boot-epoch-ms` if that file exists, otherwise from the hardware clock;
8. sets the hostname from `/etc/hostname`;
9. applies sysctl settings from `/run/sysctl.d`, `/etc/sysctl.d` and `/usr/lib/sysctl.d`;
10. runs `/usr/lib/init/rc.d/*.boot`, then `/etc/rc.d/*.boot`.

The shipped `fstab` lists only a tmpfs on `/tmp`. The installer formats a swap partition, but no
entry activates it, so an installed system runs without swap
([install flow](INSTALLER.md#install-flow)).

A failure in steps 5 to 8 does not stop the boot, and neither does a hook of step 10 that fails.
The console names it, and the next hook runs:

```text
LAPUTA_BOOT_NOTICE hook /etc/rc.d/50-mine.boot failed: ...
```

If the script itself fails, PID 1 ends and the kernel panics. On an installed disk `/etc` belongs to
both generations, so returning to the earlier one would not help. The hooks of step 3 still stop
the boot when they fail, because they mount the state that everything after them needs.

Sysctl errors stop the boot only where `doas` is installed, which includes the Workstation.
Elsewhere the console names them:

<!-- source: packages/baselayout/files/rootfs/usr/lib/init/rc.boot -->
```xsh
if p"/usr/bin/doas".exists() {
  sysctl_result?
  require_safe_terminal_policy()
}
```

`require_safe_terminal_policy` refuses to continue unless `dev.tty.legacy_tiocsti` is 0.

The Workstation's `rc.d` hooks set the owner and mode of `/home/laputa` and create
`/run/user/1000` for the `laputa` user.

## 5. Installed state

The image build writes `rc.early.d/00-installed-state.boot` into every profile that includes
`e2fsprogs`:

<!-- source: system/container_build.xsh -->
```xsh
  run XSH_MODULE_PATH=/usr/lib/laputa-lifecycle /bin/xsh /usr/lib/laputa-lifecycle/installed-state-boot.xsh
```

`guest/installed-state-boot.xsh` then:

1. starts `generation-watchdog.xsh`, which keeps the kernel's watchdog from resetting the machine;
2. copies the running generation's receipt to `/run/laputa-running-generation.json`;
3. finds `LAPUTA_STATE` on the same disk as the root and mounts it at `/run/laputa-state`;
4. binds its `etc`, `home` and `var` trees over the root's, except for the package
   records in `/var/lib`, which stay with the generation;
5. prints `LAPUTA_STATE_MOUNTED DEVICE`;
6. records a pending generation's boot, or returns to the confirmed one, possibly by rebooting.

So `/etc`, `/home` and `/var` belong to the state partition for everything after this point,
including the files `rc.boot` reads next. PID 1 read `/etc/inittab` before the mount, so that
came from the root slot.

A disk with no state partition skips steps 3 to 6. If state can't be mounted, no service starts:

<!-- source: guest/installed-state-boot.xsh -->
```xsh
  if let Err(problem) = start() {
    rescue_shell(problem.message)
  }
```

`rescue_shell` prints `LAPUTA_STATE_RESCUE` and the reason, opens a root `/bin/xshi` on
`/dev/console` and `/dev/tty1`, and reboots when a shell exits. See
[the state filesystem](INSTALLER.md#state-filesystem), [damaged state](INSTALLER.md#damaged-state)
and [activation](INSTALLER.md#activation).

## 6. Services

`xinit scan boot` loads each module in `/usr/lib/xinit/services` whose `targets` include
`boot`, and starts a unit as soon as its dependencies allow. Units without a path between them
run in parallel. On the Workstation:

```text
devices ──► seat ──► tinyland
   ├───────────────────►
   └┄┄► audio ──► audio-levels
net    dhcp-eth0    dhcp-wlan0    wpa_supplicant
```

Solid arrows are `need`: the target waits until the source is ready, and stays `pending` if it
fails. The dotted arrow is `uses`: `audio` waits for `devices` to be ready but tolerates failure.
The bottom row waits for nothing, and nothing waits for it, so a missing network never delays
the desktop.

| Unit | Kind | Ready when | Runs |
| --- | --- | --- | --- |
| `devices` | longrun | it signals its readiness descriptor, after it has settled every device there is | `devices.xsh`, which gives nodes their group and mode |
| `seat` | longrun | it signals its readiness descriptor | [the seat service](SEAT.md), which lends the screen and the input devices |
| `doas` | longrun | it signals its readiness descriptor | [the doas service](DOAS.md), which runs commands as root for members of `wheel` |
| `tinyland` | longrun | its process starts | `tinyland-launch.xsh`, step 7 |
| `net` | oneshot | it exits 0 | `ifup -a`; the shipped configuration has only `lo` |
| `dhcp-eth0` | longrun | it signals its readiness descriptor | `wired.xsh` on the wired interface |
| `dhcp-wlan0` | longrun | its process starts | `when-link.xsh`, which waits for `wlan0` and then runs `dhcpc` |
| `wpa_supplicant` | longrun | its process starts | the Wi-Fi client for `wlan0` |
| `laputa-station` | longrun | its process starts | in `qemu-workstation-station` only, instead of `wpa_supplicant`: `when-link.xsh`, which waits for `wlan0` and then runs `wifi_service.xsh` |
| `audio` | longrun | `/run/laputa-audio/ready` exists | sound routing, after it restores the saved levels |

The wired service runs the same supervised client as `dhcpc` through XSH's `lib.dhcp_live`.
It prepares the program in a private cache under `/run/dhcpc-prepared`, then replaces
itself once before opening sockets. This releases the checker's heap while keeping
the same PID and readiness descriptor. The cache uses temporary storage until reboot.
Remove the extra exec when a cold client meets the desktop memory budget on its own.

For example, `seat` cannot open devices until `devices` has set their groups and modes:

<!-- source: packages/laputa-seat/seat-service.xsh -->
```xsh
  dependencies: {need: ["devices"]},
  targets: ["boot"],
  readiness: "notify",
```

A unit that fails to start becomes `failed`, and the scanner prints
`xinit-start-failed: service=NAME`. Other units keep running. A longrun is retried with a
growing delay; a oneshot, such as `net`, stays failed until someone runs
`xinit restart net`. A service module that can't be loaded still stops the scanner; run
`xinit check` after changing one.

`xinit graph` prints the dependency graph on the running system, and `xinit inspect SERVICE`
prints a unit's settings and the file they came from. See
[dependencies](../xinit/docs/INIT.md#dependencies), [restart](../xinit/docs/INIT.md#restart), the
[supervision model](../xinit/docs/SUPERVISION.md) and the
[boot device policy](CORE-INFRASTRUCTURE.md#boot-device-policy).

The Workstation has no firewall, system logger or SSH server unit.

## 7. Desktop session

`tinyland-launch.xsh` starts as root. It checks that `seat` is ready, then replaces itself with
`su`. In a normal boot `session` is `/usr/lib/laputa/tinyland-interactive.xsh`:

<!-- source: profiles/qemu-tinyland-ghostty/usr/lib/laputa/tinyland-launch.xsh -->
```xsh
  unix.exec(process.command_argv(p"/usr/bin/su", ["su", "-p", "laputa", "-s", "/usr/bin/xsh", session], env: {PATH: "/usr/local/bin:/usr/bin:/bin", XDG_RUNTIME_DIR: runtime, LIBSEAT_BACKEND: "seatd", SEATD_SOCK: "/run/seatd.sock"}))
```

XSH's `su` sets the `laputa` user's uid, gid and supplementary groups (`wheel`, `tty`, `seat`)
and executes the session script. It stays in the same process, so no root parent remains between
the scanner and the desktop. The script becomes the compositor:

<!-- source: profiles/qemu-workstation/usr/lib/laputa/tinyland-interactive.xsh -->
```xsh
  ["tinyland", "--seat", @settings, "--", "/usr/lib/laputa/terminal.xsh"],
```

`tinyland` opens the display and input devices through the `seat` service and starts one Ghostty terminal,
whose shell is `/usr/bin/xshi`. At that prompt, the boot is complete.

There is no login prompt before the desktop. Where the installer was given a password, the desktop
starts locked, and `doas` asks for that password. An unattended install without a password
starts unlocked, and members of `wheel` use `doas` without one. See
[session security](TINYLAND.md#session-security-contract) and
[start, copy, capture and lock](TINYLAND.md#start-copy-capture-and-lock).

If the compositor exits, the scanner starts the session again after its restart delay.

## Shutdown

On the Workstation, [`doas poweroff` and `doas reboot`](TINYLAND.md#start-copy-capture-and-lock) ask PID 1 for it.

PID 1 stops its inittab entries, then every other process, and then runs `rc.shutdown`, which runs
the shutdown hooks and unmounts filesystems. It halts, powers off or reboots even if a step
fails. See [lifecycle signals](../xinit/docs/INIT.md#inittab).

## Other profiles

| Boot | Difference from the Workstation | Interactive shell |
| --- | --- | --- |
| `baselayout` alone | The base inittab and `rc.boot`, with only the units that installed packages add. | None |
| Maintained (`qemu-maintained`) | Mounts its state disk with `rc.early.d/00-maintained-state.boot`. The scanner uses the console. Adds the units below. | None. SSH runs one XSH command per session as the operator account |
| Developer (`qemu-developer`) | `net` and `dhcp-eth0` only. The scanner uses the console. | None by default |
| Installer medium | Adds `xshi` respawned on the serial console, and hooks for the network and unattended installs. | Root, on the serial console |
| Installed aarch64 disk | Firmware starts the kernel as `BOOTAA64.EFI` with no stub, so the built-in line's `LAPUTA_ROOT` is always the root. No generation words or slot B. | As its profile |
| Asterinas | Its own kernel, inittabs and services; see [Asterinas](ASTERINAS.md). | See there |

Maintained runs these units:

- `logger` and `firewall` start without dependencies. `firewall` loads its rules once.
- `oxish`, the SSH server, needs `firewall`, `oxish-hostkey` and `net`. If the firewall rules
  can't be loaded, SSH doesn't start. It is ready when it owns the listener on port 22.
- With a valid `/etc/xnet/agent.json`, `firewall` admits the mesh and `xnet` starts after `firewall` and `net`. See [xnet](XNET.md).
- `dhcp-eth0`, `ra-eth0` and `dhcp6-eth0` configure the network, and `ntpd-rs` sets the clock.
- `laputa-timers` runs scheduled jobs, and `diagnostics` records the boot after `logger`.

The SSH server runs as root and hands each session to the operator account that the first-boot
document created. That account's shell, `/usr/bin/xsh-login`, accepts only a command to run. See
[remote administration](REMOTE-ADMIN.md).

## Qualification programs

The Workstation image has none, so the image that a proof tests is the one that ships. A proof comes
on a read-only disk of its own, which `system/workstation_proof.xsh` writes, and
`guest/workstation-proof-setup.xsh` copies it from there into the guest's root file system. How that
starts depends on the boot:

- **The kernel alone:** its `init=` words make the first program mount the disk, copy the proof, add
  a `once` line for it to `/etc/inittab`, and then become `/init`.
- **A disk from the CI installer medium:** the boot stub takes no `init=` from firmware, so the boot
  hook `guest/workstation-proof-hook.xsh` on the state partition does it, when
  `LAPUTA_PROOF_DISK=DEVICE` and `LAPUTA_PROOF_PROGRAM=NAME,ARGUMENT` are on the command line.
- **Another disk that boots from firmware:** one boot of the kernel alone puts the proof into a copy
  of the disk and powers off. The copy then boots with nothing attached.

The profiles that exist only for proofs still carry theirs in the image.

The [execution census](EXECUTION-CENSUS.md) lists every program a Workstation boot executes, and
`tests/integration/workstation_installed.xsh` proves the installed boot.

## Left out on purpose

- **systemd and logind:** `xinit` owns PID 1 and services, and the [seat service](SEAT.md) owns seat access.
- **D-Bus and Polkit:** the desktop has no message bus. Privilege goes through `doas`.
- **sudo, and every setuid program:** [`doas`](DOAS.md) asks a service that runs as root.
- **BusyBox-style shell utilities:** commands such as `su`, `ifup` and `ls` are XSH programs in
  `/usr/lib/xsh/core`.

`getty` is optional rather than excluded: XSH installs it, but no shipped inittab starts it.
