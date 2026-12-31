# Laputa Development

The root `Makefile` is the entry point for host tools, package builds, and VM
workflows. Tests are covered in [testing](TESTING.md).

Laputa builds on Linux aarch64 and x86_64 hosts and on Apple Silicon macOS.
`ARCH` (the seed and package target) defaults to the host's architecture, and
every container runs on the host's native Docker platform (`linux/arm64` or
`linux/amd64`). There is no cross-architecture build. The root `profile-*` Make
targets select `qemu-tinyland-ghostty`. The typed CLI also loads
`qemu-maintained`, `qemu-self-hosting` and `qemu-developer`; their proof and platform limits are in
[QEMU](QEMU.md) and [self-hosting](SELF-HOSTING.md).

## Host requirements

On a Linux host (aarch64 or x86_64) you need only `git`, `make`, Docker
with the Buildx plugin (the daemon running and usable by your user), and
network access for the fetch steps. On Ubuntu or Debian:

```sh
sudo apt-get install git make docker.io docker-buildx
sudo usermod -aG docker "$USER"   # then log in again
```

The image builds read the `TARGETARCH` that BuildKit sets, so Docker's legacy
builder cannot build them.

`make test` runs on the host and also needs `rg` and `jaq`, which the
Asterinas scripts use. Ubuntu 24.04 packages ripgrep but not jaq; take jaq from
its [releases](https://github.com/01mf02/jaq/releases):

```sh
sudo apt-get install ripgrep
sudo curl -fsSLo /usr/local/bin/jaq \
  https://github.com/01mf02/jaq/releases/download/v3.2.0/jaq-$(uname -m)-unknown-linux-musl
sudo chmod 755 /usr/local/bin/jaq
```

A few tests also need host `cargo`,
`clang` or a `readelf`, and skip with the missing tool named when
it is absent; `sudo apt-get install cargo clang binutils` runs them
too. The XSH trust policy test also needs `docker pull debian:stable-slim`. Run as
root, the three tests that make a directory read-only skip, because root
writes through it. You don't need a Rust toolchain or a pre-built XSH. `make
host-xsh` downloads the pinned XSH release's static binaries (no compiling) and
`make mirror` builds the mirror in XSH's own build image.

The mirror's package data persists outside the checkout at
`~/.local/share/laputa/mirror` (`MIRROR_DATA` overrides): publish artifacts
there with `make publish` (served by `make mirror` on loopback), and other
checkouts or hosts reuse them by pointing `XSH_PM_REPO` (host PM) or
`LAPUTA_REPO_URL` (profile Docker builds) at a serving mirror or a synced
`file://` tree. Plans then resolve exact remote artifacts instead of
rebuilding; without the variable, builds stay offline. Moving an existing
`.out/mirror` directory to the persistent path preserves its contents.

The x86_64 compiler wrapper defaults to `-march=x86-64-v3`
(`packages/llvm-toolchain/PKGBUILD.xsh::default_march`). Native package proofs
need a CPU that supports that baseline.

On macOS (Apple Silicon), build XSH's release binaries (`xsh` and `xsht`)
with `cargo build --release` in `XSH_ROOT`. The mirror and `make mirror-test`
run through `cargo`. Docker must run `linux/arm64` natively (for example
OrbStack).

VM host requirements belong to [QEMU](QEMU.md#host-requirements),
[installer](INSTALLER.md#entry-points), and [Asterinas](ASTERINAS.md).

## XSH tools

XSH is a separate checkout at `XSH_ROOT` (default `../xsh`). The Makefile
takes host tools from `$XSH_ROOT/target/release/` when that build exists, and
otherwise from the XSH release that `make host-xsh` writes to
`.out/host/<arch>/`. That release is `release-$XSH_COMMIT` of
`laputa-systems/xsh`, with `XSH_COMMIT` from `infra/asterinas/inputs.lock`;
`ci/xsh-release` downloads it and checks the archive against `ci/xsh-release.sums`,
the release's `SHA256SUMS`. `sh ci/xsh-release pin COMMIT` moves the pin: it
rewrites `XSH_COMMIT` and the sums together. XSH can add the macOS archive to a
release later than the Linux ones; until the release is pinned again, Macs cannot
fetch it. `make test-ci`, the CI path filter and
`make host-xsh` run this one script. The guest seed under `.out/seed/<arch>`
likewise comes from that published release by default: `make seed` downloads
and verifies the pinned release's target binaries and core tarball against
their `.sha256` sidecars (`SEED_SOURCE=1 make seed` compiles XSH_ROOT instead,
for XSH co-development). Override the directory with `XSH_BIN_DIR`.
The same script installs Buildlib's `vm.xsh`, `c_build.xsh` and `confined_task.xsh` into `vmlib/` at the root
(git-ignored). `system/qemu.xsh` imports `vmlib.vm`; PM and the C recipes import
`vmlib.c_build`, which runs a confined task through `confined_task.xsh`. `ci/vm-module.lock` pins the release archive's URL,
size and SHA-256 and each module's SHA-256, and nothing lands in `vmlib/` unless all match. Every
Make target that runs host XSH runs `sh ci/xsh-release vmlib` first, so a host XSH built elsewhere
gets it too. Move the pin by pasting the `archive` row and the `module` rows of those three files that
Buildlib's `scripts/package_xsh.xsh -- --url URL OUT` prints for the release, and give
`packages/buildlib/PKGBUILD.xsh` the same release and archive digest. The pinned `xsh` unpacks the archive.
The ordinary Make targets use the XSH checkout for test support. The
guest seed includes the released core applets. Asterinas builds from the locked
XSH commit in their managed source snapshot. Make targets set
`XSH_MODULE_PATH` to this Laputa checkout, which PM needs to load recipes and
spawn runners. Set it yourself when you run XSH directly:

```bash
export XSH_MODULE_PATH="$PWD"     # from the checkout root
export XSH_ROOT="$PWD/../xsh"
XSH_BIN_DIR="$XSH_ROOT/target/release"
if [ "$(uname -s)" = Linux ] &&
   { [ ! -f "$XSH_BIN_DIR/xsh" ] ||
     [ ! -f "$XSH_BIN_DIR/xsht" ]; }; then
  XSH_BIN_DIR="$PWD/.out/host/$(uname -m | sed 's/^arm64$/aarch64/; s/^amd64$/x86_64/')"
fi
export XSH_HOST="$XSH_BIN_DIR/xsh"
export XSHT="$XSH_BIN_DIR/xsht"
export PATH="$XSH_BIN_DIR:$PATH"
```

## Seed and package-tools image

Containers mount the seed from `.out/seed/<arch>/`. Run
`make host-xsh fetch-seed seed` with network access. The default
`fetch-seed` prepares the build images and `seed` downloads and checks
the pinned XSH release. For a full source build, `make fetch` also
populates `.cache/sources/sha256/` with recipe inputs including LLVM.

To compile XSH locally, set `SEED_SOURCE=1` for both `make fetch-seed`
and `make seed`. The fetch step prepares the XSH crate cache.
Cargo uses the mycrates archive for crates.io packages and the native mycrates
registry for selected dependencies. Publish newly locked upstream versions to
the archive before fetching an updated lockfile. The seed cache tracks both
XSH's lockfile and its Cargo source configuration.

After acquiring the seed, images and required sources, run the smoke check offline.

```bash
make seed-smoke  # the seed runs, plans, and passes a PM subset in the image with --network none
```

`SEED_SOURCE=1 make seed` requires `XSH_ROOT` HEAD to contain the XSH commit pinned in
`infra/asterinas/inputs.lock` and records that pin in the seed's manifest. Every
build that uses the seed checks the manifest's pin, architecture, target triple
and feature list, even outside Make. Rebuild a stale seed with `make seed`.
A moved checkout keeps the relative `.out/xsh-target` cache link usable, and
the seed build removes an obsolete dangling link before creating its target.

The source build compiles `XSH_ROOT` with the release profile inside `xsh-test`,
reusing the cargo target `.out/xsh-target`.
`.out/seed/<arch>/manifest.json` records the sha256 of `xsh`, `xsht` and `core.tar.xz` and the XSH
commit and dirty flag. `xshi` is a link to `xsh`, which is the interactive shell when it starts
as `xshi` or `sh`; the `xsh` package and every build root install the same link, and a seed whose
`xshi` is anything else is refused. The `laputa-package-tools` image adds only the LLVM seed
from the source cache. Containers mount the seed at `/bin/{xsh,xshi,xsht}` and
`/usr/lib/xsh/core`, so an XSH or PM change rebuilds no image. Image tags are
derived from the published host-tools digest and the package-tools inputs (`seed/images.xsh`).

The LLVM seed stays prebuilt. Its pin belongs to
`packages/llvm-toolchain/PKGBUILD.xsh`. The `xsh` recipe packages the local
seed rather than compiling another interpreter in the package world.

### Rebuilding and repinning build images

Both architectures are published; the aarch64 layouts were built on an
Apple Silicon Mac under Docker. For each architecture, prepare an XSH seed and an LLVM source
context containing `sha256/<llvm-seed-digest>`, then run:

```bash
xsh seed/images.xsh -- build --arch ARCH --seed-root /absolute/path/to/seed --sources /absolute/path/to/sources
```

The command creates OCI layouts in `.work/images/ARCH/current/host-tools` and
`.work/images/ARCH/current/package-tools`; it does not publish them. Publish both
layouts to their respective repositories, record their published digests in
`seed/images.lock`, and update `dockerfile_sha256` to the SHA-256 of
`seed/Dockerfile.host-tools`. After recording the host digest, run
`xsh seed/images.xsh -- key --arch ARCH` and record its output as
`package_key_ARCH`. Repeat for both architectures. A changed Dockerfile or
package input is rejected as a stale lock until rebuilt and repinned.

### Package build authority

World containers and system-profile containers without `LAPUTA_REPO_URL` use
Docker's `--network none`. Recipes in those containers cannot reach host or
external IP endpoints through the container network. Loopback remains available.
Profiles with `LAPUTA_REPO_URL` retain Docker networking because PM fetches the
configured repository's index and artifacts inside the container. That path
also exposes networking to recipes and remains outside the offline boundary.
World fetch and mirror publication run on the host.

The trusted bootstrap closure includes the Docker daemon and Linux kernel,
the complete package-tools image, the mounted XSH seed, and the checkout.
The host-tools image contains Alpine packages installed by unpinned `apk`.
Its published digest is the bootstrap input; rebuilding the Dockerfile can change
those packages. The LLVM archive and the XSH seed are additional trusted
prebuilt inputs.

The uv recipe downloads pinned upstream musl binaries. It does not compile
uv or carry a distribution verifier patch. The ffmpeg recipe likewise installs
the `runtime` archive from a pinned
[ffmpeg-build](https://github.com/laputa-systems/ffmpeg-build) release:
`ffmpeg` and `ffprobe` with no network protocols or devices, the seven shared
libav* libraries, their headers, and pkg-config files, which need `libva`.
ffmpeg-build owns the sources, components, and qualification. An update changes
the release tag in the source URL and both target checksums. The play recipe
installs Play's release for either architecture and keeps the FFmpeg 9.1
libraries it was built with in `/usr/lib/play/lib`, because the ffmpeg package
is older. Tailscale uses its package-scoped
pinned Go distribution, offline vendor archive and distrust overlay. Its build
and proof use the ordinary offline PM executor.

The checkout and seed mounts are read-only. Writable host mounts are `/output`,
`/artifacts`, and `/var/cache/laputa/linux-kbuild`. The container's image layer,
temporary directories, and Docker-provided device and pseudo-filesystems also
remain writable. Builds run as root with Docker's default capabilities.
The checkout mount exposes the whole checkout, including its cached inputs.
These containers do not enforce a per-package executable, library, environment,
or filesystem-read closure. The image environment and ambient tool paths inside
the container remain build inputs. The adapters request only explicit PM
environment settings. Docker client proxy configuration can still inject
additional environment values.

The opt-in closed cohort below qualifies a stricter invocation. Ordinary
package-tools builds retain the authority described above.

### Meson and Ninja build commands

Laputa builds Meson and Ninja graphs with gluon, the Rust Meson front end and
Ninja executor. `gluon/` is vendored from laputa-systems/gluon at `ba818ba`
and packaged as `gluon` (`usr/bin/meson`, `usr/bin/ninja`). Only its Laputa
harness under `gluon/tests/laputa/` lives here; every other change goes
upstream, not in-tree. The copy omits upstream's `.github/`, `.gitignore` and
`.cargo/`; Laputa's root Cargo config resolves the same crate mirror. One
divergence is in-tree: the Python harness scripts under `gluon/tests/` are XSH
here and still Python upstream, so take the port upstream before re-vendoring or
the Python returns. A recipe configures with `meson setup`, builds with
`ninja -C build`, and installs with `meson install -C build`. gluon's Ninja
runs a command that parses as plain words directly and sends anything else to
`sh -c`; with `GLUON_SHELL=forbid` such an edge fails instead, which is how the
package proof shows Meson-generated graphs need no shell.

Recipes that replace a generated tool path, such as the native
`wayland-scanner` in a cross build, use `pm.ninja` to rewrite that argument on
the generated command lines; it fails when no command uses the old path. Each
consumer declares `repository/pm/ninja.xsh` as a source input so helper changes
invalidate its build.

`gluon/tests/laputa/run.sh` checks gluon against reference Meson and Ninja on
every Meson package Laputa ships, from the cached upstream sources, by
comparing installed trees. A missing source or a failed reference setup, build
or install fails the run regardless of `expected-fail`, which lists only gluon
divergences, and a run that compares no package fails.
`gluon/tests/laputa/controls.sh` checks those rules against stub tools.

## Local bootstrap

```sh
git clone https://github.com/laputa-systems/laputa.git
git clone https://github.com/laputa-systems/xsh.git    # beside laputa: ../xsh
cd laputa
make host-xsh        # networked: the pinned XSH release's static xsh/xshi/xsht in .out/host/<arch>/
make fetch           # the networked step: pinned sources, crates, and published build images
make seed            # offline: the XSH seed in .out/seed/<arch>/
make mirror &        # http://127.0.0.1:3000, data in ~/.local/share/laputa/mirror by default
make build           # offline: every package, in Docker with --network none
make publish         # the same plan's artifacts into the local mirror
make root PKGS=baselayout   # import from the mirror, compose a root, check it runs
kill %1              # stop the mirror
```

To check a fresh checkout without building the world, stop after the seed and
run the tests: `make host-xsh fetch seed test`. On a fresh Ubuntu 24.04
container with 8 CPUs (2026-11-22), building the host tools from source took 11
to 20 minutes; `make host-xsh` now downloads them in a few seconds. `make fetch` 1 to 9 minutes for about 1 GB of sources and 931 crates, `make
seed` under a minute and `make test` about 3 minutes; it passes as root and as
an unprivileged user with umask 002. `make lint` runs the full workspace lint and reports only the `lint.prefer-inferred-variant` warnings tracked by XSH-532.

Pins move with every merge, and the stored inputs only with `make fetch`.
`make fetch-check` needs no network and takes a few seconds. It says whether
the stored inputs are enough for this checkout, and names what is missing.

PM has no default remote; these make targets use the loopback mirror.

- `make build` plans and builds in package-tools with `--network none`. The
  checkout, with the source cache, is mounted read-only. The artifact store
  `.out/artifacts/<arch>` is the build cache. Plans are offline, so every node
  reads `build`, and the executor reuses every artifact the store holds. An
  unchanged rebuild reuses those artifacts.
- `JOBS` (default 4) bounds how many packages build at once. A package starts
  as soon as the packages it needs are in the store, not when a whole plan
  level finishes. Each one builds in its own child process with its log in
  `.out/world/<arch>/logs/<package>.log`, so the console shows one line per
  start and finish. A failure stops the other builds and prints the failing
  package, its log path, and the log's tail. The build ends with its slowest
  packages.
- `PKGS` (space-separated names) plans those packages' closures. `STOP=pre-cmake` runs
  `repo plan --all --without cmake --without linux`, a fast first signal on a
  new seed or toolchain. With neither, the build covers every package. The
  plan is `.out/world/<arch>/plan.json`.
- The kernel recipe keeps its Kbuild discovered-plan and archive-plan caches
  in `.out/cache/linux-kbuild`, mounted into world and profile containers.
  By default, entries are checked against `.config`, reachable Kbuild or
  Makefile inputs, the active included files, the source architecture, and the
  cached plan before use. Explicit trust
  overrides can bypass fingerprint checks. `kbuild.plan_fingerprint` requires
  the source architecture to resolve those inputs.
  `kbuild.discover_plan_with_process_pool` takes a parsed configuration and
  shares it with every discovery worker. It returns a `KbuildDiscovery` with
  the plan and per-directory input records; `kbuild.discover_with_inputs`
  returns the same information for local discovery.
  `kbuild.plan_fingerprint_for_discovery` binds those records to a plan.
  Temporary pool files use `TMPDIR` when set and `/tmp` otherwise; an empty
  `TMPDIR` is rejected.
  Objects, archives and link inputs follow Kbuild's descent whatever order the
  scans finish in: a directory links where its makefile lists it, and library
  objects follow every built-in object, sorted within their directory. Initcalls
  of one level run in this order.
  The source tree's local scan-record cache uses format `linux-local-records-v6`;
  older records are discarded and rebuilt on the next discovery.
  The compile-flags cache binds parsed inputs and stored flags with format
  `linux-kbuild-compile-flags-v8` to preserve single-quoted arguments with spaces, and
  discovered-plan fingerprints use `linux-kbuild-plan-fingerprint-v14`.
  Archive-plan cache format `linux-archive-plan-cache-v6` binds the C build module's epoch, the compiler
  path, prepared flags and source selections, EFI stub helper, and the report
  and summary.
  With `XSH_LINUX_KBUILD_CONFINE=1`, which `make build PKGS=linux XSH_LINUX_KBUILD_CONFINE=1` puts in the
  recipe's environment, every scheduled task of the x86_64 kernel
  that writes below the top of the source tree runs confined by Landlock ABI 6 to its declared paths
  (`packages/linux/confine.xsh`), and an undeclared read fails that task. It is off by default and does not
  change the artifact key, so a stored kernel is not built again; the confined and ordinary packages are
  byte-identical. A file that an
  assembly source embeds must be an input in `kbuild.xsh`, because no depfile records it.
  X86 EFI stub plans require `XSH_PM_RECIPE_DIR` to name the staged recipe;
  the copy task binds the helper digest and checks stripped objects for absolute
  relocations before running the stub copy.
  `kbuild.prepare_archive_analysis` returns a `PreparedArchivePlan` containing
  the plan, target and captured items consumed by
  `kbuild.plan_builtin_archives_with_analysis_workers`; worker inputs carry
  prepared items. Plan-only cache hits validate the summary without reading the
  full report.
- Containers have no network, so only host processes reach the mirror.
  Host planning, importing, publishing, and composition call typed PM operations
  in the same process under a scoped `XSH_PM_REPO` value.
  `make publish` builds the same selection (a no-op when nothing changed),
  then `pm repo publish` uploads that plan's verified artifacts from the
  host.
- `make root` plans `PKGS` against the mirror on the host and requires every
  node to be an exact mirror artifact. It imports their closure into a fresh
  store under `.out/world/<arch>/root/`. Then, in an offline container, it
  composes the root, runs musl's loader over every dynamic ELF inside it, and
  runs the root's own `xsh`. `inspection.json`, `files.txt` and
  `generation.json` land beside that store.

See [artifact identity](PM.md#identity-store-and-snapshots) for rebuild rules
and [publication](PM.md#publication) for immutable objects and index updates.

## Containers and file ownership

Builds use rootful Docker and containers run as root (recipes build as root
and `make root` chroots). Package-tools containers start through
`seed/container_entry.xsh`, which runs the command, then gives the writable
mounts (`/output`, the store at `/artifacts`, and the Kbuild cache) to the host
user that started the build. So the world, the store, and profile outputs
under `.out/` and `target/` belong to you after every run, failed or not.

The cargo builds in `xsh-test` (`make seed`, the mirror) still
leave root-owned target directories, so `make clean` and `make root` delete
derived state from a container on Linux and no `sudo` is needed.

On macOS, Docker maps container writes to the host user.

### Closed cohort qualification

Run `bash tests/docker/closed_build.sh TOOL_SNAPSHOT [COMPILER_IMAGE]` on Linux
x86_64 with a local Docker daemon. `TOOL_SNAPSHOT` contains frozen
`bin/{xsh,xshi,xsht}` and `core/` directories. The default compiler image is
the locally available `xsh-test`. The test resolves its immutable image ID
before building, uses `--network none`, and never pulls an image.

`tests/docker/closed_build.Dockerfile` declares the compiler seed paths copied
into a scratch image: LLVM 23, musl headers and static libc, binutils, their
listed shared libraries, and the fixed Rust nightly toolchain. These are
trusted bootstrap exceptions, alongside the selected XSH runners, core
applets, PM modules, and cohort recipe sources. The compiler seed is not a
source bootstrap or a declaration of each tool as a PM artifact.
The `/usr/bin/clang` symlink preserves LLVM's canonical executable location,
so Clang resolves its builtin headers from `/usr/lib/llvm23/lib/clang/23`.

The driver also copies the host's selected `kache` and `mold` executables into
the declared seed at `/bin`. Rust compilation runs through `kache`. All cohort
musl links use `mold`. Kache's cache, runtime directory, and daemon socket stay
under the container's `/scratch`, with local-only caching and no host cache mount.
The run output reports both host tool versions and copied file sizes alongside
the compiler image identity. The image identity alone does not identify these
two host-selected seed inputs. The qualified kache 1.0.0 and mold 3.0.0 copies
add 45,455,072 file bytes
to the seed. This qualification does not measure their build-time cost.

The cohort runs through `pm.execute.build_plan` as your nonzero UID with no Linux
capabilities, no new privileges, and no network. A root caller uses UID 65534.
Docker makes the image root
read-only. Only `/scratch` and the fresh `/output` store are writable, apart
from the standard null, random, and terminal device interfaces. Source and
seed files are read-only. Only standard input, output, and error descriptors
enter the recipe. The Linux kernel, Docker daemon, Docker's default seccomp
policy, and its proc, sys, and device mounts remain trusted host interfaces.

The C recipe probes forbidden reads, writes, tools, libraries, environment,
privileges, and inherited descriptors once in each container. Three separate
PM recipes build a static C program, a static Rust program, and an XSH-generated
payload offline. PM runs each package's payload proof and publishes all three
artifacts. The driver builds twice into independent stores with different
checkout locations and ambient host environment values. It checks the poison
sentinels and matches receipts by package name. Each package's artifact key,
payload digest, and actual payload archive must match across both stores.
The output identifies the compiler seed and
executor provenance. The driver removes its disposable containers, image,
and working directories on exit.

The 2026-11-12 final rerun uses clean XSH `d7b4c9c85cbeefd20954156bd362805eabf4e35c`, PM source `d3dddf0e3a80040ed577ae53118250e7faa78b0e`, and compiler image `sha256:2d6f716aada6a0161fbf11d9b1a53c16fbc7747ab95c1e339c6aefdc07a56911`. Both independent stores match the C, Rust and XSH artifact keys, payloads and archive bytes. Hostile read, write and TCP probes are denied. Missing Landlock refuses before child execution. Tool, source and compiler-image hashes remain unchanged. Evidence remains at `.work/wt/resume-network-live/.work/tmp/final-closed/`, including `closed-build.log`, the tool snapshot and hash manifests.

This qualifies the bounded cohort invocation. Ordinary package-tools builds
still run recipes with the host executor's filesystem and environment.
Their build-root PATH prefix is not confinement. The cohort does not prove
production per-package isolation, a self-hosted compiler, resource isolation,
or protection against a compromised kernel or Docker daemon.

## The canonical profile

```bash
make profile-plan
make profile-build
make profile-test
make profile-boot
make profile-clean
```

The profile CLI (`laputa.xsh`) builds its artifacts into the same store in
native Docker and boots the result in QEMU on the host. It needs `make seed`
but not the mirror. [QEMU proof](QEMU.md) covers its outputs, host
requirements, and the proof contract.

## Installer

`make installer-image` and `make installer-qemu-test` take `ARCH` and import
their package roots from the local mirror, so `make mirror` must be running
and `make publish` done. See [installer](INSTALLER.md).

## Verify the artifact store

The profile CLI has no store command. Run the PM verifier inside
package-tools with the seed mounted:

```bash
ARCH=x86_64 PLATFORM=linux/amd64     # or ARCH=aarch64 PLATFORM=linux/arm64
docker run --rm --network none --platform "$PLATFORM" \
  --mount type=bind,src="$PWD/.out/artifacts/$ARCH",dst=/artifacts,readonly \
  --mount type=bind,src="$PWD",dst=/src/laputa,readonly \
  --mount type=bind,src="$PWD/.out/seed/$ARCH/xsh",dst=/bin/xsh,readonly \
  --mount type=bind,src="$PWD/.out/seed/$ARCH/core",dst=/usr/lib/xsh/core,readonly \
  --workdir /src/laputa \
  --env XSH_MODULE_PATH=/src/laputa \
  "$(xsh seed/images.xsh -- ref --arch "$ARCH")" \
  /bin/xsh /src/laputa/pm.xsh -- store verify --store /artifacts
```

Every artifact must verify. `pm store verify` re-hashes every object and
mutates nothing.

## Inspect a generated system

Mount the profile output at `/profile` the same way and run
`pm root inspect` on its generation:

```bash
docker run --rm --network none --platform "$PLATFORM" \
  --mount type=bind,src="$PWD/target/laputa/qemu-tinyland-ghostty",dst=/profile,readonly \
  --mount type=bind,src="$PWD",dst=/src/laputa,readonly \
  --mount type=bind,src="$PWD/.out/seed/$ARCH/xsh",dst=/bin/xsh,readonly \
  --mount type=bind,src="$PWD/.out/seed/$ARCH/core",dst=/usr/lib/xsh/core,readonly \
  --workdir /src/laputa \
  --env XSH_MODULE_PATH=/src/laputa \
  "$(xsh seed/images.xsh -- ref --arch "$ARCH")" \
  /bin/xsh /src/laputa/pm.xsh -- root inspect /profile/current/generation.json
```

`profiles/qemu-tinyland-ghostty.xsh` owns `package_roots`, `forbidden_packages`, and
`forbidden_sonames`. The profile build checks the runtime closure against
these exclusions before execution and checks sonames in the composed files.
`profiles/qemu-maintained.xsh` is the long-lived profile and sets `development`
false. Its roots add OxiSH, crabtables (the `nfcrt` firewall loader and ruleset), and laputa-net. The other profiles set
`development` true and keep their current roots.

## Git history

Run `git-filter-repo` only in an isolated clone, never in the main checkout.
A local history rewrite lost the following retired Gluon branch objects and the
stash object. Their contents remain unknown; integrated Gluon work does not
establish that every branch delta was integrated.

| Original Gluon branch | Unrecovered object |
|---|---|
| `backend` | `48c8a28f6fb8659410a61874751407f9d58dcb76` |
| `builtins` | `758c4ea360dbe4e2f4c789a3c4eb5219bdefd05b` |
| `install` | `250104c412b9ac6fd03f14a3634f22c03a91b2d9` |
| `link` | `801eaf6deb8d703a3f6bee78b52400d7f06d9274` |
| `pkgconfig` | `1f419229c862b117432f6eb72d1c0ad90ea496a8` |
| `preprocess` | `44c7af4e0d773929c242f8362987fac8fe388f4f` |
| `rpath` | `2b4e7bd2e2ea18aeb02d4b8b8cb81b72dc5a8295` |

The unrecovered `refs/stash` object is `92dc314a6198cf00e3aec1f05d72537e81a3a6da`.

## Derived state

| Path | Holds | Removed by |
|---|---|---|
| `.cache/sources/sha256/` | fetched upstream sources, by digest | `make distclean` |
| `.cache/cargo/` | XSH and mirror crates | `make distclean` |
| `.cache/asterinas/` | pinned Asterinas and XSH source caches | `make asterinas-clean` |
| `.out/host/<arch>/` | host `xsh`/`xshi`/`xsht`, `laputa-mirror` and `trust-fixture-server` (Linux) | `make clean` |
| `.out/xsh-target/`, `.out/mirror-target/` | incremental cargo targets for the seed and host tools | `make clean` |
| `.out/seed/<arch>/` | the XSH seed and its manifest | `make clean` |
| `.out/artifacts/<arch>/` | the PM artifact store, which is the build cache | `make clean` |
| `.out/world/<arch>/` | the last plan and the `make root` tree | `make clean` |
| `.out/cache/linux-kbuild/` | the kernel recipe's Kbuild plan cache | `make clean` |
| `.out/asterinas-firecracker/` | immutable Asterinas + Laputa bundles, writable run disks, and logs | `make asterinas-clean` |
| `~/.local/share/laputa/mirror/` | local mirror data (`MIRROR_DATA`) | retained |
| `target/` | profile (`target/laputa/`) and installer outputs | `make clean` |

`make clean` removes checkout build outputs and preserves mirror data,
Asterinas run disks, installed mirror dependencies, and shared Docker state.
`make distclean` also removes `.cache/`, the `laputa-*` build images, and the
legacy Laputa Docker volumes. `make fetch` restores the fetched inputs.
Both targets preserve the `xsh-test` images. Laputa tags its build image `xsh-test:<digest>`, the first 16 hex digits
of the SHA-256 of `XSH_ROOT`'s `Dockerfile.test`. Each Dockerfile pins its own
nightly and the builds run offline, so an older XSH checkout keeps its own
toolchain image. XSH's tooling builds `xsh-test:latest` separately.

## Make targets

The `Makefile` is the reference; its comments describe each target. The ones
below carry behavior not stated elsewhere in this guide.

| Command | Does |
|---|---|
| `make host-xsh` | the pinned XSH release's static musl `xsh`/`xshi`/`xsht` for the host arch in `.out/host/<arch>/`, downloaded and checked by `ci/xsh-release`; a current install is a stamp comparison. It also runs `make vmlib` |
| `make vmlib` | `vmlib/vm.xsh`, `vmlib/c_build.xsh` and `vmlib/confined_task.xsh`, from the release `ci/vm-module.lock` pins; a current install is three digest comparisons, and every target that runs host XSH depends on it |
| `make ci-host-tools` | what `make test-ci` runs for the host tools: `host-xsh`, then `xsh-test-pull`, `mirror-crates` and `host-mirror` only when the digest in `.out/host/<arch>/laputa-mirror.inputs` (the mirror's tracked files and build commands, which name the `xsh-test` image; needs `XSH_ROOT`) is missing or differs |
| `make xsh-test-image` | build the `xsh-test` image from `XSH_ROOT`'s `Dockerfile.test` with Docker Buildx unless it exists (`make fetch` and `xsh-test-pull` provide it too; `host-mirror` needs it and names these targets when it is missing) |
| `make check` | `xsht check` over the tree, plus XSH scripts without a `.xsh` name, found by their `#!/bin/xsh` shebang |
| `make lint` | `xsht lint` over the workspace configured in `xsht-config.ini` (report only; never `--fix`) |
| `make fetch` | pinned sources into `.cache/sources/sha256/` (`pm sources fetch`), XSH's crates, the `xsh-test` image, and the published build images |
| `make fetch-check` | contacts no host; names each seed input and pinned source that `make fetch` still has to get, and each lockfile that has to be stored before its crates have names, and fails when there is one. A stored source counts by its name, which is the SHA-256 it was checked against. The mirror's own crates are not covered |
| `make fetch-mirror` | fetch the mirror's locked crates into the shared Cargo registry using the local `xsh-test` image |
| `make mirror-crates` | the crate fetch of `make fetch-mirror` alone, without the seed inputs |
| `make xsh-test-pull` | pull the `xsh-test` image that `XSH_ROOT`'s `dev/images.lock` publishes and tag it as the image `make xsh-test-image` would build; refuses a lock whose digest is not `Dockerfile.test`'s |
| `make seed-smoke` | the seed in package-tools with `--network none`: offline plan plus a PM subset |
| `make mirror-build` | host `cargo build` for `mirror/`; needs a host Rust toolchain |
| `make update-checksums` | `pm repo update-checksums` for every recipe (networked) |
| `make store-gc` | remove store artifacts that neither the last world plan nor a profile plan names (between builds only) |
| `make verify` | the whole host proof from `make clean`, one step at a time, with logs and a timing table in `.out/verify/` |
| `make clean`, `make distclean` | see [derived state](#derived-state) |

Suites (including `test-pm-docker` and `test-pm-native`) are in [testing](TESTING.md), mirror targets in [mirror usage](../mirror/README.md)
and [mirror deployment](MIRROR-DEPLOYMENT.md), and `asterinas-*` targets in
[Asterinas](ASTERINAS.md).
