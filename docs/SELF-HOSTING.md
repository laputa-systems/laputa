# Run the headless self-hosting proof

Use Linux x86_64 with writable KVM, QEMU, Docker, Python 3, jaq, flock, Git, Bash, and GNU tar. The saved disk-tools image must contain `/usr/sbin/debugfs` and `/sbin/mkfs.ext4`. Reserve 12 GiB and two CPUs for build phases. Runtime boot checks use 4 GiB and two CPUs. Rust uses two jobs.

The closed C, Rust, and XSH cohort was qualified on 2026-11-14 with
`nightly-2026-11-09` and compiler image
`sha256:0945d878e03536b232d642bdb42ee6232f20948e56f24d57b5dec63b9997eab7`,
built from XSH `Dockerfile.test`. With the installed PM seed from XSH
`befe5ced1ab8a75b1c92b21c55ed6d6b86f2d4bb`, run:

```sh
bash tests/docker/closed_build.sh .out/seed/x86_64 sha256:0945d878e03536b232d642bdb42ee6232f20948e56f24d57b5dec63b9997eab7
```

The two independent stores matched all three package keys, payload digests,
and archive bytes. Hostile read, write, and TCP builds were refused, and a
kernel without Landlock was refused before a build child ran. This result
qualifies the closed cohort; it does not rerun the successor boot workflow below.

## Prepare the saved inputs

Set these variables to exact saved inputs:

- `SOURCE_REPOSITORY`: the Laputa checkout containing this workflow.
- `FROZEN_XSH`: matching frozen `bin/{xsh,xshi,xsht}` and `core/` trees.
- `XSH_SOURCE`: the frozen source snapshot, including the authorized working-tree patch, without `.git`, `target`, or object caches.
- `VENDOR`: the complete Cargo.lock vendor directory for that source.
- `PM_SEED`: the canonical PM seed directory containing its existing manifest, binaries, core tree, and core archive.
- `SOURCE_CACHE`: the pinned source cache with `sha256/` entries for the selected package closure.
- `SAVED_ARTIFACTS`: the existing immutable PM artifact store.
- `SEED_IMAGE`: the saved xsh-test image ID containing nightly-2026-11-09 for x86_64 musl.
- `PACKAGE_TOOLS_IMAGE`: the saved package-tools image ID for composing A.
- `TOOLS_IMAGE`: the saved disk-tools image ID containing `debugfs` and `mkfs.ext4`; use the package-tools image when it contains both.
- `KACHE_TOOL` and `MOLD_TOOL`: the declared bootstrap executable paths.

Check that `.work/` is ignored through the checkout's local Git exclude. Create a disposable Laputa snapshot:

```sh
set -euo pipefail
git -C "$SOURCE_REPOSITORY" check-ignore .work/
REPOSITORY="$SOURCE_REPOSITORY/.work/tmp/self-hosting/repository"
INPUT_ROOT="$REPOSITORY/.work/input-root"
OUTPUT_ROOT="$REPOSITORY/.work/output"
ARTIFACTS="$REPOSITORY/.work/artifacts"
CONTEXT="$REPOSITORY/.work/context"
XSH="$FROZEN_XSH/bin/xsh"
mkdir -p "$REPOSITORY" "$INPUT_ROOT" "$OUTPUT_ROOT" "$ARTIFACTS"
(
  cd "$SOURCE_REPOSITORY"
  git ls-files -z --cached --others --exclude-standard |
    tar --null --files-from=- -cf -
) | tar -C "$REPOSITORY" -xf -
mkdir -p "$REPOSITORY/.out/seed/x86_64" "$REPOSITORY/.cache/sources"
cp -R "$PM_SEED/." "$REPOSITORY/.out/seed/x86_64/"
cp -R "$SOURCE_CACHE/." "$REPOSITORY/.cache/sources/"
cp -R "$SAVED_ARTIFACTS/." "$ARTIFACTS/"
```

Construct the existing closed-build scratch image with explicit seed inputs:

```sh
mkdir -p "$CONTEXT/bin" "$CONTEXT/core" "$CONTEXT/links/usr/bin"
for name in xsh xshi xsht; do
  cp "$FROZEN_XSH/bin/$name" "$CONTEXT/bin/$name"
done
cp "$FROZEN_XSH/core/"*.xsh "$CONTEXT/core/"
cp -R "$FROZEN_XSH/core/lib" "$CONTEXT/core/lib"
cp "$KACHE_TOOL" "$CONTEXT/bin/kache"
cp "$MOLD_TOOL" "$CONTEXT/bin/mold"
chmod 0755 "$CONTEXT/bin/kache" "$CONTEXT/bin/mold"
cp "$REPOSITORY/pm.xsh" "$CONTEXT/pm.xsh"
cp -R "$REPOSITORY/pm" "$CONTEXT/pm"
mkdir -p "$CONTEXT/vmlib"
cp "$REPOSITORY/vmlib/c_build.xsh" "$CONTEXT/vmlib/c_build.xsh"
cp -R "$REPOSITORY/tests/docker/fixtures/closed-build" "$CONTEXT/cohort"
mkdir -p "$CONTEXT/cohort/pm"
cp "$REPOSITORY/pm/proof.xsh" "$CONTEXT/cohort/pm/proof.xsh"
cp "$CONTEXT/cohort/probe.c" "$CONTEXT/probe.c"
ln -s ../lib/llvm23/bin/clang "$CONTEXT/links/usr/bin/clang"
SCRATCH_IMAGE="laputa-self-hosting-inputs:local"
docker build --network none --pull=false --build-arg "SEED_IMAGE=$SEED_IMAGE" \
  -f "$REPOSITORY/tests/docker/closed_build.Dockerfile" -t "$SCRATCH_IMAGE" "$CONTEXT"
container=$(docker create "$SCRATCH_IMAGE" /bin/xsh)
docker export "$container" | tar -C "$INPUT_ROOT" -xf -
docker rm "$container"
```

