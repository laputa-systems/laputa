##! Package recipe for ntpd-rs.
use pm.rust as pm_rust

## Package declaration.
export const name = "ntpd-rs"

## Package declaration.
export const package_kind = "payload"

## Package declaration.
export const ver = "2.0.0-alpha.20260715"

## Package declaration.
export const rel = "3"

## Package declaration.
export const deps = ["crabc-runtime"]

## Package declaration.
export const mkdeps_target = ["crabc-dev"]

## Buildlib's Crabc linker uses unstable Cargo settings, so the build takes the nightly toolchain.
export const mkdeps_host = ["buildlib", "llvm-toolchain", "rust-nightly"]

## Package declaration.
export const runtime_only_deps = ["ca-certificates", "xinit"]

## Package declaration.
export const upstream_sources = [
  {
    source: p"repository/ntpd-rs",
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
    source: p"repository/ntpd-rs/Cargo.lock => vendor",
    kind: "cargo-vendor",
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
    source: p"launch.xsh",
    kind: "auto",
    architectures: ["all"],
    checksums: [{arch: "all", sha256: "SKIP"}],
  },
  {
    source: p"ntp.toml",
    kind: "auto",
    architectures: ["all"],
    checksums: [{arch: "all", sha256: "SKIP"}],
  },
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
]

## Package declaration.
export const filetree = [
  {
    path: p"usr/bin/ntp-daemon",
    kind: "binary",
  },
  {
    path: p"usr/bin/ntp-ctl",
    kind: "binary",
  },
  {
    path: p"usr/bin/ntp-metrics-exporter",
    kind: "binary",
  },
  {
    path: p"usr/lib/ntpd-rs/launch.xsh",
    kind: "file",
  },
  {
    path: p"usr/share/ntpd-rs/ntp.toml",
    kind: "file",
  },
  {
    path: p"usr/lib/xinit/services/ntpd-rs.xsh",
    kind: "file",
  },
]

## Package operation.
export proc build(dest: Path) [fs, process, env, error] {
  let programs = ["ntp-daemon", "ntp-ctl", "ntp-metrics-exporter"]
  let release = pm_rust.build_sharing_crabc(programs, [
    "--jobs", "2", "--package", "ntpd", "--no-default-features", "--features", "graviola,rustcrypto", "--bins",
  ])?

  for binary in programs {
    fs.install(release / binary, fp"{dest}/usr/bin/{binary}", 0o755, parents: true, overwrite: true)
  }
  fs.install(p"launch.xsh", fp"{dest}/usr/lib/ntpd-rs/launch.xsh", 0o644, parents: true, overwrite: true)
  fs.install(p"ntp.toml", fp"{dest}/usr/share/ntpd-rs/ntp.toml", 0o644, parents: true, overwrite: true)
  fs.install(p"service.xsh", fp"{dest}/usr/lib/xinit/services/ntpd-rs.xsh", 0o644, parents: true, overwrite: true)
}
