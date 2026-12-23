# Helium browser

`qemu-tinyland-browser` is the canonical Tinyland desktop closure plus the
released Helium musl browser. The profile reuses `qemu-tinyland-ghostty`'s
profile module and shared overlay files, adds the browser and packaged fonts,
and boots under the existing QEMU profile harness.

## Pinned release

`packages/helium/PKGBUILD.xsh` pins the owned
[`helium-0.20.3.1-r6`](https://github.com/laputa-systems/chromium-build/releases/tag/helium-0.20.3.1-r6)
archive:

- asset: `helium-0.20.3.1-r6-linux-x86_64-musl.tar.xz` (228,117,284 bytes)
- SHA-256: `61788ea583735fca773aae2b4cce76033bbfb8af7ffb1a238cfd648898f8d462`

The archive extracts to a relocatable bundle under `/usr/lib/helium`. Its
manifest records Helium 0.20.3.1 (Chromium 156.0.8078.79), 495 files and 121
bundled libraries. The package installs the files unchanged (`nostrip = true`), preserves the
archive's `chrome_sandbox` setuid-root mode `4755`, and adds an XSH launcher at
`/usr/bin/helium`; the archive's `/bin/sh` `helium-wrapper` is not used because
Laputa's `/bin/sh` is not a POSIX shell.

`helium` and its bundled closure have no `RPATH` or `RUNPATH`. `readelf -d`
shows one external loader dependency, `libc.musl-x86_64.so.1`; every other
`DT_NEEDED` name resolves inside `/usr/lib/helium/lib`. The package therefore
declares `deps = ["musl"]`, installs `/etc/ld-musl-x86_64.path` with the bundle
directory, and the launcher prepends the bundle to `LD_LIBRARY_PATH`. The
package's runtime-only dependencies are `xsh` (the launcher) and `alsa-lib`
(`/usr/share/alsa/alsa.conf`, which the bundled `libasound.so.2` opens).

The bundle ships its own `libdbus-1`, `libX11`, `libudev`, `libLLVM`, Mesa
`libEGL`/`libgallium` and SwiftShader libraries. Those are archive files, not
Laputa packages; the profile keeps D-Bus, PipeWire, PulseAudio, X11/GTK,
systemd, input, and wlroots packages forbidden.

## Profile and session

`profiles/qemu-tinyland-browser.xsh` derives from
`profiles/qemu-tinyland-ghostty.xsh` and adds `helium`, `alsa-lib`,
`font-ttf-dejavu-sans` and `font-ttf-hack` to the canonical roots. The overlay
shares the Tinyland session, service and boot-hook files by relative symlink;
`system/container_build.xsh` materializes them into the generation overlay.
The canonical `qemu-tinyland-ghostty` overlay now accepts the browser proof flag
in its Tinyland launcher and proof dispatcher, and gives the sound devices to
the `laputa` group. The browser package's fontconfig includes both its bundled
Noto fonts and `/usr/share/fonts`, so the packaged DejaVu, Hack, Devanagari,
CJK and emoji fonts are visible.

The session keeps Ghostty as the compositor's long-lived client. The browser
runs as the ordinary `laputa` user as a second toplevel; closing it returns
focus to Ghostty and leaves Tinyland and Ghostty alive.

QEMU attaches `virtio-sound-pci` with `-audiodev wav,id=snd0,path=.../audio.wav`
for profiles that select `qemu_audio: .VirtioSnd`. The profile requests 4096M
of guest memory and 1280x800 virgl scanout. The kernel configuration enables
`CONFIG_SECCOMP=y` and `CONFIG_SECCOMP_FILTER=y` in addition to the existing
user, PID, network, IPC and UTS namespaces; the sandbox is not weakened.

The passing proof's three live renderers each report `NoNewPrivs=1`,
`Seccomp=2`, a three-field `NSpid` and their own PID namespace inode. They
share Chromium's sandbox user and network namespaces with each other; those are
distinct from the session baseline. Chromium's internal zygote switch
`--no-zygote-sandbox` is a distinct switch from the rejected `--no-zygote`;
no process argv carries `--no-sandbox`, `--single-process` or `--no-zygote`.

## Guest proof

From the checkout root, on Linux x86_64 with KVM and a virgl-capable host:

```sh
agent-admit --class agent --memory-max 12G --wait 20m -- \
  env XSH_MODULE_PATH="$PWD:$PWD/../xsh/core" XSH_ROOT=../xsh \
  .out/host/x86_64/xsh laputa.xsh -- test qemu-tinyland-browser
```

The proof runs as the ordinary `laputa` user and checks:

- `helium` is launched without `--no-sandbox`, `--single-process` or
  `--no-zygote`; no live process carries those flags.
- A local XSH HTTP server inside the guest serves the fixture page and records
  its events; no internet access is used.
- The fixture page's ComputedStyle colours are green `rgb(51, 204, 102)`,
  yellow `rgb(255, 204, 0)` and pink `rgb(204, 51, 102)`. QMP captures the
  native Wayland frame as `screenshot-browser-page.ppm` and the host checks
  those colours in the captured pixels.
- QMP clicks the page input with a native pointer event, types lowercase text
  into it, then clicks the page button with a second pointer event; the page
  posts the focus, input and button events to the guest server.
- A second tab is created with the DevTools HTTP endpoint, loads its own page
  and colour, and closes while the first tab remains.
- Every live renderer has `NoNewPrivs: 1`, `Seccomp: 2`, more than one
  `NSpid`, and its own PID namespace; its user and network namespace
  identities are distinct from the session baseline.
- The button click plays a 440 Hz WAV through Chromium's ALSA backend to
  virtio-snd. The guest observes `AUDIO_STARTED` and `AUDIO_ENDED`; the host
  requires the QEMU WAV recording to contain nonzero 16-bit PCM samples.
- Closing the browser's tabs exits the browser process with no browser
  descendants, while the Tinyland PID, Ghostty terminal and final compositor
  screenshot remain healthy.

The proof logs these acceptance markers on the serial console:

```
LAPUTA_BROWSER_PAGE_COLOURS
LAPUTA_BROWSER_INPUT
LAPUTA_BROWSER_POINTER_CLICK
LAPUTA_BROWSER_TABS
LAPUTA_BROWSER_SANDBOX
LAPUTA_BROWSER_AUDIO_STARTED
LAPUTA_BROWSER_AUDIO_ENDED
LAPUTA_BROWSER_CLOSE
LAPUTA_BROWSER_COMPOSITOR_ALIVE
LAPUTA_TINYLAND_BROWSER_PROOF_OK
```

## Measurements

Measured on Linux x86_64/KVM on threadripper at this revision:

| Item | Command | Value |
|---|---|---|
| bundle disk image | `stat -c %s target/laputa/qemu-tinyland-browser/current/disk.img` | 1,859,125,248 bytes |
| guest root used bytes | `LAPUTA_BROWSER_DISK` in `console.log` | 1,406,398,464 of 1,783,398,400 bytes |
| installed `helium` binary | `LAPUTA_BROWSER_DISK` in `console.log` | 466,369,200 bytes |
| extracted package tree | `du -sb .work/tmp/helium-extracted-0.20.3.1-r6/helium-0.20.3.1-r6-linux-x86_64-musl` | 947,813,181 bytes |
| compressed package payload | `du -sb .out/artifacts/x86_64/v2/sha256/5d1611d0…/payload.tar.gz` | 328,223,579 bytes |
| browser RSS with fixture open | `LAPUTA_BROWSER_PROCESS` markers | main 255,716 kB; three renderers 150,876 / 137,364 / 79,668 kB; 14 processes 1,239,876 kB summed RSS |
| idle Tinyland / Ghostty RSS after close | `LAPUTA_BROWSER_RSS` marker | 11,300 kB / 70,720 kB |
| guest memory after close | `LAPUTA_BROWSER_MEM` markers | MemTotal 4,031,964 kB, MemAvailable 3,864,140 kB |
| boot to first userspace | `LAPUTA_TINYLAND_T first-userspace` | 15.42 s uptime |
| Tinyland session ready | `LAPUTA_TINYLAND_T session-ready` | 17.54 s uptime, 9.17 s after start |
| browser fixture ready | `LAPUTA_TINYLAND_T profile-ready` | 19.56 s uptime, 11.04 s after start |
| audio WAV recording | `stat -c %s target/laputa/qemu-tinyland-browser/audio.wav` | 1,173,704 bytes, 176,398 nonzero 16-bit samples, peak 8000 |

The full proof command exited 0 in about 34 s of QEMU wall time including
the 15.42 s kernel/initramfs-to-userspace startup on the 4 GiB guest.

## Runtime observations

The guest proof logs filtered browser runtime diagnostics as
`LAPUTA_BROWSER_RUNTIME` and the ALSA device state as
`LAPUTA_BROWSER_ASOUND`. The observations below are recorded from that log.

### What the browser asked for and did not get

The passing run's `LAPUTA_BROWSER_RUNTIME` lines and the source/ELF audit show:

- **D-Bus and portals:** no D-Bus connection or portal request was observed.
  The `use_dbus=false` build links `libdbus-1.so.3` only as part of the bundled
  `libatspi`/`libatk-bridge` closure; there is no system or session bus, no
  `xdg-desktop-portal`, no notifications and no logind. GLib-GIO logs its
  missing GSettings schema source (`g_settings_schema_source_lookup`) without
  affecting the page or audio.
- **Wayland protocols Tinyland does not advertise:** Chromium logs missing
  `wp_viewporter`, `zcr_alpha_compositing_v1`, `overlay_prioritizer`,
  `wp_content_type_v1`, `wp_color_management_surface_v1` and `text-input-v3`.
  It renders and accepts keyboard and pointer input over `wl_shm`/
  `xdg-shell` without them.
- **GPU paths:** no DRM primary-node access is granted to the session user
  (`/dev/dri/card0` is denied by the Tinyland proof); the browser renders with
  its bundled Mesa llvmpipe (`LIBGL_ALWAYS_SOFTWARE=1`, `GALLIUM_DRIVER=llvmpipe`)
  and bundled `libEGL`/`libgallium` over Wayland. VA-API probe fails with
  `vaInitialize failed: unknown libva error` because there is no hardware VA-API
  device or driver; FFmpeg falls back to software. The bundle also carries
  SwiftShader (`libvk_swiftshader.so`, `vk_swiftshader_icd.json`) but the proof
  uses the Mesa software path.
- **udev / DNS:** `/run/udev/control` is absent (bundled `libudev` is only used
  for device enumeration fallbacks), and Chromium logs `Failed to read
  DnsConfig` because there is no systemd-resolved or D-Bus DNS service; the
  fixture is loopback-only and needs no DNS.

## Limits

- The package is x86_64-only because the release has no aarch64 asset here.
- The proof uses software rendering (Mesa llvmpipe); VA-API and real GPU paths
  are not exercised in the VM. There is no hardware GPU, no portal, no system
  or session bus, no PipeWire and no PulseAudio; the browser's non-D-Bus
  fallbacks are used.
- Audio is one playback stream to virtio-snd; capture, mixing and hotplug are
  not part of this proof.
- Clipboard, file upload/download, extension loading, TLS, media codecs and
  the full Helium UI acceptance matrix remain covered by the browser project's
  own contract and later desktop stages.