Stage the frozen source, vendor, and workflow. Preserve Clang's canonical resource-directory path and the saved image's libc alias:

```sh
mkdir -p "$INPUT_ROOT/inputs/laputa" "$INPUT_ROOT/inputs/xsh" \
  "$INPUT_ROOT/inputs/vendor" "$INPUT_ROOT/src/laputa" "$INPUT_ROOT/artifacts" \
  "$INPUT_ROOT/output" "$INPUT_ROOT/scratch" "$INPUT_ROOT/proc" "$INPUT_ROOT/dev"
tar -C "$REPOSITORY" --exclude='./.work' --exclude='./.out' --exclude='./.cache' -cf - . |
  tar -C "$INPUT_ROOT/inputs/laputa" -xf -
cp -R "$XSH_SOURCE/." "$INPUT_ROOT/inputs/xsh/"
cp -R "$VENDOR/." "$INPUT_ROOT/inputs/vendor/"
cp "$REPOSITORY/guest/self-hosting-build.xsh" "$INPUT_ROOT/inputs/build.xsh"
cp -R "$CONTEXT/cohort" "$INPUT_ROOT/checkout-one"
cp -R "$CONTEXT/cohort" "$INPUT_ROOT/checkout-two"
ln -s ../../lib/ld-musl-x86_64.so.1 "$INPUT_ROOT/usr/lib/libc.so"
```

## Build and qualify the replacement

Build A through the existing profile builder:

```sh
XSH_MODULE_PATH="$REPOSITORY" "$XSH" "$REPOSITORY/seed/self_hosting_profile.xsh" -- \
  "$REPOSITORY" "$ARTIFACTS" "$OUTPUT_ROOT" "$PACKAGE_TOOLS_IMAGE"
cp -R "$PM_SEED" "$INPUT_ROOT/inputs/seed-A"
cp -R "$ARTIFACTS" "$INPUT_ROOT/inputs/artifacts-A"
cp -R "$SOURCE_CACHE" "$INPUT_ROOT/inputs/source-cache"
cp "$OUTPUT_ROOT/current/generation.json" "$INPUT_ROOT/inputs/generation-A.json"
"$REPOSITORY/tests/integration/self_hosting.sh" compile \
  "$REPOSITORY" "$INPUT_ROOT" "$OUTPUT_ROOT" "$TOOLS_IMAGE" "$XSH"
"$REPOSITORY/tests/integration/self_hosting.sh" qualify \
  "$REPOSITORY" "$INPUT_ROOT" "$OUTPUT_ROOT" "$TOOLS_IMAGE" "$XSH"
```

The compile phase requires a missing output disk and creates an empty 24 GiB filesystem. The driver normalizes copied modes through PM's checkout policy. A UID 65534 probe reads every regular input file, checks writable output and scratch, and opens `/dev/null` before formatting the input disk. The guest runs Cargo offline with the pinned toolchain, as UID 65534 inside a chroot and private network namespace. kache receives no host object cache.

Qualification compares baseline and replacement package keys, payload digests, and archive bytes for the existing C, Rust, and XSH cohort. Existing artifact metadata must name the runners that executed each build. The replacement runs the existing long-double printf and arbitrary-precision seq tests.

## Compose and boot the successor

```sh
"$REPOSITORY/tests/integration/self_hosting.sh" compose \
  "$REPOSITORY" "$INPUT_ROOT" "$OUTPUT_ROOT" "$TOOLS_IMAGE" "$XSH"
"$REPOSITORY/tests/integration/self_hosting_successor.sh" \
  "$REPOSITORY" "$INPUT_ROOT" "$OUTPUT_ROOT" "$TOOLS_IMAGE" "$XSH"
```

Inside A, the compiled runners populate B's existing seed format. PM builds the selected closure and composes a matching kernel/root bundle, including the closed cohort. PM reuses immutable A kernel artifacts. Source mounts remain read-only during execution. The guest publishes the complete bundle beneath `/successor` on the output disk.

The host extracts the completed bundle with debugfs. Before boot, the verifier reads the actual root filesystem receipt from the disk's root partition, compares the selected PM kernel, and validates the GPT disk image. Stale-generation, mixed A-root/B-disk, corrupt-disk, and altered-kernel candidates must fail for their specific invariants. A's kernel, disk, and receipt bytes must remain unchanged across rejection.

B must report its expected running generation, differ from A, and have installed runner hashes equal to the actual guest compilation outputs. B executes the C and Rust payloads and reads the XSH payload. The driver publishes verified A and B bundles into the normal activation store. It admits their exact kernel and disk hashes under a local development policy, stages B, and boots through `qemu.boot_command_argv`.

Two deliberate B health failures exhaust the normal attempt budget and select A. The driver checks A's receipt and seed runner hashes after fallback. It then restages B, verifies B's receipt, boot serial, runner hashes, and payload behavior, and calls the normal manual confirmation operation. Finally it stages and confirms A as an operator rollback. The driver compares A's bundle hashes and the mutable build-volume hash across the failed boots and rollback. Both root disks use the existing launcher's snapshot mode.

