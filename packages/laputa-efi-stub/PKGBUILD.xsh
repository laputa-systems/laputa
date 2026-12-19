##! Laputa EFI stub: the firmware fallback loader that boots a bundled Linux kernel with its bundled command line.
## Package recipe export.
export const name = "laputa-efi-stub"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## Exported declaration `ver`.
export const ver = "1"

## Exported declaration `rel`.
export const rel = "1"

## Only the x86-64 stub exists; aarch64 firmware boot is not qualified yet.
export const architectures = ["x86_64"]

## The stub is a freestanding UEFI application with no runtime dependencies.
export const deps: List[Str] = []

## Clang compiles the stub for the UEFI x86-64 ABI and lld-link writes the PE image.
export const mkdeps_host = ["llvm-toolchain"]

## Exported declaration `upstream_sources`.
export const upstream_sources = [
  {
    source: p"files/stub.c",
    kind: "auto",
    architectures: [
      "all",
    ],
    checksums: [
      {
        arch: "all",
        sha256: "SKIP",
      },
    ],
  },
]

## Exported declaration `filetree`.
export const filetree = [
  {
    path: p"usr/lib/laputa-efi-stub/stubx64.efi",
    kind: "file",
  },
]

## Compile the stub as a relocation-free PE32+ EFI application; /Brepro keeps the image free of timestamps.
export proc build(dest: Path) [fs, process, env, error] {
  let build_root = e"XSH_PM_BUILD_ROOT" ?? ""
  let llvm = fp"{build_root}/usr/lib/llvm23/bin"
  let output = fp"{dest}/usr/lib/laputa-efi-stub/stubx64.efi"
  output.parent.mkdir()

  env ({LD_LIBRARY_PATH: f"{build_root}/usr/lib:{build_root}/usr/lib/llvm23/lib"}) {
    run fp"{llvm}/clang-23" "--target=x86_64-unknown-windows" "-ffreestanding" "-fno-stack-protector" "-fshort-wchar" \
      "-mno-red-zone" "-fno-builtin" "-Os" "-Wall" "-Wextra" "-Werror" "-c" "stub.c" "-o" "stub.obj"
    run fp"{llvm}/lld-link" "/subsystem:efi_application" "/entry:efi_main" "/nodefaultlib" "/Brepro" f"/out:{output}" "stub.obj"
  }
}
