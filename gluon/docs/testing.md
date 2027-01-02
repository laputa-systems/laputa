# Testing

The differential harness resolves Meson and Ninja from `PATH` once and
checks their versions against [`tests/upstream/PINS`](../tests/upstream/PINS).
It rejects executables that match the gluon candidates, and any reference that
is not the upstream implementation: Meson must be the Python script, and Ninja
must list its `-t` subtools. That keeps an installed gluon release earlier on
`PATH` from serving as its own reference. It stops if the reference setup
reports `oxidized-meson`. Put the pinned upstream tools
first on `PATH` before running the corpus.

For successful Ninja fixtures, the harness compares file contents. After
each successful Meson or Ninja build, the second Ninja invocation must
exit successfully without executing an edge. `make test-ci` exercises
the file and idle checks with injected failures.
`tests/differential/edits.py REFERENCE CANDIDATE` edits an input while the
command that read it still runs, and compares which commands the next
builds run.
The harness also runs `tests/differential/depfiles.py REFERENCE CANDIDATE`,
which gives both Ninjas the same depfiles, with and without `deps = gcc`,
and compares warm builds, header edits and recorded paths. It also compares
random graphs whose depfiles name generated files.
`tests/differential/regeneration.py` edits each file of one project and
compares which edits rewrite `build.ninja` and when the build is idle again.
For linked binaries and archives compared by symbols, the harness reads
defined global symbols in portable `nm` format. Archive member headings
are ignored, and an extraction error fails the fixture.

The expected-fail ledger (`tests/differential/expected-fail`) lists
fixtures known to diverge, one per line with a one-line cause. The harness
fails on any unlisted mismatch and on any listed fixture that now passes.
The ledger is empty. Setup and build must exit zero on both sides unless
the fixture declares the expected status in `setup-exit` or `build-exit`.
Intentional failure fixtures cover a missing install script, a missing
Ninja input and an absent dyndep file after its producer completes.

A Ninja fixture can name a target in `prepare-target`. Both engines build
it before the default build so the fixture can exercise incremental state.
A fixture with `tool-args.txt` instead compares stdout, stderr, and exit
status for each space-separated `-t` invocation, without building.

`cargo test --locked -p meson --lib pkgconfig::tests -- --nocapture`
compares the in-process dependency metadata reader against host `pkgconf`; it
prints a skip if the oracle is absent. Runtime dependency lookup reads `.pc`
files directly and does not require a pkg-config executable. On macOS the
built-in search includes `/opt/homebrew/lib/pkgconfig`,
`/opt/homebrew/share/pkgconfig` and the directory Homebrew ships for this
macOS release; put keg-only directories in `PKG_CONFIG_PATH`. `PKG_CONFIG_LIBDIR` replaces the built-in directories.
The synthetic `pkg-config` package advertises compatibility version 0.29.2
when no `.pc` file exists; no external program is queried for its version.
Gluon preserves repeated `-Xlinker` pairs, unlike pkgconf 3.0.11, which can
orphan an argument. The extended-field oracle test checks `Requires.internal`
and `Cflags.shared`: pkgconf 3.0.11 includes internal libraries and shared
compiler flags, so the reader implements rather than skips these fields.

Meson fixtures with `requires-pkg-config` are reported as skipped when
their listed dependencies are unavailable. For a full run, provide zlib,
wayland-client, wayland-protocols and the Wayland scanner. The Alpine
3.24.2 run used `zlib-dev`, `wayland-dev` and `wayland-protocols`.
Check `.work/tmp/diff/results.log` for skips before recording full
coverage.

A Meson fixture with a `test-commands` file also runs its tests. Each line is
`EXIT TOOL ARGS...`, where `meson` stands for `meson test -C BUILD` and `ninja`
for `ninja -C BUILD`. Both sides must exit with that status and must agree on
which tests ran, their results, exit statuses, commands and output, which the
harness reads from `testlog.json`. For `--list` it compares what was printed.
Files in the fixture's `test-edit` directory replace the sources after the
build, so that the first command sees a stale binary.

A fixture with an `install-commands` file also runs `meson install`. Each line is
`EXIT ARGS...`. Each side installs its own build into a new `DESTDIR`. Both must
exit with that status and leave the same files, contents, modes and links.

Pass fixture names, such as `meson/test-results`, to `run.sh` to run only those.
On Debian and its derivatives the reference picks a multiarch `libdir`, so the
install fixtures differ there; use another system for a full run.

The macOS CI job builds both release binaries and runs
`bash tests/differential/run-macos.sh`. The script verifies the pinned
Meson wheel and upstream Ninja archive before using them. It accepts a
skip only for the two Wayland fixtures. For a local run, use Python 3.10
or newer and build the binaries with
`cargo build --release --locked -p gluon-meson -p gluon-ninja`.

Gates, narrowest first:

- `cargo test --workspace` — unit/integration suites for all crates.
- `tests/differential/run.sh` — the fixture corpus; exit 0 only with the
  ledger honored.
- `tests/install/run.sh` — focused install fixtures (versioned shared
  library, an executable linked against it, headers in a subdir, pkgconfig)
  installed with reference Meson and with gluon; installed trees and
  RPATH/RUNPATH must match, without rpath, with `install_rpath` and with a
  build-only `build_rpath`.
- Use the [release workflow](../.github/workflows/release.yml) build command
  to verify static Linux musl artifacts on either architecture.
  `tests/upstream/musl.sh` checks only x86-64 binary invocation.
- Rustybench harnesses in `crates/*/benches` measure parse and plan work.
  The CLI benchmark checks commands and artifacts, including paired libdrm
  builds. See [benchmarks](benchmarks.md) for its oracle, timing gates and
  anchor capture procedure.

## Consumer checks

- [`tests/consumers`](../tests/consumers/README.md) sets up, builds and installs 13 pinned
  projects with the reference tools and with gluon, and compares what they install. It runs on
  Linux, by hand.
- FFmpeg-build's `build_dav1d` builds and installs the locked archive through
  Meson and Ninja. Verify the installed library with a linked decoder check.
- Laputa's `packages/gluon/proof.xsh` covers shell-free setup, build and
  installation.
- Kache's `make cc-project-meson GLUON_BIN=<dir>` configures a C/C++ project
  with the candidate `meson` and builds it with the candidate `ninja`, using
  kache as a compiler launcher prefix in `CC`/`CXX`. Raw, cold, warm, edit,
  revert and relocated builds must produce byte-identical objects and the
  expected cache hits ([kache](https://github.com/joshuarli/kache),
  `scripts/cc-project-meson.py`).
- Build Play's pinned libplacebo and SPIRV-Cross against the candidate tools
  in an isolated checkout, then link the player crates against the dependency
  prefix. [Play's dependency build](https://github.com/joshuarli/play/blob/bae10f91b7003e208964eab030ba024d9b6c1a49/scripts/build-deps.sh)
