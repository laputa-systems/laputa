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
export const tinyland_revision = "a6214fa7a3bf20526d0c546564004fc73ecfe3fa"

## Checksum-pinned workspace and dependency sources shared by its packages.
export let tinyland_workspace_sources = [
  {
    source: fp"https://github.com/laputa-systems/tinyland/archive/{tinyland_revision}.tar.gz",
    kind: "auto",
    architectures: ["all"],
    checksums: [{arch: "all", sha256: "ecb69ab76464132d9c146be5a602ff217797ecb031b5eec8bbe39c7874ef4a02"}],
  },
  {
    source: fp"https://raw.githubusercontent.com/laputa-systems/tinyland/{tinyland_revision}/Cargo.lock => vendor",
    kind: "cargo-vendor",
    architectures: ["all"],
    checksums: [{arch: "all", sha256: "903072f68f659b67ef5cc7ea397bb6c2abe9aaf86c5e70617acf286451911dd7"}],
  },
  {
    source: p"https://github.com/laputa-systems/kbvm/archive/c21a0508a6505639ec0d46e6f21a60de2d83e2e4.tar.gz => git-kbvm",
    kind: "cargo-git-workspace",
    architectures: ["all"],
    checksums: [{arch: "all", sha256: "f100ee351808d32f0227d4f29938d51f266a83faea6d37615dd4893856d327f3"}],
  },
  {
    source: p"https://github.com/joshuarli/img/archive/094072b4da493520bebb6253e4225c8a455584d3.tar.gz => git-img",
    kind: "cargo-git-workspace",
    architectures: ["all"],
    checksums: [{arch: "all", sha256: "5b0ceb70aaa2d2728c872320b0f7a77f738beea0f5ec228d9e87742457de7599"}],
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
export const crabc_revision = "45fd7fa3de05c540d24b724d1daadd55eca6bf6e"

## The dynamic archive holds both the interpreter and development files.
export let crabc_dynamic_source = {
  source: fp"https://github.com/joshuarli/crabc/releases/download/release-{crabc_revision}/crabc-dynamic-ARCH-unknown-linux-musl.tar.xz => crabc",
  kind: "archive",
  architectures: ["all"],
  checksums: [
    {arch: "aarch64", sha256: "12ef03ef4445c6610d8ef5bf8f4506207aed40170bcaece1499a52a67ca3703d"},
    {arch: "x86_64", sha256: "28ddcfbf7493b3d6a9f680b208b7d36a57652a67e7b5525355abf4250a2087ab"},
  ],
}

## The static archive of the same release. Only it carries the unwinder, which shared programs link too.
export let crabc_static_source = {
  source: fp"https://github.com/joshuarli/crabc/releases/download/release-{crabc_revision}/crabc-static-ARCH-unknown-linux-musl.tar.xz => crabc",
  kind: "archive",
  architectures: ["all"],
  checksums: [
    {arch: "aarch64", sha256: "38b504fbbd261d1045dd900c8417713a20b1be99ae579eea53fe2cbcc51fbe00"},
    {arch: "x86_64", sha256: "bb28b89cdfb2e9fce871389b2c46f9fcff855f0374e0b5cdb1cb104a30b79f1b"},
  ],
}