For the portable receipt gate, run `xsht test tests/system/self_hosting.xsh`
with the configured module path. The test pairs the frozen A receipt with the
same generation identity and a different root digest. It checks that install,
stage, restage, and confirm all refuse the mismatch before calling disk
tools, publishing images, or changing the current/fallback record.
This check does not boot a guest. The remaining integration step is the
existing installed-tools A-to-B-to-A run below with the saved inputs on
Linux x86-64/KVM.

## Rebuild selected packages with installed tools

Use this shorter path to change the installed `baselayout` package without rebuilding XSH. Prepare the same declared tool root, Laputa snapshot, seed, artifact store, and source cache. Omit the XSH source and Cargo vendor copies. Keep `inputs/seed-A`, `inputs/artifacts-A`, `inputs/source-cache`, and `inputs/generation-A.json`. Use a saved disk-tools image containing both `debugfs` and `mkfs.ext4`; the package build image and disk-tools image may differ.

Save A's `etc/os-release` as `inputs/previous-os-release`. Write the intended replacement to `inputs/development-os-release`. The two files must differ. The guest copies that declared edit into its disposable `packages/baselayout/files/rootfs/etc/os-release` source before invoking normal PM. Keep the repository's package sources unchanged on the host.

Install A's verified bundle into the local activation store before building
inside A. Supply the saved expected receipt separately from the candidate
bundle. Activation checks the full receipt, including the root digest, before
inspecting disk contents or changing activation state:

```sh
XSH_MODULE_PATH="$REPOSITORY" "$XSH" "$REPOSITORY/seed/self_hosting_activation.xsh" -- \
  install "$OUTPUT_ROOT" "$OUTPUT_ROOT/current" "$INPUT_ROOT/inputs/generation-A.json" \
  "$OUTPUT_ROOT/current/vmlinuz" "$TOOLS_IMAGE"
"$REPOSITORY/tests/integration/self_hosting.sh" compose-package \
  "$REPOSITORY" "$INPUT_ROOT" "$OUTPUT_ROOT" "$TOOLS_IMAGE" "$XSH"
"$REPOSITORY/tests/integration/self_hosting_successor.sh" \
  "$REPOSITORY" "$INPUT_ROOT" "$OUTPUT_ROOT" "$TOOLS_IMAGE" "$XSH" installed-tools
```

Start with a missing `output.ext4`. The package phase creates the same empty 24 GiB build volume as the source-build phase. Each phase formats a 12 GiB read-only input disk. A verifies that the declared seed runners equal its installed runners before invoking the existing successor composer. The composer rebuilds `baselayout` and builds the C, Rust, and XSH cohort through normal PM, then produces B. B must contain the intended `os-release` bytes and a different `baselayout` artifact key. Both A recovery boots require the original file. This mode compares B's installed runners to the declared A seed; it does not claim an XSH source rebuild.

Keep the closed cohort's sources and tools unchanged when checking its existing payload assertions. For a component change, update the owning behavior regression with the intended result before running the successor proof.

To reproduce the 2026-11-12 Linux x86_64/KVM selected-package input set, use Laputa base `b4bc8a8a87acf8eeffa74ed0ede727303921d3cd` with this workflow. Keep these declared bootstrap identities:

- Seed xsh SHA-256: `6b001589607bf7723e38e53496d9bb3ce7f5fc5bde2ac131fd4c7d42200754de`.
- Seed xsht SHA-256: `744e89ae2c55230fa2fe2d0b4eaaba2eefc76184804b2c223399af81bbcc1379`.
- The seed manifest records XSH `131ccc686b6afcf8a47981176d9985d839f5f54c` with a dirty source tree. The binary hashes identify the supplied products; this result does not qualify a clean build of that source revision.
- Package-tools image: `sha256:d2bf78f7f521a0992f72b620632fe31fb88ccbe5433e41240a5ddc7064c8f397`.
- Saved declared tool-root image: `sha256:cbe8e464fc60abc466bc08467f335476428299294446db8b85e973b6d21db4cc`.
- Disk-tools image: `sha256:2d6f716aada6a0161fbf11d9b1a53c16fbc7747ab95c1e339c6aefdc07a56911`.
- Reused Linux kernel SHA-256: `6207db4b3bfa96545a468ef37242fa795f298323314feb42737d53d5fb7d71d0`.

Write these three lines, ending with a newline, as the development `os-release` input:

```text
NAME="Laputa Linux"
ID=laputa
BUILD_ID="self-hosted-baselayout"
```

The rebuilt `baselayout` artifact key is `5b68612a6560f600bd493fddffbf1e0acb080163f00e16df27d9a75b323d0668`; A's original key is `243fbf890a1f205daeddac93860b3c835bb94d7126f4095b6f801ee49792c3e8`.

The recorded combined `self_hosting_successor.sh ... installed-tools` run exits zero. A is generation `906009468ffe783b2078aacfe5f1002e7294a15ac57712e50a2d09766229a8a5`; B is `9c6c2e501c9763fa8636699ba68e25d440a18914bcbded9f8f4128d00959230d`. Two deliberate B failures restore A. B then passes the actual receipt, runner, package-key, metadata, and C/Rust/XSH behavior checks and confirms at boot serial 3. Operator rollback confirms A at serial 4. A's four bundle hashes and the complete mutable build-volume hash remain equal before and after the sequence. The focused activation, launcher, QEMU, and self-hosting native checks pass 65 tests; the host-lock regression also passes.

## Build and test XSH in the Developer guest

The `qemu-developer` profile boots a guest that clones XSH, builds it and runs `xsht` with no host-prepared tool roots, bind mounts or saved compiler images. Its closure is the compiler closure plus the owned releases below; no Python, Node, Lean or Zig is installed.

