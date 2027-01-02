# Package Manager

`pm.xsh` is the typed Laputa package manager. It turns package recipes into a
deterministic `BuildPlan`, executes only that plan through immutable artifacts,
publishes verified snapshots, and composes runtime-only root generations.

Repository index rows mark metadata-only packages with `metapackage: true` and
empty `tarball` and `sha256` fields. Remote plans preserve that empty pair as a
metadata-only retrieval; import verifies the metadata kind and empty payload
inventory, then stages the same canonical marker used by local builds. Archive
rows require both payload fields, while the legacy non-metadata empty-pair form
continues to resolve to its historical archive path. Saved plans keep the same
empty-pair encoding for a metadata-only retrieval and reject a half-declared
archive pair.

## Package Contract

Recipes live at `packages/<package>/PKGBUILD.xsh` and export:

- `ver: Str`, optional `name: Str`, and optional positive `rel: Str`;
- optional `package_kind: "payload" | "meta"`;
- optional `architectures: List[Str]`, the targets (`aarch64`, `x86_64`) the
  package exists for;
- `deps`, `mkdeps_host`, and optional `mkdeps_target` and `runtime_only_deps`;
- `upstream_sources` and `filetree`;
- `build(dest: Path)` for payload packages.

An omitted `name` uses the recipe directory name, `rel` defaults to `"1"`,
and `package_kind` defaults to `"payload"`. Production recipe names must match
their directories. An upstream source without `architectures` uses `["all"]`;
a checksum without `arch` uses `"all"`. Explicit values remain authoritative.
`repo lint` reports declarations equal to these defaults without rewriting them.

