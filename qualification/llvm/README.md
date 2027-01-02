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
lavapipe. The actual build and guest proofs must pass before promotion.

The producer header's `LLVM_HOST_TRIPLE` is a GNU host triple. Mesa uses it
for debug disassembly; its ORC JIT also uses LLVM's process triple. The recipe
sets the target musl triple explicitly for both gallivm JIT paths so the
producer's host triple cannot select the JIT ABI. The second target backend
in each archive is unused by the native Mesa configuration.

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
