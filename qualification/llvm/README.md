# LLVM input to Mesa

Mesa consumes the development archive of the same `llvm-prebuilt-musl` release
as `packages/llvm-toolchain`: the build-only archive supplies `llvm-config`,
LLVM headers and static libraries, and a static `libz.a`. The producer keeps
zlib enabled so its linker can read compressed debug sections. Mesa requests
static LLVM; `llvm-config` adds `-lz` and its archive's library directory.
The development tree is staged only as a source input, never installed by Mesa.

The Mesa recipe requires `llvm-config` and `libz.a`, attributes live LLVM
sections in the gallium link map to the staged archive, and rejects dynamic
`libLLVM`, `libc++` and `libz.so` dependencies. The Mesa proof also rejects
those dependencies on all its runtime libraries and exercises llvmpipe and
lavapipe. The x86_64 build and proof pass; the native aarch64 build and guest
proofs remain pending.

The producer header's `LLVM_HOST_TRIPLE` is a GNU host triple. Mesa uses it
for debug disassembly; its ORC JIT also uses LLVM's process triple. The recipe
sets the target musl triple explicitly for both gallivm JIT paths so the
producer's host triple cannot select the JIT ABI. The second target backend
in each archive is unused by the native Mesa configuration.

## Replacing the former separate LLVM library recipe

The prebuilt development archive replaces the deleted `packages/llvm-static`
recipe for Mesa. Decisions below come from the pinned release
`llvm-musl-23.1.5-dc0d9b9` (checksums pinned in `packages/upstream_pins.xsh`).

| Setting | Mesa needs | Development archive | Decision |
| --- | --- | --- | --- |
| Version | 23.1.5, matching `llvm-toolchain` | `llvm-config --version` and both `llvm-config.h` say 23.1.5 | Accepted |
| Patches | Any library matching the toolchain's source | Producer applies a DeadStoreElimination stack-depth patch; its Python and host-triple patches affect LLVM's own build and host tools, which Mesa does not run | Accepted |
| RTTI | `-Dcpp_rtti=false` | `--has-rtti` says `NO`; `--cxxflags` has `-fno-rtti` | Matches |
| Exceptions | No C++ exceptions across the boundary | `--cxxflags` has `-fno-exceptions`; producer cache has `LLVM_ENABLE_EH=OFF` | Matches |
| zlib | Mesa keeps `-Dzlib=disabled`; LLVM may link static zlib | Producer has `LLVM_ENABLE_ZLIB=ON`, headers say `LLVM_ENABLE_ZLIB 1`, archive ships static `libz.a`, `--system-libs` prints `-lz` | Accepted: static `libz.a` is a build-only link input; no zlib package, shared library or runtime dependency is added |
| zstd | `-Dzstd=disabled` | Headers say `LLVM_ENABLE_ZSTD 0`; producer cache `LLVM_ENABLE_ZSTD=OFF` | Matches |
| libxml2 | `-Dxmlconfig=disabled` | Producer cache `LLVM_ENABLE_LIBXML2=OFF` | Matches |
| PIC | Shared objects without text relocations | `llvm-config` static archives link into `libgallium` and `libvulkan_lvp`; the build and proof pass, and no `TEXTREL` appears | Accepted |
| C++ library and ABI | Static toolchain C++ runtime, no dynamic `libc++` | `--cxxflags` has `-stdlib=libc++`; `abi-breaking.h` has ABI-breaking checks 0 and reverse iteration 0 | Accepted: Mesa links toolchain libc++/libc++abi statically; runtime `NEEDED` has no `libc++` |
| Targets | Native backend | `--targets-built` prints `X86 AArch64`; both archives carry both backends | Accepted: Mesa asks `llvm-config` for the native configuration and the unused backend is not linked |
| Host triple | Target musl ABI for JIT | `--host-target` prints `x86_64-unknown-linux-musl`; the header's `LLVM_HOST_TRIPLE` is `x86_64-unknown-linux-gnu` | Accepted: the recipe patches both gallivm JIT paths to the target musl triple |
| CPU flags | No ISA above the target baseline | Producer does not set `-march`; the default is lower than `x86-64-v3` | Accepted |

Per installed archive entry, the decision is the same on both architectures:

| Archive path category | Entries | Decision |
| --- | --- | --- |
| `bin/llvm-config` | 1 | Build-only query tool; Mesa requires it and does not install it |
| `include/` | 2,483 | Build-only LLVM and zlib headers; Mesa does not install them |
| `lib/libLLVM*.a` | 119 | Static link input; linked into Mesa's libraries, never a runtime library |
| `lib/libz.a` | 1 | Static link input for LLVM's zlib references; never installed or dynamically linked |
| `lib/cmake/` | 42 | Unused: Mesa builds with Meson; not installed |
| `lib/libRemarks.so*` | 2 | Unused shared library and symlink; not installed, and rejected dynamically |

