# Native-code census

The ELF provider audit in [the font stack](FONT-STACK.md) identifies shared
libraries. It does not see C and C++ linked into an executable. The census
accounts for both for the Tinyland and Ghostty profile
(`qemu-tinyland-ghostty`) and for Play, and it is the starting point for
[LAP-51](rfc/LAP-51-c-free-userspace.md). Count FFmpeg, codecs, Linux, Mesa
drivers and allocators. For the shared Crabc migration, identify the actual
libc provider from link inputs and the installed loader. Count one shared
image once even when multiple interpreter and library paths refer to it.
Record static copies separately.

The byte measurements below describe the artifacts recorded at `d4601fa`,
before the independent Tinyland workspace migration. On 2026-11-20 the census
was rerun on a root rebuilt at Laputa `997567b8` (gluon `ba818ba`) and passes:
`native census verified: 7 binaries; 0 attributions open`. On that root
tinyland uses its native Rust seat client, needs only `libc.so`, and the C
`libseat.so.1` client no longer ships. Re-measure before quoting the sizes for
a later root.

## Native Utility Displacement

For [LAP-179](../work/tickets/LAP-179.json), compare pinned Developer and
Workstation generations with the [usr adoption contract](https://github.com/laputa-systems/stuff/blob/main/docs/roadmap.md#native-utility-displacement).
Join installed paths, package and build roots, bundled helpers, static copies
and transitive providers to the [execution census](EXECUTION-CENSUS.md).
Count shared runtime bytes once per profile. Report removed bytes and paths,
retained mechanisms and products with reasons, and unobserved coverage.
Keep development, bootstrap and isolated oracle dependencies distinct.
A proposed replacement changes no measured baseline.

## Build dependencies

The PM graph reports which runtime, bootstrap, proof and build inputs lead to
a provider. It resolves both Linux musl architectures from the same checkout.
From the repository root, with the pinned host tools on `PATH`, run

```sh
export XSH_MODULE_PATH="$PWD"
xsh qualification/native-census/census.xsh -- dependencies
xsh qualification/native-census/census.xsh -- dependencies --providers llvm-toolchain
xsh qualification/native-census/census.xsh -- ratchet HEAD^1
```

The default provider is CMake. Compare the output with
[`cmake.json`](../qualification/native-census/cmake.json). When retiring a
dependency, regenerate that file with `dependencies` piped through `jaq .` and
review the removed edges. Tests compare the allowance to the resolved graph.
CI also rejects additions relative to the integration parent, including a new
consumer in place of a removed one. The graph records declarations. Cargo build
scripts, generation tools and the producers of imported artifacts still need
separate source and execution checks.

The native recipe comparison runs all selected PM proofs with no network in
the build container. On each native Linux host with Docker, fetch the pinned
inputs and compare the payload digests from two empty artifact stores.

```sh
arch=$(uname -m)
make host-xsh fetch-seed seed
XSH_MODULE_PATH="$PWD:$PWD/.out/seed/$arch/core" \
  ".out/host/$arch/xsh" qualification/native-recipes/build.xsh -- qualify "$arch" --fetch
```

The SDKs still install discovery metadata for external consumers. Only the
independent comparison against the previous SDK needs an external CMake
reader. Neither recipe builds nor package proofs execute it.

## Maintenance inputs

Some recipes build from checked-in generator output; their generator tools are
maintenance inputs, not build or bootstrap dependencies. They are recorded
separately from the PM build graph in
[`maintenance.json`](../qualification/native-census/maintenance.json). Each
record names the package, generator, pinned tools, sources, generated outputs
and the command that reproduces them. The Linux record references
[`regeneration.json`](../packages/linux/regeneration.json), whose per-file
records name the generator, pinned kernel/package inputs, tools, output digest
and offline command described in [the Linux README](../packages/linux/README.md).

```sh
export XSH_MODULE_PATH="$PWD:$XSH_ROOT/core"
xsh qualification/native-census/census.xsh -- maintenance
xsh qualification/native-census/census.xsh -- maintenance-ratchet HEAD^1
```

`maintenance` prints the maintenance inputs separately from the build and
bootstrap dependency graph and fails when a package has `files/generated`
without a maintenance record, when a generated file has no record, or when a
record omits its generator, tools, sources, command or outputs. It records the
Mesa, fontconfig, perf, tmux and xkeyboard-config inputs with their existing
host generators; those recipes are not ported. `maintenance-ratchet` rejects a
new package, tool name or output entry in `maintenance.json`, or a new
generator, tool or output in the Linux regeneration manifest, relative to the
given revision; versions and source strings are not compared, so pin bumps pass.
It runs in CI beside the CMake ratchet.

`tests/pm/linux_regeneration.xsh` checks manifest rejection cases,
`tests/pm/perlasm.xsh` compares perlasm helper outputs with literals derived
from the real Perl output, and `tests/system/native_census_maintenance.xsh` checks the maintenance census and
ratchet. Full Linux regeneration verification is run by hand with the offline
command in [the Linux README](../packages/linux/README.md); `verify` regenerates
every recorded file for both architectures and compares bytes.

The maintenance scan only looks in `packages/*/files/generated`, so generated
files stored elsewhere are not discovered; `packages/e2fsprogs/files` and
`packages/xfsprogs/files` hold such files and are tracked in LAP-274.

## Run it

Build and compose the profile's runtime roots with the existing commands, then
run the audit against the composed root. The three commands are the ones this
document was measured with; the plan is the profile's transitive closure, not
the font-only plan that an earlier `make plan` selection leaves behind:

```bash
make build PKGS="baselayout ca-certificates xsh laputa-pm xinit laputa-seat laputa-doas tinyland ghostty-custom play"
xsh pm.xsh -- repo plan --repo . --target x86_64-linux-musl \
  --root baselayout --root ca-certificates --root xsh --root laputa-pm --root xinit \
  --root laputa-seat --root laputa-doas --root tinyland --root ghostty-custom \
  --root play --output .out/census-plan.json
xsh pm.xsh -- root compose .out/census-plan.json --store .out/artifacts/x86_64 \
  --runtime-root baselayout --runtime-root ca-certificates --runtime-root xsh \
  --runtime-root laputa-pm --runtime-root xinit \
  --runtime-root laputa-seat --runtime-root laputa-doas --runtime-root tinyland \
  --runtime-root ghostty-custom --runtime-root play --output .out/census-root
xsh qualification/native-census/census.xsh -- census .out/census-root \
  --plan .out/census-plan.json
```

On the x86_64 Ghostty and Play root built with musl 1.2.6-16, the PM census
passed for all seven tracked binaries. Of 47 regular ELF files, 38 declared
shared-library dependencies. For each of those files, host `lddtree` 1.27
and the packaged musl loader resolved the same transitive set of files after
following root-relative symlinks, including the musl loader and libc alias.
The remaining nine files had no `DT_NEEDED` entries. To repeat the comparison
for one object, set `ROOT` to the absolute composed root and `OBJECT` to its
absolute guest path, then run both commands on native x86_64 Linux:

```sh
lddtree -l -R "$ROOT/" "$OBJECT"
unshare -Ur chroot "$ROOT" /usr/lib/ld-musl-x86_64.so.1 --list "$OBJECT"
```

The first command includes the object itself and prints host-prefixed paths.
The second uses the guest's loader search paths. Both cover startup
dependencies; libraries opened later with `dlopen` need workload evidence.

`make fetch` does not supply Play's release archive when it stops on the
unrelated source. Download it and store it under its SHA-256 in
`.cache/sources/sha256/`.

The measured root was composed from the plan at `d4601fa`, where every planned
artifact is in `.out/artifacts/x86_64`. Re-running the sequence at a later
revision first needs `make build` to fill the store for the packages whose
recipes changed; at `997567b8` the whole closure, including the C++ packages,
builds on x86_64.

`census` reads `qualification/native-census/components.json`. For each listed
binary it checks that the exact `DT_NEEDED` set, `RUNPATH`, and every provider
owner match; that each declared static component still has all of its string
markers; and that each marker declared absent is absent. It also fails when a
package that ships ELF files has no provider entry, so a new native package
must be explained before the audit passes. Every unknown needs its evidence and
a step that would settle it, and each carries `settled`. The run prints the
closed and open counts per binary and ends with
`native census verified: N binaries; M attributions open`, so a remaining
attribution is visible in the output rather than assumed away. On this root no
attribution remains open. Negative runs of a removed marker, a removed provider
entry, and a removed `DT_NEEDED` entry each fail.

`symbols` attributes the symbols of an unstripped build to the archives that
were linked into it. It requires the unstripped and released binaries to share
a build ID, and fails when more than 4,096 non-Rust bytes remain unattributed:

```bash
xsh qualification/native-census/census.xsh -- symbols \
  /absolute/path/to/root/usr/bin/player ~/d/play/build-linux/bin/mpv \
  --archive-dirs ~/d/play/.work/deps/linux/lib --archive-dirs /usr/lib \
  --archive-dirs /usr/lib/gcc/x86_64-alpine-linux-musl/15.2.0
```

## Subject revisions

| Subject | Identity |
|---|---|
| Laputa | `d4601fa` or later; XSH `4da11c9e1` |
| Root | x86_64, 31 packages, 1,535 unique regular files, 332,862,988 bytes, 48 ELF files |
| Ghostty | joshuarli/ghostty `c4f036c72`; release archive SHA-256 `a269c413…efd93b`; installed executable SHA-256 `b26f67cf…9144f0` |
| Play | v0.43.2 at `58e8ffd05bbd`; release archive SHA-256 `1b259f2c…7272c1`; `player` SHA-256 `0c69a185…cc688`; build ID `3e03a0eaca019d8b40b01922e93e8edaac4308ed` |

The root figure is what the composed root measures now. An earlier revision of
this document recorded 332,868,952 bytes; composing the same 31-package file
list from the artifacts in the store gives bytes that do not reproduce it, and
I could not reconstruct which artifact carried the difference. Building the
same root before `d4601fa` gives 332,863,084, and after it 332,862,988 — the
96-byte fall is exactly the removed `/usr/lib` RUNPATH strings on doas-rs (16),
mdevd-rs (48), seatd-rs (16), and tinyland (16). The `tinyland` component
therefore expects `runpath` empty, which only holds from `d4601fa` on.

The release `player` is byte-identical to the `dist/player` that a local
`scripts/build-linux.sh` produced in `~/d/play`, so its unstripped sibling
`build-linux/bin/mpv` (same build ID) is valid symbol evidence for the
release. Play's build used rustc 1.100.0-nightly `574ff7d98` (2026-09-14),
GCC 15.2.0 from Alpine, and the FFmpeg runtime 9.0.2+20261107. The `player`
SHA-256 above is the release archive member. The installed
`usr/bin/player` hashes differently (`4d1bee19…f24d01`) because PM runs
`llvm-strip --strip-unneeded` on every declared binary, which rewrites the
section headers of the already-stripped release; `.text` is byte-identical
between the two and the build ID is unchanged, so `symbols` still applies.

Ghostty has no unstripped counterpart. Its static code is attributed by build
recipe and string markers on the release, and by symbol sizes from a
`-Dstrip=false` build of the same pinned commit (see the Ghostty section).

## Providers

Every package with an ELF file in the root has an entry. `retained` and
`retained-exception` stay native under the LAP-51 scope. `replacement-candidate`
is native code a Rust replacement could plausibly remove.

| Package | Language | Disposition | Role |
|---|---|---|---|
| `alsa-lib` | C | retained | Play audio. [LAP-119](../work/tickets/LAP-119.json) tracks the direct PCM spike. |
| `ffmpeg` | C | retained-exception | FFmpeg runtime and CLI |
| `freetype` | C | replacement-candidate | glyph rasterizer |
| `harfbuzz` | C++ | replacement-candidate | shaper |
| `libdrm` | C | retained | DRM for Mesa |
| `libffi` | C | retained | installed with the Wayland client |
| `libpng` | C | replacement-candidate | FreeType PNG bitmaps |
| `libva` | C | retained-exception | VA-API for the FFmpeg runtime |
| `libxkbcommon` | C | replacement-candidate | Ghostty keyboard translation |
| `mesa` | C/C++ | retained-exception | EGL, virgl, lavapipe, static LLVM |
| `musl` | C | retained-exception | libc and loader |
| `vulkan-loader` | C++ | retained | `libvulkan.so.1` |
| `wayland-libs-client` | C | replacement-candidate | Wayland client library |
| `zlib` | C | replacement-candidate | `libz.so.1` for Play |
| `ghostty-custom`, `play` | Zig or Rust with static C/C++ | prebuilt-release | below |
| `rust-fontconfig`, `tinyland`, `xsh` | Rust (xsh also static C) | rust | below |

`play` declares `libva` for the FFmpeg runtime, which links it.
`libxkbcommon` declares `xkeyboard-config` for its keyboard data. The earlier
root plan had 20 build-only packages: `llvm-toolchain`, a separate LLVM library producer, `cargo`,
`cmake`, `muon`, `samurai`, `pkgconf`, `tic`, `linux-headers`, `gnu-stubs`,
`expat`, `vulkan-headers`, `wayland-dev`, `wayland-protocols`,
`wayland-libs-server`, `wayland-libs-cursor`, and the four optional font packs.
The set tracks the build-system transition: at `d4601fa` the Meson and Ninja
packages still build through `muon` and `samurai`, later revisions replace
both with `gluon`, and removing the separate LLVM library producer brings the
count to 18 without changing the installed
root.

### DRM device discovery

In both graphical profiles the XSH [device service](CORE-INFRASTRUCTURE.md#boot-device-policy)
sets the modes of DRM nodes, and the [seat service](SEAT.md) opens the screen and the input devices for the compositor. Ghostty's EGL driver and Mesa Venus enumerate nodes with
libdrm and read DRM device metadata from sysfs. Play uses lavapipe in the
Ghostty profile and the virtio Vulkan ICD in the Venus profile.

In libdrm 2.4.134, `-Dudev=false` selects node creation through `mknod` in the
legacy DRM open path. `drmGetDevices2` enumerates `/dev/dri` and inspects sysfs
independently. Mesa 26.2.4 uses libudev for its optional Vulkan direct-display
hotplug listener. Both Laputa profiles present through Wayland and exclude
libudev. The package catalog retired `libudev-zero` and its USB ID database
provider `hwdata`.

## Ghostty

`usr/bin/ghostty-custom` is 27,206,760 bytes: 9,064,091 of `.text` and
17,260,592 of `.rodata`. It has no `RUNPATH`.

**Shared providers.** `libfreetype.so.6` (freetype), `libharfbuzz.so.0`
(harfbuzz), `librust_fontconfig.so.5.0.2` (rust-fontconfig), `libEGL.so.1`
(mesa), `libwayland-client.so.0` (wayland-libs-client), `libxkbcommon.so.0`
(libxkbcommon), and musl.

**Static native code.** The release workflow builds with
`zig build -Dapp-runtime=wayland -Doptimize=ReleaseFast -Dstrip=true
-Demit-themes=false -Di18n=false -Dcpu=baseline
-Dfont-backend=rust_fontconfig_freetype -fsys=freetype -fsys=harfbuzz
-fsys=libpng -fsys=zlib` on Alpine with Zig 0.17.0. The default OpenGL
renderer, `-Dinspector`, and `-Dsimd` are on, `sentry` is off on Linux. Each
component below is a Zig-built C or C++ package under `pkg/`, or a vendored
file, and each has a string marker in the stripped binary.

| Component | Language | Version | Evidence beyond the marker |
|---|---|---|---|
| glslang | C++ | source 14.2.0, stamped 13.1.1 | the tarball is glslang-14.2.0; `pkg/glslang/override/glslang/build_info.h` hard-codes 13.1.1, which is the binary's version string |
| SPIRV-Cross | C++ | `476f384e` | `pkg/spirv-cross` fetches that commit |
| oniguruma | C | 6.9.9 | `pkg/oniguruma/build.zig` |
| Dear ImGui with dcimgui | C++ | 1.92.5-docking | the binary reports `Dear ImGui 1.92.5 (19250)` |
| wuffs | C | `7411f488` | `pkg/wuffs` |
| stb_image and resize | C | vendored | `src/stb/stb.c`, PNG only |
| simdutf | C++ | 5.2.8 | `pkg/simdutf`; implementation names `haswell`, `westmere`, `fallback` |
| glad GL and EGL loaders | C | vendored | `vendor/glad/src/gl.c`, `glad_egl.c` |
| Wayland protocol glue | C | generated | wayland-scanner output |
| sound control socket | C | first party | `src/sound/control.c` |
| libc++abi and libunwind | C++ | Zig 0.17.0 bundle | `link_libcpp`; Zig supplies both |

Libraries absent from the binary by marker: Sentry and Breakpad, libpng,
and zlib's own messages (wuffs carries its own deflate).

**Unknowns.** The pinned commit was rebuilt locally with
`-Dstrip=false` and the same `-Doptimize=ReleaseFast -Dcpu=baseline` flags, so
the shares below are measured, not inferred. The local build is not
byte-identical to the CI artifact (its `.text` is 9,242,030 bytes against
9,064,091 and its `.rodata` 17,277,936 against 17,260,592, about 2% larger), so
these are shares of the pinned source rather than of the shipped bytes; the
component set and the stripped markers agree with the release.

| Subject | Why it was unknown | What settled it |
|---|---|---|
| Highway 1.2.0 | `addSimd` links it whenever `-Dsimd` is on, but the stripped binary has no Highway string | the unstripped build: `nm -S` finds 12 `hwy::` symbols (3,545 bytes) and 16 Highway-instantiated `ghostty::N_{AVX2,SSE2,SSE4,SSSE3}` kernels (5,576 bytes); `build.zig.zon` pins highway 1.2.0 |
| Byte share of every component above | the executable is stripped | symbol bytes by archive and object membership, below |
| compiler-rt and translate-c output | no version strings | 42 Zig-runtime symbols (20,913 bytes), one compiler-rt arithmetic helper (207 bytes), no `translate-c` marker, so no C enters this way |

| Component | Symbols | Bytes |
|---|---:|---:|
| SPIRV-Cross | 4,449 | 1,735,020 |
| glslang | 2,891 | 1,635,275 |
| Dear ImGui with dcimgui | 2,738 | 924,031 |
| oniguruma | 1,051 | 469,786 |
| wuffs (prefix) | 508 | 228,922 |
| simdutf | 337 | 222,065 |
| glad GL | 4 | 55,031 |
| stb_image and resize (prefix) | 40 | 36,445 |
| Highway (11 runtime symbols plus 16 instantiated kernels) | 26 | 6,716 |
| sound control socket | 12 | 4,996 |
| glad EGL | 4 | 130 |

The named symbols sum to 5,318,417 bytes. The remainder, 21,018,930 bytes in
12,760 symbols, is Ghostty's own Zig code and runtime plus the Wayland protocol
glue, which the build emits per protocol rather than as one archive. `symbols`
needs a shared build ID and Ghostty's release has none, so this attribution is
a separate check from the Play one. Highway's runtime part alone is the
`hwy::` symbols at 3,545 bytes; the rest is the four-target dispatch kernels
Ghostty instantiates from Highway headers, which is why a stripped binary has
no Highway string: they are unnamed at the C level and only the mangled
`ghostty::N_*` names survive.

## Play

`usr/bin/player` is 9,574,616 bytes with `RUNPATH $ORIGIN/../lib`.

**Shared providers.** `libz.so.1` (zlib), `librust_fontconfig.so.5.0.2`,
`libharfbuzz.so.0`, `libfreetype.so.6`, `libavformat.so.63`,
`libavcodec.so.63`, `libswscale.so.10`, and `libavutil.so.61` (ffmpeg),
`libasound.so.2` (alsa-lib), `libvulkan.so.1` (vulkan-loader),
`libwayland-client.so.0`, and musl. `libva` is reached through the FFmpeg
libraries, not by Play. The only use of zlib is `compress2` for screenshots.

**Static native code.** `crates/player-output/linux-link.args` names
`libplacebo.a`, `libshaderc_combined.a`, `/usr/lib/libstdc++.a`, and
`libgcc.a`; `scripts/build-linux.sh` adds `-static-libgcc`.
`scripts/build-deps-linux.sh` pins the sources and verifies each source by
SHA-256. The unstripped build attributes symbols to the archives that
define them:

| Component | Version | Symbols | Bytes |
|---|---|---:|---:|
| SPIRV-Tools | `ef96ed76` | 9,319 | 2,155,720 |
| glslang | `e1b562a8` | 4,154 | 1,494,257 |
| libplacebo | 7.387.0 | 1,321 | 575,472 |
| libstdc++ | GCC 15.2.0 | 2,397 | 713,649 |
| shaderc | 2026.4 | 200 | 31,478 |
| libgcc and libgcc_eh | GCC 15.2.0 | 110 | 30,386 |
| Rust (the player and its crates) | rustc 1.100.0-nightly | | 2,473,841 |
| Unattributed, not Rust | | 17 | 3,257 |

The 5,000,962 attributed native symbol bytes are 52% of the stripped
executable. Symbol sizes do not include section padding, strings, or unwind
tables. The earlier table named `libshaderc.a`, which lacks the `shaderc_util`
front end; `linux-link.args` names `libshaderc_combined.a`, and with that
archive the residue drops from 25,121 to 3,257 bytes, so `play_symbols`
archives the combined archive and caps residue at 4,096 bytes. The 17 remaining
symbols are `crt`, `main`, `_init`, and `_fini`, `rust_eh_personality`, the four
libm forwarders, and `completed.1`/`object.0` from Rust's self-contained musl
libc — each accounted for, none unexplained. The pinned build-only inputs are
Vulkan-Headers 1.4.363.0, SPIRV-Headers `04fd3caa`, fast_float 8.3.2 (a
libplacebo third-party header), and the Python packages glad2, Jinja2, and
MarkupSafe used by libplacebo's build. Rust crates do not compile C for Linux:
`cc` serves only the macOS bridge and `wayland-backend`, and `compress2` is the
only imported zlib function.

**Unknowns, now closed.**

- SPIRV-Headers is headers only, and no member of `libSPIRV-Tools.a` or
  `libSPIRV.a` names a SPIRV-Headers translation unit.
- `cc` 1.11.1 is reached only from `player-display` and `wayland-backend`.
  `player-display/build.rs` compiles `bridge/metal_window.m` only when
  `CARGO_CFG_TARGET_OS == macos`, which Linux never sets; `wayland-backend`
  compiles its two `log_shim.c` files only under its `log` feature, and
  `cargo tree -e features` shows neither consumer enabling it. No Linux C is
  compiled by a Rust build script.

## Other binaries in the root

**Mesa.** `libgallium-26.2.4.so` (64,825,776 bytes) and `libvulkan_lvp.so`
(67,300,968) in the current x86_64 build each embed LLVM 23.1.5 from the
prebuilt development archive of `llvm-toolchain` with the toolchain libc++abi,
and libgallium also carries LLVM's libunwind. Both are stripped and need
`librt.so` (musl's libc alias) and `libdrm.so.2`; `libvulkan_lvp.so` also needs
`libwayland-client.so.0`. `libvulkan_lvp.so` exports its LLVM symbols
dynamically: 26,062 `llvm::` symbols carry 13,642,673 of the library's
14,781,103 dynamic symbol bytes — 92% of that symbol table and 20% of the
67,300,968-byte file, before section padding. `libgallium-26.2.4.so` exports
only 83 symbols through a version script and links those static LLVM archives
with `-Wl,--gc-sections`; the string `LLVM version 23.1.5` is present but no
`llvm::` symbol survives in the stripped library. The Mesa recipe builds the
link with `-Wl,-Map=libgallium-link.map` and reports the live input-section
totals to its build log: the 46,359,823-byte map attributes 40,548,973 bytes
in 71,646 sections to the development archive's LLVM archives and 416,944
bytes in 2,311 sections to llvm-toolchain's libc++ and libunwind. That is 53.5%
of the 75,795,768-byte linked image and 62.6% of the 64,825,776-byte stripped
file, closing the byte-share attribution. The earlier separate LLVM library
build produced 69,526,696- and 72,798,344-byte libraries with 44,830,058 bytes
in 82,172 LLVM input sections.

**tinyland.** It needs only `libc.so` (musl) and has no `RUNPATH`; at `d4601fa`
it also needed `libseat.so.1`. Its only static native code observed is the LLVM libunwind
in Rust's musl runtime plus clang's CRT. The `could not load
libwayland-server.so` string is wayland-backend's `types::server` `Display`
impl, which compiles in whichever backend is selected. This build selects only
the `rs` backend: the binary imports no `dlopen` or `dlsym`, has no
`libwayland-server.so.0` string, and carries none of the C entry points the
`sys` backend resolves (`wl_display_create`, `wl_global_create`,
`wl_display_run`). The string is therefore unreachable, not a loaded library.
The clang 23.1.5 object in `.comment` is `usr/lib/crtbeginS.o` from the
`llvm-toolchain` package (its other CRT objects and the musl CRT are clang
23.1.0-rc2; rustc 1.99.0 supplies the Rust objects).

**seatd, doas.** The candidate profile selects XSH services for both. In the measured root neither had a `RUNPATH`. seatd needed only `libc.so`, and
doas needed `libcrypt.so` as well, both from musl. At `d4601fa`
seatd-rs also shipped `libseat.so.1` (25,120 bytes), the upstream C client cut
from the pinned seatd release; it is gone from the current root.

**xsh and xsht.** These pre-built seed binaries have no `DT_NEEDED` entries. They
incorporate mimalloc (`libmimalloc-sys 0.1.49`), zstd 1.5.7 (`zstd-sys
2.1.0`), and liblzma (`liblzma-sys 0.4.9`) as C, beside the Rust
zlib-rs 0.6.3, libbz2-rs-sys 0.2.5, and lzma-rust2 0.16.5. The C symbols are
present: 71 `lzma_*`, 236 `ZSTD_*`, and 99 `mi_*` in `xsh`. The `.comment`
GCC 9.4.0 object is Rust's bundled musl self-contained sysroot — `libc.a`,
`crt1.o`, `Scrt1.o`, `crti.o`, `crtn.o`, and `libunwind.a` — which rustc
1.100.0-nightly 2026-09-14 ships for the musl target; the three C archives are
clang 23.1.4/23.1.5. The xz-utils inside `liblzma-sys` 0.4.9 is 5.8.4, from the
crate's `xz/NEWS`.

**Existing closure audit.** The shared-stack closure audit passed on this root
before its candidate recipe and audit were removed. The Rust packages (doas,
mdevd, seatd, tinyland, and the other Rust daemons) no longer pass
`-rpath /usr/lib`, which the default search path made redundant. The audit
accepted a `RUNPATH` only when it was exactly `$ORIGIN/../lib` on a `usr/bin`
file or `$ORIGIN` on a `usr/lib` file, both of which resolve to `/usr/lib`;
Play and the prebuilt FFmpeg archive carry these and the repository has no tool
that rewrites them.

## Replacement gates

Promotion needs all four gate classes for a candidate. These gates apply
before any default changes. Only the zlib candidate's interface and
differential gates have been run, recorded in [zlib gate
evidence](#zlib-gate-evidence-zlib-rs); no gate is closed and this document
replaces nothing.

**Common to every candidate.**

- Correctness: a differential corpus against the C library as oracle, driven
  through the real consumer (Ghostty's font-filtered Zig tests: 206 pass,
  13 skip; Play overlay and subtitle rendering; guest proofs), with every
  skip reported rather than counted.
- Failure: malformed and hostile inputs and allocation, I/O, and disconnect
  failures give the same error class as the oracle, with no unwinding across the C
  ABI, and a fuzz corpus run.
- Closure: `census.xsh` passes with the provider entry updated; the consumer's
  `DT_NEEDED` set shrinks by the replaced SONAME and gains nothing; `nm -D`
  shows the same exported symbol set and `SONAME`; the new provider adds no
  `cc` or `-sys` crate (checked by adding the old library's marker to
  `absent`); unique installed bytes are reported before and after.
- Performance: at least five interleaved samples of baseline and candidate
  with host-readiness checks before and after, median CPU time with range,
  and no regression larger than the observed spread. Startup and idle RSS use
  the existing guest method in [the font stack](FONT-STACK.md).

**Candidates, in the order LAP-51 prioritizes them.**

1. The seatd client (`libseat.so.1`; sole consumer tinyland). Its closure
   target holds since the Tinyland workspace migration: tinyland's `DT_NEEDED`
   is `libc.so` alone and `libseat.so.1` has left the root. The differential
   gates below were not run for that migration. Oracle: the C
   client against the Rust seatd daemon. Correctness covers open seat, open
   and close device, disable acknowledgement, session switch, and device-FD
   ownership. Failure covers daemon disconnect, denied open, `EINTR`, and FD
   exhaustion, and must fail closed. Closure target: tinyland's `DT_NEEDED`
   becomes `libc.so` alone and `libseat.so.1` leaves the root. Performance:
   seat open latency and tinyland guest startup.
2. libxkbcommon (consumer Ghostty). The contract is Ghostty's undefined `xkb_*`
   import list, taken from `nm -D --undefined-only`. Correctness: keysym and
   UTF-8 output for every keycode, modifier state, and group across the
   layouts the proofs use, plus compose sequences and modifier masks.
   Failure: malformed keymap text and a missing XKB directory. Closure:
   `libxkbcommon.so.0` leaves and the `xkeyboard-config` data dependency is
   either kept or replaced by the new provider's data. Performance: keymap
   compile time and per-key cost.
3. zlib as a Rust `libz.so.1` (zlib-rs). Consumers: Play, FreeType, and libpng.
   Output bytes need not match, so correctness is round-trip plus inflate by
   the C oracle at every level, streaming across split inputs, gzip, checksums,
   and return codes. Failure: truncated, corrupt, and bomb inputs; allocator
   hooks. Closure: identical exported symbol set. Performance: `compress2`
   on screenshot-sized RGBA and inflate of compressed PCF fonts. Does not touch
   `ffmpeg-build`.
4. FreeType, HarfBuzz, and libpng together (Skrifa, Swash, Zeno, HarfRust).
   Both applications must move at once to keep one distribution provider.
   Correctness reaches final pixels: fallback boundaries, combining
   sequences, ZWJ emoji, color and bitmap fonts, variable axes, metrics, and
   the Arabic corpus. Failure: the FreeType fuzz corpus and malformed fonts.
   Performance: the 100,000-iteration Arabic shape-and-rasterize workload
   (362.177 ms median CPU with the LTO FreeType) and the startup and idle
   memory pairs. Closure: `libfreetype.so.6`, `libharfbuzz.so.0`, and
   `libpng16.so.16` all leave.
5. Wayland client library. Defer: Mesa's EGL Wayland platform imports the C
   API, so a replacement must pass the same ABI gates for Mesa, Ghostty, and
   Play before it can remove the SONAME.
6. Static components inside prebuilt releases (oniguruma, simdutf, stb,
   wuffs, glslang, SPIRV-Cross, Highway in Ghostty; shaderc, glslang,
   SPIRV-Tools, libplacebo in Play). These change the upstream fork's or Play's
   sources, not a Laputa package. Each now has its unstripped baseline and
   per-component byte share above. A candidate needs an output-equivalence
   corpus (regular-expression matches for oniguruma; shader module validation
   and rendered frames for the shader stack). Play's libplacebo depends on
   shaderc for its generated GLSL, so a front-end swap needs the whole shader
   pipeline rendered identically before it is considered.

## zlib gate evidence (zlib-rs)

The `zlib-rs` package (`packages/zlib-rs`) builds `libz.so.1` from
laputa-systems/zlib-rs at `7495b3eda94f4f37a6e0fa88c20aa678a6e30d91`
(zlib-rs 0.6.8, the `libz-rs-sys` C API with the `gz` feature, rust-nightly 1.102.0). Cargo
builds a static archive and the C toolchain links it under the fork's
`zlib.map` version script, because Rust cannot version symbols itself. The
package installs under `usr/lib/zlib-rs/`, shares no path with `packages/zlib`,
and no profile installs it. The only registry crate it adds to the fork's own
lockfile is `libc 0.2.172`, which the `gz` feature needs.

Run from the checkout root with host XSH tools:

```bash
xsh qualification/zlib-rs/run.xsh -- x86_64   # or aarch64
```

It builds `zlib`, `zlib-rs` and `llvm-toolchain`, composes a root of the three,
and runs `qualification/zlib-rs/check.xsh` in the offline package-tools
container. At Laputa `0314dc09` the `package_key_x86_64` in `seed/images.lock`
no longer matches `packages/llvm-toolchain`, so `make build` stops with `stale
image lock`; the run below used a scratch copy of that commit with only that
key set to the current one, and the local package-tools image digest unchanged.

**What ran (aarch64, 2026-12-25; exit 0).** The current fork commit, in arm64
Linux containers on Apple Silicon: the interface and ABI checks below with the
same two missing exports, and the differential with 56,540 checks, 0 failures
and 9 recorded divergences. This commit fixes the four defects listed after the
table, which are required matches now. This commit has not run on x86_64.

**What ran (x86_64, 2026-11-22; exit 0).** Fork commit `496c33cd`, before those
fixes.

- Interface. SONAME is `libz.so.1` in both. `DT_NEEDED` is `libc.so` alone in
  both, with no `RUNPATH`. The C library exports 95 versioned dynamic symbols
  and the candidate 93, with identical `ZLIB_*` versions on the shared 93 and no
  extra export. The two missing are `gzprintf` and `gzvprintf`: both are variadic
  and zlib-rs defines variadic functions only behind its unstable
  `gzprintf` feature, which the recipe does not enable. The
  static LLVM unwinder that Rust's `std` pulls in is linked with its symbols
  hidden.
- ABI. `z_stream` and `gz_header` offsets and sizes, the integer type sizes,
  and 61 constants are identical between the two `zlib.h` files.
- Differential, C zlib 1.4 as oracle (moved from 1.3.2 by the zlib-rs qualification; the 1.3.2
  run was 15 groups, 56,501 checks, 0 failures): 16 groups, 56,540 checks, 0
  failures, 13 recorded divergences. Every level (-1 to 9) and strategy on nine
  inputs, each stream decoded by both libraries; window bits, memLevel, raw,
  zlib and gzip wrappers; `compress`, `compress2`, `uncompress`, `uncompress2`,
  `compressBound`; streaming with input and output buffers from 1 to 4,096
  bytes; every flush mode; `deflateParams`, dictionaries, priming, copy, reset
  and tuning; `gz_header` round trip; `inflateBack`; `gzopen` write and read
  at every mode, seek, rewind, `gzdirect`, append, `gzdopen`, `gzsetparams`;
  `crc32`, `adler32` and their combines with split, unaligned and overflow
  inputs; truncation at every prefix length, single-byte corruption at every
  position of small zlib, raw and gzip streams, and random junk, each requiring
  the same return code from both; invalid arguments and version checks;
  `inflateSync`; allocator hooks with the allocation failing at every index (no
  leak, same `Z_MEM_ERROR` class); a 256 MiB zeros bomb inflated in full and
  capped at 16 MiB. Controls: the oracle against itself gives 0 failures and
  0 divergences; swapping the roles fails.
- The "zlib 1.4 fixed paths" group (39 checks) is new. It runs inputs for the
  1.4 ChangeLog fixes, each library in its own forked child so that a crash is
  an outcome: `inflateGetDictionary` after an invalid window size and a reset
  (with a 32 KiB buffer and guard bytes), across window modes and for NULL
  arguments; `inflateReset` across `windowBits` 0 streams; `inflateSync` after
  a header error; whole-byte `inflatePrime` into the `inflate_fast` path;
  repeated `deflatePrime` until the pending buffer is full; `inflateBack` on
  600 random and 600 mutated streams with two different window fills (an
  output that differs between the fills read uninitialized window bytes);
  `gzseek` as the first write and repeated `gzseek`; `gzwrite` of large and
  small writes, and with flushes, into a full nonblocking pipe, retrying the
  unconsumed part with a freed caller buffer; length limits; bad CRC, bad
  length, cut and trailing-byte gzip trailers; `deflateSetDictionary` and
  `inflateSetDictionary` misuse; `total_in` after `Z_NEED_DICT`; `inflateCopy`
  of an invalid source; `deflateResetKeep` mid-stream; `gzopen` with `x`; and
  `gzseek` past the end. As a control the same inputs run with zlib 1.3.2 built
  under AddressSanitizer as oracle and 1.4 as candidate: 1.3.2 faults
  (heap-buffer-overflow in `inflateGetDictionary`, `deflatePrime` and
  `inflate_fast` after priming, use-after-free in `gzwrite` on a stalled
  write, a NULL read in `inflateSetDictionary`) or gives different results on
  the `windowBits` 0 reset, `inflateSync`, `inflateBack`, `gzseek`, trailer,
  `total_in`, `inflateCopy` and `deflateResetKeep` inputs. The
  `inflateSync` input with an automatic window is the only one of the
  `inflateSync` inputs that separates 1.3.2 from 1.4.
- Consumer imports. From the 2026-11-20 census root, FreeType imports
  `inflateInit2_`, `inflate`, `inflateEnd`, `inflateReset`; libpng imports
  those plus `crc32`, `deflate`, `deflateInit2_`, `deflateEnd`,
  `deflateReset` and `inflateReset2@ZLIB_1.2.3.4`; Play imports `compress2`.
  All are exported with the same versions. Against the zlib 1.4 build,
  mandoc 1.14.6 additionally imports `gzdopen`, `gzread`, `gzerror`, `gzclose`
  and `zError`.

**Type-aware host comparison.** Libabigail detected a deliberate
structure-size change in a control with identical exported symbols. On
debug-enabled x86_64 glibc builds of the two zlib providers it reported the
two known missing exports and 74 changed function descriptions.
`get_crc_table` returns the table address in both libraries. The C debug
info describes a pointer to an element and the Rust debug info describes a
pointer to the 256-element array. Libabigail treated the C and Rust stream
pointer types as a substitution and left the Rust implementation's field
layout unverified.
Use this comparison as a diagnostic. The header comparison and behavioral
differential remain the qualification checks.

**Differences between zlib-rs and zlib 1.4.** `check.xsh` reports each as a
`KNOWN DIVERGENCE`, matched against the exact recorded outcome of both
libraries, and exits 0; they stay open until accepted or fixed in the fork. A
run of the same inputs with 1.3.2 as oracle gives the second column. "1.4
change" means 1.4 differs from 1.3.2 on purpose and the candidate still
behaves like 1.3.2; "candidate defect" means the candidate differs from both,
or fails in a way neither 1.3.2 nor 1.4 does.

| Input | 1.3.2 | 1.4 | zlib-rs | Class |
|---|---|---|---|---|
| `uncompress`, `uncompress2` into a zero-length buffer | `Z_BUF_ERROR` | same | `Z_DATA_ERROR`, `uncompress2` reports one more input byte | candidate defect, error class |
| gz file under four bytes | transparent read | same | `Z_BUF_ERROR`, no data | candidate defect |
| gz file with a damaged header or first block | read transparently or ended silently (194 samples) | 8 samples | error | candidate defect, narrowed by 1.4 |
| gz file with a bad CRC or length, or damaged data | partial data, then the error | all inflated bytes, then the error | fewer or no bytes, same error | 1.4 change (deliver all gzip data before the error); the candidate is stricter, not unsafe |
| `inflateGetDictionary` with `windowBits` 9 | at most 512 bytes | same | up to 32,768 bytes, correct contents | candidate defect, no memory effect |
| `inflateReset` of a `windowBits` 0 stream, then a larger window | `Z_DATA_ERROR` "invalid window size" | inflates | `Z_DATA_ERROR` | 1.4 change; candidate lags |
| `deflateResetKeep` mid-stream, then a raw stream | does not decode | decodes | does not decode | 1.4 change; candidate lags |
| `inflateSetDictionary` with a NULL dictionary | segmentation fault | `Z_STREAM_ERROR` | `Z_OK`, no read | 1.4 hardening; candidate lags, no fault |
| `inflateCopy` of an invalid source | leaves `dest->state` | sets it NULL | leaves it | 1.4 hardening; candidate lags |

Inputs where the candidate already matches 1.4 and 1.3.2 does not:
`inflateGetDictionary` after an invalid window size and a reset (32,768 bytes,
guard bytes intact), `inflateSync` with an automatic window, whole-byte
`inflatePrime` before `inflate_fast`, `gzseek` as the first write and repeated
`gzseek` zero fill, `total_in` after `Z_NEED_DICT`, and `deflateSetDictionary`
misuse. Inputs that do not separate 1.3.2 from 1.4, and so say nothing about
those fixes: the `inflateSync` inputs with a zlib, raw or gzip window, and the
repeated `inflatePrime` return-code sequence.

Until `7495b3ed` the candidate also aborted on repeated `deflatePrime` with
memLevel 1, copied stale window bytes from `inflateBack` on corrupt streams,
crashed in `gzwrite` of a large buffer into a full nonblocking pipe (the
CVE-2026-85091 path), and lost count of the bytes after a stalled `gzwrite`. It
now gives the zlib 1.4 result for each. The fork also corrects one flaw that
zlib 1.4 still has: `gzprintf` there can report an error for text it accepted.

**Exposure of the installed consumers to the 1.4 fixes** (source greps of the
cached FreeType 2.15.0, libpng 1.6.59 and mandoc 1.14.6 sources, and the
dynamic imports of their installed binaries and of Play 0.43.2; linkage alone
was not used):

| 1.4 fix | FreeType | libpng | mandoc | Play | build-essential-native members |
|---|---|---|---|---|---|
| `gzwrite` buffer overflow (CVE-2026-85091) | no `gz*` | no `gz*` | reads only (`gzdopen`, `gzread`, `gzerror`, `gzclose`) | no | none imports `libz.so.1` |
| `inflateGetDictionary`, `inflateSync`, `inflatePrime`, `inflateBack`, `inflateCopy` | no | no | no | no | none |
| `deflatePrime`, `deflateSetDictionary`, `inflateSetDictionary` | no | no | no | no | none |
| `gzseek`, `gzread` pending skip, zero fill | no | no | no `gzseek` | no | none |
| `gzread` truncated stream and deliver-all-data | no | no | yes, `gzread` at `read.c:508` of a `.gz` page | no | none |
| `deflateResetKeep` mid-stream | no | `deflateReset` (which runs it) before each new chunk stream (`pngwutil.c:430`); mid-stream only after a failed write | no | no | none |
| `inflateReset` and `windowBits` 0 | no, uses -15 and 47 | yes: `inflateInit2` and `inflateReset2` with 0 and `inflateReset` after `Z_STREAM_END` on the same stream, which keeps the same window | no, `gzdopen` uses 47 | no | none |
| `Z_NEED_DICT` `total_in` | treats `Z_NEED_DICT` as an error (`ftgzip.c:766`), never reads `total_in` | the same (`png.c:1021`) | no | no | none |
| `inflate_fast` entry (`bits < 8`) | all `inflate` callers pass through it; no priming, so unchanged | same | same | no `inflate` | none |
| `compress2` | no | no | no | `compress2` for screenshots; not in the ChangeLog | none |

FreeType also carries its own zlib copy in `src/gzip`, which the installed
`libfreetype.so.6.20.7` does not use: it imports `inflate`, `inflateEnd`,
`inflateInit2_` and `inflateReset` from `libz.so.1`. Play's source was read from
the working copy at `/home/josh/repos/play` (commit `26e63f8`, no v0.43.2 tag
there), because the package installs a prebuilt release; the installed
`player` imports `compress2` and no other zlib symbol. The `build-essential-native`
members (`ca-certificates`, `musl`, `zlib`, `llvm-toolchain`, `pkgconf`,
`gluon`, `cmake`, `m4`, `flex`, `bison`, `linux-headers`) and the `rust-nightly`
and `xsh` packages that its plan also builds have no ELF with `libz.so.1` in
`DT_NEEDED` or an undefined zlib symbol. `cmake`, `rust-nightly`'s cargo, `xsh`, `ffmpeg` and
several `llvm-toolchain` binaries contain zlib strings, which this scan cannot
attribute to a bundled copy; such a copy is outside this package.

Qualification on the zlib 1.4 build (`make build JOBS=1`, x86_64): `zlib` (`zlib
ok`), `libpng` (`libpng ok: PNG RGBA round trip`), `freetype` (`freetype ok`),
`mandoc` (`mandoc ok`), `play` and `build-essential-native` all build and pass
their proofs. The installed `player` also runs `--version` and plays a
half-second WAV headlessly against `libz.so.1.4`, printing `duration=0.5`. zlib 1.4
also builds and passes its proof on aarch64.

Other observations. `compressBound` differs from the oracle but never falls
below the size of a real compression; the candidate's `zlibVersion()` is
`1.3.0-zlib-rs-0.6.8` while its header says `1.3.2.zlib-rs-0.6.8`. Over the
test corpus at level 6 the candidate's streams total 621,141 bytes against
572,036 for the oracle; byte equality is not a gate. Installed size is 471,512
bytes against 106,224 for `libz.so.1.4`.

**Not run.** Play screenshots through `compress2` and the font stack's libpng
and FreeType in the guest, including the PCF gzip path. The x86_64 run
of the current fork commit. The fuzz corpus run. The interleaved
performance gate. The closure gate with an installed root, so `census.xsh` is
unchanged and unique installed bytes before and after are not measured.
Acceptance of the divergences above. No gate is closed and no default changes.