| Package | Pin |
| --- | --- |
| `git` 2.56.0 | `laputa-systems/git-build` `release-ce37e7876c0f365862c09b57805363e41acd6560`, sha256 per architecture in `packages/git/PKGBUILD.xsh` |
| `jaq` 3.2.0 | `laputa-systems/jaq` `release-477b0407d558e61531336f9ac5040d200cf5d728`, sha256 per architecture in `packages/jaq/PKGBUILD.xsh` |
| `buildlib` 0.16.1 | the Buildlib release `ci/vm-module.lock` pins (`release-d144c814190ae21bed6c5e24176218b451284cbd`), `buildlib-xsh.zip` sha256 `f7286483d740b45df6cd99370032b2cd207298afa609d2aa82e87fa9817ac3a1` |
| `epsh` 0.0.9 | built from source at `joshuarli/ish` `67b944be3413c14cd8fcb6f2390bab9c5aaf17b1` (the merge of [ish#113](https://github.com/joshuarli/ish/pull/113), which fixed traps, background lists, `printf`, word and parameter handling and process groups to match a POSIX `sh`; ish#112 made `cd` accept `--` and ish#111 added the `ulimit` semantics), the source archive and the `Cargo.lock` crate set pinned by sha256 in `packages/epsh/PKGBUILD.xsh`; crates resolve from the stuff mirror and the build uses `rust-nightly` because the crate needs unstable library features. Linked as `/usr/bin/sh` by the profile overlay. 21 s to build |
| `gzip` 1.15 | GNU release `https://ftp.gnu.org/gnu/gzip/gzip-1.15.tar.xz`, sha256 `9aa0cc78...ff48` (`packages/gzip/PKGBUILD.xsh`), built with the packaged `cc` and `sh`/`make` from the tarball's own `configure`, linked statically against musl; no interpreter. 1.15's `gunzip` and `zcat` are shell scripts, so only `/usr/bin/gzip` is installed (`gzip -d`, `gzip -dc`) |
| `make` 4.4.1 | GNU release `https://ftp.gnu.org/gnu/make/make-4.4.1.tar.gz`, sha256 `dd16fb1d...58fb` (`packages/make/PKGBUILD.xsh`), built with the packaged `cc` and `sh`, linked statically against musl, no Guile or gettext; installs `/usr/bin/make`. It runs the repositories' own `Makefile` targets, which are the test entry points |
| `rust-nightly` 1.102.0 | the `nightly-2026-11-09` distribution XSH's `rust-toolchain.toml` pins: `cargo`, `rustc` and `rust-std` archives, sha256 per architecture in `packages/rust-nightly/PKGBUILD.xsh`, installed under `/usr/lib/rust-nightly` |

The stable `cargo` package cannot build XSH: `xsh-allocator` needs `feature(thread_local)` and the XSH sources use library features (`drop_guard`, `trim_prefix_suffix`) that no stable release has. `rust-nightly` is the only toolchain in the profile.

Build the generation and run the drill from the repository root. The driver boots the guest through Buildlib's `vm.xsh`, attaches a 24 GiB ext4 work disk that persists between runs (`--fresh` recreates it), and reads the `LAPUTA_DEVELOPER_*` markers from the console:

```sh
xsh laputa.xsh -- build qemu-developer --jobs 4
xsh tests/integration/developer_guest.xsh -- --memory 5500M --jobs 1
xsh tests/integration/developer_guest.xsh -- --memory 5500M --jobs 4 --tests ALL --minutes 100
```

The drill runs the XSH commit `infra/asterinas/inputs.lock` pins (`XSH_COMMIT`) unless `--xsh-rev SHA` names another. A 5.5 GiB guest needs `--jobs 1` for a build from an empty target directory: with `--jobs 2` the kernel OOM-killed the `xsh` library's `rustc` (4.6 GiB resident) when the flags changed and everything rebuilt.

The guest waits for its DHCP lease, mounts the work disk, fetches the pinned XSH commit with the packaged `git` over HTTPS, builds `xsh` and `xsht` with the `verification` profile and the seed link flags, and runs `xsht test`. The linker is the packaged LLVM `lld`. The static-musl aliases `__isoc23_sscanf` and `__isoc23_strtol` need `-Wl,-u,sscanf -Wl,-u,strtol` there. The guest's LLD 23.1.5 reports `symbol not found: sscanf` when `libc.a` holds the only definition and a `--defsym` right-hand side is the only reference; `-C link-self-contained=no` (so that rust-std's bundled `libc.a` is not in play) fails the same way, which was tried in the guest. LLD 23.1.7 on the host links with the `--defsym`s alone, so the workaround can go once the packaged LLVM moves past 23.1.5; the seed proof's `mold` never needed it. The three copies of the aliases are tracked in LAP-83.

Qualified on 2026-12-21 on Linux x86_64 with KVM, XSH `50bcdcc51ee65cb8fbb4c5edc61b4c97367a336a` (the commit `infra/asterinas/inputs.lock` pins), Linux 7.2.15 in the guest, four vCPUs:

- **Clone and build.** The packaged `git` fetches the commit in about 3.5 seconds and `cargo build` produces `xsh` and `xsht` from an empty target directory in 1,067 seconds with `--jobs 1` in a 5.5 GiB guest. The lowest `MemAvailable` was 458 MiB. The `xsh` library crate alone holds about 4.8 GiB of anonymous memory in `rustc`; with `--jobs 2` the guest peaks near 5.6 GiB. Guests of 3 and 4 GiB thrash without finishing, and a 5 GiB guest with `--jobs 2` is OOM-killed. The 12 GiB build reservation above is therefore generous: a 5.5 GiB guest in a 6 GiB leaf builds XSH with `--jobs 1`. A repeat build in the same work disk is a no-op (0.3 seconds).
- **Quick gate, `core/tests/test-uu-sort-`.** Without the two oracles below, 186 tests: 179 pass and 7 fail. With both built from the committed tree, **186 of 186 pass** in 28.1 seconds of test time (57 seconds for the whole boot, `--jobs 2`, 5.5 GiB guest in a 6 GiB leaf, host cgroup peak 5.95 GB including page cache; the build step was a no-op against the persisted work disk). The oracles:
  - five fd-limit tests run `/bin/sh -c 'ulimit -Sn 27 && ...'`. The `xsh` package's `/usr/bin/sh` is a link to `xshi`, which prints `xshi: disabled`, so the tests need a POSIX `sh` with `ulimit`. The owned producer is `epsh` (joshuarli/ish `crates/epsh`), whose `ulimit -S/-H/-n` already has the needed semantics (`crates/epsh/tests/ulimit_exec.rs`, [ish#111](https://github.com/joshuarli/ish/pull/111)). ish's releases carry only `ish`, and a new release is the owner's to dispatch because it moves the owner's login shell, so Laputa builds `epsh` from source at the pinned commit instead. Moving the pin to an `epsh-<target>-static` release asset later changes only the recipe.
  - two compression tests (`test_uu_sort_compress`, `test_uu_sort_compress_merge`) run `sort --compress-program gzip`; the `gzip` package above supplies it.

- **Full suite, `--tests ALL --jobs 4`.** It does not pass and did not finish: after 350 seconds `xsht` aborted with `native test thread remains running after 6s of cancellation; process shutdown is required`. At least 264 tests had failed by then (the drill prints the first 400 non-passing lines), most of them for the same reason as the quick gate's. The failing groups are the `awk` matrix, the GNU-compat logs, `getent`, `ifup`/`ifdown`, and the `dev/`, `showcase/` and `bench/codemode` scripts, which need the POSIX `sh`, `gzip`, `perl`, `dnsmasq` and util-linux reference executables XSH's own test image supplies; many network and namespace tests skip. A green full suite needs the remaining oracles first; the quick gate is the meaningful acceptance bar until then.

### Test-only oracle disk

The full-suite oracles are a test-only input of the Developer drill, not part of the `qemu-developer` profile, its package roots, or its image. `guest/developer-oracles.lock` pins every input by URL, byte size and SHA-256. `guest/developer-oracles.xsh -- fetch` fills `.cache/sources/sha256/`; `guest/developer-oracles.xsh -- build [--image IMAGE]` builds the disk offline from that cache and verifies every lock row before use. The disk is a deterministic 256 MiB ext4 image written by `packages/laputa-fs/files/mkfs.ext4.xsh` and labelled `LAPUTA_ORACLES`; a second build inside `unshare -Urn` produced the byte-identical SHA-256 `9627b3f9bb04b5ca774658e32f7535429ff2dda9c1ccd723191305fbc01462a2`.

```sh
xsh guest/developer-oracles.xsh -- fetch
unshare -Urn xsh guest/developer-oracles.xsh -- build --image .work/tmp/developer/oracles-offline.ext4
xsh tests/integration/developer_guest.xsh -- --memory 5500M --cpus 4 --jobs 1 --tests core/tests/test-curl.xsh --oracles
```

It carries Alpine `perl` 5.42.3-r0, `dnsmasq` 2.92_p2-r0, and `tcpdump` 4.99.6 with `libpcap` 1.10.7-r0, together with their musl loader, `libperl`, `libz`, `libbz2` and `libpcap`. Wrapper scripts in the tree's `usr/bin`, `usr/sbin` and `bin` invoke the tree's loader with its library path; the `perl` wrapper also sets `PERL5LIB` to the tree's core module directories. The versions and build flags come from XSH's `Dockerfile.test` at `50bcdcc51ee65cb8fbb4c5edc61b4c97367a336a`.

The fleet Alpine mirror serves `musl`, `zlib`, `libbz2` and `perl`. It does not serve these needed files: `dnsmasq-2.92_p2-r0.apk`, `dnsmasq-common-2.92_p2-r0.apk`, `libpcap-1.10.7-r0.apk`, `libpcap-dev-1.10.7-r0.apk` and `tcpdump-4.99.6-r1.apk`; the tcpdump source tarball `tcpdump-4.99.6.tar.gz` is not an Alpine repository file at all. The lock therefore pins the exact upstream Alpine v3.24 packages for the missing dnsmasq and libpcap files, and pins the exact checksummed tarball `Dockerfile.test` names for tcpdump 4.99.6; it uses no unpinned or upstream-latest input.

`tests/integration/developer_guest.xsh` takes `--oracles`, which builds the disk offline from the lock and attaches it as an additional read-only virtio disk after the work disk and an optional `--script` disk (`/dev/vdc`, or `/dev/vdd` when `--script` is also present). Without `--oracles` nothing changes. `guest/qemu-developer-proof.xsh` mounts it at `/run/developer-oracles` with `ro,noload,nosuid,nodev` and adds `/run/developer-oracles/{usr/bin,usr/sbin,bin}` to the `PATH` of the `xsht` run only. The loader and libraries stay inside the tree.

Measured on 2026-12-22 in a 5.5 GiB guest with four vCPUs, `--jobs 1`, a 6 GiB host leaf, XSH commit `50bcdcc51ee65cb8fbb4c5edc61b4c97367a336a`, generation `84074416f5ec33e6eb2548c35cf090286be68056771c47bbd876ae8a5246e855`. Each group ran alone through `xsht test` before and after adding `--oracles`:

| Group | Before (pass/fail/skip) | With `--oracles` (pass/fail/skip) |
| --- | --- | --- |
| `test-curl` | 9/2/29 | 38/2/0 |
| `test-wget` | 2/1/18 | 20/1/0 |
| `stdlib/net_redirects` | 0/0/6 | 6/0/0 |
| `stdlib/fs_prims` | 41/0/9 | 43/0/7 |
| `test-gnu-env` | 1/1/0 | 2/0/0 |
| `test-gnu-rm` | 34/1/10 | 35/0/10 |
| `test-gnu-sort` | 15/2/1 | 16/1/1 |
| `test-namei` | 1/0/24 | 1/0/24 |
| `test-mountpoint` | 1/0/25 | 1/0/25 |
| `test-lsipc` | 1/0/50 | 1/0/50 |
| `test-lsmem` | 0/0/57 | 0/0/57 |
| `test-lslocks` | 0/1/69 | 0/1/69 |
| `util-linux-*` | 13/0/21 | 13/0/21 |
| `test-dhcp-reference` | 0/0/1 | 1/0/0 |
| **Total** | **118/8/320** | **177/5/264** |

The oracle disk fixes 59 previously skipped or failed tests: `perl` unskips the 29 `test-curl`, 18 `test-wget`, 6 `net_redirects`, 2 `fs_prims` and 1 `test-gnu-sort` cases and fixes the `perl: not found` failures in `test-gnu-env`, `test-gnu-rm` and `test-gnu-sort`; `dnsmasq` and `tcpdump` pass `test-dhcp-reference`.

Remaining failures after `--oracles`: the two `test-curl` TLS tests (`test_curl_tls_verification`, `test_curl_https_with_an_empty_trust_store_fails_unless_told_otherwise`) fail with `curl: (35) TLS connect error: handshake failure` and `test-wget::test_wget_tls_verification` exits 5; all three fail identically before `--oracles` and are a guest XSH TLS handshake issue against the loopback XSH TLS fixture, unrelated to the oracle disk. `test-gnu-sort::test_gnu_sort_sort_locale_log` needs `/bin/bash`, which the profile does not install. `test-lslocks::test_lslocks_exited_flock_acquirer` needs `/usr/bin/python3`, which the profile forbids.

Remaining skips all have environmental causes: 7 `fs_prims` skips are 6 macOS-only clonefile/hdiutil cases and 1 unprivileged-ownership case; 11 `test-gnu-rm`/`test-gnu-sort` skips are root bypassing permission checks; the 246 util-linux-group skips split into 126 requiring the XSH tests' hard-coded `/usr/bin/*` and `/bin/mountpoint` reference paths (the oracle tree is exposed only on `PATH`, so the disk carries no util-linux tools) and 120 requiring `XSH_UTIL_LINUX_PRIVATE=1` private namespace contexts (plain `xsht test` does not set the marker that XSH's dev runner sets). Making those util-linux groups pass needs XSH test-support changes or runner environment, which is outside this test-only disk's scope.

