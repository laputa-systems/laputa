# Tinyland profiles

`qemu-tinyland-ghostty` is the canonical profile: unprivileged tinyland and
Ghostty through Rust seat and device brokers, with the compositor scanning
out on a 2D GPU and Ghostty rendering on virgl. It requires a host GPU render
node (`docs/QEMU.md`).

`qemu-workstation` runs the same session with Tinyland's desktop mode instead of
the kiosk: [Workstation desktop](#workstation-desktop). The [boot chain](BOOT.md) shows what
starts before the session.

## Source and artifact contract

Tinyland comes from the independent
[upstream workspace](https://github.com/laputa-systems/tinyland), pinned once
in `packages/upstream_pins.xsh`. Recipes fetch checksum-pinned archives and lockfiles. Shared
fixes, adjustments, and features land upstream before recipe pins change.
No component implementation is vendored here.

`pm/rust.xsh` owns standard-library staging for package builds. Recipes retain
their distribution linker and dependency policy. Tinyland's native
client speaks to the [seat service](SEAT.md), which is written in XSH here.

Keep the privileged seat daemon and unprivileged compositor in separate
processes. Supervision and distribution session policy remain here. Component
Cargo tests belong upstream; PM package proofs and installed guest qualification
belong here. Standalone static builds cannot qualify the dynamically linked
distribution artifacts. Broker loss must never select direct device access.

## Session security contract

Normal boot loads `usr/lib/sysctl.d/10-terminal.conf`, which disables
`dev.tty.legacy_tiocsti`. When doas is installed, boot requires the live value
to be zero before running user-session hooks. Development passwordless delegation is not a
production security policy.
The [device policy](CORE-INFRASTRUCTURE.md#boot-device-policy) gives the special `/dev/tty` node mode 0666 so an ordinary user
can open its controlling terminal; numbered VT permissions remain separate.

Privileged setup resolves the `laputa` account and creates `/run/user` as
root:root 0755, then `/run/user/<uid>` as the account's UID and GID with mode
0700. It rejects existing entries with the wrong type, ownership, or mode.
The parent directories prevent an unprivileged user replacing the selected
entry. Ownership changes do not follow symlinks.

The session records real and effective identities, supplementary groups,
and effective capabilities. Device denial probes open DRM read/write and
evdev read-only with nonblocking descriptors. Only EACCES and EPERM count
as denied access. Missing devices and unrelated errors fail qualification.
The guest deliberately grants access to the same DRM node and requires the
probe to fail before restoring the node mode. A second account attempts to
plant runtime-directory symlinks.

The profile stages the installed-doas qualification helper. It uses the
XSH su applet and the packaged `/usr/bin/doas`, including terminal-attached
and detached execution. The command comes from the [doas service](DOAS.md), not from a
setuid program.

One xinit scanner owns the device service, the seat service, and the session.
The device service signals readiness once every device has its group and mode. The seat service starts
after that and signals readiness separately. Launchers require actual
readiness rather than accepting xinit's timeout promotion. Session exit,
compositor loss, and broker loss restart the session under that scanner.
The proof counts broker instances and binds reader readiness to each session.

## Verification entry points

Run component checks in their upstream repositories. See [testing](TESTING.md) for
those inputs and the explicit integration target.

`make profile-test` composes PM artifacts and boots the disposable
qemu-tinyland-ghostty guest. Preserve the real keyboard-to-Ghostty input,
changed pixels, confirmed presentation, and screenshot checks alongside
crash, broker-loss, device-removal, and scanner-shutdown cases.

Keep package and generation receipts as the artifact identity source.
A source check, cross-build, or unavailable KVM run is not guest qualification.
Linux aarch64 and unsupported VT infrastructure require separate evidence.

## Current qualification

`make profile-test` builds the canonical image; its last recorded pass on Linux
x86_64/KVM used `ghostty-custom` 1.4.1-2 and Play 0.43.1. The guest exercises
the installed doas and XSH su paths, permitted and denied identities, live
TIOCSTI policy, runtime-directory attacks, the same-device access-granted
negative control, compositor crash, single keyboard removal, broker loss,
application exit, scanner shutdown, Ghostty on a 4.3 core context, and
modifier input. After the input proof, Play renders an FFmpeg-made
320x240 PNG-in-Matroska fixture as laputa through `--vo=gpu-next
--gpu-context=waylandvk` on lavapipe, the only Vulkan device the loader finds,
and exits; tinyland then returns to Ghostty, whose marker the host screenshot
must still show. The proof also captures named screenshots
of Ghostty and Play showing Arabic, Devanagari, CJK and a ZWJ emoji, and the
host fails the run when a line renders as tofu (see
[font stack](FONT-STACK.md#guest-qualification-of-the-rust-fontconfig-stack)).

Linux aarch64 and macOS host execution remain unverified. The root gate also
exposed and repaired seed acceptance being persisted after activation. A
separate interruption during seed copying can still leave an incomplete trust
generation. That recovery gap and the development delegation policy prevent
treating these graphical results as production qualification.

## Venus presentation (experimental)

`qemu-tinyland-venus` runs Play through Mesa's Venus `virtio` Vulkan driver on
the host GPU instead of lavapipe, with no Ghostty, virgl, lavapipe or LLVM in
the guest. Its proof passed on 2026-11-23 on Linux x86_64/KVM with the Play
fixture and the five-line subtitle frame rendered by `Virtio-GPU Venus (AMD ...
RADV)`, and the host screenshot showing Play's magenta frame. Since 2026-12-23
Play presents dma-bufs there, not shared memory
([how the proof shows it](QEMU.md#venus-profile-experimental)). Tinyland imports
linear buffers only and composes on the CPU: Mesa no longer copies the frame into
shared memory, but Tinyland still reads it from the dma-buf into its own
framebuffer. Measurements, host requirements and the
virglrenderer 1.3.0 null-pointer crash that the `mesa-venus` recipe patch
avoids are in [QEMU](QEMU.md#venus-profile-experimental). The base
`seed/images.lock` was stale, so the builds ran from a scratch copy whose
`package_key_x86_64` matched `xsh seed/images.xsh -- key --arch x86_64`;
the lock itself was not repinned.

## Remote launcher check

On Linux, extract the Workstation `tinyland` and `tinyland-launcher` packages
under the same root. Supply a trusted checkout at the `tinyland_revision`
in [the source pins](../packages/upstream_pins.xsh) and the DejaVu Sans
font used by Tinyland's launcher tests. The target verifies the upstream
launcher scenario and its `tinyland.xsh.tlr` import before starting a session.

```sh
make remote-workstation WORKSTATION_ROOT="$root" TINYLAND_ROOT="$tinyland" TEST_FONT="$font"
```

The compositor runs on the host with a private home and Wayland socket.
The scenario waits for the launcher pixels, types a filter and clicks the
result. The test checks that only Wheel ran and both sockets disappeared.
The entry uses host `touch` to leave its receipt. A second session opens
Files with Super+Shift+E and checks the pixels of a PNG thumbnail, its inline
preview and the separate `see` window. Both sessions use Tinyland's
own TLR client. This covers packaged programs independently of the
installed guest's display and input tests.

To refresh the [kernel requirements](../qualification/kernel-closure.toml),
run the command under `strace -ff -s 0 -o "$trace" -e trace=execve,memfd_create,fcntl,ioctl,epoll_create1,sendmsg,recvmsg`.
Use the successful exec calls to identify the compositor and launcher.
Verify the seal flags, nonblocking socket setup and descriptor exchange
against those processes. Keep the guest requirements open until the
corresponding semantics are exercised on the pinned kernel.

## Workstation desktop

`qemu-workstation` is the system the [Workstation campaign](roadmap.md#campaign-laputa-workstation)
builds on. `profiles/qemu-workstation.xsh` composes the browser profile and
`qemu-developer`, and adds `tmux`, `e`, `fastermod`, `fz`, `gh` and `tinyland-launcher`. Its overlay shares the kiosk's
services and boot hooks by link, and starts Tinyland in
[desktop mode](https://github.com/laputa-systems/tinyland/blob/main/tinyland/docs/desktop.md):
windows tile, workspaces are numbered, and programs drive the compositor through its
control socket.

- **Settings load in three layers.** The `tinyland` package installs shared defaults
  at `/usr/share/tinyland/desktop.conf`. The Workstation integration layer at
  `/usr/share/laputa/tinyland/desktop.conf` supplies its terminal, browser, bar, audio and
  unlock paths. If present, `/etc/tinyland/desktop.conf` loads last for user changes.
  Later settings replace earlier ones, so package updates bring shared defaults forward
  while the user's `/etc` remains in place. Bindings can be replaced but not removed.
- **A mistake in `/etc/tinyland/desktop.conf` doesn't keep the desktop from starting.** The
  wrong line is skipped, the bar names it for 20 seconds, and it goes to
  `/var/log/tinyland/current`. If the line looks as if it was about locking, the session
  starts [locked](https://github.com/laputa-systems/tinyland/blob/main/tinyland/docs/desktop.md#desktop-mode).
  After changing `unlock-check`, lock and unlock once while there is another way in. A line
  that still names `check-password.xsh`, which is gone, keeps the lock closed: delete it.
- **Windows have no title bar.** Tinyland tells programs to leave theirs out and draws none:
  the bar names the focused window, Super+Shift+Q closes it, and Super with the left button
  moves a window. The browser still draws its own buttons beside its tabs.
- **Keyboards, mice and displays can be plugged in and out during a session.** The desktop
  stays without any of them and takes the next one.

- **The browser is one package root and one command.** Only
  [`usr/lib/laputa/browser.xsh`](BROWSER.md#profile-and-session), shared with the
  browser profile, names it. The key binding and the
  proof start that command.
- **The desktop user is `laputa`** (uid 1000) from the overlay. A boot hook gives it
  its home directory, because image files belong to root.
- **Closing the last window leaves an empty desktop.** The session ends only with the
  `exit` action or the compositor.

The proof drives the session that every boot starts, over the control socket:

```sh
$XSH_HOST laputa.xsh -- test qemu-workstation
```

- A terminal and the browser open as windows and tile without overlapping. The host
  captures one frame and requires the page's colours and the terminal's marker side
  by side.
- The default tiles fill the output with no gaps. The browser gets 55% of the
  width on the left. Monocle gives the focused browser the entire width and
  hides the terminal. Returning to tile restores the split. The proof also
  checks `workspace` and `move-to-workspace`.
- In the terminal, the unprivileged user compiles a Rust program with the installed
  `rustc`. The program then reads the line QEMU types.
- The page plays a tone that the host finds in QEMU's audio recording.
- The browser's processes pass the [browser profile's sandbox, Mesa
  and GPU compositing checks](BROWSER.md#guest-proof).
- Closing the browser ends its processes and leaves the terminal, the compositor's
  process and the session running. Its net log names no host.

### Keep the desktop's state across an upgrade

The drill runs on a disk the installer wrote. `DIR` is a published
`qemu-workstation` bundle with another kernel release, and the state partition must
have room for its images:

```sh
LAPUTA_INSTALLER_GROWTH_MB=12288 make installer-qemu-test INSTALLER_PROFILE=qemu-workstation
xsh tests/integration/workstation_guest.xsh -- \
  target/laputa-installer-x86_64-qemu/laputa-target.img DIR
```

The first boot leaves a file and a compiled program in the home directory and a value
in the browser's local storage, then changes the [shared volume](AUDIO.md#volume) right
before it stops. Six more boots each find all four: reboot, activate the second
generation, confirm it, roll back, confirm the first one, and one more that must still
run the first one.

### Use the interactive tools

The desktop user runs every tool the profile adds, on an installed disk, with no network
and no credential:

```sh
xsh pm.xsh -- sources fetch oxish-client
xsh tests/integration/workstation_tools.xsh -- \
  target/laputa-installer-x86_64-qemu/laputa-target.img
```

- **`cargo`, `rustc` and `rustdoc`** are links in `/usr/bin` to `/usr/lib/rust-nightly/bin`,
  so every login finds them. The desktop session's `PATH` still finds the versioned
  directory first.
- **A tmux session** keeps running after its only client detaches and the program that
  started it ends, and another client can attach.
- **`gh`** reads public data without a token. The image holds none, and there is no login
  step. `gh api` shows the control characters in a JSON reply as text such as `^[`, and
  refuses to print a raw file that contains them on a terminal. It passes a raw file
  through unchanged when its output is a pipe or `--allow-escape-sequences` is given.
  `gh repo view` and `gh pr list` use GitHub's GraphQL API, which needs a token.
- **`ssh`** is the owned client from [ssh-build](https://github.com/laputa-systems/ssh-build),
  not OpenSSH. git uses it without configuration. It refuses a host whose key is not in
  `~/.ssh/known_hosts`, and `ssh --help` lists the options it knows. The profile has no SSH
  server; the drill brings one. The Developer profile has [the same proof](SELF-HOSTING.md#git-over-ssh).

These packages, with `libevent` and `utf8proc` for tmux, make the image 175,112,192 bytes
larger (3,803,185,152 instead of 3,628,072,960). `fastermod` alone installs 107 MB.

### Set up usr on an installed system

The desktop user clones usr, runs `sh sync apply` and `sh sync doctor`, then runs both
again. The second run must leave every file below the home directory as it was. `USR` is a
checkout of usr whose committed `HEAD` is tested:

```sh
xsh tests/integration/usr_guest.xsh -- \
  target/laputa-installer-x86_64-qemu/laputa-target.img USR
```

The guest gets that commit and the XSH runtime that usr pins on a read-only disk, and
doesn't use the network. usr installs no packages on Laputa: it stops before any change
when the generation lacks a command from its `host/laputa/required.txt`, or when the home
directory can't share file extents. The second run uses the `PATH` that usr's configuration
gives the user's shell. Agent-mail enrollment needs a secret from another host and is not part of the
drill.

### Workstation results, 2026-12-23

The proof and the drill pass on x86_64 under KVM. In the drill, every boot found the
state partition, ext4 at the time, cleanly unmounted. The drill also passes with state on XFS.

| Profile | Packages | Used in the root filesystem | Image |
| --- | ---: | ---: | ---: |
| `qemu-tinyland-browser` | 39 | 0.88 GB | 1.17 GB |
| `qemu-developer` | 27 | 1.67 GB | 2.12 GB |
| `qemu-workstation` | 65 | 2.48 GB | 3.11 GB |

With one terminal open, the idle desktop uses 202 MB of a 4 GiB guest: `MemTotal` minus
`MemAvailable` is 196,944 KiB. Tinyland's resident set is 11,428 KiB and Ghostty's is
63,032 KiB.

Not shown: aarch64, and a physical GPU, sound card or touchpad.

### Start, copy, capture and lock

| Key | What it does |
| --- | --- |
| Print Screen | Saves a [picture](https://github.com/laputa-systems/tinyland/blob/main/tinyland/docs/desktop.md#screenshots) of the output in the home directory |
| Shift+Print Screen | Saves one of the focused window |
| Super+Escape | Exits Tinyland to the console |
| Super+Shift+Escape | [Locks](https://github.com/laputa-systems/tinyland/blob/main/tinyland/docs/desktop.md#lock) the session |
| Shift+Enter | Opens the [launcher](https://github.com/laputa-systems/tinyland/blob/main/tinyland/docs/desktop.md#launcher): type to filter, Enter or a click starts, Escape closes |
| Super+E | Toggles the layout |
| Super+Shift+E | Opens Files. Press `m` to browse mounted drives and `r` to refresh the listing |

- **The launcher lists `/usr/share/applications` and nothing else.** The generation brings
  Terminal, Plain terminal, Browser, Files, Mount USB drive, Eject USB drive and
  Join Wi-Fi. The binding names the directory, the font and the
  terminal for entries that need one. The Workstation integration layer supplies the font
  and terminal paths; a user binding in `/etc/tinyland/desktop.conf` can name others.
- **The [status bar](https://github.com/laputa-systems/tinyland/blob/main/tinyland/docs/desktop.md#bar)**
  is `tinyland-bar`, which Tinyland starts with the session. It shows the workspaces, the
  focused window's title, the volume of the first sound card, the network, a battery if
  there is one, and the local time. The `bar` line in the Laputa integration layer
  names its place, its font and the card. A line in
  `/etc/tinyland/desktop.conf` can replace the bar but not remove it. If the bar dies, its
  rows go back to the windows and it stays away until the next session.
- **`notify TEXT` shows a [short text](https://github.com/laputa-systems/tinyland/blob/main/tinyland/docs/desktop.md#notifications)**
  in place of the title for five seconds, such as `notify 'The build is done'`. It works for
  any program of the session, and there is no history. While the session is locked or no
  bar is shown, it fails and says why. Screenshots and [USB drives](#usb-drives) use it.
- **Ctrl and a click on a web address in the terminal open it in the browser,** as a new tab
  when one runs. Ghostty and other programs call `xdg-open ADDRESS` for that, which here is a
  short script and not the `xdg-utils` package. A program can print any address behind any
  text, so it takes only `http://` and `https://`, up to 8192 bytes. It refuses
  files, other schemes, and an address with a space, a control character or an invisible
  mark that turns the direction of text. Nothing on the screen says so. The browser stays when the terminal closes. Mail links do
  nothing: there is no mail program, and no `xdg-email`.
- **In the browser's list of downloads, a click on a name opens the file and the folder button opens a terminal there.**
  PDFs, pictures (`png`, `jpg`, `jpeg`, `gif`, `webp`, `avif`, `bmp`) and texts (`txt`, `log`, `md`)
  open in a tab. For anything else the bar says where the file is. HTML and SVG are among
  that, because they can hold scripts, and no file is ever run. The browser alone has the `xdg-open` for this, in
  `/usr/lib/laputa/browser-bin`. Terminals keep the one above.
- **The installer asks for the password,** and the installed session
  [starts locked](INSTALLER.md#install-flow): autologin stays, so the user types it once.
  The live image and an unattended install have none. There, locking fails and says to set
  one with `doas passwd laputa`: the screen shows the lock for a moment, and the text goes
  to `/var/log/tinyland/current` or to the program that asked. After setting one, add
  `lock-at-start yes` to `/etc/tinyland/desktop.conf` to lock each start.
- **The installer asks for a time zone too,** and links `/etc/localtime` to it. Without that link,
  as in the live image and after an unattended install, local time is UTC. Set or change it with:

  ```sh
  doas ln -sf /usr/share/zoneinfo/Europe/Berlin /etc/localtime
  ```

  A running program keeps the zone it started with, except the status bar, which follows
  within a minute. It writes `UTC` beside the time while there is no link.
  [Timers](TIMERS.md) stay on UTC.
- **The lock takes the password that `login` takes:**
  Tinyland runs `/usr/lib/laputa-doas/unlock.xsh`. The broker checks the password
  for the kernel-reported peer against `/etc/shadow`. The request accepts no
  account name, command or file descriptors. Tinyland stays unprivileged.
- **To lock an idle session,** set `lock-after` in `/etc/tinyland/desktop.conf`. It is off
  by default, and a playing video doesn't hold it off.
- **A compositor that dies while locked comes back locked.** A reboot starts as
  `lock-at-start` says.
- **With a password from the installer, `doas` asks for it.** The installer writes
  `/etc/doas.conf` with `permit :wheel` and free rules for
  [USB drives](#usb-drives) and [Wi-Fi](#wi-fi). The user's own programs can't become root
  without the password. They can try passwords at the lock's check, without a limit on
  tries but with a line in the `doas` log for each wrong one. A program that shows a
  false prompt can still learn it.
- **The lock works independently of administrative policy.** A missing, unsafe or
  malformed policy still prevents administrative commands. Unlocking
  does not grant repair privileges. Keep a recovery path available and check
  edits as the desktop user:

  ```sh
  doas -C /etc/doas.conf /usr/lib/laputa/drives-root.xsh
  ```

  An error names the line. `permit` or `deny` means that every line parses. The command
  doesn't look at the owner and mode: the file has to be root's, with mode 0644. Files in
  `/etc/doas.d` [count too](DOAS.md#policy).
- **What runs `doas -n`, or has no terminal, gets no root there:** it ends with status 1
  and `doas: a password is needed`. `doas` doesn't remember an answer.
- **The live image and an unattended install keep `permit nopass :wheel`,** so
  `doas passwd laputa` can set a first password. That leaves `/etc/doas.conf` as it is, and
  so does a new generation. To ask there too, replace `permit nopass :wheel` by hand with:

  ```
  permit :wheel
  permit nopass :wheel as root cmd /usr/lib/laputa/drives-root.xsh args
  permit nopass :wheel as root cmd /usr/lib/laputa/wifi-root.xsh args
  permit nopass :wheel as root cmd /usr/lib/laputa/power-root.xsh args
  ```

  The last matching rule wins, so keep them in this order. The last three let `drives`, `wifi` and the
  launcher's power entries work. A system whose installer set a password before one of them existed needs its
  line added by hand.
- **"Turn off" and "Restart" are in the launcher.** Each opens a terminal and waits for a word, `off` or
  `restart`; a mistaken Enter only closes it. Nobody is asked about unsaved work: every window closes at once.
  They need no password, because `doas` runs their root step, `power-root.xsh`, for members of `wheel`. That
  step serves only the user who has the screen and the keyboard, as the [seat service](SEAT.md#who-may-ask) says.
- **`doas poweroff` and `doas reboot` do the same from a terminal.** They need the password as every `doas`
  does, and without `doas` they say so and change nothing. All four ask PID 1, which
  [stops the services and unmounts the filesystems](BOOT.md#shutdown) first. The power button does nothing
  ([LAP-226](../work/tickets/LAP-226.json)). A drill turns a copy of the built image off from the launcher, restarts it with `doas` and then cuts its power, and
  asks each next boot whether the filesystem had to be repaired:

  ```sh
  $XSH_HOST tests/integration/workstation_power.xsh
  ```
- **Ctrl+Alt+Fn does nothing here.** The [seat service](SEAT.md#virtual-consoles) follows no console as shipped.
- **What is copied from a window survives that window:** its text, or a picture copied without
  text, up to 16 MiB. There is no primary selection.

The proof boots the image, types on the guest's own keyboard and compares what the display
shows with what the guest reports:

```sh
$XSH_HOST laputa.xsh -- build qemu-workstation
$XSH_HOST tests/integration/workstation_session.xsh
```

- The terminal and the browser copy to each other a short text with several scripts and
  one of 2.9 MB. For the large terminal copy, a program writes an OSC 52 sequence to XTTY;
  XTTY does not keep scrollback for a selection of that size. Both texts arrive byte for
  byte, also after the window they came from is closed.
- The browser saves a download in the home directory's `Downloads`, and Ctrl+S leaves it running.
- The picture of the output has the same pixels as the capture QEMU takes of the display,
  and the picture of a window is that part of it.
- The launcher opens in the middle of the output with its entries, closes on Escape,
  after a click on another window and when the session locks, and starts the terminal and
  the browser by typing, and the terminal by a click.
- The bar's rows stay free of windows. The display shows it change when the sound is muted,
  the link goes down, another workspace is shown and the minute ends. A fullscreen window
  and the lock hide it. A notification takes the title's place and ends, and so does the
  one of a screenshot. After the bar is killed, the windows have its rows and the session
  goes on.
- The proof prints how often Tinyland and the bar wake up in two minutes without input, and
  fails if the bar does so more than once in five seconds.
- While locked, the display holds only the lock's three colours: at rest, while a password is
  typed, after another window opened, after a wrong password, after a switch to another
  virtual terminal and back, and after the compositor was killed. The page counts no input,
  the bindings do nothing, and the control socket refuses every action.
- An account without a password is not locked and the request says why.
- An idle session locks itself, and the right password ends each lock. The proof adds
  `lock-after` and one binding to `/etc/tinyland/desktop.conf`, which replace the
  defaults, and lets the seat follow the virtual consoles for the terminal switch.

The second proof installs the image at the installer's own prompts, giving wrong answers
first, and boots the disk. The desktop starts locked, stays locked after a wrong password,
and opens with the one the installer was told. It needs what
[`installer-qemu-test`](INSTALLER.md#entry-points) needs, and 48 GB of sparse disk of
which it fills about 11:

```sh
$XSH_HOST tests/integration/workstation_installed.xsh
```

The third proof boots a copy of that disk with the profile kernel. The manual installer leaves
out the test hooks. Before init, the VM bind-mounts the user drill over the desktop proof
launcher for this boot only. The installed account, policy and services stay in place.
The preceding test covers the firmware boot. As the desktop user, the drill tries to become root
without the password: through other commands, arguments and spellings of the path, and
through a planted `PATH`, home, module path, cache, shadow file, working directory, limits
and umask. Then it types a wrong and the right password at `doas`, asks from confined programs,
restarts and kills the service while commands run, reads the log, changes the policy and
checks that the lock still opens, and changes the password with `doas passwd laputa`:

```sh
$XSH_HOST tests/integration/workstation_doas.xsh -- target/laputa-installer-x86_64-manual/target.img
```

### USB drives

Files also opens from the launcher. Open an image with Enter to view it in `see`, or a
media file to play it with `player`. Run `view [DIRECTORY]` or `see IMAGE` from a
terminal. Both accept `--font FILE`. See the [file browser and picker controls](https://github.com/laputa-systems/tinyland/blob/main/tinyland/docs/desktop.md#files-and-images).

Nothing is mounted by itself unless you [switch that on](#mount-drives-by-themselves). `drives`
does it on request, and so do two launcher entries:

| Command | What it does |
| --- | --- |
| `drives` | Lists the USB drives, their volumes and file systems |
| `drives mount [sdb1]` | Mounts one volume, or all, below `/run/media` |
| `drives eject [sdb]` | Writes everything out, unmounts and detaches one drive, or all |

- **vfat, exfat, ext4 and xfs work.** Anything else is refused by name, such as NTFS, btrfs
  or LUKS. On vfat and exfat the files belong to the user who asked. ext4 and xfs keep the
  owners they have, so files of another user id stay closed.
- **Programs on a drive don't run:** mounts are `nosuid`, `nodev` and `noexec`.
- **A drive in use isn't ejected.** `drives eject` names the programs that hold it.
- **Eject before you pull.** Pulling a drive during a write loses what was not written yet.
  The writing program gets an error, and the next `drives` command removes the dead mount
  and says so.
- **The status bar says it too** when a drive was mounted, ejected or found pulled out. The
  user's own `drives` sends that, not the root step, and it never shows a label.
- **A drive the system needs is kept back:** one that isn't on a USB port, one with a
  partition that is mounted elsewhere, swapped to or held by the device mapper, and one that
  starts a Laputa system, which has a partition named `LAPUTA_ESP`.
- **The kernel still reads the partition table of any drive that is plugged in,** also while
  the session is locked, so its USB, SCSI and partition code meets untrusted input then.

#### Mount drives by themselves

```sh
doas touch /etc/laputa/automount
```

From then on, each USB drive that is plugged in is mounted as `drives mount` would do it, and
the status bar says where. Removing the file switches it off.

- **Only what comes from then on, at an open desktop.** A drive that was plugged in before, that
  is there at boot, or that comes while the session is locked waits for `drives mount`.
- **Once for each time it is plugged in.** A drive that you unmounted, or that couldn't be
  mounted, stays as it is. `/var/log/devices/current` has the reason.
- **Eject before you pull,** as always.
- **It trusts what is plugged in more:** the kernel then reads the file system of any drive
  without being asked, not only its partition table.
- **No program waits for drives.** The `devices` service, which gives each new device its
  group, starts `automount.xsh` once at its own start and after each block device that comes.
  That program notes which USB drives are there, mounts those that weren't at its last run,
  and ends. A card put into a reader that was already plugged in may not be noticed.

#### How it works

The root step is `drives-root.xsh`, which `doas` runs without arguments. Its input is one
request with at most a kernel name such as `sdb1`, checked against what the kernel reports
before and after the device is opened. A label from a drive is only ever shown, cleaned of
control characters.

The proof plugs emulated drives into the built image, mounts, uses and ejects one of each
file system, pulls one of each during a write, and mounts one by itself. It also tries drives with hostile names,
links planted at the mount point, and the attacks of the third proof above, and boots the
system from a USB drive, which must keep itself back:

```sh
$XSH_HOST tests/integration/workstation_drives.xsh
```

It needs `mkfs.vfat` and `mkfs.ext4` on the host.

### Terminal and pager

Super+Return, the launcher's Terminal and the session's first window all run
`/usr/lib/laputa/terminal.xsh`. It starts XTTY with the user's shell from `/etc/passwd`.

- **XTTY starts the shell directly.** The launcher passes the account shell after `--`.
  A legacy `command` in `~/.config/ghostty/config` cannot replace it.
- **Without that shell there is still a terminal.** `/etc/passwd` can name a shell that the
  running generation doesn't have. The terminal then runs `/bin/xshi` and says so.
- **Plain terminal** starts `/bin/xshi --no-config` for recovery.
- The XTTY package supplies the static Crabc unwind executable and matching
  `xterm-ghostty` terminfo. The separate Ghostty profile retains OpenGL.
- **`epsh` stays installed as `/usr/bin/sh`** for the [Developer closure](#workstation-desktop)
  and for programs that call `sh` themselves: `make`, `tmux`, `m4`, `cmake`, Git's hooks, shell
  aliases and merge and submodule scripts, `gh`'s shell aliases, Cargo build scripts, and
  anything that calls `system` or `popen` in musl.

`less` is Laputa's own pager, from the `laputa-pager` package, and `less --help` lists its keys
and options. It keeps the name because Git, mandoc and usr start a program called `less`.

The session sets what a login would, because there is none: `USER`, `LOGNAME`, `SHELL` and `HOME` from
`/etc/passwd`, `LANG=C.UTF-8` and `PAGER=less`. `ssh HOST` takes the name from `USER`, tmux shows letters
outside ASCII only with such a `LANG`, and `gh` needs `PAGER`. The user's own shell configuration can
change each of them for what it starts. No `EDITOR` is set yet, because `e` can't be left in this terminal
([LAP-225](../work/tickets/LAP-225.json)), so give Git its message with `-m`.

- **Only colors take effect.** Other control characters in the text are shown, such as `^[`.
- **A file is read where it is looked at.** Opening a log of 100 MB and going to its end
  reads less than 1 MB. A search reads as far as it has to, and Ctrl-C stops it.
- **A pipe is read as far as it is shown,** and at most its first 256 MiB are kept.
- **It is not GNU `less`:** there is no horizontal scrolling, no `-S`, `-N` or `lesskey`, and
  the text doesn't stay on the screen after quitting, `-X` or not. Unknown options are errors.

This proof opens terminals from the keyboard, pages a manual page and a Git log, and checks
that the browser starts sandboxed and survives a page's WebAssembly fault:

```sh
make terminal-workstation
```

### Wi-Fi

| Command | What it does |
| --- | --- |
| `wifi` | Lists the networks in range and the saved ones |
| `wifi join [NAME]` | Joins a network and saves it. Without a name, it asks which one |
| `wifi forget NAME` | Leaves a network and removes its key |

- **A saved network is joined again by itself,** after a restart and after the access point
  was away. When several are in range, the one joined last is taken.
- **WPA2 with a password and open networks work.** WPA3 without WPA2, WPA, WEP and networks
  with a user name are listed as not supported.
- **The password is asked for without showing it,** and travels on standard input. What is
  saved is the key derived from it, in `/etc/wpa_supplicant/wpa_supplicant.conf`, which only
  root reads. That key is enough to join the network, so treat it as a password. A wrong
  password is refused, and nothing is saved.
- **An open network doesn't replace a saved one** that has a password and the same name.
- **A name is chosen by whoever runs the network.** One with control or invisible characters
  is shown as bytes and can't be joined.
- **A cable is preferred:** its default route has metric 100, and the one of Wi-Fi 600. When
  the cable is pulled, new connections go through Wi-Fi, and through the cable again once it is
  back. The kernel skips the routes of a link without a carrier for this (`40-changeover.conf`).
  An open connection stays on the link it began on.
- **Nothing waits for Wi-Fi.** Without an adapter, `wpa_supplicant` and the DHCP client of
  `wlan0` sleep until the kernel reports one. The kernel has no driver or firmware of a real
  adapter yet: those come with roadmap stage W10.

The launcher entry is "Join Wi-Fi". The root step is `wifi-root.xsh`, which `doas` runs
without arguments. Its input is one request: look, join or forget, the name in hex and the
password.

The proof boots the built image with a kernel that has two simulated radios and that no
profile installs, and pulls the cable while Wi-Fi is up. It also compares when the desktop is
there on a machine with a cable, without any adapter, with a cable that nothing answers DHCP
on, and with a saved network out of range. The access point is the same `wpa_supplicant` source with its access point
mode, in a network namespace of its own. The user joins with a wrong and the right password,
the access point goes away and comes back, and the machine restarts. The machine must rejoin
the saved network on its own and the desktop user must be able to forget it. The drill checks
hostile names and an open network with the same name as a saved one. It runs the privilege
checks last because they change the password and access rules on the disk.

Run the full drill with

```sh
make wifi-workstation
```

### Experimental native Wi-Fi station

`qemu-workstation-station` is the Workstation with the XSH station of `system/wifi_*.xsh`
instead of `wpa_supplicant`. Nothing installs it unless you name it, and `qemu-workstation`
keeps `wpa_supplicant`. Its overlay goes over the one of the Workstation, so the two images
differ only in the Wi-Fi files and in the package. It is qualified on simulated radios only: no
physical adapter has run it, and nobody outside the project has reviewed its security.

- **WPA2 with a password and WPA3 work.** WPA3 needs group 19, hash-to-element and protected
  management frames. The station repeats its commit when the access point asks for an
  anti-clogging token. WPA2 uses protected management frames when offered or required, including
  PSK-SHA256, and keeps the legacy handshake for access points without them. An adapter without
  BIP-CMAC-128 can't join an access point that offers them. A mixed WPA2/WPA3
  offer selects WPA3 without falling back to WPA2 on a failed join. Open networks aren't listed.
- **Another access point of the same network takes over** when the one in use goes away. The
  station checks the association on link events and every ten seconds as a backstop. The address
  stays. The station doesn't leave a weak access point for a stronger one.
- **Each saved network in range gets its turn** when one refuses, and then each of its access
  points.
- **The station comes back by itself** after the radio was switched off, or after the adapter
  was unplugged and plugged in again. An adapter with another hardware address joins too, but
  `dhcpc` keeps using the old address and gets no lease until its service restarts.
- **The protection is shown before the password is requested.** A join carries the selected WPA2
  or WPA3 protection to the station; if the offer changes, it refuses before starting a different
  handshake. Other refusals carry no reason: `wifi` says "station unavailable or request refused"
  for a wrong password as well as for a station that doesn't run.
- The saved networks are in `/var/lib/laputa-station/networks`, which only root reads. For WPA3
  that is the password itself, because the handshake needs it. Networks saved by
  `wpa_supplicant` are not taken over.

The image needs an XSH with the `crypto.sae_p256_*` functions, which the release in
`ci/xsh-release.sums` may lack: build the seed from such a checkout with `make seed XSH_ROOT=...`.

The proof runs the Wi-Fi proof above against two access points on two radios, and also moves
between them in both directions, with WPA3 and with WPA2, and while the session is locked. The
access point is `hostapd`, which no package has: `HOSTAPD` names a directory with the program
and its libraries, built with `CONFIG_DRIVER_NL80211=y`, `CONFIG_LIBNL32=y`, `CONFIG_SAE=y` and the
run path `/usr/lib/laputa-drill`. They reach the guest on the drill's disk and are not in the image:

```sh
make wifi-workstation-station HOSTAPD=/path/to/directory
make census-workstation CENSUS_PROFILE=qemu-workstation-station
```

The census fails when `wpa_supplicant`, `wpa_cli` or `wpa_passphrase` is in the package graph, among
the installed files or in the trace. Its guest has no adapter, so there the station only waits.

### Measure presentation

```sh
$XSH_HOST laputa.xsh -- build qemu-workstation
$XSH_HOST tests/integration/workstation_presentation.xsh -- --runs 2
```

The command boots the published image afresh for each run, prints a table, and writes
one JSON object for each scenario and run, raw samples included, to
`target/laputa/qemu-workstation/presentation/record.jsonl`. It sets no limit. A run
takes about two minutes.

A terminal and a browser page are open. The guest writes input to its own evdev nodes,
so Tinyland reads it as it reads a person's, and takes the frame times from the
`TINYLAND_PRESENTED` lines Tinyland logs. Each scenario first sends single inputs to a
still desktop, then a steady stream for five seconds:

- **Input to frame** is the time from a single input to the next page flip. The frame
  may show only part of the effect: a key press gives two frames, and a wheel step
  about 14, because the browser animates it. An input that follows another frame by
  less than 40 ms, or causes none, counts as unsettled and has no latency.
- **Frame time** is the time between page flips in the steady stream. A **missed**
  frame is a period without one, counted at the refresh or the input period,
  whichever is longer.
- **CPU** is the scheduler's time for Tinyland's threads and for the desktop user's
  other processes, as a share of one core.

Results on 2026-12-23, x86_64 KVM, 1280x800, two runs on a shared host with the
Tinyland revision `6ce3e7be`. The last column is the lowest and highest of four runs
with the revision before it, `9a102852`:

| Scenario | Input to frame, median ms | p95 ms | Frame, median ms | Frames in 5 s | Missed | Compositor CPU | per frame, ms | per frame before, ms |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Typing in the terminal, a key every 32 ms | 13.8, 12.9 | 20.4, 85.2 | 13, 13 | 307, 263 | 0, 24 | 6.1%, 5.5% | 1.00, 1.05 | 2.05 to 2.38 |
| Scrolling the browser | 15.4, 13.6 | 23.4, 31.1 | 14, 14 | 279, 281 | 95, 92 | 5.8%, 5.9% | 1.04, 1.05 | 1.83 to 2.73 |
| Moving a window | 7.1, 6.8 | 13.0, 12.9 | 13, 13 | 375, 375 | 0, 0 | 7.3%, 8.1% | 0.97, 1.08 | 1.90 to 2.32 |
| Resizing a window | 6.5, 6.7 | 12.8, 12.6 | 13, 13 | 375, 373 | 0, 2 | 11.5%, 11.3% | 1.53, 1.51 | 2.25 to 3.04 |
| Switching workspaces, every 100 ms | 7.3, 7.5 | 13.0, 13.1 | 13, 13 | 233, 230 | 0, 0 | 6.6%, 6.3% | 1.42, 1.36 | 2.23 to 2.56 |

These two runs agree within 1.8 ms on the median latency, on the median frame time, and
within 0.11 ms on the compositor's CPU time per frame. The four earlier runs spread
further: up to 3.4 ms and 0.9 ms. The CPU share follows the number of frames, so compare
the time per frame. The tails do not repeat: in three of the six runs typing had a p95
above 80 ms. The browser missed 33 to 69 frames in the earlier runs and more here. Neither
was looked into.

The earlier revision mapped the scanout buffer again for every frame, which cost about
2,000 page faults each time. What the rest goes to is
[LAP-157](../work/tickets/LAP-157.json).

Moving a window needs no client, and its 7 ms is about half a refresh, the average wait
for the next flip. Typing and scrolling add the client's own drawing.

**A VM on this host says nothing about a real display.** virtio-gpu has no scanout: it
ends a page flip on a 75 Hz timer, not when light changes. The numbers leave out the
keyboard and its USB polling, the panel, tearing, variable refresh, and a GPU, because
the terminal and the browser draw on the CPU here. Use them to compare two builds on one
host.

## Ghostty stack decisions

- Tinyland's keyboard engine is KBVM. Its native Rust seat client replaces
  libseat, and the package proof rejects either libseat or libxkbcommon as a
  runtime dependency. The optional `oracle` feature uses libxkbcommon only
  for component tests. Historical binary and closure measurements below
  predate the upstream migration and require fresh installed-artifact checks.
- `ghostty-custom` is a prebuilt musl release of the `joshuarli/ghostty` fork,
  pinned per architecture with SHA-256 in `packages/ghostty-custom/`. Its
  declared `DT_NEEDED` set is listed in the [font stack](FONT-STACK.md). The `xterm-ghostty` terminfo entry is
  compiled with the XSH `tic` from a source-matched fixture; a cross-arch
  binary is never executed to produce it.
- Ghostty renders with virgl on an OpenGL 4.3 core context; softpipe tops out
  at 3.3. QEMU cannot `screendump` a GL scanout, so virgl profiles attach a 2D
  `virtio-gpu-pci` first as card0 for tinyland scanout and
  `virtio-gpu-gl-pci` as the render device.
- The fork binds `wl_seat` after its listener exists and polls the display fd
  instead of spinning, picks the `wl_shm` format from the compositor's
  advertised set, and follows the compositor scale. Earlier releases never
  create a keyboard.
- The keyboard proof injects a line, not Ctrl+D: on a canonical tty the EOF
  character races the queued line and is discarded, so the reader uses
  `io.stdin_line()`.
- aarch64 is compile and package proof only.

- Mesa also ships the lavapipe Vulkan driver on static LLVM, which makes
  llvmpipe the software GL driver. Ghostty still renders on virgl; Play
  renders on lavapipe. Play 0.43.1 is the first release that requests a
  pointer only when the seat advertises one; tinyland's seat is
  keyboard-only and rejects the request otherwise.

Measured on the canonical profile at `ghostty-custom-1.4.1-2` (Linux x86_64/KVM):

| Item | Value |
|---|---|
| `tinyland` binary | 3,015,600 bytes |
| `ghostty-custom` binary | 30,586,216 bytes |
| Closure | 38 plan nodes |
| Image | disk 308M, rootfs 276M; 455M and 423M with Mesa `26.2.4-3` (lavapipe); 498M and 466M with Play and its closure |
| Session ready with a 4.3 context | 16.74 s guest uptime |
| Idle RSS after input | tinyland 7,156 KB, Ghostty 41,416 KB; tinyland 7,176 KB, Ghostty 61,604 KB with Mesa `26.2.4-3`; tinyland 7,180 KB, Ghostty 61,480 KB with Play in the profile |

## Historical graphical evidence

Before the hardening run, the profiles recorded successful mediated rendering
and keyboard input using Laputa foot 1.28.0. Earlier external source pins
included tinyland `e40d653`, seatd-rs `e32d931`, and mdevd-rs `4334f17`.
These pins describe historical runs; recipes now consume the independent
upstream commits named by their source records.

The unbound proof recorded compositor-crash recovery, broker-loss session
termination, and removal of one keyboard while input continued on another.
The VT-bound proof recorded tty1-to-tty2-to-tty1 transitions, seat disable and
resume, and the post-resume magenta marker. Device removal is covered.

Those runs used the old read-based denial assertion and manually managed
broker recovery. They establish historical rendering and input behavior,
not the stronger mediation and supervisor claims under review now.

Real hardware remains outside this evidence.
