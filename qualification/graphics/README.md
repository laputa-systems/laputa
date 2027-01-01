# LAP-271: 2D package experiment, not a qualified desktop

This is a **PM resolution experiment**, not an installed Mesa-free system. It
uses the real target-specific catalog and profile APIs; it neither builds nor
runs the packages. The new tests are `tests/system/graphics_closure.xsh`.
The result does not prove the absence of late-loaded or bundled Mesa code and
must not be used as a GPU, browser, media, security, or desktop qualification.
LAP-51 and the existing Workstation and graphics gates are unchanged.

## Resolved candidate and blockers

Use the runtime roots of `qemu-xtty`, plus `tinyland-launcher`. For each of
x86_64-linux-musl and aarch64-linux-musl, `catalog.load_for_target`,
`profile.runtime_roots`, and `graph.runtime_closure` resolve the following
runtime packages (the EFI stub is x86_64 only):

```
baselayout ca-certificates crabc-runtime e2fsprogs
font-ttc-noto-sans-cjk font-ttf-dejavu-sans font-ttf-noto-color-emoji
font-ttf-noto-sans-devanagari laputa-doas laputa-pm laputa-seat musl
tinyland tinyland-launcher xfsprogs xinit xkeyboard-config xsh xtty
[laputa-efi-stub on x86_64]
```

Neither Mesa package, Ghostty, Chromium nor Play resolves into this candidate.
This is **only the declared runtime package graph**. `qemu-xtty` alone omits
`tinyland-launcher`, which owns `/usr/bin/view` and `/usr/bin/see` as well as
the launcher and bar (`packages/tinyland-launcher/PKGBUILD.xsh:123-145`).
img is pinned as a workspace source (`packages/upstream_pins.xsh:56-60`), not
an independent installed package. The package proof checks that its notices
name img and that each of the four clients has no ELF interpreter or
DT_NEEDED (`packages/tinyland-launcher/proof.xsh:6-19`); that proof was **not
run here**. XTTY's package proof checks static PIE, no interpreter or needed
libraries (`packages/xtty/proof.xsh:31-45`); it too was not run here. The
Tinyland recipe selects the broker, shared Crabc and XKB data
(`packages/tinyland/PKGBUILD.xsh:17-24`) and its proof checks the Crabc link
(`packages/tinyland/proof.xsh:21-27`). These are artifact contracts, not new
observations of the saved Workstation disk.

`qemu-tinyland-terminal` actually includes Mesa through Ghostty on both targets;
replacing Ghostty with XTTY is material. Workstation includes Mesa on x86_64
through Chromium. Workstation cannot currently resolve on aarch64: Chromium is
an x86_64-only package (`packages/chromium/PKGBUILD.xsh:17-22`). The tests
check the specific PM missing-root error, rather than silently dropping the
browser. Both Ghostty and Chromium are positive controls: adding either where
available brings Mesa into the candidate's runtime closure.

No `qemu-tinyland-2d` profile was added: a named profile also needs its own
overlay and guest proof (`system/container_build.xsh:34,143-149`), and the
existing screenshot checks are explicitly selected by profile name
(`system/qemu.xsh:957-970`). Those files are outside this task's write boundary.
Copying only the profile would not yield a valid, equivalent proof. The existing
`qemu-xtty` gate also does not forbid `mesa`, `mesa-venus`, or their SONAMEs;
its 2D QEMU setting is not an absence guarantee. The tests demonstrate both
that fact and the behavior of a proposed in-memory forbidden-name policy. Even
that policy does not detect arbitrary bundled drivers, unversioned objects,
ICD manifests, dynamically opened names, or the host renderer: the existing
root gate only inspects ELF SONAME and DT_NEEDED
(`system/container_build.xsh:208-224`).

## Graphics consumer and loader evidence

