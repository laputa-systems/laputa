# Build Laputa on Laputa

An installed Laputa Developer system builds the system that replaces it, activates it, and returns from it. The
[drill](#build-and-activate-a-successor-on-an-installed-disk) proves that on Linux x86_64 with KVM. The sections after it
cover building and testing XSH and the sibling repositories in the Developer guest, the closed cohort, and the fixtures
that need a disposable guest.

## Build and activate a successor by hand

These are the commands of an unprivileged user on an installed `qemu-developer` system. `LAPUTA` and `XSH` are clones
of the two repositories, with the change to try already made. XSH must contain the commit `infra/asterinas/inputs.lock`
pins.

```sh
cd LAPUTA
export XSH_MODULE_PATH="$PWD" CARGO_HTTP_CAINFO=/etc/ssl/cert.pem
mkdir vmlib && cp /usr/lib/buildlib/vm.xsh /usr/lib/buildlib/c_build.xsh /usr/lib/buildlib/confined_task.xsh vmlib/
xsh seed/seed.xsh -- fetch --native --arch x86_64 --xsh-root XSH
xsh seed/seed.xsh -- build --native --arch x86_64 --xsh-root XSH --jobs 1
xsh seed/inputs.xsh -- admit x86_64 INPUTS SHA256
xsh laputa.xsh -- build qemu-developer --native --jobs 1
```

Then, as root:

```sh
laputa-generation activate LAPUTA/target/laputa/qemu-developer/current
reboot
laputa-generation confirm      # on the successor, once it is healthy; without it the next boot returns
laputa-generation rollback     # to go back; reboot and confirm again
```

A changed package recipe or package file needs only the last `xsh` command. A changed XSH also needs the seed build, and
rebuilds only the `xsh` package, because artifact keys do not include the runner that built them.

`--native` runs the commands the Docker runners run (`system/build.xsh`, `seed/xsh_seed.xsh`), so there is one
composition for the host and the guest. Instead of a container, `system/native.xsh` gives them a private view of the
machine in new user, mount, network, process and IPC namespaces. A seed build sees the installed `/usr` for its Rust and
LLVM tools, the XSH checkout read-only, the Cargo home and the Cargo target directory. A profile build does not mount
the installed `/usr`; it sees the verified seed runners and core applets at `/usr/bin` and `/usr/lib/xsh/core`, the
installed LLVM tree, wrappers and musl loader as the explicit bootstrap tool source, the checkout read-only, the store,
the outputs and the kbuild cache. Each native recipe build and package proof runs in a second private view whose `/usr`
is only its composed build or proof toolchain root, plus the installed LLVM tree and musl loader when that root lacks
them for a bootstrap compiler edge or the strip step. No view needs root or has a network. A failed native profile
command prints its full output and leaves no partial log. On the same inputs the native runner and the package-tools
container write the same bundle, byte for byte.

### Bootstrap inputs

Everything a successor is built from is one of these. A missing one stops the build.

| Input | Where it comes from | What checks it |
| --- | --- | --- |
| The running system's `/usr` | Only outside profile views: the seed build's Rust, LLVM and `xsh`, and the installed generation's `e2fsprogs`, EFI stub and Git for installed-drill steps | Its receipt |
| Laputa and XSH sources | Git over HTTPS | The commit ids |
| XSH's crates | `seed.xsh fetch --native`, the only step of the seed that uses the network | `Cargo.lock`, and a stamp of the lock and registry configuration |
| The unchanged packages' artifacts | `seed/inputs.xsh export` on a system whose store has them, here a read-only disk | The declared SHA-256 of the manifest, and the manifest's SHA-256 and size of every file |
| Sources of packages that are rebuilt | `pm.xsh sources fetch PACKAGE...` | The SHA-256 in the recipe |
| `vmlib/` | The installed `buildlib` package | `ci/vm-module.lock` |

The kernel, the toolchains and most packages are therefore reused, not rebuilt. This is a one-package feedback loop, not a
source bootstrap of the whole system.

## Build and activate a successor on an installed disk

The drill needs a KVM host, the pinned host tools, a built `qemu-developer` profile and the disk the installer test
leaves. See [the installer](INSTALLER.md) for the mirror that test needs. The guest clones the revision under test, so push
it first.

```sh
LAPUTA_INSTALLER_GROWTH_MB=24576 LAPUTA_INSTALLED_MEMORY=3G make installer-qemu-test INSTALLER_PROFILE=qemu-developer
xsh tests/integration/installed_successor.xsh -- --installed target/laputa-installer-x86_64-qemu/laputa-target.img
```

The guest gets 5.5 GiB and one build job by default, because `rustc` needs about 4.8 GiB for the `xsh` crate. Every boot
is a firmware boot of the machine the boot before it left: a new overlay on its disk, and a copy of its firmware variables.
`--keep` leaves them, and `--from LABEL` then continues at that boot.

The drill also takes an installed Workstation. Its desktop then has to run after every activation. The Workstation image
does not contain the guest half; the CI medium puts it into `/etc/rc.d` of the disk it installs.

```sh
LAPUTA_INSTALLER_GROWTH_MB=32768 make installer-qemu-test INSTALLER_PROFILE=qemu-workstation
xsh tests/integration/installed_successor.xsh -- --profile qemu-workstation --user laputa --memory 6G --keep \
  --installed target/laputa-installer-x86_64-qemu/laputa-target.img
```

Qualified on the Workstation on 2026-12-24 on Linux x86_64 with KVM: Laputa `ff730bedc0349d07fc77239b0904ba0005f581cc`, XSH
`bdeeeab1ff98881f3c215de3288c4fb39c2e911d`, four vCPUs and a 6 GiB guest in a 7 GiB leaf, as uid 1000. The host was shared with
other lanes.

- All seven boots passed in one run of 82 minutes, 52 of them the seed build. The guest had at least 1,036 MiB available.
- The desktop ran after every activation, the rollback and the fallback.
- The declared inputs were 1,144 MB. Building B took 175 seconds and building C took 152.
- The four rebuilt packages and the bundle were identical, as on the Developer disk.
- C failed at `getent does not find user 1000`, and the next boot fell back to A.

| Boot | Runs | What it does |
| --- | --- | --- |
| `seed` | A | The user clones Laputa and XSH, changes one line of XSH, and builds the seed |
| `build` | A | The user admits the inputs. With one artifact taken away the build fails for its missing source. With it back, the build publishes B, and root activates it |
| `successor` | B | The receipt, the three runners, the changed line and a lookup are B's. Root confirms it |
| `rebuild` | B | B builds a C, a Rust and two XSH packages again. Their payloads and the whole bundle are identical, and B's runner is recorded as the builder. XSH's own number-formatting tests and development driver pass on B. Root rolls back |
| `rolled-back` | A | The original runners and version are back, and root confirms. The user changes one line of `getent` in `baselayout` and builds C, which root activates |
| `broken` | C | The health check fails, so nothing confirms C |
| `fallback` | A | The firmware started C once, so A runs again. Early boot drops C and says so, and A is healthy |

The first boot writes a token to `/etc`, `/home` and `/var`. Every later boot must find it on the state partition. The
checkouts must stay at their commits, unmodified.

Qualified on 2026-12-23 on Linux x86_64 with KVM: Laputa `4a3b0cd748842bdec6652f736a71f945d7608048`, XSH
`50bcdcc51ee65cb8fbb4c5edc61b4c97367a336a`, four vCPUs and a 5.5 GiB guest in a 7 GiB leaf, as uid 1001. The host was shared
with other lanes.

- All seven boots passed in one run of 66 minutes, 42 of them the seed build. With the seed and the inputs in place, building
  B took 111 seconds and building C took 110.
- The declared inputs were 757 MB. Without `zlib` the build stopped at `zlib source ... is not in the source cache`.
- B's rebuilt `epsh`, `laputa-efi-stub`, `baselayout` and `xsh` had the payloads A had built or admitted, and
  `SHA256SUMS` was the same.
- C failed at `getent does not find user 1001`. The next boot printed `LAPUTA_GENERATION_FELL_BACK` with A's generation.

What the drill does not show:

- **A complete bootstrap.** The inputs above are trusted by digest; the drill does not rebuild the toolchains or the kernel.
- **Release trust.** Activation checks the bundle's own `SHA256SUMS`. Nothing signs a locally built successor.
- **Other machines.** Only x86_64 under QEMU and OVMF ran. The aarch64 installer has no second slot loader.

## Build and test XSH in the Developer guest

The `qemu-developer` profile boots a guest that clones XSH, builds it and runs `xsht` with no host-prepared tool roots, bind mounts or saved compiler images. Its closure is the compiler closure plus the owned releases below; no Python, Node, Lean or Zig is installed.

| Package | Pin |
| --- | --- |
| `git` 2.56.0 | `laputa-systems/git-build` `release-ce37e7876c0f365862c09b57805363e41acd6560`, sha256 per architecture in `packages/git/PKGBUILD.xsh` |
| `oxish-client` 0.2.0 | `/usr/bin/ssh`, `oxish-scp` and `oxish-sftp` from the ssh-build release that `packages/upstream_pins.xsh` pins for it and the `oxish` server package |
| `jaq` 3.2.0 | `laputa-systems/jaq` `release-477b0407d558e61531336f9ac5040d200cf5d728`, sha256 per architecture in `packages/jaq/PKGBUILD.xsh` |
| `buildlib` 0.16.1 | the Buildlib release `ci/vm-module.lock` pins (`release-d55f8703b8b327e2645bd16494216dcbbafc92ac`), `buildlib-xsh.zip` sha256 `c1134ae3deabffb97014b67fa84ed4804e33079805035d45ecb79a0638cb7e54` |
| `epsh` 0.0.9 | built from source at `joshuarli/ish` `d01404dc9c889286e36f0de80e2b2df1d5ec7d96` (the merge of [ish#116](https://github.com/joshuarli/ish/pull/116), which sets `PWD` at startup and accepts `-l`; [ish#113](https://github.com/joshuarli/ish/pull/113) fixed traps, background lists, `printf`, word and parameter handling and process groups to match a POSIX `sh`; ish#112 made `cd` accept `--` and ish#111 added the `ulimit` semantics), the source archive and the `Cargo.lock` crate set pinned by sha256 in `packages/epsh/PKGBUILD.xsh`; crates resolve from the stuff mirror and the build uses `rust-nightly` because the crate needs unstable library features. Linked as `/usr/bin/sh` by the profile overlay. 21 s to build |
| `gzip` 1.15 | GNU release `https://ftp.gnu.org/gnu/gzip/gzip-1.15.tar.xz`, sha256 `9aa0cc78...ff48` (`packages/gzip/PKGBUILD.xsh`), built with the packaged `cc` and the declared `epsh` and `make` build roots from the tarball's own `configure`, linked statically against musl; no interpreter. 1.15's `gunzip` and `zcat` are shell scripts, so only `/usr/bin/gzip` is installed (`gzip -d`, `gzip -dc`) |
| `rust-nightly` 1.102.0 | the `nightly-2026-11-09` distribution XSH's `rust-toolchain.toml` pins: `cargo`, `rustc` and `rust-std` archives, sha256 per architecture in `packages/rust-nightly/PKGBUILD.xsh`, installed under `/usr/lib/rust-nightly` |

The stable `cargo` package cannot build XSH: `xsh-allocator` needs `feature(thread_local)` and the XSH sources use library features (`drop_guard`, `trim_prefix_suffix`) that no stable release has. `rust-nightly` is the only toolchain in the profile.

The Developer profile does not install GNU make. It is a recipe build tool: `packages/gzip` declares `make` and `epsh`, and `packages/make` bootstraps from its own `build.sh` with the declared `epsh` shell instead of a preinstalled make.

Build the generation and run the drill from the repository root. The driver boots the guest through Buildlib's `vm.xsh`, attaches a 24 GiB ext4 work disk that persists between runs (`--fresh` recreates it), and reads the `LAPUTA_DEVELOPER_*` markers from the console:

```sh
xsh laputa.xsh -- build qemu-developer --jobs 4
xsh tests/integration/developer_guest.xsh -- --memory 5500M --jobs 1
xsh tests/integration/developer_guest.xsh -- --memory 5500M --jobs 4 --tests ALL --minutes 100
```

The drill runs the XSH commit `infra/asterinas/inputs.lock` pins (`XSH_COMMIT`) unless `--xsh-rev SHA` names another. A 5.5 GiB guest needs `--jobs 1` for a build from an empty target directory: with `--jobs 2` the kernel OOM-killed the `xsh` library's `rustc` (4.6 GiB resident) when the flags changed and everything rebuilt.

The guest waits for its DHCP lease, mounts the work disk, fetches the pinned XSH commit with the packaged `git` over HTTPS, builds `xsh` and `xsht` with the `verification` profile and the seed link flags, and runs `xsht test`. The linker is the packaged LLVM `lld`. The static-musl aliases `__isoc23_sscanf` and `__isoc23_strtol` need `-Wl,-u,sscanf -Wl,-u,strtol` there. The guest's LLD 23.1.5 reports `symbol not found: sscanf` when `libc.a` holds the only definition and a `--defsym` right-hand side is the only reference; `-C link-self-contained=no` (so that rust-std's bundled `libc.a` is not in play) fails the same way, which was tried in the guest. LLD 23.1.7 on the host links with the `--defsym`s alone, so the workaround can go once the packaged LLVM moves past 23.1.5; the seed proof's `mold` never needed it. The three copies of the aliases are tracked in LAP-83.

Qualified on 2026-12-21 on Linux x86_64 with KVM, XSH `50bcdcc51ee65cb8fbb4c5edc61b4c97367a336a` (the commit `infra/asterinas/inputs.lock` pinned then), Linux 7.2.15 in the guest, four vCPUs:

- **Clone and build.** The packaged `git` fetches the commit in about 3.5 seconds and `cargo build` produces `xsh` and `xsht` from an empty target directory in 1,067 seconds with `--jobs 1` in a 5.5 GiB guest. The lowest `MemAvailable` was 458 MiB. The `xsh` library crate alone holds about 4.8 GiB of anonymous memory in `rustc`; with `--jobs 2` the guest peaks near 5.6 GiB. Guests of 3 and 4 GiB thrash without finishing, and a 5 GiB guest with `--jobs 2` is OOM-killed. The 12 GiB build reservation above is therefore generous: a 5.5 GiB guest in a 6 GiB leaf builds XSH with `--jobs 1`. A repeat build in the same work disk is a no-op (0.3 seconds).
- **Quick gate, `core/tests/test-uu-sort-`.** Without the two oracles below, 186 tests: 179 pass and 7 fail. With both built from the committed tree, **186 of 186 pass** in 28.1 seconds of test time (57 seconds for the whole boot, `--jobs 2`, 5.5 GiB guest in a 6 GiB leaf, host cgroup peak 5.95 GB including page cache; the build step was a no-op against the persisted work disk). The oracles:
  - five fd-limit tests run `/bin/sh -c 'ulimit -Sn 27 && ...'`. The `xsh` package's `/usr/bin/sh` is a link to `xshi`, which prints `xshi: disabled`, so the tests need a POSIX `sh` with `ulimit`. The owned producer is `epsh` (joshuarli/ish `crates/epsh`), whose `ulimit -S/-H/-n` already has the needed semantics (`crates/epsh/tests/ulimit_exec.rs`, [ish#111](https://github.com/joshuarli/ish/pull/111)). ish's releases carry only `ish`, and a new release is the owner's to dispatch because it moves the owner's login shell, so Laputa builds `epsh` from source at the pinned commit instead. Moving the pin to an `epsh-<target>-static` release asset later changes only the recipe.
  - two compression tests (`test_uu_sort_compress`, `test_uu_sort_compress_merge`) run `sort --compress-program gzip`; the `gzip` package above supplies it.

- **Full suite, `--tests ALL --jobs 4`.** It does not pass and did not finish: after 350 seconds `xsht` aborted with `native test thread remains running after 6s of cancellation; process shutdown is required`. At least 264 tests had failed by then (the drill prints the first 400 non-passing lines), most of them for the same reason as the quick gate's. The failing groups are the `awk` matrix, the GNU-compat logs, `getent`, `ifup`/`ifdown`, and the `dev/`, `showcase/` and `bench/codemode` scripts, which need the POSIX `sh`, `gzip`, `perl`, `dnsmasq` and util-linux reference executables XSH's own test image supplies; many network and namespace tests skip. A green full suite needs the remaining oracles first; the quick gate is the meaningful acceptance bar until then.

### Git over SSH

An unprivileged user in the Developer guest clones a repository, pushes to it and clones it again. git runs
`/usr/bin/ssh` without configuration, and `ssh` finds its key and `known_hosts` in `~/.ssh`. The server is the pinned
release's `oxish-server`, which the drill starts in the guest on loopback. An unknown and a changed host key are refused.

```sh
xsh pm.xsh -- sources fetch oxish-client
xsh laputa.xsh -- build qemu-developer --jobs 4
xsh tests/integration/developer_ssh.xsh
```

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

Remaining failures after `--oracles`: the two `test-curl` TLS tests (`test_curl_tls_verification`, `test_curl_https_with_an_empty_trust_store_fails_unless_told_otherwise`) and `test-wget::test_wget_tls_verification` failed in this run, because the installed `/etc/laputa/trust-policy` forbids turning verification off and the tests expected `curl -k` and `wget --no-check-certificate` to work. XSH's tests expect the refusal since a78d4e613e, which the pinned release has: all three pass on an emulated machine with the policy installed (2026-12-27). `test-gnu-sort::test_gnu_sort_sort_locale_log` needs `/bin/bash`, which the profile does not install. `test-lslocks::test_lslocks_exited_flock_acquirer` needs `/usr/bin/python3`, which the profile forbids.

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

An installed Workstation runs the same drill with `--profile qemu-workstation --user laputa`. Qualified on 2026-12-24 with XSH
`bdeeeab1ff98881f3c215de3288c4fb39c2e911d`, four vCPUs and a 6 GiB guest in a 7 GiB leaf, as uid 1000. Both bundles declared
the state format `laputa-maintained-state-1`:

- The first build took 1,722 seconds, with a lowest `MemAvailable` of 803 MiB. The leaf peaked at 7.5 GB, page cache included.
- All seven boots passed, and every later boot found the same checkout and the same `xsh` digest.
- The disk ran 7.2.15 from slot A, then 7.2.15-lap164b from slot B, then 7.2.15 from slot A again.
- The drill does not check the desktop.

### Clone and test Laputa, Buildlib and usr in the Developer guest

The second SH1 stage runs the sibling repositories' own test entry points in the same guest. `tests/integration/developer_guest.xsh` takes `--script FILE`, which attaches the file read-only as a third virtio disk (`/dev/vdc`); the guest proof runs it with the `xsh` it just built after the XSH build and prints its last 1,500 lines as `LAPUTA_DEVELOPER_SCRIPT` lines. `--tests NONE` skips the `xsht` quick gate for a stage-only run.

```sh
xsh tests/integration/developer_guest.xsh -- --memory 5500M --cpus 4 --jobs 1 --tests NONE \
  --script tests/integration/developer_laputa.xsh --script-minutes 90 --minutes 150
```

`tests/integration/developer_laputa.xsh` is XSH like the rest of the fleet's automation; it clones Laputa, Buildlib and usr at their default branches with the packaged `git` (shallow fetch over HTTPS), copies the packaged `vm.xsh`, `c_build.xsh` and `confined_task.xsh` from `/usr/lib/buildlib` to `vmlib/` (their digests equal the `ci/vm-module.lock` pins), links the guest-built `xsh`, `xshi` and `xsht` into `.out/host/x86_64`, and builds `laputa-mirror` from `mirror/` with the guest's own `rust-nightly` and `cargo` against the crate mirror (1 minute 42 seconds, a 6.5 MB static binary, no Docker). At the measured commit the guest had `make`; the Developer profile now leaves it out, so the stage calls each `Makefile` target's `xsht` or `xsh` command directly. That rewritten stage has not been rerun in the guest; the results below are from the earlier `make` run. The `ci-pins` target's `ci-keys` half is the remaining exception: `CI_MIRROR_DIGEST` expands with `make -n`, so the stage runs only the `xsh infra/asterinas/prepare-xsh.xsh` preparation command and leaves the key calculation as a reported gap. `/usr/lib/xsh/core/` applets (`sed`, `awk`, `grep`, `find`, `xz`, `curl`, `sha256sum`, `install`, `xargs`, `diff`, `patch`, `mktemp`, `timeout`, `cmp`, `od`, `ps`, `unshare`) are linked into `/usr/bin` by the profile overlay because some tests run with a hermetic `PATH`.

What `make test-ci` needs and the guest does without: the `xsh-test` Docker image (the guest builds XSH itself and can attach the test-only oracle disk above), `host-mirror` and `mirror-crates` (replaced by the in-guest `laputa-mirror` build, passed as `MIRROR_BIN_DEPS=` empty so `make` does not rebuild it through Docker), and `prepare-xsh`, which is XSH now: the guest stage invokes `xsh infra/asterinas/prepare-xsh.xsh`, the part of `test-ci` that prepares the pinned XSH source snapshot. The rewritten direct-command stage has not been rerun in the guest, so the measured row below still records the earlier `make ci-pins` run. The `ci-keys` half of `make ci-pins` still expands `CI_MIRROR_DIGEST` through `make -n`, so it remains a gap.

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

The concrete gap list, with the follow-up in [work/tickets](../work/tickets):

- **`bash`** (LAP-147): resolved for `make test-system` (2026-12-22). No shell script remains under `infra/asterinas/`: `viability`, `native-batches`, `account-native` and `native-fixture-root` are XSH, the `run-cancellable.sh` and `cpu-budget.sh` libraries are replaced by `cancellable.xsh` and `cpu_budget.xsh`, and the remaining cases from `asterinas_host.sh`, `asterinas_runners.sh`, `asterinas_cpu_budget.sh` and `asterinas_native_accounting.sh` moved to `asterinas_viability.xsh`, `asterinas_native_batches.xsh`, `asterinas_native_accounting.xsh`, `asterinas_cancellable.xsh`, `asterinas_vm_proof.xsh` and `asterinas_qualification.xsh`. `make test-system` runs `xsht` only. The XSH pin, snapshot and target scripts that `make test-ci` ran with bash are XSH too (`infra/asterinas/prepare-xsh.xsh`, `select-xsh-target.xsh`), as are `run-ktest.xsh`, `build-native-fixture.xsh`, `inject-guest-file.xsh`, `linux-reference.xsh`, `run-test-vm.xsh`, `run-witness.xsh`, `run-guest-case.xsh`, `resources.xsh`, `qualify.xsh`, `qualify-cohort.xsh`, `storage-cohort.xsh`, `setup.xsh`, `preflight.xsh`, `fetch.xsh`, `fetch-firecracker.xsh`, `clean.xsh`, `published-inputs.xsh` and `stage-xsh-test.xsh` (with `checkout_kernel` and `cargo_input_digest` in `setup_inputs.xsh`), and the `seed.xsh` test no longer shells out to bash.
- **`unzip`** (LAP-147): resolved (2026-12-22). `ci/xsh-release vmlib` unpacks the archive with the host's `xsh`.
- **`python3`** (LAP-147): resolved for Laputa (2026-12-22). The TLS fixture server behind the 10 skipped `test-pm` tests is a Rust program, `mirror/fixture-tls`, which `developer_laputa.xsh` builds beside the mirror. Buildlib's own `make test` is still pytest through `uv`, so Buildlib is exercised through its XSH targets only. usr's `xsht test` finds no tests because usr has no `xsht-config.ini`; its XSH modules run directly.
- **Root in the guest** (LAP-148): some `test-system` permission cases skip, because root ignores file modes. The usr test that failed for the same reason is fixed in [usr #288](https://github.com/joshuarli/usr/pull/288); the drill has not run since.
- **Session of the guest suites**: `xinit` gives only `respawn` entries their own session, so a suite started by the proof shared its session and the two `backup_quiesce.xsh` tests saw the wrong supervisor. `developer_laputa.xsh` now runs each suite under `setsid --wait`.
- **Host-only dependencies**: 4 `test-system` skips need `LAPUTA_VM_BACKEND=firecracker-restore` and 7 need a host kernel at `/boot/vmlinuz-*`; the guest has no nested virtualization.
- **usr's launcher**: `tools/sync/run-xsh.sh` runs `CDPATH='' cd -- "$(dirname -- "$0")"`, which the earlier pinned epsh rejected (`cd: --: No such file or directory`). [ish#112](https://github.com/joshuarli/ish/pull/112) fixed the `cd` builtin and [ish#113](https://github.com/joshuarli/ish/pull/113) further POSIX differences that the suites found; the `epsh` pin contains both, so the stage runs the three usr modules through `sh tools/sync/run-xsh.sh MODULE` (with `SYNC_LINKS_XSH` and `SYNC_LINKS_XSH_BUILDLIB` naming the guest's `xsh` and Buildlib's modules) with the same results as running them directly.
- **Full-suite oracles** (`perl`, `dnsmasq`, `tcpdump`): the test-only oracle disk above supplies them without changing the profile. The measured groups are recorded in the oracle disk section; the remaining util-linux skips are caused by XSH's absolute reference paths and private-namespace marker, and the remaining failures by the TLS handshake issue, `/bin/bash` and `/usr/bin/python3`.

About one in ten back-to-back boots once ended without a DHCP lease (LAP-145): the client missed a
carrier that came up before it listened for link events. The pinned XSH looks at the link once more
after it starts to listen. If it happens again, the proof prints the client's status file before it
fails.

## Check the closed cohort

`tests/docker/closed_build.sh` builds a C, a Rust and an XSH package twice in closed containers. It compares the two
stores, refuses hostile reads, writes and connections, and refuses a kernel without Landlock before a build starts.

```sh
bash tests/docker/closed_build.sh .out/seed/x86_64 sha256:0945d878e03536b232d642bdb42ee6232f20948e56f24d57b5dec63b9997eab7
```

Qualified on 2026-11-14 with `nightly-2026-11-09`, that compiler image (built from XSH `Dockerfile.test`) and the PM seed of
XSH `befe5ced1ab8a75b1c92b21c55ed6d6b86f2d4bb`.

## Run the guest replay fixtures

Some fixtures set the wall clock, kill process groups or change the network, so they run only in a disposable guest of the
`qemu-self-hosting` profile:

```sh
xsh laputa.xsh -- build qemu-self-hosting
xsh tests/integration/guest_replay.xsh
```

The guest reads the checkout's tracked files from a read-only disk. The host stops QEMU once, for three seconds, when the
clock fixture is ready. A resume marker before QEMU acknowledges the stop fails the run.

- **Clock:** `clock_budget_guest.xsh` steps the wall clock, checks readiness, restart and stop budgets, and restores it.
- **Lifecycle:** `lifecycle_replay_guest.xsh` checks that a crashed leader's descendants are gone before finish and respawn.
  Its deliberately wrong copy must report the surviving descendant.
- **Network:** `network-policy-guest.xsh` records one address request followed by an invalid gateway, and must refuse to infer
  ownership afterwards. It does not qualify convergence or address withdrawal. The
  [live IPv4 qualification](../packages/laputa-net/README.md#live-ipv4-guest-qualification) covers the controller.
