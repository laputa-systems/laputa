##! Installed generation's shared Crabc image, separate from the musl namespace.
use packages.upstream_pins
use pm.util as pm_util

## Package name.
export const name = "crabc-runtime"

## Explicit package payload.
export const package_kind = "payload"

## Keep the runtime and development sysroot on the same producer revision.
export const ver = upstream_pins.crabc_revision

## Package release revision.
export const rel = "1"

## No host compiler is needed for the verified binary distribution.
export const mkdeps_host: List[Str] = []

## Preserve the producer's exact ELF bytes.
export const nostrip = true

## Both products come from one target-specific sysroot.
export let upstream_sources = [upstream_pins.crabc_dynamic_source]

## The shared ELF is its own interpreter.
export const deps: List[Str] = []

## Only the canonical Crabc interpreter belongs in the global library directory.
export const filetree_x86_64 = [
  {path: p"usr/lib/crabc/libc.so", kind: "binary"},
  {path: p"usr/lib/ld-crabc-x86_64.so.1", kind: "symlink"},
]

## The ARM64 interpreter has an architecture-specific name.
export const filetree_aarch64 = [
  {path: p"usr/lib/crabc/libc.so", kind: "binary"},
  {path: p"usr/lib/ld-crabc-aarch64.so.1", kind: "symlink"},
]

## Default manifest for PM's architecture-independent recipe loader.
export let filetree = filetree_aarch64

## Laputa maps /lib to usr/lib. Keep both names inside the selected root.
export proc build(dest: Path) [fs, env, error] {
  let arch = pm_util.target_arch()?
  let loader = f"ld-crabc-{arch}.so.1"
  let libc = p"crabc/usr/lib/libc.so"
  guard hash.sha256(fp"crabc/lib/{loader}")? == hash.sha256(libc)? else {
    fail "Crabc loader and libc differ"
  }
  fs.install(libc, fp"{dest}/usr/lib/crabc/libc.so", 0o755, parents: true, overwrite: false)
  fp"{dest}/usr/lib/{loader}".symlink(to: p"crabc/libc.so")
}
