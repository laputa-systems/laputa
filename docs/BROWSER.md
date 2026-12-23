# Helium browser

`qemu-tinyland-browser` is the canonical Tinyland desktop closure plus the
released Helium musl browser. The profile reuses `qemu-tinyland-ghostty`'s
profile module and shared overlay files, adds the browser and packaged fonts,
and boots under the existing QEMU profile harness.

## Pinned release

`packages/helium/PKGBUILD.xsh` pins the owned
[`helium-0.20.3.1-r10`](https://github.com/laputa-systems/chromium-build/releases/tag/helium-0.20.3.1-r10)
archive:

- asset: `helium-0.20.3.1-r10-linux-x86_64-musl.tar.xz` (228,154,980 bytes)
- SHA-256: `897e59fa7889627983dca8aeaada01352e211852d020961ef3aded8e833effe1`

It is a prerelease: the `r6` browser repacked with a library search path in its
ELF files. The browser was not rebuilt and has none of the `r7` to `r9` changes.

The archive extracts to a relocatable bundle under `/usr/lib/helium`. Its
manifest records Helium 0.20.3.1 (Chromium 156.0.8078.79), 495 files and 121
bundled libraries. The package installs the files unchanged (`nostrip = true`), preserves the
archive's `chrome_sandbox` setuid-root mode `4755`, and adds an XSH launcher at
`/usr/bin/helium`; the archive's `/bin/sh` `helium-wrapper` is not used because
Laputa's `/bin/sh` is not a POSIX shell.

Libraries resolve through each ELF file's `RUNPATH`, which is relative to the
file: `$ORIGIN/lib` for the programs and `$ORIGIN` for the files in `lib`. The six
top-level libraries (ANGLE, Vulkan and SwiftShader) need only musl and have none.
musl searches the program's `RUNPATH` for `dlopen` too, so the launcher sets no
`LD_LIBRARY_PATH`. It does set `GBM_BACKENDS_PATH` to the bundle: without it the
bundled Mesa loads `/usr/lib/gbm/dri_gbm.so` from Laputa's different Mesa release
and the GPU process crashes. The only dependency outside the bundle is
`libc.musl-x86_64.so.1`; the package proof checks every `DT_NEEDED` name of all 130
ELF files. The package therefore declares `deps = ["musl"]` and installs nothing
under `/etc`. The package's runtime-only
dependencies are `xsh` (the launcher) and `alsa-lib` (`/usr/share/alsa/alsa.conf`,
which the bundled `libasound.so.2` opens).

The bundle ships its own `libdbus-1`, `libX11`, `libudev`, `libLLVM`, Mesa
`libEGL`/`libgallium` and SwiftShader libraries. Those are archive files, not
Laputa packages; the profile keeps D-Bus, PipeWire, PulseAudio, X11/GTK,
systemd, input, and wlroots packages forbidden.

## Profile and session

`profiles/qemu-tinyland-browser.xsh` derives from
`profiles/qemu-tinyland-ghostty.xsh` and adds `helium`, `laputa-audio`,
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
agent-admit --class agent --memory-max 6G --wait 20m -- \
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
- The button click plays a 440 Hz WAV through Chromium's ALSA backend and
  the [shared mix](AUDIO.md) to virtio-snd. The guest observes `AUDIO_STARTED` and `AUDIO_ENDED`; the host
  requires the QEMU WAV recording to contain nonzero 16-bit PCM samples.
- The browser log reports no GPU process exit.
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
LAPUTA_BROWSER_GPU_PROCESS
LAPUTA_BROWSER_COMPOSITOR_ALIVE
LAPUTA_TINYLAND_BROWSER_PROOF_OK
```

## Limits

- The package is x86_64-only because the release has no aarch64 asset here.
- No D-Bus, portal, PipeWire, PulseAudio or hardware GPU; VA-API is absent.
- The bundle has no GBM backend, so hardware buffers on a real GPU are unavailable ([LAP-155](../TODO.md)). In the guest ANGLE runs on Mesa llvmpipe; Chromium's blocklist keeps WebGL off there.
- Tinyland lacks `wp_viewporter`, `zcr_alpha_compositing_v1`, `overlay_prioritizer`, `wp_content_type_v1`, `wp_color_management_surface_v1` and `text-input-v3`.
- The browser's own proof covers playback only. [Desktop sound](AUDIO.md) proves mixing, capture and hotplug with other programs.
- Clipboard, file upload/download, extension loading, TLS, media codecs and the full Helium UI acceptance matrix remain unverified here.
