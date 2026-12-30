##! Shared upstream pin records for package recipes.
## The dated upstream path segment used by Rust distribution sources.
export const rust_distribution_date = "2026-10-01"

## Target checksums for Rust distribution standard-library archives.
export const rust_std_checksums = [
  {
    arch: "aarch64",
    sha256: "ea8fd309578a09c9e12401621a470e6d6b1047f25933207fb8a39d66647d4561",
  },
  {
    arch: "x86_64",
    sha256: "b106b0aa4565cc3525fd3161c69203a9e39044e6e6b4d618f261c3eeda14ad50",
  },
]

## The kernel release shared by the kernel, headers, and perf packages.
export const linux_kernel_version = "7.2.15"

## The canonical source record for the pinned Linux kernel tarball.
export let linux_kernel_source = {
  source: fp"https://cdn.kernel.org/pub/linux/kernel/v7.x/linux-{linux_kernel_version}.tar.xz",
  kind: "auto",
  architectures: ["all"],
  checksums: [
    {
      arch: "all",
      sha256: "d0f6b1d7324c937ccaeb5c4ca7084bfcf71db2edb3e2d3a31f0ad83a681809ab",
    },
  ],
}

## The shared compositor, daemon, and protocol workspace commit.
export const tinyland_revision = "5547e386da69cd678e6b172a0bdc0ff1ef4db70d"

## Checksum-pinned workspace and dependency sources shared by its packages.
export let tinyland_workspace_sources = [
  {
    source: fp"https://github.com/laputa-systems/tinyland/archive/{tinyland_revision}.tar.gz",
    kind: "auto",
    architectures: ["all"],
    checksums: [{arch: "all", sha256: "238d968d0365a676f06f366e6adb893af351de37e0e69c05e1e018d10196bf4d"}],
  },
  {
    source: fp"https://raw.githubusercontent.com/laputa-systems/tinyland/{tinyland_revision}/Cargo.lock => vendor",
    kind: "cargo-vendor",
    architectures: ["all"],
    checksums: [{arch: "all", sha256: "92583e0cf2a63fa1a06c5ac3e596f7f204064da559f4671c4360e26bc3b1b670"}],
  },
  {
    source: p"https://github.com/laputa-systems/kbvm/archive/c21a0508a6505639ec0d46e6f21a60de2d83e2e4.tar.gz => git-kbvm",
    kind: "cargo-git-workspace",
    architectures: ["all"],
    checksums: [{arch: "all", sha256: "f100ee351808d32f0227d4f29938d51f266a83faea6d37615dd4893856d327f3"}],
  },
  {
    source: p"https://github.com/joshuarli/img/archive/79551f4732ac7bf64a965ad74f80dc9b52625bdb.tar.gz => git-img",
    kind: "cargo-git-workspace",
    architectures: ["all"],
    checksums: [{arch: "all", sha256: "a93f6f44648c3a49b00b04e2c9282f4f50d46fc36c948e7cbb946702b069cfa4"}],
  },
]

## The `oxish` product version in the ssh-build release.
export const oxish_version = "0.2.0"

## The ssh-build release of the OxiSH server and its clients. The archive has no top-level directory: `bin/` and the documents below.
export let oxish_release_source = {
  source: p"https://github.com/laputa-systems/ssh-build/releases/download/release-14ef69a2b82eb04923d23e80135262862a54bcd4/oxish-VERSION-ARCH-unknown-linux-musl.tar.xz => oxish",
  kind: "auto",
  architectures: ["all"],
  checksums: [
    {arch: "aarch64", sha256: "8d74ccdd77f7c1a7e2017af5c7656817d01c7a3270eafa03e8d5f55cda4b56eb"},
    {arch: "x86_64", sha256: "b051a4da080c5b238faa0d62cff1c2feed1a47eb1625834012b54b7048710b6a"},
  ],
}

## The licenses, notices and provenance record at the top of the release archive.
export const oxish_release_documents = ["LICENSE-APACHE", "LICENSE-MIT", "THIRD-PARTY.md", "provenance.json"]

## Both halves of the installed Crabc ABI must move with the generation.
export const crabc_revision = "9e3b3d6cb8670098d07a99885dc77a82e5821e3d"

## The dynamic archive holds both the interpreter and development files.
export let crabc_dynamic_source = {
  source: fp"https://github.com/joshuarli/crabc/releases/download/release-{crabc_revision}/crabc-dynamic-ARCH-unknown-linux-musl.tar.xz => crabc",
  kind: "archive",
  architectures: ["all"],
  checksums: [
    {arch: "aarch64", sha256: "267158985f372f930ca89c782a7976e5389e6b2498c290230945681d1fc2cb38"},
    {arch: "x86_64", sha256: "5c964a9680ae36c45ab0c7f2b5c7c37b763a01e0e362126502555ec3ed941475"},
  ],
}

## The static archive of the same release. Only it carries the unwinder, which shared programs link too.
export let crabc_static_source = {
  source: fp"https://github.com/joshuarli/crabc/releases/download/release-{crabc_revision}/crabc-static-ARCH-unknown-linux-musl.tar.xz => crabc",
  kind: "archive",
  architectures: ["all"],
  checksums: [
    {arch: "aarch64", sha256: "c3aee4fa92a7c41d6ff844d2c5fcdf6f07d176627a54e227dfbc3bad225ac6a9"},
    {arch: "x86_64", sha256: "f71ca9c5ab44dbc151fcfc5541214d9066946088128bac1be0945d1b9c1a6297"},
  ],
}