| Consumer | Package/API evidence | Interpretation and limits |
| --- | --- | --- |
| Tinyland | `packages/tinyland/PKGBUILD.xsh:17-24`; `docs/TINYLAND.md:104-112` | Device broker and CPU compositor; the documented Venus path imports dma-bufs. A 2D guest scanout does not by itself prove the host GPU or compositor are absent. |
| XTTY | `packages/xtty/PKGBUILD.xsh:61-67`, `packages/xtty/proof.xsh:31-45` | Static-PIE artifact contract, XKB runtime data. No actual artifact was inspected in this experiment. |
| view/see and img | `packages/tinyland-launcher/PKGBUILD.xsh:123-145`, `packages/tinyland-launcher/proof.xsh:6-19` | Files and static-ELF/linked-notice proof are explicit; img decoding, actual displayed pixels and supported formats remain untested. |
| Ghostty | `packages/ghostty-custom/PKGBUILD.xsh:17-23`, `docs/NATIVE-CENSUS.md:190-202` | EGL/OpenGL renderer, direct Mesa dependency even on 2D scanout. |
| Chromium | `packages/chromium/proof.xsh:8-11,26-48,57-69,92-102`; `docs/BROWSER.md:33-37` | `chrome` needs `libgbm.so.1`; ANGLE opens `libEGL.so.1` and `libGLESv2.so.2` by name. Package proof checks release manifest, bundle closure and ownership. Checking DT_NEEDED alone misses those opened names. |
| Play | `packages/play/PKGBUILD.xsh:18-30`, `packages/mesa/proof.xsh:189-190,256-260`; `docs/TINYLAND.md:84-90,104-112` | Play's runtime graph names the Vulkan loader but not Mesa; lavapipe or Venus is an independently selected ICD. This is not evidence Play renders without Mesa. Venus uses guest Mesa and host rendering. |

This table covers the named investigation's consumers, not an exhaustive audit
of all executable or dynamically loaded code in the Workstation generation.
Other media, browser subsystems, bundled software renderers, hardware and
indirect consumers remain unqualified. `libvulkan.so` or a Mesa-free package
name alone cannot establish a renderer's implementation. Capture ICD manifests,
resolved libraries and maps at runtime as well as ELF metadata and the source
release identities. Distinguish guest userspace, guest kernel/virtio, QEMU,
virglrenderer and host GPU drivers in each observation.

## Read-only Workstation reference

The supplied `native-desktop-dec31/target/laputa/qemu-workstation/current`
`build-plan.json` has SHA-256
`e257960c0dc820303008a69d12bef3162f07d9bf3573df33fb1d631be2428569`;
`generation.json` has SHA-256
`20d96e9e4e1b022c74f60b8e9338c4e0eb4a9145edc1cbbb57eaf87e61201a78`.
The generation references build plan
`0401eb4bdac72e9ac93bcc0bd826613c8f4830754af20679b2796061bdcf638c`
and has generation identity
`4d5c889d1ffdce7923e2d25e137078004b15b3bf33c753fbe1019aa447c4af81`.
Both documents were read, not rebuilt. The generation selects tinyland
0.1.0-25, xtty 0.1.0-4, tinyland-launcher 0.1.0-11, Chromium
156.0.8078.79-3, Play 0.43.6-1, vulkan-loader 1.4.363.0-1 and Mesa
26.2.4-4; Ghostty is not in that build plan. Chromium's runtime edge names
Mesa, while Play names the Vulkan loader. These are plan/receipt claims, not
independent ELF inspection or proof that the disk was booted. The reference
disk and any host renderer were not inspected or run.

## Parent integration and VM proof still needed

1. Wire a non-default profile, matching overlay, guest proof and host screenshot
   selection together; keep all existing qualification intact. Prohibit both
   current Mesa packages and test negative installation controls; inventory all
   Mesa providers, ICD JSON and actual ELF files, including static/bundled code
   and late loads, in the composed root. Show that a deliberately added provider
   is rejected. Do not equate a package exclusion or SONAME check with this proof.
2. On an installed headless guest with no possible Mesa load path, actually
   exercise Tinyland, XTTY, view and see with pinned img fixtures. Compare
   captured pixels to reference images (including orientation, alpha, color,
   text and error cases). Record artifact identities and capture methods.
3. Exercise application exit/restart, compositor crash, broker loss and device
   removal/recovery; prove denial never falls back to direct device access.
   Record memory, CPU and frame-time distributions with workload, sample count,
   resolution and host configuration, plus a comparable control.
4. Repeat for supported targets and page sizes before promotion; identify the
   host renderer separately. Play, Vulkan, browser, video decoding, physical
   GPUs and their failure/recovery paths remain outside this experiment. No VM,
   hardware, large payload build, network access or live system change was used.
