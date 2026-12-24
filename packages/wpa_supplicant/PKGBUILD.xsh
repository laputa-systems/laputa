##! Package recipe metadata and build operations.
use packages.wpa_supplicant.objects

## Package recipe export.
export const name = "wpa_supplicant"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## Package recipe export.
export const ver = objects.version

## Package recipe export.
export const rel = "2"

## Package recipe export.
export const deps = ["musl", "libnl3"]

## Package recipe export.
export const mkdeps_host = ["llvm-toolchain", "linux-headers", "libnl3"]

## The build installs an xinit service module; xinit runs it at runtime.
export const runtime_only_deps = ["xinit"]

## Package recipe export.
export const upstream_sources = [
  objects.upstream_source,
  {
    source: p"service.xsh",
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
  {
    source: p"wpa_supplicant.conf",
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

## Package recipe export.
export const filetree = [
  {
    path: p"etc/wpa_supplicant/wpa_supplicant.conf",
    kind: "file",
  },
  {
    path: p"usr/bin/wpa_cli",
    kind: "binary",
  },
  {
    path: p"usr/bin/wpa_passphrase",
    kind: "binary",
  },
  {
    path: p"usr/bin/wpa_supplicant",
    kind: "binary",
  },
  {
    path: p"usr/lib/xinit/services/wpa_supplicant.xsh",
    kind: "file",
  },
]

## Package recipe export.
export proc build(dest: Path) [fs, process, env, error] {
  objects.install_programs(dest, objects.station_defs, objects.station_sources, [
    {name: "wpa_supplicant", main: p"wpa_supplicant/main.c"},
    {name: "wpa_cli", main: p"wpa_supplicant/wpa_cli.c"},
    {name: "wpa_passphrase", main: p"wpa_supplicant/wpa_passphrase.c"},
  ])

  fs.install(
    p"service.xsh",
    fp"{dest}/usr/lib/xinit/services/wpa_supplicant.xsh",
    0o644,
    parents: true,
    overwrite: true,
  )

  fp"{dest}/etc/wpa_supplicant".mkdir()

  fs.install(
    p"wpa_supplicant.conf",
    fp"{dest}/etc/wpa_supplicant/wpa_supplicant.conf",
    0o600,
    parents: true,
    overwrite: true,
  )
}
