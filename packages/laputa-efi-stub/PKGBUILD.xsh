##! Laputa EFI stub: the firmware fallback loader that boots a bundled Linux kernel with its bundled command line.
use pm.target as pm_target
use pm.types as types

## Package recipe export.
export const name = "laputa-efi-stub"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## Exported declaration `ver`.
export const ver = "1"

## Exported declaration `rel`.
export const rel = "1"

## The architectures whose firmware a stub is built for.
export const architectures = ["x86_64", "aarch64"]

## The stub is a freestanding UEFI application with no runtime dependencies.
export const deps: List[Str] = []

## Clang compiles the stub for the target's UEFI ABI and lld-link writes the PE image.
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

## The x86-64 payload.
export const filetree_x86_64 = [{path: p"usr/lib/laputa-efi-stub/stubx64.efi", kind: "file"}]

## The aarch64 payload.
export const filetree_aarch64 = [{path: p"usr/lib/laputa-efi-stub/stubaa64.efi", kind: "file"}]

## Exported declaration `filetree`.
export const filetree = filetree_x86_64

## Compile the stub as a relocation-free PE32+ EFI application; /Brepro keeps the image free of timestamps.
export proc build(dest: Path) [fs, process, env, error] {
  let build_root = e"XSH_PM_BUILD_ROOT" ?? ""
  let llvm = fp"{build_root}/usr/lib/llvm23/bin"
  let compile = match types.pm_target_arch(pm_target.recipe_target()?) {
    "x86_64" => {name: "stubx64.efi", flags: ["--target=x86_64-unknown-windows", "-mno-red-zone"]}
    "aarch64" => {name: "stubaa64.efi", flags: ["--target=aarch64-unknown-windows"]}
    else => { fail "the EFI stub has no build for this architecture" }
  }
  let flags = compile.flags
  let output = fp"{dest}/usr/lib/laputa-efi-stub/{compile.name}"
  output.parent.mkdir()

  env ({LD_LIBRARY_PATH: f"{build_root}/usr/lib:{build_root}/usr/lib/llvm23/lib"}) {
    run fp"{llvm}/clang-23" @flags "-ffreestanding" "-fno-stack-protector" "-fshort-wchar" \
      "-fno-builtin" "-Os" "-Wall" "-Wextra" "-Werror" "-c" "stub.c" "-o" "stub.obj"
    run fp"{llvm}/lld-link" "/subsystem:efi_application" "/entry:efi_main" "/nodefaultlib" "/Brepro" f"/out:{output}" "stub.obj"
  }
}
