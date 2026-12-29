##! Private dynamic sysroot for linking against the matching installed Crabc generation.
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

## Both products come from one target-specific sysroot.
export let upstream_sources = [{...upstream_pins.crabc_dynamic_source, kind: "file"}]

## Install the canonical interpreter with the matching sysroot.
export const deps = ["crabc-runtime"]

## Keep the sealed archive intact. PM payloads do not preserve the merged ARM64 loader inode.
export const filetree = [
  {path: p"usr/lib/crabc-dev", kind: "tree"},
]

## Supply an offline sources lock and cache for Buildlib's crabc.acquire.
export proc build(dest: Path) [fs, env, error] {
  let arch = pm_util.target_arch()?
  let target = f"{arch}-unknown-linux-musl"
  let asset = f"crabc-dynamic-{target}.tar.xz"
  let root = fp"{dest}/usr/lib/crabc-dev"
  let source = fp"crabc/{asset}"
  let version = f"release-{ver}"
  let url = f"https://github.com/joshuarli/crabc/releases/download/{version}/{asset}"
  let input = {name: asset, version, target, url, sha256: hash.sha256(source)?.hex(), size: source.metadata()?.size}
  fs.install(source, root / asset, 0o644, parents: true, overwrite: false)
  json.write(root / "sources.lock.json", {schema_version: 1, inputs: [input]})?
}