### Build XSH on an installed Developer disk

The same drill runs on a disk the installer wrote, as the unprivileged user the first-boot document creates. `--second-bundle` names a second published `qemu-developer` bundle with another kernel release.

```sh
LAPUTA_INSTALLER_GROWTH_MB=24576 LAPUTA_INSTALLED_MEMORY=3G make installer-qemu-test INSTALLER_PROFILE=qemu-developer
xsh tests/integration/developer_guest.xsh -- --memory 5500M --jobs 1 --tests NONE \
  --installed target/laputa-installer-x86_64-qemu/laputa-target.img --second-bundle DIR
```

The guest binds `/home/USER/developer`, on the state partition, over `/work`, and runs the drill there with that user's ids and no supplementary groups. Seven boots of one copy of the disk follow: build, reboot, activate the second generation, confirm it, roll back, confirm the first one, and one more that must still run the first one. Each boot after the first must find the checkout at the same commit and the same `xsh` binary, and Cargo must compile nothing again. Each boot also reports its kernel release, root slot and generation, which must change with the upgrade and return with the rollback.

Qualified on 2026-12-23 on Linux x86_64 with KVM, XSH `50bcdcc51ee65cb8fbb4c5edc61b4c97367a336a`, four vCPUs and a 5.5 GiB guest in a 7 GiB leaf, as uid 1001:

