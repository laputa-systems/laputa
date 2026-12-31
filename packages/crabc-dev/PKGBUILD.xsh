##! The pinned Crabc release's archives, for linking against the matching installed Crabc generation.
use packages.upstream_pins
use pm.util as pm_util

## Package name.
export const name = "crabc-dev"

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

## A shared program links the dynamic sysroot and the static archive's unwinder.
export let upstream_sources = [
  {...upstream_pins.crabc_dynamic_source, kind: "file"},
  {...upstream_pins.crabc_static_source, kind: "file"},
]

## Install the canonical interpreter with the matching sysroot.
export const deps = ["crabc-runtime"]

## Keep the sealed archives intact. PM payloads do not preserve the merged ARM64 loader inode.
export const filetree = [
  {path: p"usr/lib/crabc-dev", kind: "tree"},
]

## Supply an offline sources lock and cache for Buildlib's crabc.acquire.
export proc build(dest: Path) [fs, env, error] {
  let arch = pm_util.target_arch()?
  let target = f"{arch}-unknown-linux-musl"
  let root = fp"{dest}/usr/lib/crabc-dev"
  let version = f"release-{ver}"
  var inputs = []
  for linkage in ["dynamic", "static"] {
    let asset = f"crabc-{linkage}-{target}.tar.xz"
    let source = fp"crabc/{asset}"
    let url = f"https://github.com/joshuarli/crabc/releases/download/{version}/{asset}"
    fs.install(source, root / asset, 0o644, parents: true, overwrite: false)
    inputs += [{name: asset, version, target, url, sha256: hash.sha256(source)?.hex(), size: source.metadata()?.size}]
  }
  json.write(root / "sources.lock.json", {schema_version: 1, inputs})?
}
