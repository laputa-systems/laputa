##! The Rust nightly toolchain XSH's rust-toolchain.toml pins, installed under
##! /usr/lib/rust-nightly. XSH needs unstable language and library features.
use pm.util as pm_util

## Package name.
export const name = "rust-nightly"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## The rustc release the nightly reports, `rustc 1.102.0-nightly`.
export const ver = "1.102.0"

## Package release revision.
export const rel = "4"

## The compiler and its linker run against these libraries.
export const deps = ["musl", "llvm-toolchain", "gnu-stubs"]

## Host-side build dependencies: none, the build only installs files.
export let mkdeps_host: List[Str] = []

const dist_date = "2026-11-09"

## Preserve the released binaries without stripping.
export const nostrip = true

## The three nightly archives of one distribution date, per architecture.
export let upstream_sources = [
  {
    source: fp"https://static.rust-lang.org/dist/{dist_date}/cargo-nightly-ARCH-unknown-linux-musl.tar.xz => cargo",
    kind: "auto",
    architectures: [
      "all",
    ],
    checksums: [
      {arch: "aarch64", sha256: "026f727977ef19976608b6b7b3da807fd5da182e1e777acac474fcbc5b5a518c"},
      {arch: "x86_64", sha256: "4df682002e1f2f58f9e91c6bb7abb4e735f1d5e3a8ca13c2cad3dca4b5334cc5"},
    ],
  },
  {
    source: fp"https://static.rust-lang.org/dist/{dist_date}/rustc-nightly-ARCH-unknown-linux-musl.tar.xz => rustc",
    kind: "auto",
    architectures: [
      "all",
    ],
    checksums: [
      {arch: "aarch64", sha256: "fd56ca625431301a1f221ba98e9ca7a95bdf7ca64230ec8316ee85865aed4833"},
      {arch: "x86_64", sha256: "e36cfb908d79b18bbdf389a4a0cdfa76e8681bd9c7780a5c8b674e6b76a0f75d"},
    ],
  },
  {
    source: fp"https://static.rust-lang.org/dist/{dist_date}/rust-std-nightly-ARCH-unknown-linux-musl.tar.xz => rust-std",
    kind: "auto",
    architectures: [
      "all",
    ],
    checksums: [
      {arch: "aarch64", sha256: "84a0ad1fc2d9fb3ee2491e7615ef633072977cb0e660fb431d81fff1a769d4ac"},
      {arch: "x86_64", sha256: "365cba2a2125f2209f0489de27cfb6761f7f95a635206257ebfc8466b3d4c6b7"},
    ],
  },
]

const filetree_common = [
  {path: p"usr/lib/rust-nightly", kind: "tree"},
]

## Installed file tree on aarch64.
export let filetree_aarch64 = filetree_common.extend(
  [
    {path: p"usr/lib/rust-nightly/bin/cargo", kind: "binary"},
    {path: p"usr/lib/rust-nightly/bin/rustc", kind: "binary"},
    {path: p"usr/lib/rust-nightly/bin/rustdoc", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/libdarling_macro-51a7d3abb3db3288.so", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/libderive_setters-d61a6d88fc4607dd.so", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/libderive_where-0d4be45c3b0371be.so", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/libdisplaydoc-80263a544ad605e9.so", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/libproc_macro_hack-f9d915f5be9b0796.so", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/libref_cast_impl-d6d177eeebb431d2.so", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/librustc_driver-de5f98ce50d491f8.so", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/librustc_index_macros-6b9050602251a211.so", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/librustc_macros-edf630b470946703.so", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/librustc_type_ir_macros-358f0d4b6bb3f3f5.so", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/libschemars_derive-349ccf72f3f3c7c4.so", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/libserde_derive-af57481cf4ebaf69.so", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/libthiserror_impl-06aeae09a494b65f.so", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/libtracing_attributes-c25be9434c89e33f.so", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/libunic_langid_macros_impl-9b8f921493148dc4.so", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/libyoke_derive-f0a8133c78897ddb.so", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/libzerofrom_derive-7425c3d6a68f6a89.so", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/libzerovec_derive-e3fd712454cd553a.so", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/rustlib/aarch64-unknown-linux-musl/bin/gcc-ld/ld.lld", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/rustlib/aarch64-unknown-linux-musl/bin/gcc-ld/ld64.lld", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/rustlib/aarch64-unknown-linux-musl/bin/gcc-ld/lld-link", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/rustlib/aarch64-unknown-linux-musl/bin/gcc-ld/wasm-ld", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/rustlib/aarch64-unknown-linux-musl/bin/rust-objcopy", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/rustlib/aarch64-unknown-linux-musl/bin/wasm-component-ld", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/rustlib/aarch64-unknown-linux-musl/lib/libstd-2fb46731a289e6d5.so", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/rustlib/aarch64-unknown-linux-musl/lib/self-contained/Scrt1.o", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/rustlib/aarch64-unknown-linux-musl/lib/self-contained/crt1.o", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/rustlib/aarch64-unknown-linux-musl/lib/self-contained/crtbegin.o", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/rustlib/aarch64-unknown-linux-musl/lib/self-contained/crtbeginS.o", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/rustlib/aarch64-unknown-linux-musl/lib/self-contained/crtend.o", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/rustlib/aarch64-unknown-linux-musl/lib/self-contained/crtendS.o", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/rustlib/aarch64-unknown-linux-musl/lib/self-contained/crti.o", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/rustlib/aarch64-unknown-linux-musl/lib/self-contained/crtn.o", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/rustlib/aarch64-unknown-linux-musl/lib/self-contained/rcrt1.o", kind: "binary"},
    {path: p"usr/lib/rust-nightly/libexec/rust-analyzer-proc-macro-srv", kind: "binary"},
  ],
)