- The first build took 1,398 seconds on the installed disk, with a lowest `MemAvailable` of 408 MiB. The host was shared with other lanes. The leaf peaked at 7.5 GB, page cache included.
- The builds of the five later boots took 0.3 to 1.4 seconds and compiled nothing, with the same `xsh` digest each time.
- The disk ran 7.2.15 from slot A, then 7.2.15-second from slot B, then 7.2.15 from slot A again.

### Clone and test Laputa, Buildlib and usr in the Developer guest

The second SH1 stage runs the sibling repositories' own test entry points in the same guest. `tests/integration/developer_guest.xsh` takes `--script FILE`, which attaches the file read-only as a third virtio disk (`/dev/vdc`); the guest proof runs it with the `xsh` it just built after the XSH build and prints its last 1,500 lines as `LAPUTA_DEVELOPER_SCRIPT` lines. `--tests NONE` skips the `xsht` quick gate for a stage-only run.

```sh
xsh tests/integration/developer_guest.xsh -- --memory 5500M --cpus 4 --jobs 1 --tests NONE \
  --script tests/integration/developer_laputa.xsh --script-minutes 90 --minutes 150
```

`tests/integration/developer_laputa.xsh` is XSH like the rest of the fleet's automation; it clones Laputa, Buildlib and usr at their default branches with the packaged `git` (shallow fetch over HTTPS), copies the packaged `/usr/lib/buildlib/vm.xsh` and `c_build.xsh` to `vmlib/` (their digests equal the `ci/vm-module.lock` pins), links the guest-built `xsh`, `xshi` and `xsht` into `.out/host/x86_64`, and builds `laputa-mirror` from `mirror/` with the guest's own `rust-nightly` and `cargo` against the crate mirror (1 minute 42 seconds, a 6.5 MB static binary, no Docker). The guest has `make` (above), and `/usr/lib/xsh/core/` applets (`sed`, `awk`, `grep`, `find`, `xz`, `curl`, `sha256sum`, `install`, `xargs`, `diff`, `patch`, `mktemp`, `timeout`, `cmp`, `od`, `ps`, `unshare`) are linked into `/usr/bin` by the profile overlay because some tests run with a hermetic `PATH`.

