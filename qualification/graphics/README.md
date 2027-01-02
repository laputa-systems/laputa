# LAP-271: 2D reference and remaining qualification

The opt-in `qemu-tinyland-2d` profile adds tinyland-launcher to the
qemu-xtty roots. Its package and composed-root gates reject known Mesa
providers, graphics library names and the lavapipe and Venus ICD names.
Neither the package graph nor a filename/ELF gate proves the absence of
renamed, bundled, static or late-loaded code. Package selection of the other
profiles is unchanged; the stricter composed-root check applies to them too.

## Graphics consumers

| Consumer | Evidence and limits |
| --- | --- |
| Tinyland | `packages/tinyland/PKGBUILD.xsh`, `docs/TINYLAND.md`: brokered devices and CPU composition; Venus imports dma-bufs. Guest scanout does not identify the host renderer. |
| XTTY | `packages/xtty/proof.xsh`: static PIE and XKB runtime data are package contracts, not a running-system observation. |
| view/see and img | `packages/tinyland-launcher/PKGBUILD.xsh` and `proof.xsh`: client ownership and static ELF/linked notices; image decoding and displayed pixels remain untested. |
| Ghostty | `packages/ghostty-custom/PKGBUILD.xsh`, `docs/NATIVE-CENSUS.md`: EGL/OpenGL and Mesa, including on 2D scanout. |
| Chromium | `packages/chromium/proof.xsh`, `docs/BROWSER.md`: GBM and ANGLE's late-loaded EGL/GLES; package proof covers its bundle. |
| Play | `packages/play/PKGBUILD.xsh`, `packages/mesa/proof.xsh`, `docs/TINYLAND.md`: Vulkan loader and separately selected ICD; Venus also uses host rendering. |

This is not an exhaustive Workstation audit or a browser, media, GPU, security
or desktop qualification. Capture actual libraries, ICD manifests, process maps
and artifact identities; distinguish guest userspace and kernel from QEMU,
virglrenderer and host GPU drivers. LAP-51 and existing desktop gates remain.

## VM proof

On 2027-01-02 `laputa test qemu-tinyland-2d` passed on x86_64 under KVM. The
guest has 38 package artifacts and no Mesa. It presented Tinyland and XTTY at
1280x800, denied the session direct device access, showed the typed
characters and reported its success marker. XTTY's one embedded font shows
missing glyphs for the multilingual rows, which the proof accepts.

Still pending: on an installed headless guest, establish
that no Mesa load path exists and exercise Tinyland, XTTY, view and see with
pinned img fixtures and pixel comparisons. Test errors, exits, compositor and
broker failure, device removal and recovery; record CPU, memory and frame-time
distributions with a comparable control. Repeat on supported targets and page
sizes. Play, browser, video, hardware and host renderer behavior remain
unqualified.