## Installed file tree on x86_64.
export let filetree_x86_64 = filetree_common.extend(
  [
    {path: p"usr/lib/rust-nightly/bin/cargo", kind: "binary"},
    {path: p"usr/lib/rust-nightly/bin/rustc", kind: "binary"},
    {path: p"usr/lib/rust-nightly/bin/rustdoc", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/librustc_driver-640d82e8b6e1301c.so", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/rustlib/x86_64-unknown-linux-musl/bin/gcc-ld/ld.lld", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/rustlib/x86_64-unknown-linux-musl/bin/gcc-ld/ld64.lld", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/rustlib/x86_64-unknown-linux-musl/bin/gcc-ld/lld-link", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/rustlib/x86_64-unknown-linux-musl/bin/gcc-ld/wasm-ld", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/rustlib/x86_64-unknown-linux-musl/bin/rust-objcopy", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/rustlib/x86_64-unknown-linux-musl/bin/wasm-component-ld", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/rustlib/x86_64-unknown-linux-musl/lib/libstd-d20800c0e0538567.so", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/rustlib/x86_64-unknown-linux-musl/lib/self-contained/Scrt1.o", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/rustlib/x86_64-unknown-linux-musl/lib/self-contained/crt1.o", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/rustlib/x86_64-unknown-linux-musl/lib/self-contained/crtbegin.o", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/rustlib/x86_64-unknown-linux-musl/lib/self-contained/crtbeginS.o", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/rustlib/x86_64-unknown-linux-musl/lib/self-contained/crtend.o", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/rustlib/x86_64-unknown-linux-musl/lib/self-contained/crtendS.o", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/rustlib/x86_64-unknown-linux-musl/lib/self-contained/crti.o", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/rustlib/x86_64-unknown-linux-musl/lib/self-contained/crtn.o", kind: "binary"},
    {path: p"usr/lib/rust-nightly/lib/rustlib/x86_64-unknown-linux-musl/lib/self-contained/rcrt1.o", kind: "binary"},
    {path: p"usr/lib/rust-nightly/libexec/rust-analyzer-proc-macro-srv", kind: "binary"},
  ],
)

## Installed package file tree.
export let filetree = filetree_common

## Install the three archives under usr/lib/rust-nightly, where rustc finds its
## sysroot relative to itself.
export proc build(dest: Path) [fs, env, error] {
  let arch = pm_util.target_arch()?
  let prefix = fp"{dest}/usr/lib/rust-nightly"
  let _ = fs.copy_tree(p"cargo/cargo", prefix, parents: true, overwrite: true)?
  let _ = fs.copy_tree(p"rustc/rustc", prefix, parents: true, overwrite: true)?
  let _ = fs.copy_tree(fp"rust-std/rust-std-{arch}-unknown-linux-musl", prefix, parents: true, overwrite: true)?

  if ! fp"{prefix}/bin/rustc".exists() or ! fp"{prefix}/bin/cargo".exists() {
    fail "the nightly archives did not install bin/rustc and bin/cargo"
  }

  # Laputa links through the LLVM package's lld; no build invokes rust-lld.
  fp"{prefix}/lib/rustlib/{arch}-unknown-linux-musl/bin/rust-lld".remove()

  # No Laputa build compiles sanitizer-instrumented code.
  let runtime_lib = fp"{prefix}/lib/rustlib/{arch}-unknown-linux-musl/lib"
  for runtime in ["asan", "lsan", "msan", "tsan"] {
    fp"{runtime_lib}/librustc-nightly_rt.{runtime}.a".remove()
  }

  # Keep the licence texts; drop the HTML, README and man-page documentation.
  let docs = fp"{prefix}/share/doc"
  fp"{docs}/rust/COPYRIGHT.html".remove()
  fp"{docs}/rust/COPYRIGHT-library.html".remove()
  fp"{docs}/rust/README.md".remove()
  fp"{docs}/cargo/README.md".remove()
  fp"{prefix}/share/man".remove()
}
