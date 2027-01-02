# Chromium browser

`qemu-tinyland-browser` is the canonical Tinyland desktop closure plus the
desktop Chromium that chromium-build releases for musl. The profile reuses
`qemu-tinyland-ghostty`'s profile module and shared overlay files, adds the browser
and packaged fonts, and boots under the existing QEMU profile harness.
[`qemu-workstation`](TINYLAND.md#workstation-desktop) installs the same package and
starts it with the same command.

## Pinned release

`packages/chromium/PKGBUILD.xsh` pins the owned
[`chromium-desktop-156.0.8078.79-r3`](https://github.com/laputa-systems/chromium-build/releases/tag/chromium-desktop-156.0.8078.79-r3)
archive:

- asset: `chromium-desktop-156.0.8078.79-r3-linux-x86_64-musl.tar.xz` (135,335,152 bytes)
- SHA-256: `042f303583493aba598a5be5fbff2cdbf9b0013f63a3a94a10a6a80acc7942dd`

The producer repository was archived on 2027-01-01, so this release is the last one and
gets no security updates. Manganese replaces it once it passes the browser proofs.

It is chromium-build's workstation profile of Hydrogen: ALSA, the PDF viewer and
DevTools are in, and libraries the desktop does not need are out. Its programs are
stripped, its ad blocker starts from a prebuilt engine, and the address bar's pop-up
pages, which kept a renderer each, are off. The package installs
the bundle's files unmodified under `/usr/lib/chromium` (`nostrip = true`), keeps
`chrome_sandbox` setuid root (mode `4755`), and adds an XSH launcher at
`/usr/bin/chromium`. The release's `NOTICES.txt`, `CORRESPONDING-SOURCE.txt` and
`licenses/` go to `/usr/share/licenses/chromium/` instead. It installs nothing under
`/etc`.

The bundle holds 21 libraries. Each ELF file finds them through a `RUNPATH` relative
to itself, so the launcher sets no `LD_LIBRARY_PATH`. The launcher's fontconfig file
adds `/usr/share/fonts` to the bundled Noto fonts.

**Graphics come from Laputa's Mesa.** `chrome` links `libgbm.so.1`, and ANGLE opens
`libEGL.so.1` and `libGLESv2.so.2` by name. The recipe depends on `mesa` for all
three. A second Mesa or a GLVND dispatcher would load drivers from another release into
the GPU process, so the package proof fails on any graphics library under `/usr` that
neither the `mesa` package nor ANGLE owns.

The runtime-only dependencies are `xsh` (the launcher) and `alsa-lib`
(`/usr/share/alsa/alsa.conf`, which the bundled `libasound.so.2` opens).

## Profile and session

`profiles/qemu-tinyland-browser.xsh` derives from
`profiles/qemu-tinyland-ghostty.xsh` and adds `chromium`, `laputa-audio`,
`font-ttf-dejavu-sans` and `font-ttf-hack` to the canonical roots. The overlay
shares the Tinyland session, service and boot-hook files by relative symlink;
`system/container_build.xsh` materializes them into the generation overlay. The
profile forbids X11, GTK, GLib, D-Bus, PipeWire, PulseAudio, systemd, libinput, wlroots
and shared LLVM libraries.

The session keeps Ghostty as the compositor's long-lived client. The browser runs as
the ordinary `laputa` user as a second toplevel; closing it returns focus to Ghostty and
leaves Tinyland and Ghostty alive.

`/usr/lib/laputa/browser.xsh` starts the browser and picks its GPU. Chromium opens the
first render node, and in these guests that is the 2D virtio GPU Tinyland scans out on,
where Mesa can only fall back to software. The script then passes the first render node
that has 3D. A machine whose first render node can render gets no flag. Chromium
composites on the virgl GPU and hands Tinyland dma-bufs. Their pixels live on the host, so
Tinyland asks for a copy of each frame before it reads one; its revisions before
`4b5dc25a` showed the browser black.

QEMU attaches `virtio-sound-pci` with `-audiodev wav,id=snd0,timer-period=2000,path=.../audio.wav`
for profiles that select `qemu_audio: .VirtioSnd`. The profile requests 4096M
of guest memory and 1280x800 virgl scanout. The kernel configuration enables
`CONFIG_SECCOMP=y` and `CONFIG_SECCOMP_FILTER=y` in addition to the existing
user, PID, network, IPC and UTS namespaces. Never run the browser with its sandbox off.

## Guest proof

From the checkout root, on Linux x86_64 with KVM and a virgl-capable host:

```sh
agent-admit --class agent --memory-max 6G --wait 20m -- \
  env XSH_MODULE_PATH="$PWD:$PWD/../xsh/core" XSH_ROOT=../xsh \
  .out/host/x86_64/xsh laputa.xsh -- test qemu-tinyland-browser
```

The proof runs as the ordinary `laputa` user. A local XSH HTTP server inside the guest
serves the fixture pages and records their events. The proof checks:

- **Page.** The host finds the page's green, yellow and pink in a captured native
  Wayland frame.
- **Keyboard and pointer.** QMP clicks the page's input, types into it and clicks its
  button; the page reports each event.
- **Tabs.** A second tab loads its own page and closes while the first stays.
- **Sound.** The button plays a 440 Hz WAV through ALSA and the
  [shared mix](AUDIO.md). The host requires nonzero samples in QEMU's recording.
- **PDF.** The viewer shows a one-page document, and the host finds the page's blue in a
  captured frame.
- **DevTools.** The bundled frontend opens in a tab and attaches to the fixture page.
- **Sandbox.** Every live renderer has `NoNewPrivs: 1`, `Seccomp: 2`, more than one
  `NSpid`, and user, PID and network namespaces other than the session's. The GPU
  process has `Seccomp: 2`. No process carries `--no-sandbox`, `--single-process`,
  `--no-zygote` or a switch that turns off one sandbox layer.
- **GPU.** The GPU process maps Laputa's `libgallium` and no graphics library from the
  bundle except ANGLE. The browser reports `gpu_compositing` as enabled on virgl over the
  DevTools protocol, and no renderer was started for software compositing. WebGL draws a pixel on virgl with Chromium's blocklist on and
  with it off, and the GPU process never exits.
- **Stored data.** A second start on the same profile finds the value the first one left
  in local storage.
- **Requests.** Chromium's net log of both starts names no host except `127.0.0.1`.
- **Exit.** Closing the browser's tabs ends all its processes; Tinyland, Ghostty and the
  final frame stay healthy.

`browser-audit.xsh` in the overlay owns the sandbox, GPU library and request checks. The
workstation proof runs the same script on its own browser.

## Crash handler

Chromium starts `chrome_crashpad_handler` with the browser, and two of its processes stay
resident for 1.8 MiB. This build does not run without it (Chromium 156.0.8078.79, release 3, 2026-12-26):

- With `--disable-crashpad-for-testing`, Chromium's switch for this, the network service
  aborts with `Crashing due to FD ownership violation` and starts again: 1,117 times in 12 seconds.
- `--disable-breakpad` changes only reporting. The handler still starts.
- Without the file, the browser ends at startup: `posix_spawn .../chrome_crashpad_handler: No such file or directory`.

So it stays until the package itself goes (LAP-202): the archived producer releases no build without Crashpad.

## Limits

- x86_64 only: the release has no aarch64 archive.
- No screen reader support.
- No file chooser. This Chromium asks one for the place of each download, and without the policy
  `/etc/chromium/policies/managed/no-file-chooser.json` of the profile overlay a download ends without a file or a
  message, and Ctrl+S or the button that changes the folder for downloads ends the whole browser (segmentation fault).
  With it, downloads go to `/home/NAME/Downloads`, Ctrl+S does nothing, and that button and `Save link as` are grey.
  A finished one [opens from the browser's list](TINYLAND.md#start-copy-capture-and-lock).
  `Save image as`, a page's file field and Ctrl+O still do nothing. The browser's menu says
  `Managed by your organization`, as it does with any policy.
- Buttons for a file on the browser's own pages still end it, whatever the policy says: `Import bookmarks` and
  `Export bookmarks`, `Load unpacked` for extensions, and `Select file` for importing passwords (LAP-222).
- Ctrl+P and a page's own print button do nothing. A page may be allowed to show notifications, but none appears. For
  sharing, the browser offers its own tabs, and an empty list of windows.
- No D-Bus, portal, PipeWire or PulseAudio, and no VA-API.
- Chromium's blocklist keeps rasterization on the CPU in the guests; only compositing and
  WebGL use the GPU.
- No physical GPU has run it. The guests prove Mesa's virgl driver only.
- The PDF viewer, DevTools and input to the page are proven in `qemu-tinyland-browser`,
  not again in `qemu-workstation`.
- Tinyland lacks `wp_viewporter`, `zcr_alpha_compositing_v1`, `overlay_prioritizer`, `wp_content_type_v1`, `wp_color_management_surface_v1` and `text-input-v3`.
- The browser's own proof covers playback only. [Desktop sound](AUDIO.md) proves mixing, capture and hotplug with other programs.
- Extensions, TLS and media codecs are not tested here.