What `make test-ci` needs and the guest does without: the `xsh-test` Docker image (the guest builds XSH itself and can attach the test-only oracle disk above), `host-mirror` and `mirror-crates` (replaced by the in-guest `laputa-mirror` build, passed as `MIRROR_BIN_DEPS=` empty so `make` does not rebuild it through Docker), and `prepare-xsh`, which is XSH now: the guest runs `make ci-pins`, the part of `test-ci` that prepares the pinned XSH source snapshot, and it passes.

Measured on 2026-12-22 in a 5.5 GiB guest with four vCPUs, as root, with Laputa at `acda1c5e`, Buildlib at `67e64710` and usr at `0a985d32`. On an empty work disk the whole run took 23 minutes, 20 of them building XSH, and the host side peaked at 7.7 GB. A second run on the kept disk took under two minutes and gave the same results:

| Entry point | Result |
| --- | --- |
| Laputa `make test-pm` | 426 passed, 0 failed, 3 skipped |
| Laputa `make test-system` | 548 passed, 0 failed, 23 skipped; then 7 passed |
| Laputa `make test-xinit` | 72 passed |
| Laputa `make test-linux` | 48 and 6 passed |
| Laputa `make ci-pins` | passes (the `test-ci` step that prepares the pinned XSH source snapshot, run by XSH in the guest) |
| Buildlib `make test-vm` | 35 passed |
| Buildlib `make test-ci-filter` | 38 passed |
| Buildlib `make test-release-gate` | 12 passed |
| usr `test_json_text`, `test_xsh_lock` | 5 and 8 cases passed |
| usr `test_links` | 82 passed, 1 failed (`test_69_journal_failure_removes_the_staged_link`) |

The concrete gap list, with the follow-up in [TODO.md](../TODO.md):