The two archives have identical normalized path lists (2,648 entries each).
Mesa's built payload installs 41 files, all in its declared `filetree`; none is
a file from the development archive. Its runtime libraries need only the
declared runtime dependencies and libc/libm:

```text
libgallium-26.2.4.so: libdrm.so.2 librt.so
libvulkan_lvp.so: librt.so libdrm.so.2 libwayland-client.so.0
libEGL.so.1.0.0: libgallium-26.2.4.so libgbm.so.1 libdrm.so.2 libwayland-client.so.0 libm.so
libGLESv2.so.2.0.0: libgallium-26.2.4.so
libgbm.so.1.0.0: libdrm.so.2 libm.so
gbm/dri_gbm.so: libgallium-26.2.4.so libm.so libdrm.so.2
```

### Manifest commands

Run from the worktree with scratch under `.work/tmp`; these commands exited 0:

```sh
mkdir -p .work/tmp/llvm-manifest && cd .work/tmp/llvm-manifest
base=https://github.com/laputa-systems/llvm-prebuilt-musl/releases/download/llvm-musl-23.1.5-dc0d9b9
curl -sS --fail --location "$base/checksums" -o checksums
for a in x86_64 aarch64; do
  curl -sS --fail --location "$base/clang+llvm-23.1.5-$a-linux-musl-dev.tar.xz" \
    -o "clang+llvm-23.1.5-$a-linux-musl-dev.tar.xz"
done
grep -- '-dev.tar.xz' checksums | sha256sum -c
for a in x86_64 aarch64; do
  tar -tJf "clang+llvm-23.1.5-$a-linux-musl-dev.tar.xz" | cut -d/ -f2- > "$a.paths"
  awk '{
    if ($0 == "bin/llvm-config") d="use:build-only:llvm-config";
    else if ($0 ~ /^include\//) d="use:build-only:headers";
    else if ($0 ~ /^lib\/libLLVM.*\.a$/) d="use:static-link:libLLVM-archive";
    else if ($0 == "lib/libz.a") d="use:static-link:zlib-archive";
    else if ($0 ~ /^lib\/cmake\//) d="ignore:meson-not-cmake";
    else if ($0 ~ /^lib\/libRemarks\.so/) d="ignore:shared-not-linked";
    else d="ignore:unused";
    print d, $0
  }' "$a.paths" > "$a.decisions"
  cut -d' ' -f1 "$a.decisions" | sort | uniq -c
done
diff -u x86_64.paths aarch64.paths
tar -xJf clang+llvm-23.1.5-x86_64-linux-musl-dev.tar.xz
d="$PWD/clang+llvm-23.1.5-x86_64-linux-musl"
for args in --version --host-target --targets-built --has-rtti --cxxflags --ldflags \
  "--link-static --libs core executionengine mcjit native" \
  "--link-static --system-libs core executionengine mcjit native"; do
  "$d/bin/llvm-config" $args
done
"$d/bin/llvm-config" --link-static --libfiles core executionengine mcjit native \
  | tr ' ' '\n' | { missing=0; while IFS= read -r f; do test -f "$f" || missing=$((missing + 1)); done; echo "missing=$missing"; }
```

Observed: checksum verification reported both archives `OK`; category counts
were `42 ignore:meson-not-cmake`, `2 ignore:shared-not-linked`,
`2483 use:build-only:headers`, `1 use:build-only:llvm-config`,
`119 use:static-link:libLLVM-archive`, `1 use:static-link:zlib-archive`;
`diff` printed nothing; `llvm-config` reported 54 library files and `missing=0`.

The x86_64 build (`make build PKGS=mesa JOBS=8`) and `packages/mesa/proof.xsh`
passed: `llvmpipe (LLVM 23.1.5, 256 bits)` ran OpenGL ES, desktop GL and
lavapipe (`VK_DEVICE_TYPE=4`, Vulkan 1.4). The link map attributed 40,548,973
bytes in 71,646 live input sections to the development archive's LLVM
libraries and 416,944 bytes in 2,311 sections to toolchain libc++/libunwind.

## Moving the pin

Move the version and release revision of the compiler archive in
`packages/llvm-toolchain/PKGBUILD.xsh` and the development archive in
`packages/upstream_pins.xsh` together. Verify each architecture's SHA-256
against the release assets, update both development checksums, and bump Mesa's
release revision. Confirm `llvm-config` reports the intended version, native
target, static libraries and system libraries. Rebuild Mesa on each Linux musl
target and run its proof; check that its link map and dynamic dependencies
satisfy the guards above. Re-run the native census when changing this input.
Editing the toolchain recipe also changes the package-tools image key and
requires its separate image-release process.
