# Tinyland profiles

`qemu-tinyland-ghostty` is the canonical profile: unprivileged tinyland and
Ghostty through Rust seat and device brokers, with the compositor scanning
out on a 2D GPU and Ghostty rendering on virgl. It requires a host GPU render
node (`docs/QEMU.md`).

`qemu-workstation` runs the same session with Tinyland's desktop mode instead of
the kiosk: [Workstation desktop](#workstation-desktop).

## Source and artifact contract

Tinyland and its separate seatd daemon come from the independent
[upstream workspace](https://github.com/laputa-systems/tinyland), pinned once
in `packages/upstream_pins.xsh`. mdevd-rs and doas-rs retain separate upstream
repositories. Recipes fetch checksum-pinned archives and lockfiles. Shared
fixes, adjustments, and features land upstream before recipe pins change.
No component implementation is vendored here.

`pm/rust.xsh` owns standard-library staging for package builds. Recipes retain
their distribution linker and dependency policy. The seatd package installs
its daemon and xinit service; it no longer ships the unused C libseat client.
Tinyland's native Rust client uses the shared upstream protocol crate.

Keep the privileged seat daemon and unprivileged compositor in separate
processes. Supervision and distribution session policy remain here. Component
Cargo tests belong upstream; PM package proofs and installed guest qualification
belong here. Standalone static builds cannot qualify the dynamically linked
distribution artifacts. Broker loss must never select direct device access.

## Session security contract

Normal boot loads `usr/lib/sysctl.d/10-terminal.conf`, which disables
`dev.tty.legacy_tiocsti`. When doas is installed, boot requires the live value
to be zero before running user-session hooks. Doas retains its independent
terminal refusal check. Development passwordless delegation is not a
production security policy.
Mdev policy gives the special `/dev/tty` node mode 0666 so an ordinary user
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
and detached execution. An explicit loader invocation cannot establish a
setuid transition.

One xinit scanner owns mdevd, seatd, and the session.
Mdevd signals readiness before the coldplug oneshot runs. Seatd starts after
successful coldplug and signals readiness separately. Launchers require actual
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

`make profile-test` builds the canonical image from the published
`ghostty-custom-1.4.1-2` and passes on Linux x86_64/KVM. The guest exercises
the installed doas and XSH su paths, permitted and denied identities, live
TIOCSTI policy, runtime-directory attacks, the same-device access-granted
negative control, compositor crash, single keyboard removal, broker loss,
application exit, scanner shutdown, Ghostty on a 4.3 core context, and
modifier input. After the input proof, `play-0.43.1` renders an FFmpeg-made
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
RADV)`, and the host screenshot showing Play's magenta frame. Upstream Tinyland
now implements linear `zwp_linux_dmabuf_v1` (v1–v4) import and non-blocking
implicit fence waiting (`laputa-systems/tinyland#28`, in the revision `packages/upstream_pins.xsh` names),
but the `qemu-tinyland-venus` profile still retains `MESA_VK_WSI_DEBUG=sw`
until dma-buf presentation and frame-time comparisons are qualified on a
`/dev/dri`-capable host. Measurements, host requirements and the
virglrenderer 1.3.0 null-pointer crash that the `mesa-venus` recipe patch
avoids are in [QEMU](QEMU.md#venus-profile-experimental). The base
`seed/images.lock` was stale, so the builds ran from a scratch copy whose
`package_key_x86_64` matched `xsh seed/images.xsh -- key --arch x86_64`;
the lock itself was not repinned.

## Ghostty stack decisions

- Tinyland's keyboard engine is KBVM. Its native Rust seat client replaces
  libseat, and the package proof rejects either libseat or libxkbcommon as a
  runtime dependency. The optional `oracle` feature uses libxkbcommon only
  for component tests. Historical binary and closure measurements below
  predate the upstream migration and require fresh installed-artifact checks.
- `ghostty-custom` is a prebuilt musl release of the `joshuarli/ghostty` fork,
  pinned per architecture with SHA-256 in `packages/ghostty-custom/`. Its
  declared `DT_NEEDED` set is `libEGL.so.1`, `libwayland-client.so.0`,
  `libxkbcommon.so.0`, and `libc.so`. The `xterm-ghostty` terminfo entry is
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
resume, and the post-resume magenta marker. Device removal is covered;
adding devices dynamically remains outside the static kiosk contract.

Those runs used the old read-based denial assertion and manually managed
broker recovery. They establish historical rendering and input behavior,
not the stronger mediation and supervisor claims under review now.

Real hardware remains outside this evidence.
