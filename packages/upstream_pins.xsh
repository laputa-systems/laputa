##! Shared upstream pin records for package recipes.
## Build-only LLVM headers, archives, llvm-config and static zlib for Mesa.
## Keep this version and revision in lockstep with packages/llvm-toolchain/PKGBUILD.xsh.
export const llvm_prebuilt_dev_source = {
  source: p"https://github.com/laputa-systems/llvm-prebuilt-musl/releases/download/llvm-musl-23.1.5-dc0d9b9/clang+llvm-23.1.5-ARCH-linux-musl-dev.tar.xz => llvm-dev",
  kind: "auto",
  architectures: ["all"],
  checksums: [
    {arch: "aarch64", sha256: "cf6e217a470dbe7b0b19ac10fccb8859ee29db8685a04bb1489ee04efa4b1d62"},
    {arch: "x86_64", sha256: "cbc92a14a2bbb6c0e52bb6efc1fd1b23000351e40336afb2ceac53df7e45c3f6"},
  ],
}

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
  source: p"https://github.com/laputa-systems/ssh-build/releases/download/release-561ab1dd0bc5a2419a06e71b3c07ebd5708dc937/oxish-VERSION-ARCH-unknown-linux-musl.tar.xz => oxish",
  kind: "auto",
  architectures: ["all"],
  checksums: [
    {arch: "aarch64", sha256: "67483c121cb3dd06954d67d248d1aa0d56f3039f11b4a6f65500026dbed2618f"},
    {arch: "x86_64", sha256: "d6f0a92cfebff3f540f5d6eb3a11a9f67a57a6c47fd8e060a80d920315a3cfa6"},
  ],
}

## The licenses, notices and provenance record at the top of the release archive.
export const oxish_release_documents = ["LICENSE-APACHE", "LICENSE-MIT", "THIRD-PARTY.md", "provenance.json"]

## Both halves of the installed Crabc ABI must move with the generation.
export const crabc_revision = "221ebad38e2a808de811c482191f586adce45a1b"

## The dynamic archive holds both the interpreter and development files.
export let crabc_dynamic_source = {
  source: fp"https://github.com/joshuarli/crabc/releases/download/release-{crabc_revision}/crabc-dynamic-ARCH-unknown-linux-musl.tar.xz => crabc",
  kind: "archive",
  architectures: ["all"],
  checksums: [
    {arch: "aarch64", sha256: "07f050e007b7580576a566d818f8af2b74ec6ec7fdf2a0d07bb1979bd4a8c940"},
    {arch: "x86_64", sha256: "dc4c6cf44453004e4466628a51eae66387ac64152181a07eeb3ed3f53f3a7bec"},
  ],
}

## The static archive of the same release. Only it carries the unwinder, which shared programs link too.
export let crabc_static_source = {
  source: fp"https://github.com/joshuarli/crabc/releases/download/release-{crabc_revision}/crabc-static-ARCH-unknown-linux-musl.tar.xz => crabc",
  kind: "archive",
  architectures: ["all"],
  checksums: [
    {arch: "aarch64", sha256: "8b735aa69b1778a5aaec18eb9a82be00ed958d11a7a06d5b5b1c6e5f771ddb64"},
    {arch: "x86_64", sha256: "cb310e5f977fd38223c2ff5873c1ef11d511e71670788da396d96c60b654dbf1"},
  ],
}