- **`bash`** (LAP-147): resolved for `make test-system` (2026-12-22). No shell script remains under `infra/asterinas/`: `viability`, `native-batches`, `account-native` and `native-fixture-root` are XSH, the `run-cancellable.sh` and `cpu-budget.sh` libraries are replaced by `cancellable.xsh` and `cpu_budget.xsh`, and the remaining cases from `asterinas_host.sh`, `asterinas_runners.sh`, `asterinas_cpu_budget.sh` and `asterinas_native_accounting.sh` moved to `asterinas_viability.xsh`, `asterinas_native_batches.xsh`, `asterinas_native_accounting.xsh`, `asterinas_cancellable.xsh`, `asterinas_vm_proof.xsh` and `asterinas_qualification.xsh`. `make test-system` runs `xsht` only. The XSH pin, snapshot and target scripts that `make test-ci` and `need-xsh` ran with bash are XSH too (`seed/locked-xsh.xsh`, `infra/asterinas/prepare-xsh.xsh`, `select-xsh-target.xsh`), as are `run-ktest.xsh`, `build-native-fixture.xsh`, `inject-guest-file.xsh`, `linux-reference.xsh`, `run-test-vm.xsh`, `run-witness.xsh`, `run-guest-case.xsh`, `resources.xsh`, `qualify.xsh`, `qualify-cohort.xsh`, `storage-cohort.xsh`, `setup.xsh`, `preflight.xsh`, `fetch.xsh`, `fetch-firecracker.xsh`, `clean.xsh`, `published-inputs.xsh` and `stage-xsh-test.xsh` (with `checkout_kernel` and `cargo_input_digest` in `setup_inputs.xsh`), and the `seed.xsh` test no longer shells out to bash.
- **`unzip`** (LAP-147): resolved (2026-12-22). `ci/xsh-release vmlib` unpacks the archive with the host's `xsh`.
- **`python3`** (LAP-147): resolved for Laputa (2026-12-22). The TLS fixture server behind the 10 skipped `test-pm` tests is a Rust program, `mirror/fixture-tls`, which `developer_laputa.xsh` builds beside the mirror. Buildlib's own `make test` is still pytest through `uv`, so Buildlib is exercised through its XSH targets only. usr's `xsht test` finds no tests because usr has no `xsht-config.ini`; its XSH modules run directly.
- **Root in the guest** (LAP-148): some `test-system` permission cases skip, because root ignores file modes. The usr test that failed for the same reason is fixed in [usr #288](https://github.com/joshuarli/usr/pull/288); the drill has not run since.
- **Session of the guest suites**: `xinit` gives only `respawn` entries their own session, so a suite started by the proof shared its session and the two `backup_quiesce.xsh` tests saw the wrong supervisor. `developer_laputa.xsh` now runs each suite under `setsid --wait`.
- **Host-only dependencies**: 4 `test-system` skips need `LAPUTA_VM_BACKEND=firecracker-restore` and 7 need a host kernel at `/boot/vmlinuz-*`; the guest has no nested virtualization.
- **usr's launcher**: `tools/sync/run-xsh.sh` runs `CDPATH='' cd -- "$(dirname -- "$0")"`, which the earlier pinned epsh rejected (`cd: --: No such file or directory`). [ish#112](https://github.com/joshuarli/ish/pull/112) fixed the `cd` builtin and [ish#113](https://github.com/joshuarli/ish/pull/113) further POSIX differences that the suites found; the `epsh` pin is now the latter's merge commit, so the stage runs the three usr modules through `sh tools/sync/run-xsh.sh MODULE` (with `SYNC_LINKS_XSH` and `SYNC_LINKS_XSH_BUILDLIB` naming the guest's `xsh` and Buildlib's modules) with the same results as running them directly.
- **Full-suite oracles** (`perl`, `dnsmasq`, `tcpdump`): the test-only oracle disk above supplies them without changing the profile. The measured groups are recorded in the oracle disk section; the remaining util-linux skips are caused by XSH's absolute reference paths and private-namespace marker, and the remaining failures by the TLS handshake issue, `/bin/bash` and `/usr/bin/python3`.

LAP-145 records the DHCP lease that sometimes never binds on a back-to-back boot; the proof prints the client's status file before it fails.

## Run the guest replay fixtures

```sh
"$REPOSITORY/tests/integration/self_hosting.sh" replay \
  "$REPOSITORY" "$INPUT_ROOT" "$OUTPUT_ROOT" "$TOOLS_IMAGE" "$XSH"
```

The clock fixture changes only the disposable guest's wall clock, exercises readiness, restart, and stop budgets, and restores the clock. The host stops and resumes QEMU once, with three seconds between acknowledgments. A resume marker preceding the stop acknowledgment invalidates the attempt. Guest monotonic time need not include the host pause.

The qualified lifecycle fixture checks canonical descendant cleanup before finish and respawn. Its deliberate wrong-copy replay must report the surviving-descendant invariant and clean up both process groups. The network fixture records one successful address request followed by an invalid-gateway failure and rejects subsequent ownership inference. It does not qualify general network convergence or address withdrawal.

The 2026-11-12 lifecycle rerun uses clean XSH `d7b4c9c85cbeefd20954156bd362805eabf4e35c` as an explicit runtime overlay on canonical A, generation `906009468ffe783b2078aacfe5f1002e7294a15ac57712e50a2d09766229a8a5`. Full PM receipt validation passes after replacement. Canonical cleanup, the surviving-descendant negative control and the LAP-34 marker pass in the Linux 7.2.9 KVM guest. The host accepts complete raw serial lines, verifies all four original-root hashes and reaps QEMU. Evidence remains in XSH `.work/wt/final-system-replay/.work/tmp/`, including `final-vm-result.txt` and `vm/console.log`. This rerun qualifies the final runtime for the lifecycle fixture. The earlier installed-successor and clock results retain their original product identities. The separate [live IPv4 qualification](../packages/laputa-net/README.md#live-ipv4-guest-qualification) qualifies the network controller on the same final runtime.

## Preserve the execution boundaries

Run the bounded host-lock regression:

```sh
"$REPOSITORY/tests/integration/self_hosting_lock_test.sh" "$REPOSITORY"
```

Every phase acquires nonblocking locks for the canonical input root, output root, and backing output disk before changing inputs or formatting. A competing phase fails immediately. Backing disks must stay under the disposable repository's `.work/` and have one hard link. Runtime boots retain the same output root and backing-disk lock. Their input disk contains only proof scripts, declared seed tools, receipts, and expected package metadata; compiler and source-cache inputs remain in the original input root.

Runtime boots attach the completed build volume as a read-only block device. The successor verifies that authority through sysfs and mounts the synced ext4 outputs with `ro,noload`. An ext4 `ro` mount alone can replay the journal and write metadata. This inspection path does not qualify recovery of interrupted builds or damaged filesystems.

The installed boot hook validates the canonical PM generation receipt and disposable-guest kernel token before invoking the declared input entry. The entry is trusted guest-root code. Never run guest entries on the host or in Docker. The host supervisor owns QEMU, cancels it on failure or deadline, and bounds each QMP helper to five seconds.

The linker uses declared Clang, mold, and Rust self-contained CRT objects. Target flags retain the exact two static-musl aliases owned by the pinned XSH build contract: `__isoc23_sscanf=sscanf` and `__isoc23_strtol=strtol`. Host proc macros receive neither alias. Remove this bootstrap exception after qualifying a replacement SDK against the upstream XSH link contract.

This is a local Linux x86_64 development proof. Release trust, remote admission, automatic promotion, aarch64, Asterinas, and interactive xshi remain unqualified. The bootstrap xshi remains the existing stub. The successor reuses the existing Linux kernel artifact.


## Check the debug driver stack

After the source, successor, and guest replay proofs, run one bounded debug-driver check:

```sh
"$REPOSITORY/tests/integration/self_hosting.sh" debug \
  "$REPOSITORY" "$INPUT_ROOT" "$OUTPUT_ROOT" "$TOOLS_IMAGE" "$XSH"
```

The guest runs the frozen source's exact `cargo dev --help` alias with its default dev profile. It sets and reads back soft and hard stack limits of 8,388,608 bytes. The build uses two jobs, a separate empty `target-debug` directory, offline crates, and a 1,200-second command deadline. The serial log records the stack limits and Cargo exit status. The qualified supplied source prints help and exits zero; the previously reported stack overflow is not reproduced.