`deps` and `mkdeps_*` are build inputs: each is installed into the build root
with its runtime closure, and its artifact key enters the dependent's key.
`deps` are also runtime dependencies. `runtime_only_deps` are packages a
runtime root needs but no build uses (the `xsh` runner of an XSH script,
`xinit` for a service module, a font named by default config): they are never
installed into a build root (the dependent's or, transitively, its
dependents'), never order a build, and never enter an artifact key, so
rebuilding one rebuilds none of its dependents. A package may appear in only
one of `deps`, `mkdeps_*`, and `runtime_only_deps`; one the build uses belongs
in `deps`. A build tool's own runtime needs stay `deps` when dependents run it
at build time (`flex` and `bison` need `m4`), except `xsh`, which the executor
seeds into every build root.

A recipe without `architectures` exists for every target. One that names a
subset (CPU microcode for one vendor's x86 parts, say) is left out of the
catalog for any other target, so `--all` never plans it there, a `--root` on
it finds no recipe, and a package that depends on it fails to load for that
target. A per-source `architectures` list only selects that source's inputs.

A package that compiles against the kernel's userspace API headers takes
`linux-headers` as a build dependency, never `linux`. `linux-headers` installs
those headers from the pinned kernel tarball without a compiler, through an
XSH port of the kernel's `headers_install`. The parity tests live in
`packages/linux-headers/tests/`. `linux` ships only the kernel image and
config, so a kernel config or Kbuild change rebuilds only the kernel, and no
runtime root pulls in the kernel through a library.

Payload recipes also carry `proof.xsh`. Metapackages declare no payload
`filetree`; they may contain dependencies only. `filetree` is the exact output
contract: each file or symlink is explicit, while a `tree` declaration covers
ordinary descendants. ELF outputs must be declared as `binary`.

A package may also carry `proof_deps.xsh`, exporting `proof_deps: List[Str]`.
These target-native packages and their `deps` closures enter only the proof
root. They order execution, but enter neither the package build root nor its
payload artifact key. They do not enter an installed generation unless a
runtime edge selects them. For example, `man-pages` declares `mandoc` here.

Recipe loading is quarantined in `pm/recipe.xsh`. The rest of PM receives only
typed `Package` values; runtime lifecycle hooks are not part of the package
contract.

Use `pm/target.xsh::recipe_target()` and `build_target()` for typed `Target`
values at recipe target boundaries. Match `Aarch64LinuxMusl` and
`X86_64LinuxMusl` explicitly; reject `TargetReserved`. `rust_triple(target)`,
`kernel_arch(target)`, and `lp64_musl_abi(target)` own the supported mappings.
Package proof entry points validate `Target` before inspecting payload files.
Recipe architecture declarations and serialized target names remain strings
validated at their loading boundaries.

Static Rust programs that link Laputa's musl use
`pm/rust.xsh::static_musl_flags(target, cc, libdir)`. This disables Rust's
bundled libc. For the ARM64 non-PIE link, Clang looks for `crtbeginT.o`
and `crtend.o`. The recipe gives Clang a private search directory with
those names pointing to the packaged compiler-rt pair. The x86_64
static PIE link already uses the installed names.

Recipe hooks (`build`, optional `prepare` and `prepare_sources`) take one `Path`
and return `Result[Unit]`. `pm/recipe_hooks.xsh` lists the accepted effect sets,
compared exactly. A missing optional hook is a no-op; a present hook with an
incompatible signature or effects is rejected before invocation.

`upstream_sources` selects `auto`, `archive`, `zip`, `cpio`, `file`,
`directory`, `cargo-vendor`, or `cargo-git-workspace` materialization (see [Sources](#sources)). A URL source pins a sha256 per architecture; a
`SKIP` checksum is accepted only for a relative repository-local source. Source
strings may name whole-word placeholders such as `VERSION` and `ARCH`
(`pm/util.xsh::expand_source` lists them); a word that merely contains one, such
as `PATCHES`, is left alone. Source preparation is part of
the package build identity. Repository directory staging and fingerprinting
share one input enumeration. Component `target`, `.work`, `work`, and `.git`
trees are excluded from both; test sockets and build products cannot enter a
package's prepared source tree. A `repository/` source is hashed after the same
expansion and only for the targets it selects, so `repository/.out/seed/ARCH`
keys each target's `xsh` by that target's seed alone. A recipe directory may
not hold a symlink that leaves it; shared PM code is imported through the
module path.

## Commands

The command list and options are the help text in `pm.xsh` (`pm --help`).
Targets are `aarch64-linux-musl` and `x86_64-linux-musl`. `pm.xsh` declares the
typed command tree; `pm/cli.xsh` owns domain validation and execution and does
not parse argv. Missing or malformed arguments exit 2 with usage. Domain
selection errors keep `PmError.Usage` and exit 3. Empty commands and groups
print help and exit 0.

`--without PACKAGE` (with `--all` only) plans every package whose build
closure contains no excluded package, and records that set as the plan's
roots; `--all --without cmake --without linux` is the `STOP=pre-cmake`
selection of `make build`. `repo plan` is the only resolution boundary. It is
offline by default. Set `XSH_PM_PACKAGE_CONFIG` for the [static package
catalog](#static-package-catalog) or `XSH_PM_REPO` for a legacy mirror such
as `http://127.0.0.1:3000` or a `file://` tree. The plan records the target, typed dependency graph, remote retrieval
identity, build/proof inputs, `BUILD_EPOCH`, action reasons, and sorted
artifact keys in an atomically written plan.

Without `--target`, `repo plan` and `sources fetch` use the host's arch; the
make targets and the profile CLI always pass the target for `ARCH` or the host
and run PM in package-tools on the host's native Docker platform.
`x86_64-linux-musl` is planned anywhere and built only on a native Linux x86_64
runner (`repo build` rejects it elsewhere before creating a store), with
target-specific source checksums, filetrees, remote index entries, and artifact
keys. Receipts carry one target and reject cross-target reuse of a key; root
preflight and composition reject mixed-target receipts.

`repo build` discovers the repository only by walking to a directory containing
both `pm.xsh` and `packages/`. It executes the saved plan with `pm/execute.xsh`;
artifact-store receipts are the sole resume state. `-j` changes scheduling only,
never a plan or artifact key.

`execute.BuildConfinement` is an execution-time profile, not a PM-wide default.
`execute.build_plan` and `execute.build_plan_node` accept one, and then they
require `-j` of one: every package build child starts through `linux.run_confined`
(Landlock ABI 6 plus `no_new_privs`) instead of in the executor process. The
profile's `read` roots bound what the child may read, list and execute, its
`write` roots what it may change, and `tcp` whether it may bind or connect. The
executor adds the build's work tree to both lists, its seeded build root to
`read`, and the running interpreter's directory to `read`. The interpreter is
the current executable when it is `xsh`, then `XSH_HOST`, then `/bin/xsh`, and
`process.which` last, so an ambient `PATH` cannot substitute it. An older or
disabled Landlock, or an unopenable declared root, fails the spawn before any
build child starts; no weaker profile is substituted. `policy.closed_build_confinement`
is the closed-build cohort's profile.

Set `XSH_PM_PACKAGE_OUTPUT` to [stage a static catalog](#static-package-catalog)
from completed plan nodes. Without static settings, `repo publish` selects
the completed plan nodes from verified receipts, uploads
immutable payload, metadata, and proof objects, then updates the index last.
Objects are named by key and the index row is the only mutable pointer (see
"Publication" below). It publishes to `XSH_PM_REPO`, under the plan target's
arch. `file://` trees and the loopback local mirror
(`http://127.0.0.1[:PORT]`, `http://localhost[:PORT]`) need no token and are
sent none; any other remote needs `LAPUTA_TOKEN` from the process environment.
PM does not store credentials.

`root compose` selects only typed runtime and runtime-only edges from the saved
plan and writes an immutable generation receipt. It never installs into a live
root. `root inspect` and `store verify` are read-only receipt checks.

`store extract` copies one manifest-declared file from the exact artifact a saved
BuildPlan names (`pm/generation_adapter.xsh::generation_adapter_copy_manifest_file`
checks the receipt, payload digest, and artifact metadata, then publishes by
atomic rename). `PATH` must be canonical and relative. Image builders use it for
kernel files absent from the runtime generation.

For a profile-owned overlay, `pm/generation.xsh::plan_profile` selects the
runtime closure and binds the overlay digest into its identity. The saved
generation plan must match the BuildPlan and overlay used for execution.

### Maintainer reports

`repo lint [--repo PATH]` loads recipes and reports redundant default
declarations. It changes no files. Recipes are executable modules, so loading
one is not inert data parsing.

`repo update-filetree PACKAGE --plan PLAN --store STORE [--repo PATH]` selects
the saved plan's target and exact immutable artifact. It verifies current recipe
inputs, receipt identity, object hashes, metadata, and the payload inventory,
including the required runtime artifact closure. The report shows removed and
added entries and a typed `filetree_aarch64` or `filetree_x86_64` replacement.
Review and apply that declaration yourself. The command never rewrites a
recipe. It requires a current recipe and a committed valid artifact; it cannot
recover output from a failed unpublished build or use a stale recipe plan.

`repo outdated PACKAGE --github-release OWNER/REPO [--repo PATH]` compares the
recipe version with the explicitly selected public GitHub repository's latest
stable release. For example, `repo outdated uv --github-release astral-sh/uv`
reports the current and upstream versions with the API source URL. Select the
upstream repository after reviewing the package's sources. PM does not infer
that mapping. Tags accept an optional `v` and dotted numeric components within
signed integer range. HTTP, network, JSON, draft, prerelease, and unsupported
version failures are errors. The command changes no recipe or source pin.

For build repositories that publish commit-tagged prereleases, the standalone
`xsh refresh-prereleases.xsh PACKAGE...` wrapper discovers the newest
`release-*` tag through the repository's public `releases.atom` feed and
proposes the pin edits. It reads the recipe through `pm.recipe`, expands the
pinned asset names through `pm.util`, takes per-architecture checksums from the
release `SHA256SUMS`, and bumps `rel`. It also rewrites the common XSH archive
tokens when the asset format changes (for example `.tar.gz` to `.tar.xz`). A
dry run prints a unified diff and writes nothing; `--apply` writes the recipe.
`--verify` stages the proposed recipe in a temporary catalog and checks the new
assets with `pm sources fetch`. A release missing a pinned asset, or publishing
two assets with the same stem, is an error rather than a guess. This tool is
not a `pm` subcommand and does not select the upstream repository for a package.

## Sources

URL sources are content-addressed. `pm sources fetch` (`make fetch`, with
`ARCH=x86_64` for the other target) downloads every pinned URL source of the
selected packages into `LAPUTA_SOURCE_CACHE` (default `.cache/sources`) as `sha256/<hash>`, at most four
at a time with retries, verifies each digest before the entry appears, skips
entries already present, and fails after reporting every dead URL and checksum
mismatch. With `--check` it contacts no host and names what the cache lacks
instead. The local mirror serves the same layout at `/sources/sha256/<hash>`.

A build resolves a URL source from that cache, else from
`${LAPUTA_MIRROR}/sources/sha256/<hash>` (verified, then added to the cache),
else it fails and names the missing source. Builds locate the cache through
`LAPUTA_SOURCE_CACHE` or `XSH_PM_REPOSITORY_ROOT`. Artifact keys hash the
recipe's source string and checksum, never where the bytes came from.
`repo checksum` and `repo update-checksums` read upstream directly to compute new
pins and add those bytes to the cache. `repo outdated` also contacts its
explicitly selected upstream release API.

`packages/upstream_pins.xsh` owns shared upstream pins. `linux`,
`linux-headers`, and `perf` use its kernel version and source record. `oxish`
and `oxish-client` install the server and the client of its ssh-build release.
Recipes that build Rust programs take the standard-library archive from
`rust-nightly`. Update those declarations once when changing a shared upstream
release.

A `cargo-vendor` source names a Cargo.lock (a pinned URL or a recipe file) and
a destination, `LOCK => vendor`. Its crates.io and owned registry `[[package]]`
records are a content-addressed crate set: each record's `checksum` is the
sha256 of its `.crate`, so the lockfile's own pin covers every
crate and the artifact key needs nothing more. `pm sources fetch` caches the
lockfile with the other URL sources, then reads it from the cache and fetches
each crates.io `.crate` from the mycrates archive and each owned registry crate
from `https://crates-blobs.17166969.xyz/blobs/{checksum}.crate` into the same
`sha256/<hash>` layout. The owned registry source must be exactly
`sparse+https://crates.17166969.xyz/current/registry/`. A
build resolves every crate like any URL source before staging anything, then
extracts each into `DEST/NAME-VERSION/` with the `.cargo-checksum.json`
cargo's directory sources need, so a recipe builds with `--offline --locked`
and `source.crates-io.replace-with` naming a directory source at `DEST`. Recipes
using the owned registry must also configure its registry URL and replace it
with the same directory source.
Records without `source` (workspace and path packages) are skipped. Other
sources are rejected unless a selected `cargo-git-workspace` source explicitly
pins the matching GitHub repository and full commit archive with a sha256.
The destination may not be the source root.

A `cargo-git-workspace` entry has the form
`https://github.com/OWNER/REPO/archive/FULL_COMMIT.tar.gz => DIRECTORY`.
It stages the verified workspace archive and writes Cargo directory-source
checksums and `DIRECTORY/.cargo-source.toml`. Pass that configuration to Cargo
with `--config`, alongside the crates.io directory-source configuration.
The original Git identity remains in Cargo.lock; builds stay offline and
locked. Undeclared revisions, archives without sha256, and sources selected
only for another architecture remain rejected. This path supports a root crate
or workspace archives whose packages live in child directories. For a root
crate, PM exposes direct path dependencies from `[dependencies]` as siblings
through relative symlinks. Their sources stay in the original tree so build
scripts can still reach vendored files relative to the crate.

## Catalog and graph

`pm/catalog.xsh` is the repository-wide typed catalog boundary. It rejects
duplicate package names and malformed recipes before resolution.
`pm/policy.xsh` holds the explicit bootstrap exceptions (the same seed rules
for both targets). `pm/graph.xsh` resolves runtime, runtime-only, build-host,
build-target, and proof edges without an implicit package-manager dependency.
`BuildPlan` records sorted topological levels and typed edge kinds. A plan
includes the runtime-only dependencies of its packages (roots compose them), but runtime-only and bootstrap edges order no build, so
a runtime-only edge may close a cycle. Plan format 4 (`laputa-build-plan-4`)
records `runtime-only` and `proof` node dependencies. Older plan formats are
rejected; resolve a new plan before building. A bootstrap edge names a build
input a seed substitutes, so it selects no package either: planning `musl` does not pull in
`zlib`, and through it `cmake`.
The Docker adapter (`system/docker.xsh`) and the native profile view share the
bootstrap tool source in `pm/policy.xsh`: `bootstrap_llvm_root` names the
seeded LLVM tree (`/usr/lib/llvm23`) and `bootstrap_llvm_wrappers` the wrappers
under `/usr/bin`. A package whose `llvm-toolchain` edge is a bootstrap seed gets
those installed wrappers last on its build `PATH` and the seeded compiler root
in `XSH_PM_BOOTSTRAP_LLVM_ROOT`, while the replacement `llvm-toolchain` package
is built. The payload strip step resolves `<bootstrap_llvm_root>/bin/llvm-strip`
directly rather than searching `PATH`, so every package with a binary output
uses the same explicit tool source. In the native profile view the installed
LLVM tree, wrappers and musl loader are mounted explicitly; the inner recipe and
proof views mount the tree and loader only when their composed root lacks them.

[Make task graphs](MAKE.md) covers the typed build helpers and scheduler.

## Identity, store, and snapshots

`pm/fingerprint.xsh` hashes canonical sorted input lines: recipe/package
inputs and proof input. The plan digest and artifact/proof keys therefore
exclude mtimes, absolute checkout paths, and `.git` state. A proof-only change
changes the proof identity without rebuilding the payload.

Checkout entries (recipe trees and `repository/` and directory sources) are
hashed and staged in git's mode model (`pm/util.xsh::checkout_mode`): 0755
for directories and executable files, 0644 for other files, and symlinks by
target alone. Mode bits beyond the executable bit, such as the umask's group
write or a setgid inherited from a parent directory, are host noise, so the
same checkout gets the same keys and payload modes on every host.

An artifact key (`pm/plan.xsh::artifact_key_for`) hashes the target, the
package id, the recipe input digest (recipe `.xsh` files, `files/` and `patches/` except `proof.xsh` and
`proof_deps.xsh`, source records and checksums, local files and directories the
recipe declares as sources, and `repository/` inputs), `pm/policy.xsh::BUILD_EPOCH`,
and the key of every direct `deps` and `mkdeps_*` dependency. Payload recipe
input digests also include a process-cached SHA-256 fingerprint of the payload
encoder: PM archives a fixed file, directory, and symlink with the same helper
and options used for payloads. A changed encoding changes every payload key.
The XSH archive encoder writes tar entries with owner 0, mtime 0 and symlink
mode `0777` on every host, so a macOS host plan computes the same keys as the
Linux package-tools build that produced the artifacts.
When a recipe module of the package imports `vmlib.c_build`, the digest also includes that
module's `BUILD_EPOCH`, so a Buildlib pin that raises the epoch rebuilds those packages and
their dependents, and a pin that keeps it reuses their artifacts.
Metapackages do not include the encoder fingerprint directly, but their keys change
when a build dependency key changes. Each dependency is
installed into the build root with its runtime closure, because recipes link
against libraries they declare only in `deps`; each dependency key covers that
dependency's own closure. Runtime-only dependency keys are excluded, and Store
receipts omit them (one artifact serves every plan that pairs it with any
runtime-only artifact). Proof dependency keys are also excluded from payload
identity and artifact dependency receipts. The proof input hashes both
`proof.xsh` and the optional `proof_deps.xsh` declaration, including its evaluated
dependency names. Build and reproof reject a changed selection after planning.
Already-proved immutable cached plans retain their attested closure without
reloading recipes. The proof key binds
the payload key, proof input, and each proof dependency artifact key; changing
a proof tool re-proves the payload without rebuilding it.

Executor identity (XSH runners, PM tree, C build module, and core applets) is provenance; the
payload encoding fingerprint is the exception in payload identity. Artifact
metadata records the executor (`executor`), and receipts record its digest
(`executor_sha256`). Artifact keys exclude both
values. A changed executor does not automatically invalidate cache entries.
Fingerprints cannot tell whether an executor change alters recipe meaning.

A change to the C build module that can alter payloads raises the module's own epoch in
Buildlib, whose tests refuse changed commands under an old epoch. If any other executor
change can alter payloads without changing recipe inputs,
bump `pm/policy.xsh::BUILD_EPOCH` before you resolve a new plan. The new epoch
changes every package artifact key. `repo build` rejects plans resolved at the
previous epoch. Keep the epoch unchanged for provenance-only changes and other
changes that cannot affect payloads. Compatible artifacts can then be reused.

`BUILD_EPOCH` is currently 2. This invalidates payloads from before installed
package metadata stopped serializing the recipe checkout `dir`. The installed
package database records package semantics without that absolute build path,
so relocating an otherwise identical checkout does not change those metadata
bytes. This is a metadata invariant, not proof of whole-payload reproducibility.

For a package-specific payload revision, bump that recipe's `rel`. Changed
fingerprinted recipe inputs also change artifact keys.

When a dependency is rebuilt, `repo plan` builds its dependents even if the
remote index already holds their tuple, and when the remote row's artifact key
differs from the local one it builds rather than reuses. A recipe tuple behind
the remote's is rejected, because publishing it would move the index back.

`pm/store.xsh` accepts only validated keys under `STORE/v2/`; older layouts
are never read. It locks a key, stages the payload, records the payload digest
computed once at staging plus metadata and proof hashes, writes the receipt
last, and atomically renames the final directory. Lookups trust those
commit-time hashes; `store verify` and `repo publish` re-hash every object.
Final artifacts are never overwritten. Remote rows without semantic artifact
identity remain decodable for tuple comparisons but require local rebuilding.
Their retrieval bytes carry no build-epoch claim, so legacy retrieval-only
identities are rejected in saved plans. `pm/repo.xsh` publishes only verified
plan receipts and updates a file or remote snapshot index last. An index row's
`deps` are the recipe's `deps`; `runtime_only_deps` lists the rest of its
runtime set (rows without the field declare none).

`repo build` composes each build and proof root by extracting every dependency
payload once, directly into the root, after a metadata-only ownership check
(`pm/root.xsh::trusted_preflight`). A proof root holds the payload's `deps`
and `proof_deps` packages, following their `deps` edges transitively.
Runtime-only edges are excluded: their targets may not be built yet when the
package is proved, so proofs cannot rely on their files. A native proof view
also gets an explicit `llvm-toolchain` proof toolchain and its runtime closure
when the plan built that artifact, so `readelf` and `cc` resolve without the
installed `/usr`; proofs that use those tools declare `llvm-toolchain` in
`proof_deps.xsh` so a single-package plan includes and orders it. A package
whose `llvm-toolchain` edge is a bootstrap seed does not need that declaration:
its native proof view mounts the installed bootstrap LLVM tree and musl loader
and puts the installed wrappers on `PATH` when the proof tool root lacks them,
so `musl` proves with `cc`, `ar` and `readelf` even when the plan builds no
`llvm-toolchain` package. Recipes see
the build root as both `LAPUTA_ROOT` and `XSH_PM_BUILD_ROOT`, with its `bin` and `usr/bin` first on
`PATH`, and `CC=cc` and `CXX=c++`, so tools that score every compiler they find
take the build root's.

Before a package's own proof runs, PM checks every ELF file it installs. Every
`DT_NEEDED` name must be provided by the package itself or by its runtime
closure. A provider must be a compatible shared ELF file reachable by the
requested filename in the consumer's RUNPATH or RPATH, or in musl's configured
system paths (defaulting to `/lib`, `/usr/local/lib`, and `/usr/lib`). The
runtime closure must include the owners of the target and every symlink used
to reach it, including symlinked directories. An alternate closure-owned path
may supply the same target when an unrelated package owns the first path's link.
The verifier supports little-endian ELF64 for x86_64 and aarch64. It requires
a bounded program header table and a nonempty dynamic segment contained in a
file-backed load segment; the musl loader remains the authority on full ELF
validity. `$ORIGIN` and `${ORIGIN}` refer to the consumer's directory. PM follows each
package executable's dependencies and their inherited search paths. A shared
object not reached by a package executable must resolve its dependencies using
its own paths and the system paths. Relative search paths are not accepted,
because their meaning depends on the process working directory. Names musl's loader resolves to itself, such as `libc.musl-x86_64.so.1`, need only musl. No
`DT_NEEDED` entry may be a path, which only a link against a SONAME-less
library by its build-time path produces.

### Publication

Package identity is the artifact key; `ver`-`rel` is for display and ordering.
Because keys exclude the executor, a new seed, a PM edit, or a rebuilt
dependency rebuilds a package under the same `ver`-`rel`. Remote objects are
therefore content-addressed (`pm/util.xsh::remote_binary_rel`,
`remote_metadata_rel`, `remote_proof_rel`):

```text
packages/<arch>/<name>/<name>-<ver>-<rel>-<artifact12>.tar.gz
metadata/<arch>/<name>/<name>-<ver>-<rel>-<artifact12>-<proof12>.json
proofs/<arch>/<name>/<name>-<ver>-<rel>-<artifact12>-<proof12>.json
```

`<artifact12>` and `<proof12>` are the first twelve hex digits of the artifact
and proof keys; the index row carries both in full. Metadata and proof also
name the proof key because a proof-only change re-proves the same payload.
Objects are uploaded with `If-None-Match: *`; the mirror applies this condition
atomically at storage admission for both direct and chunked uploads. An existing
object is accepted only when its bytes match, so a retried publication
completes. `<arch>` and the index row's `arch` come from the plan target.

`pm/repo.xsh::repo_merge_publication` treats the index row (one per arch and
name) as the only mutable pointer:

- an identical row is already published;
- a row whose `ver`-`rel` is behind the remote's is refused (`make publish`
  plans offline, so this is where it meets the remote);
- otherwise the row is replaced, which publishes a rebuild under the same
  `ver`-`rel` (a new key) or a newer release. Earlier objects stay published.

The same keys with different bytes (another store's non-reproducible payload)
fail at the object upload. Root composition and generations follow artifact
keys, not `ver`-`rel`: a rebuilt package yields a new generation digest and a
new system bundle key. Rows published before content-addressed names point at
legacy `<name>-<ver>-<rel>` objects; they stay readable, and republishing the
artifact moves the row to content-addressed names.

Network publishers read the working index and send its ETag in `If-Match` on
the index write. The mirror requires this condition and returns HTTP 412 if
the index changed; PM rereads and merges again, up to five attempts. File
repository publishers hold `.index.lock` across the read, merge and write.

### Static package catalog

To use a signed static catalog, point `XSH_PM_PACKAGE_CONFIG` at a trusted
local JSON file and set `XSH_PM_REPO_STATE_DIR` to an absolute directory
that persists across builds. Use the same settings for `repo plan` and
`repo build`. Leave `XSH_PM_REPO` and `XSH_PM_REPO_KEY_FILE` unset.

The config requires both arrays below. Replace the example prefixes and
the placeholder with your base64-encoded Ed25519 public root key. Include
the trailing slash on each prefix. Use HTTPS for remote origins. Loopback
HTTP is available for tests.

```json
{
  "origins": [{
    "heads": "https://packages.example.org/v3/heads/",
    "objects": "https://packages.example.org/v3/objects/"
  }],
  "roots": [{"algorithm": "ed25519", "key": "<base64 public key>"}]
}
```

Planning reads only the head and catalog. The plan records the compressed
catalog digest in `remote_index_sha256`. The `reuse-package` action requires
both immutable object paths and their digests. Older PM versions reject this
action. The existing `build` and `reuse-remote` actions are unchanged.
Packages absent from the catalog build locally. A conflicting row for the
same artifact key stops planning. Building rechecks the signed
catalog and the entire binding before importing objects. If the binding
changed, run `repo plan` again. The verified object cache lives under
`$XSH_PM_REPO_STATE_DIR/package-objects`. See
`tests/pm/pm_package_compose.xsh` for a complete loopback example.

For a Docker-backed `SystemProfile`, select the same config and a dedicated
persistent state directory explicitly. The directory must already exist as a
private, caller-owned direct child of
`${XDG_STATE_HOME:-$HOME/.local/state}/laputa/package-state/`, outside the
checkout and its build outputs. The `package-state` parent and the child must
both be caller-owned and have no group or other permission bits. For example,
create a `profile-builder` child there, then set `XSH_PM_PACKAGE_CONFIG` to
the absolute config file and `XSH_PM_REPO_STATE_DIR` to that child's absolute
path before running the
profile build. Keep that directory across clean builds: it contains accepted
head state as well as the package object cache. The Docker runner mounts only
the config file read-only and this one state directory writable, and passes
the settings to both planning and build commands. Do not combine static mode
with `LAPUTA_REPO_URL`, `XSH_PM_REPO`, or `XSH_PM_REPO_KEY_FILE`.

The config file is limited to 64 KiB; it and its parent must be owned by the
caller or root and must not be group- or world-writable. It contains public
roots and credential-free HTTPS or loopback HTTP origin prefixes, not credentials.
Origins must be reachable from the container. The build container runs as
root; files it creates in this dedicated state directory may be root-owned.
The runner does not recursively change ownership there; reserve the directory
for this Docker builder. Without
a static config or legacy URL, the profile container continues to run with
`--network none`.

The builder and the installed updater share the signed head verifier and
the HTTP transport in `pm/signed_head.xsh` and `pm/distribution.xsh`.
A PM seed needs only its usual PM and VM modules. The installed updater
ships these two PM modules alongside its lifecycle code.

A builder reads `/v3/heads/packages-<arch>` and the compressed catalog it
names. Catalogs use canonical PM targets such as `x86_64-linux-musl`.
The builder compares each row with the planned artifact, recipe, proof and
dependency keys before fetching any package data. It asks for each missing
object once at `/v3/objects/<sha256>` and verifies its size and digest before
staging it. A warm object cache can supply the entire import and composition.

To stage a static catalog, use an absolute output directory and a completed
plan. The command verifies the receipts already in the store.

```sh
XSH_PM_PACKAGE_OUTPUT="$PWD/registry" xsh pm.xsh -- repo publish plan.json --store "$PWD/store"
```

The command writes immutable objects under `v3/objects/` and prints a JSON
record containing `target`, the package count `packages` and a `catalog`
descriptor with `sha256` and `size`. The catalog covers only the packages
in this plan. Staging does not upload objects, sign a head or change the
current release. With no previous catalog, use a locally built plan and
leave `XSH_PM_PACKAGE_CONFIG` unset. To republish packages from a static
plan, keep the same configuration and state directory. PM authenticates the
current catalog again and rejects stale bindings. Leave existing objects
in the output directory so PM can verify and reuse them.

For a local publication rehearsal, pass the externally signed head bytes,
target, trusted roots and current time to `pm.package_publish.promote`
with the staged directory first and an independent secondary directory
second. The publisher locks both directories, verifies the signed catalog
and all objects, and copies missing objects. It retains the signed bytes in
both stores before replacing either head. It publishes the secondary head
and checks its bytes before replacing the primary. Retry an interrupted
publication with the same signed bytes. Conflicting histories stop the
operation. See `tests/pm/pm_package_promotion.xsh` for a recovery example.
This local operation uses no release secrets or cloud credentials.

The publisher indexes payloads by the digest of the uncompressed tar stream.
When a changed artifact key produces the same tar, the catalog can point at
the existing verified `tar.zst` object. The store still checks the local
receipt, metadata and proof for the selected artifact.

`package_remote_read` requires a caller-owned state directory. Protect and
retain `package-heads/packages-<arch>.json` there across cache cleanup and
mirror changes. Each architecture has one accepted head across all origins.
The client rechecks the head under a lock and persists acceptance before it
requests the catalog. A missing catalog therefore cannot authorize a return
to an older head. A damaged state file stops acquisition. Filesystem read
errors propagate to the caller.

For each command, PM tries the origin that supplied the accepted head first
for the catalog and package objects. This avoids repeating the primary's
connection retries for every object when a replica serves the head. The
remaining origins retain their configured order. Every object still has
to match its declared size and digest.

### Snapshot authentication

`index.json` stays the publishers' mutable working index, but production
clients never read it. `repo publish-snapshot --from DIR` publishes one
immutable object and the two mutable objects that point at it:

```text
indexes/<index-sha256>.json
snapshot.json
snapshot.sig
```

`indexes/<index-sha256>.json` is a copy of the exact signed index bytes, named
by their SHA-256. Clients fetch the snapshot pair, then only that digest-named
object, mirroring the consistent-snapshot filenames of TUF. Publishing a newer
`index.json` with `repo publish` therefore leaves signed clients on the prior
snapshot until the operator signs and publishes the next one; they no longer
fail closed for the whole signing ceremony.

`snapshot.json` is a versioned signed-release boundary
(`pm/repo_snapshot.xsh`) over the exact index bytes. It mirrors the
trust-release verification shape instead of inventing a cryptographic
protocol:

```text
laputa-repo-snapshot-v2
generation <canonical u64, strictly increasing>
issued-at <positive canonical unix seconds>
expires-at <unix seconds>
index-sha256 <hex of the exact published index.json bytes>
```

`snapshot.sig` is the raw 64-byte Ed25519 signature over those bytes.
Verification (`remote.load_verified_remote_index`) checks the signature
against the provisioned key set, `issued-at <= now < expires-at`, a positive
signed lifetime no longer than 90 days, the generation against the persisted accepted floor,
and the digest against the fetched index bytes. Any failure fails closed:
planning from a production repository without provisioned keys, or with a
bad snapshot, is an error, never a silent fallback to the unsigned index.

Compared with [TUF's role separation](https://theupdateframework.github.io/specification/latest/),
this boundary combines snapshot and target authorization in one offline-signed
index. It retains monotonic versions against rollback and expiry against freeze,
but does not provide TUF's delegated root updates, threshold compromise resistance,
or independently refreshed timestamps. A full TUF deployment would add role and
metadata management beyond this single-repository, out-of-band key ceremony.
The index must include exact metadata and payload digests, plus a proof digest
for any referenced proof. Missing digests and escaping paths are rejected before
acceptance; legacy indexes that discover metadata hashes from the remote cannot
be signed and admitted through this boundary. Rotation is a key-set file
of concatenated raw 32-byte public keys named by `XSH_PM_REPO_KEY_FILE`:
listing the current and next key opens a rotation window, removing a key
revokes it. Snapshots themselves never carry keys.

A first-boot document provisions the verification set through the trusted
state channel: up to four distinct `repo-key <base64 of 32 raw bytes>` lines
are written as the concatenated key file `/etc/laputa/repo-snapshot-keys` at
mode 0444, and the applied record keeps them. Point `XSH_PM_REPO_KEY_FILE` at
that file; PM does not guess a default. Re-applying a document with a different
set replaces the file, so opening a rotation window lists both keys and
revoking lists only the survivor. A document with no `repo-key` line leaves an
existing file alone. First-boot application cannot reach a running consumer's
accepted state, so it never resets the generation floor. If a trusted key is
compromised and has published an extreme valid generation, the replacement key
cannot advance the floor. The only supported recovery is an operator action:
verify the repository contents and the new key set out of band, stop every
consumer, delete the affected repository's accepted record at
`$XSH_PM_REPO_STATE_DIR/accepted/<sha256 of the repository string>.json`,
provision the replacement key file, and restart. That deletion discards rollback
protection for the repository and must be recorded as an incident action; there
is no automatic reset and no in-band recovery.

The key ceremony mirrors the trust-update ceremony: generate the pair
offline with an Ed25519 signing tool, install only the raw
32-byte public key on publishers and verifiers, compose `snapshot.json`
with `repo_snapshot.snapshot_metadata_text({generation, issued_at, expires_at, index_sha256})`
(generation = previous + 1, `issued-at` = publication time,
`expires-at` = publication time + at most 90 days), and sign the exact metadata bytes offline. Store the raw
64-byte Ed25519 signature in `snapshot.sig`. Losing the signing key means
re-provisioning keys out of band and re-issuing snapshots; there is no
in-band recovery. `repo publish-snapshot` pre-verifies the signature, the
digest against the live remote index, and the generation advance before
uploading, then uploads the immutable index copy, `snapshot.json` and
`snapshot.sig` in that order. The signature completes publication: a reader
between the last two uploads sees a metadata and signature that do not match
and fails closed for those seconds. Interrupted publication may be retried with
the identical signed metadata to restore a missing or stale signature. A
same-generation change to the signed metadata is refused. `repo publish` still writes objects first
and `index.json` last; the snapshot covers the index that publication
produced.

An existing v1 publication also fails closed at the publisher: `repo publish-snapshot`
will not overwrite it through a compatibility reader. Provision the first v2
metadata and signature out of band with trusted publisher tooling, keeping the
signature-last replacement order. Its generation must exceed the highest v1
generation verified with the provisioned signing keys. Preserve that generation
floor in client state when reprovisioning; do not reset rollback protection.

Expiry coordinates with the R2 time-bootstrap policy: verification takes
wall-clock `now`, refuses a clock behind the persisted signed publication-time
floor, and rejects future-issued, expired or over-long snapshots. The floor
is the greatest authenticated `issued-at` accepted so far, never an observation
of the local clock. A newer generation with an older publication timestamp
does not lower it. Persistence rechecks the verification clock against the
latest floor while holding the accepted-state lock.

Accepted state under `XSH_PM_REPO_STATE_DIR` contains `version: 2`, generation,
index digest and `time_floor`. Required fields are validated; unknown fields
are ignored. Version 1 metadata and legacy observed-clock state are rejected.
There is no automatic migration or reset: an operator must reprovision trusted
signed state while preserving the accepted generation. Every signed fetch requires this directory and
fails before returning packages if accepted-state persistence fails. Keep it
outside disposable caches and OS-generation rollback. A signed floor is rollback
evidence, not authenticated current time. Bootstrap requires a trustworthy RTC
or operator-set time; verification does not adjust the clock or weaken TLS.
Without trustworthy current time, expiry cannot prove freshness. Restoring both
the clock and durable state from an older VM snapshot is outside this guarantee.
`file://` trees and the loopback local mirror
stay explicit local workflows and bypass verification: possession of the
tree is the trust assumption there.

The laputa mirror serves and accepts `snapshot.json` and `snapshot.sig` verbatim
(see [mirror usage](../mirror/README.md)), so `repo publish-snapshot` and the
signed fetch run against the loopback and production mirrors, not only
`file://` trees.

Parser and size limits: snapshot metadata is LF-terminated UTF-8 of exactly
five lines at most 4 KiB; signatures are exactly 64 bytes; provisioned keys
are non-empty multiples of 32 bytes; fetched indexes stay bounded at
10 MiB. Oversize, malformed, or mismatched snapshot inputs fail closed.

When `XSH_PM_REPO_KEY_FILE` is set, `file://` and loopback repositories are
verified like production remotes, so a release staged or copied locally cannot
bypass the admission policy; without it they remain explicit unsigned local
workflows. Accepted state is written through a sibling temp file with file and
directory fsync, and persisting an older generation fails without touching
the stored record. A per-repository OS lock serializes accepted-state writers;
contention fails explicitly and process death releases the lock. Planning also
locks its index cache until the selected index digest and package coordinates
are captured, so concurrent planners cannot mix cache identities.

Linux x86_64/KVM `tests/system/repo_snapshot_guest.xsh` exercises the real
HTTP fetch boundary, rejects index tampering, and retains generation 2 across
reboot before rejecting generation 1 from the same URL. A second guest boots
the provisioned key set through four images: signing key A accepts generation
1; the A+B rotation window accepts generation 2 signed by B while A still
verifies generation 1; revoking A rejects A-signed generation 1 and recovers
delivery with generation 3 signed by B; a further reboot keeps the accepted
generation and the greatest authenticated publication time. This tests the
fetch API with provisioned fixture keys and time, not a production publisher or
guest CLI installation. `tests/pm/pm_repo_snapshot.xsh` additionally rejects
missing, negative, expired, and floor-behind verification clocks without
changing accepted state.

`xsh tests/integration/repo_snapshot_installed.xsh` builds a fixture-only
Graviola signer to sign fresh snapshots and runs the same fetch inside the
installed maintained image (the image's own `laputa-pm`, `guest/qemu-maintained-repo.xsh`
selected by the `LAPUTA_REPO_DRILL` kernel token). A real `laputa-mirror` serves
the repository on the host. The key set comes from a first-boot `repo-key` line
and the accepted state lives on the maintained state disk, so five boots cover:
accept generation 1, accept it again while a newer unsigned `index.json` is
already published, accept generation 2, reject a tampered `indexes/<sha256>.json`,
and reject a validly signed generation-1 pair after a reboot. Each outcome is
checked against the persisted accepted generation. It does not exercise a
`pm repo plan` invocation in the guest (the image carries no package catalog),
rotation in the guest, or real time sources.

The trust root is the first-boot-provisioned key set (at most four keys; rotation
and revocation by re-application). A package-seeded repository key and
TUF-style delegation or threshold signing are deliberately deferred. Reopen when
more than one independent signer must authorize a snapshot, or when installs
must proceed unattended without a first-boot document.

## Static C sysroot export

Laputa owns the target headers, startup objects and static libraries. A build
environment can consume them without installing PM, running a Laputa tool or
rebuilding the packages. The exporter reads an existing local mirror offline.
Supply the exact index SHA-256 from a trusted pin or verified PM snapshot.
Hashing an unknown mirror does not authenticate it.

```sh
make host-xsh
export XSH_MODULE_PATH="$PWD"
.out/host/x86_64/xsh sdk/export.xsh -- "$MIRROR" "$INDEX_SHA256" x86_64-linux-musl sdk.tar.gz > receipt.json
```

Use a new output path. The JSON receipt records the canonical target, archive
SHA-256, index SHA-256 and the two PM package rows. Pin the digest and target
outside the archive before use. The exporter checks each selected payload's
path, size and digest against the pinned index. It checks for required files,
including representative headers from both packages. It does not replay the
package proofs or qualify the compiler and ABI.

The gzip tar contains regular `usr/include/**/*.h` files from `musl` and
`linux-headers`, and only the following files from musl under `usr/lib`:
`libc.a`, `crt1.o`, `Scrt1.o`, `rcrt1.o`, `crti.o`, `crtn.o` and
`libclang_rt.builtins-ARCH.a`. Use explicit object and library paths.
The caller supplies the compiler and linker separately. There is no loader,
shared runtime, executable or host tool in the archive. See LAP-94 for
qualification blockers before replacing any bootstrap input.

## Root composition

`pm/root.xsh` preflights exact artifact inventories and ownership before it
mutates a generation root, so ownership conflicts are rejected before any
generation is written. `pm/generation.xsh` chooses direct runtime roots and the
runtime closure (runtime and runtime-only edges), then writes the deterministic
receipt Laputa uses to construct a disk image. Build tools do not enter the
closure unless a typed runtime edge requires them. Regular files and
directories keep permission bits through `0o7777`, including setuid helpers;
symlink metadata stays `0o777`.

Generation composition builds `usr/share/man/mandoc.db` after package extraction
and profile overlays, before atomic publication, when the selected runtime
closure contains `mandoc` and manual pages. It runs the selected root's
`makewhatis` with that root's musl loader and libraries. Linux Landlock ABI 6
or newer confines the child to retained directory capabilities. The child may
read and execute beneath the selected root, and may write only beneath its
retained `usr/share/man` directory. Replacing paths or ancestors cannot retarget
these authorities. Symlinks into outside trees cannot grant access. A missing
required tool or library, unavailable confinement, or an indexing failure aborts
publication. There is no unconfined fallback. The pinned Asterinas kernel does not implement the
required Landlock syscalls, so compositions that request a manual index fail
there. Compositions without selected mandoc or manual pages do not enter this
boundary. Package artifacts may
not own this generated path. Dependency build and proof roots do not generate
the database.

Root receipts use `laputa-root-2`. The `generated_entries` field records the
manual index path, kind, mode, and hash; the completed root digest binds those contents.
Generation verification checks the generated file against that receipt. Old
root receipts are rejected and require recomposition. This changes the root
receipt format; package artifact receipts and root plans retain their formats.

## Verification

PM behavior is covered by the modules under `tests/pm/`; `tests/pm/fixtures/`
holds staged inputs. Run the module for the contract you are changing, for
example `$XSHT test --jobs 1 tests/pm/pm_graph_contracts.xsh`. Suites and wider
runs are in [Testing](TESTING.md). In `pm/generation.xsh` the compiler can
infer private `pure` and `proc` parameter types, so those annotations are not
contracts. Keep the exported parameter annotations, private `proc` return
types, effect clauses, and `Map` or `.require()` locals: erasing them changes
the exported interface or fails the type check. Ordinary
Make targets build the local `XSH_ROOT` checkout. Independent
qualification uses the explicitly supplied frozen tool snapshot described in
[Testing](TESTING.md#use-the-fixed-xinit-tool-snapshot). There is no implicit
published runner pin.

## Recipe authoring

Package construction must not depend on `/bin/sh`, `/usr/bin/sh`, or `SHELL`,
including generated Ninja rules. Use XSH `cd` blocks, structured `run` argv,
direct tool entrypoints, or `#!/bin/xsh` wrappers. An upstream `configure` or
bootstrap script that needs a POSIX shell declares `epsh` in `mkdeps_host` and
invokes that declared shell. Inputs under `files/generated/` or package-local
`files/*.c` replace heavyweight generators; document their regeneration path
beside them.

A native profile build runs in a private view of the runner, the PM checkout
and the composed work roots, without the installed `/usr`. Recipe processes
get their tools from the package's composed build root; proof processes get
them from the package's declared proof root and the plan's explicit proof
toolchain root. Their `PATH` contains only those roots' `bin`, `usr/bin` and
seed core applets, then the bootstrap wrappers for a recipe whose
`llvm-toolchain` is a seed. It never contains the ambient `PATH`.

The `xsh` recipe exposes only the core applets declared in its `filetree`. Add
command links only when Laputa needs them. The profile launchers need `/usr/bin/su`.

## Filesystem authority limits

On 2026-11-16, five interleaved traced and untraced compositions used the
available x86_64 store and its plan with the 11 runtime roots listed in
[the font-stack measurement](FONT-STACK.md#final-composed-root). This store's
generation had 31 artifacts and 1,637 regular files; it is not the historical
1,630-file generation. On a Ryzen 9 9950X, Linux 7.2.9 and ext4, with warm
page cache, untraced wall median was 4.45 s (range 4.40–4.56) and user plus
system CPU was 3.26 s (3.25–3.27). With `strace -c -w -f -e
trace=fsync,fdatasync,syncfs`, wall was 5.63 s (5.58–5.80), CPU including
the tracer was 4.18 s (4.16–4.36), and 1,815 `fsync` calls totaled 1.177 s
(1.145–1.223), or 20.9% (20.2–21.4%) of traced wall. No `fdatasync` or
`syncfs` calls occurred. Tracing adds overhead to both totals and syscall
durations, so this is not a prediction of the benefit of removing sync. The
composition used already committed artifacts; it did not time `store.commit`.
Each run passed `perf-gate-ready` before and `perf-gate-ready -1` immediately
after. The disposable driver and raw output are `.work/tmp/perf/run.sh` and
`.work/tmp/perf/` respectively. The driver runs `/usr/bin/time -v` around
`xsh pm.xsh -- root compose PLAN --store STORE` with the 11 `--runtime-root`
arguments, alternating it with the traced command and the font measurements.
All compositions returned the same generation and root digests.

Store commit and generation composition (`store.commit`, `generation.compose`,
`root.compose_artifacts`) open their publication directory once as an
`FsRoot`: the Store's `v2/` layout, or the parent of the root or generation.
`generation.compose_beneath` accepts that root from the caller. The path-based
`compose` and `compose_artifacts` resolve their publication path exactly once,
at that open, before any other work; a swap before the open is the caller's
path and is not defended. Everything
after the open resolves beneath retained descriptors, so replacing the
publication path or an ancestor cannot redirect a write. This covers staging,
extraction, materialization, overlay application, receipts, synchronization,
publication and cleanup.

- **Staging and cleanup ownership:** each operation creates its own
  exclusive mode-0700 `.NAME.RANDOM.tmp` directory beneath the publication
  root. On failure it empties that directory through the directory's own
  descriptor and then unlinks the empty name. A non-empty replacement at that
  name fails the cleanup instead of being removed. A killed process leaves only
  its hidden staging directory. The next commit of the same Store key, or
  `store.gc`, reclaims Store staging. Nothing reclaims generation staging
  automatically.
- **Payload entries:** payloads extract with `FsRoot.extract` into a private
  sandbox under XSH's default policy, restated explicitly as `links:
  .Contained` and `special: .Refuse`. The archive cannot name parent or
  absolute paths, symlinks must stay inside the payload, hard links must target
  an earlier regular file of the same payload, and devices and FIFOs are
  refused. Every extracted file, symlink and empty directory must be declared
  in the artifact metadata. Declared symlinks must be relative and stay inside
  the root.
- **Materialization:** files are copied with `fs.root_install_file`, and
  symlinks and directories are created with rooted operations, all
  no-replace. A payload hard link becomes an independent copy, so a generation
  contains no hard links. Each entry is re-verified through the output root
  after it is created.
- **Catalog imports.** `package_fetch_stage` returns a `CatalogStage` bound to the
  target, plan node and the catalog's metadata and proof digests. The store
  checks the copied files against these values under the key lock before
  publishing the receipt. Reusing a key requires a matching receipt, including
  the executor, payload and dependency identities. A mismatch leaves an
  existing committed object in place and rejects the import.
- **Store inputs:** staged payload, metadata and proof files are opened
  beneath their own directory, so a staged symlink cannot pull in an outside
  file. The payload is hashed once, while it is copied; a copy whose digest
  differs from the staged digest fails the commit, so a writer that changes
  the staged payload after it was hashed cannot poison the key or leave a
  stale digest in a receipt. A commit holds the key's lock and reclaims staging left by an
  interrupted commit of the same key, but only real directories. Other keys'
  staging is left alone.
- **Publication and durability:** every staged regular file and directory is
  fsynced, children before parents. A `RENAME_NOREPLACE` rename then makes the
  tree visible, and the destination's parent is fsynced afterwards. The rename
  is the atomic-visibility point and the parent fsync is the durability point.
  An existing destination is never replaced, including a dangling symlink or a
  plain file.

The remaining limits are these:

- `fs.lock` is path-based.
- The manual-index child uses the existing Landlock profile. Standard streams
  remain usable, and file metadata and path resolution are outside that profile.
  The reads that decide whether indexing runs and the ELF dependency walk use
  the staging `FsRoot`; the walk inspects private copies of the files it read.
- Overlay sources are read through a root opened after the overlay was
  digested, and are not re-hashed.

Kill tests establish atomic visibility only. What survives a power cut or a
failed write is shown by the
[store fault drill](TESTING.md#lose-power-and-fail-writes-under-durable-state)
for artifacts, the accepted snapshot and the images and record of an installed
machine's generations, on ext4 and xfs. Two rules follow from it. A run that
finds an artifact already published flushes the store directory before it
reports the artifact as its own result, because the run that published it may
have been stopped before that flush. Activate, rollback and confirm flush the
activation record's directory before they build on what the record says, for
the same reason.

An installed machine's record cannot outlive the image it names. The image is
renamed into place before the record that admits it is written, and flushing
that record commits every earlier change of the filesystem's journal with it.
That holds for ext4 and xfs, the only filesystems a state partition or a store
is made on, and also when an update is stopped after the image's rename and
run again. A generation that `pm.generation` composes on a build host is not
named by any record: it is the input of a disk image, and composing onto an
existing name is refused.
