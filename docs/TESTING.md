# Testing

Set up the host tools as described in [development](DEVELOPMENT.md#xsh-tools).
The examples below use its `XSHT` environment variable.

```bash
make check         # xsht check over the tree, plus shebang-only XSH scripts
make lint          # the workspace configured in xsht-config.ini
$XSHT lint         # the full configured tree, including recipes and tests
make test-pm
make test-system   # tests/system, then tests/integration
make test-xinit
make test-linux    # the kernel recipe's Kbuild tests and linux-headers' headers_install tests
make test-xinfra   # xinfra's own suite; tests that need disposable hosts skip
make test-bench    # the benchmark driver's own tests; needs bash and jaq
make test          # every suite above
make test-root     # as root: the files with tests that an ordinary user skips
make test-ci       # make test from a bare Linux host, against the locked XSH
make test-components-integration # distribution suites and the canonical guest profile
```

Kbuild planner tests cover object-list replacement, nested `patsubst` and
`foreach` expansion, conditional defaults for defined empty flags, and
`cc-option`/`cc-disable-warning` calls, which are probed with the target
compiler when archive tasks are planned. Planning fails on any compile
argument that still contains `$(`. These fixtures do not qualify a complete kernel build.

`tests/pm/pm_directory_order.xsh` builds `baselayout` and a small C package twice, from copies that
a tmpfs lists in opposite orders, and requires the same build input, payload bytes and recorded
files. A recipe that writes down the order it was given must fail that comparison. `fs.walk` follows
the filesystem's order, so a recipe that puts a listing into its output has to sort it.

`xsht-config.ini` sets `module_path` to this checkout, so `xsht` resolves
`system.*`, `seed.*`, and PM imports, including `use` imports inside profiles
loaded through `module.load`. It excludes the fixture trees under
`tests/*/fixtures/` and `mirror/`. `make check` also checks the XSH programs
installed under other names (installer and profile boot hooks, baselayout's
`getent`), which xsht's `*.xsh` scan does not find; it finds them by their
`#!/bin/xsh` shebang.

Narrow before widening: `xsht check` on the changed modules, then the focused
suite (`$XSHT test tests/pm/pm_plan.xsh`), then the Docker builds, and QEMU
last. Run one suite at a time. `make test-pm-docker` runs the whole PM suite
inside package-tools with the seed, offline; `make test-pm-native` runs it
against `XSH_ROOT`'s debug build with coverage.

`tests/integration/cross_consumer.xsh` imports PM and the profile modules
together. Check and run it on its own to tell PM-owned diagnostics from
profile-owned ones:

```bash
$XSHT check tests/integration/cross_consumer.xsh
$XSHT test --jobs 1 tests/integration/cross_consumer.xsh
```

Component Cargo suites, Rust lints, protocol goldens, and component-only VM
harnesses belong in their upstream repositories. This repository verifies
checksum-pinned package sources, artifact constraints, supervisor policy,
and installed guest behavior. Land shared component changes upstream before
updating recipe pins.

`make test-ci` is the pull-request gate in `.github/workflows/ci.yml`. It needs
only git, make, Docker, curl, tar with xz, `rg` and `jaq` (the workflow installs
the owned `rg` and `jaq` from `.github/tools.lock.json`). The host tools are the
published XSH release `release-<XSH_COMMIT>`, where `infra/asterinas/inputs.lock`
names the commit: `ci/xsh-release` downloads the archive for the host and checks it
against `ci/xsh-release.sums`, the release's `SHA256SUMS`, then checks that the
installed `xsh` reports that commit. `make host-xsh`, the CI path filter and
`make test-ci` all run that script, so nothing compiles XSH and a clean download
takes about two seconds. The script also installs Buildlib's `vm.xsh`, `c_build.xsh` and `confined_task.xsh` into `vmlib/` from the
archive `ci/vm-module.lock` pins. `sh ci/xsh-release pin COMMIT` moves the pin: it rewrites
`XSH_COMMIT` and the sums together, and the tests read both. `make test-ci` also
checks out the pinned commit's source (`infra/asterinas/prepare-xsh.xsh`, a shallow
fetch of a few seconds) because two inputs exist only there: `core/`, whose
`tests/support` modules the DHCP fixtures import and no release ships, and the
`xsh-test` image that commit's `dev/images.lock` publishes, in which the mirror
builds. It then runs `make test` with `XSH_ROOT` set to that checkout. The workflow first lifts
Ubuntu's ban on unprivileged user namespaces, which some tests mount and route in, and
afterwards runs `make test-ci-root` with sudo for the tests that only root can run. A
file with a new test of that kind belongs in `ROOT_TESTS`.

The mirror is the one product still compiled, by `make ci-host-tools`, and only
when the digest recorded beside it in `.out/host/<arch>/laputa-mirror.inputs` differs:
its tracked files and the commands its build runs as `make -n` expands them, which
name the `xsh-test` image (the digest of `Dockerfile.test`) and the toolchain. So an
edit elsewhere in the Makefile or an XSH pin move that leaves the image alone does not
count. A current stamp skips the image pull and the cargo build. The workflow restores
the mirror with `actions/cache` under the key `make ci-pins` prints from the same
digest; a job must succeed for it to be saved, and each pull request saves its own
until it merges. Measured on hosted runners (2026-12-19, pull request 66): a run with
every cache cold takes about 4m45s (it was about 25 minutes), a warm run about 2m30s, a
change to the mirror's inputs about 4m, and a move of the XSH pin to the previous
release about 2m30s, because that image did not change. A change that only touches
documents no suite reads takes about 6 seconds.

`ci/changes.xsh` runs first and decides from the change whether any suite can
notice it. `ci/skipped-paths.txt` lists the only paths that do not run the tests:
work records and markdown that no suite opens (`work/`, `README.md`, `AGENTS.md`, `docs/*.md`
and the xinit documents). A path it does not list runs the tests, so a new kind of
file runs everything. A pull request is diffed against its merge base; a push to
master only against the commit it replaced, when that commit is the push's parent
and this workflow's push run on it passed. The job still runs and reports `test`
when it skips the tests. Add a line to the table only after checking that no suite
reads the file. The job runs the script on the XSH release `ci/xsh-release`
installs, before any other host tool exists.

The KVM, QEMU, Firecracker and profile proofs stay in their own targets.

## Experimental direct-kernel Firecracker path

The offline `trust_guest_power_cut_at_every_journal_fsync_recovers_forward` proof
runs under QEMU by default (`make test-trust-guest-qemu`) and under the
pinned Firecracker binary when `LAPUTA_VM_BACKEND=firecracker` is set
(`make test-firecracker-proof`). `make firecracker-fetch` downloads only the
binary pinned by `infra/asterinas/inputs.lock` into
`.out/asterinas-firecracker/bin/firecracker`; `make test-firecracker` also runs
the parent-death witness in `tests/system/firecracker_parent_death.xsh`. The
Firecracker driver is `system/firecracker.xsh`: it attaches no network device,
bounds the VM to the proof's 2 vCPU / 1024 MiB, and gives each boot a fresh
API socket, run directory, guest identity, and parent-death signal; the proof
supplies each phase its own writable disk copy. The guest assertions are
unchanged; under Firecracker the guest exits by reboot because this host kernel
has no working ACPI poweroff on Firecracker.

`LAPUTA_VM_BACKEND=firecracker-restore` (`make test-firecracker-restore`) runs the same
proof with every boot a restore. The test boots the proof's initramfs once to a readiness
barrier, where the guest has loaded its drivers but not `virtio_blk`, mounted nothing and
holds no per-run state, then snapshots it with a placeholder disk. Each guest launch is a
fresh Firecracker process that loads the snapshot, points the drive at that run's own
disk, resumes, and sends `RUN <mode> <seed>` on the serial console; `<seed>` is 32 host
random bytes. The guest mixes the seed into its random pool, writes a new `/etc/machine-id`
from it, and only then loads `virtio_blk` and mounts the disk. The snapshot files are mapped
privately and never written, and the guest has no network device: it asserts that `lo` is the
only interface. The guest runs no SSH server and has no NIC or vsock, so it has no host keys,
MAC or CID to refresh. `firecracker_restores_share_no_writable_state_or_identity` restores two
guests at once from one snapshot and checks that their machine-ids and random draws differ, that
each sees only its own token on its disk and in memory, that each raw disk holds only its own
token, and that the snapshot files, placeholder and base disk are byte-identical afterward.
`firecracker_restore_timing` is opt-in through `LAPUTA_FC_BENCH_OUT=FILE` (and
`LAPUTA_FC_BENCH_ROUNDS`, default 7): it interleaves cold boot, restore and restore with the
snapshot evicted from the page cache, and writes one JSON row per round with the phase times,
host load and PSS. Wait loops in this file poll every 25 ms.

### Firecracker pin and restore density (2026-12-21)

The pin is Firecracker v1.19.0 (`infra/asterinas/inputs.lock`), the official static x86_64 release. Its
archive matches the release's published `firecracker-v1.19.0-x86_64.tgz.sha256.txt` (`400ed333…`), and the
binary's SHA-256 (`2f356bb4…`) matches the `SHA256SUMS` inside that archive and the pin in Buildlib's
`benchmarks/vm-backends`, so the two repositories run one binary. v1.17.0 was the previous pin. On v1.19.0,
`make test-firecracker` and `make test-firecracker-restore` pass (the nine-guest proof restored takes 2.1 s) and
`make test-system` passes. The Asterinas path was checked as a pair: the immutable bundle
built on 2026-11-30 (Asterinas `f6e22684`, kernel SHA-256 `65b4f821…`) booted under both binaries,
5 rounds each in alternating order through `infra/asterinas/run-test-vm.xsh`; every round printed every
`check-guest-output.xsh` marker and powered off with status 0, in 10.4 to 11.2 s on v1.19.0 and 10.6 to 11.3 s
on v1.17.0. The rebuild at the new pin is recorded in the next section.

`firecracker_restore_density` (`make test-firecracker-density`) starts N guests back to back from one harness,
for N in `LAPUTA_FC_DENSITY_SIZES` (default 4, 8, 16, 32), in three arms interleaved per round: N cold boots to the
readiness barrier, N restores from one cached barrier snapshot, and N restores after evicting the snapshot from the
page cache. Each guest then runs the trust-journal preparation phase (`RUN prepare-hold`: mount its disk, apply
release B through the journaled store, print `PREPARE_OK`) and stays up so the harness can read its memory at the
peak. A guest is ready at `BARRIER_READY` (cold) or its first `PONG` (restored) and has finished its useful work
at `PREPARE_OK`, both timed from the start of that guest's own launch. The harness also records, per cell, the
makespan from the first launch to the last `PREPARE_OK`, the summed Pss, Rss, RssAnon, faults and CPU time of the
guests' Firecracker processes, the leaf cgroup's `memory.stat`, `io.stat` and `cpu.stat`, `/proc/vmstat`,
`load1` and `MemAvailable`, and the time from the first SIGKILL until every process is gone. It waits while
`MemAvailable` is under 25% of RAM and skips the first size whose memory, extrapolated from the previous size's
first cold cell, exceeds 90% of the leaf's `memory.max`.

Guests have 2 vCPUs and 160 MiB, the smallest size that boots this initramfs (35 MiB cpio) and finishes the
phase: at 128 MiB the guest kernel runs out of memory in init, and at 144 and 152 MiB it cannot exec `/init`
(error -14). The proof's own guests keep 1024 MiB.
The runs below are 2 runs of 7 rounds each (14 per cell) on the Threadripper host, inside a 12 GiB `bench` leaf the
launcher granted on the first request, while the host was shared (load1 2.1 to 20, `MemAvailable` never under 45 GiB).
Every cell completed, so admission did not stop N: 32 is the largest size run, with a peak leaf `memory.current` of
7.3 GiB for cold boots and 2.6 GiB for restores. Only ratios within a cell are meaningful on this host. Times are ms,
memory is MiB, and the percentiles cover all guests of all rounds.

| N | arm | ready p50 / p95 | done p50 / p95 | makespan | Pss | RssAnon | CPU s | read from storage | teardown |
|---|---|---|---|---|---|---|---|---|---|
| 4 | cold | 686 / 725 | 704 / 746 | 793 | 638 | 636 | 3.2 | 0.0 | 1.2 |
| 4 | restore | 35 / 42 | 74 / 85 | 120 | 70 | 28 | 0.21 | 0.4 | 1.3 |
| 4 | restore, evicted | 44 / 79 | 108 / 144 | 136 | 72 | 33 | 0.26 | 64.6 | 1.3 |
| 8 | cold | 712 / 767 | 732 / 789 | 945 | 1276 | 1273 | 6.7 | 0.0 | 2.4 |
| 8 | restore | 37 / 42 | 78 / 96 | 196 | 103 | 61 | 0.43 | 0.3 | 2.4 |
| 8 | restore, evicted | 39 / 77 | 87 / 157 | 202 | 106 | 64 | 0.47 | 66.0 | 2.5 |
| 16 | cold | 771 / 808 | 793 / 832 | 1306 | 2547 | 2544 | 14.6 | 0.0 | 87 |
| 16 | restore | 39 / 43 | 83 / 104 | 365 | 164 | 123 | 0.90 | 0.1 | 56 |
| 16 | restore, evicted | 40 / 81 | 88 / 157 | 377 | 165 | 123 | 0.96 | 66.3 | 32 |
| 32 | cold | 920 / 1308 | 966 / 1550 | 2451 | 5087 | 5084 | 34.2 | 3.5 | 111 |
| 32 | restore | 42 / 68 | 90 / 157 | 738 | 290 | 247 | 2.0 | 0.3 | 56 |
| 32 | restore, evicted | 58 / 962 | 151 / 1926 | 767 | 312 | 268 | 2.4 | 67.9 | 59 |

- A restored guest finishes the phase in about 75 to 90 ms at every N, against 700 to 970 ms cold, and 32 restored
  guests hold 290 MiB of Pss (9 MiB each, most of it the shared snapshot file pages) against 5087 MiB for 32 cold
  guests, which touch all of their RAM. Restores use about 6% of the cold boots' CPU (7% to 8% when evicted).
- The restore makespan grows with N because one harness launches guests in sequence, about 22 ms each (`launch_total_ms`);
  a parallel launcher would shorten it. The cold makespan includes the same launch loop.
- With the snapshot cached, a cell reads at most 0.4 MiB from storage and grows the page cache by under 1 MiB.
  Evicting it makes each cell read 64 to 68 MiB of the 160 MiB memory file (130 to 280 major faults, regardless of N)
  and caches the same amount; the evicted tail at N = 32 (p95 1.9 s) is the storage queue.
  `file` growth in the cold N = 32 cells is negative because the leaf reclaimed older cache.
- Restored guests take 11 000 (N = 4) to 89 000 (N = 32) minor faults from the private file mapping, about 2 800 per
  guest, and no major fault while cached. Cold boots take 160 thousand (N = 4) to 1.3 million (N = 32), and the figure
  depends on whether the host can back guest RAM with transparent huge pages (`always` here): the first run of the
  series got them at N = 4 and 8 (1.5 and 3 thousand faults) and cold boot was 516 ms against about 700 ms without
  them. Restore was within 10 ms in both regimes.
- Per-run medians of v1.17.0 and v1.19.0, alternating 17, 19, 17, 19, agree within the spread of the runs
  (restored N = 32 done p50 91 and 92 against 88 and 90 ms, Pss 249 against 247 MiB). The evicted N = 32 tail
  is the one cell that moved: p95 446 to 450 ms on v1.17.0 and 451 to 2165 ms on v1.19.0, a storage-queue spike
  from other tenants that the cached arms do not see.

```sh
make firecracker-fetch
mkdir -p .work/tmp
agent-admit --class bench --name fc-density --memory-max 12G -- \
  env TMPDIR="$PWD/.work/tmp" LAPUTA_FC_DENSITY_OUT="$PWD/.work/tmp/density.jsonl" LAPUTA_FC_DENSITY_ROUNDS=7 \
  make test-firecracker-density
jaq -s -c -f tests/system/firecracker-density-summary.jq .work/tmp/density.jsonl
```

`LAPUTA_FC_GUEST_MIB` (default 160) sets the guest RAM; run `agent-admit` again on exit 75 until the leaf is granted. The
Asterinas pair is `infra/asterinas/run-test-vm.xsh FIRECRACKER CONFIG CONSOLE FCLOG "" 300` over a copy of the bundle's
root image, once per binary.

### Asterinas bundle rebuilt at the v1.19.0 pin (2026-12-21)

`make asterinas-fetch` and `make asterinas-build` ran in a 12 GiB `bench` leaf at that day's `inputs.lock`
(Asterinas `2c23992d`, XSH `50bcdcc5`, dev image `0.19.0-20261119`, Firecracker v1.19.0) and built bundle
`a76b26a0…` with kernel SHA-256 `37326815…`. The build needed no Asterinas source change. On that bundle,
`make test-system`, `make asterinas-test` (every `check-guest-output.xsh` marker, power-off
status 0), `make test-firecracker` and `make test-firecracker-restore` pass. Five more boots through
`infra/asterinas/run-test-vm.xsh` each printed every marker and powered off with status 0 in 10, 11, 10, 10 and 10 s
(load1 2.3 to 4.1, `MemAvailable` never under 45 GiB), the same range as the previous bundle's 10.4 to 11.2 s.

### Persistent barrier snapshots (2026-12-21)

By default each test builds its barrier snapshot (boot to `BARRIER_READY`, pause, write the 1 GiB memory file) and
discards it, so one `make test-firecracker-restore` builds it twice. With `LAPUTA_FC_BARRIER_STORE=DIR` the snapshot
is kept in `DIR` and the next test or invocation restores from it. This is a harness experiment with no service:
`system/firecracker_barrier.xsh` is the store, and `ensure_barrier` in `tests/system/trust_guest.xsh` is its one
caller. Without the variable the same code runs on a store private to the test, so the default path still builds,
publishes and restores once per test.

- **Key.** `DIR/<key>/` holds `state`, `memory` and `inputs.txt`. The key is the SHA-256 of `inputs.txt`, which
  names the Firecracker binary digest, the kernel and initramfs digests, guest RAM, the host CPU (vendor, family,
  model, stepping, microcode, model name and a digest of the feature flags), the host kernel release, a digest of the
  KVM module parameters (`/sys/module/kvm*/parameters`), and the harness revision (a digest of
  `system/firecracker.xsh` and `tests/system/trust_guest.xsh`, so any edit to either rebuilds once). The vCPU
  count, drive size and boot arguments are constants in those two files, so the harness digest covers them. No CPU
  template is configured: `start_vm` sends none, so the guest sees the host CPU, which the key already names. A lookup that
  finds no entry, an `inputs.txt` that differs, or a `memory` file of the wrong size is a miss and never a restore.
  The initramfs digest is usable as a key because `build_initramfs` is now reproducible: sorted entries, one
  modification time, renumbered inodes. Two cuts of the same staging give identical bytes, which the end-to-end test
  checks.
- **Shared and read-only.** An entry is published by renaming a fully written staging directory, so a reader
  sees all of it or none. Its files are mode 0444. The snapshot's drive is a placeholder named by a path relative to the
  Firecracker process's directory; each restore creates a sparse one of its disk's size there, so the snapshot records
  no directory of the run that made it and every run still gets its own identity seed and disk, as before.
- **Retention and protection.** `LAPUTA_FC_BARRIER_KEEP` (default 2, at least 1) keeps that many keys by last use (the
  entry's modification time, which each hit sets), pruned after each publish. The one coordination is a `flock` per key,
  `DIR/.locks/KEY`: a run holds it shared from its lookup until its scope ends, and a pruner removes an entry only
  after taking it exclusive without waiting, so a busy entry is skipped and the kernel drops a dead process's lock.
  Firecracker maps the memory file privately, so removing an entry a run has already opened harms nothing; the lock
  only keeps pruning away from entries that are still starting. A path that another process removed first is a miss or
  already done, never an error. Staging directories a crashed builder left are swept by a prune once an hour old.
- **Two builders of one key** each stage and the first rename wins; the other discards its stage and adopts the winner's
  entry.
- **A bad hit does not stick.** When a restore from the store fails, the harness evicts that entry, so the next run
  builds a new one and this run reports the restore error. An entry whose files do not match its record is evicted
  by the lookup that finds it. To reset a store by hand, remove it while no suite runs:
  `rm -rf "$LAPUTA_FC_BARRIER_STORE"`.
- **Durability.** A store named by `LAPUTA_FC_BARRIER_STORE` fsyncs an entry before the rename; the default store of one
  test is discarded with it and does not.

```sh
make test-firecracker-persistent    # in a leaf of at least 6G: unit tests, reuse, invalidation, two concurrent suites
agent-admit --class bench --name fc-persist --memory-max 6G -- \
  env TMPDIR="$PWD/.work/tmp" LAPUTA_FC_BARRIER_STORE="$PWD/.work/tmp/fc-barriers" make test-firecracker-restore
git archive REV | tar -x -C .work/tmp/base-checkout   # optional third arm: the suite before the store existed
agent-admit --class bench --name fc-persist-bench --memory-max 6G -- \
  env TMPDIR="$PWD/.work/tmp" LAPUTA_FC_PERSIST_OUT="$PWD/.work/tmp/persist.jsonl" LAPUTA_FC_PERSIST_ROUNDS=6 \
  LAPUTA_FC_PERSIST_INVOCATIONS=5 LAPUTA_FC_PERSIST_BASE="$PWD/.work/tmp/base-checkout" make bench-firecracker-persistent
```

**Proof.** `tests/system/firecracker_barrier.xsh` (19 tests, no KVM) has one test per input class: a changed Firecracker
binary, kernel, initramfs, guest RAM, harness revision, host CPU, host kernel or KVM module parameters gives another
key, offers nothing from the stored entry, creates nothing and leaves the stored files byte-identical. It also covers
read-only publication, the loser of a publish race adopting the winner's entry, retention by last use, a held entry
surviving a prune until it is released, a damaged or half-removed entry being a miss and not an error, eviction, and
the staging sweep. `barrier_concurrent_publishers_all_succeed_under_a_tight_bound` runs 8 processes that each publish
40 keys (every fourth shared) into one store at keep 1: all succeed, where the previous protocol failed 5 of 8. Making
removal fail on a missing path makes it fail. `firecracker_persistent_barrier_is_reused_until_an_input_changes`
repeats the reuse and the two input changes that can really change here (guest RAM, initramfs) on real guests,
restoring one from the stored snapshot, then overwrites the stored state, shows the restore fail and the entry evicted,
and builds it again. `tests/system/firecracker_persistent.sh` starts two suites at once on an empty store: both pass,
exactly one entry is published and no staging directory or extra lock file is left; a third suite reuses it and every
file is unchanged.

**Measurement.** `bench/firecracker_persistent.xsh` runs the restore suite (`make test-firecracker-restore`: the
nine-guest proof and the two-guest isolation proof) as invocations 1 to 5, in 6 rounds that each start from an empty store,
interleaving the persistent arm, the per-invocation arm and a third arm run from a checkout of the revision before this
change (#84, `9af032ee`). Each sample records wall time, the CPU and block I/O of the run's cgroup, `load1` and
`MemAvailable` (never under 46 GiB) and the store's disk use. Load1 was 2.7 to 6.0 (up to 14.8 in the second set). Only
within-pair ratios are meaningful on this shared host; times are ms, medians of 6.

| invocation | persistent wall | per-invocation wall | wall ratio (range) | CPU ratio | MiB written, persistent / per-invocation |
|---|---|---|---|---|---|
| 1 (a miss, then a hit) | 3338 | 4498 | 0.77 (0.33 to 0.80) | 0.79 | 1025 / 2064 |
| 2 | 2427 | 4233 | 0.56 (0.21 to 0.59) | 0.56 | 1 / 2049 |
| 3 | 2362 | 4166 | 0.57 (0.53 to 0.61) | 0.57 | 1 / 2049 |
| 4 | 2410 | 4177 | 0.58 (0.55 to 0.60) | 0.59 | 1 / 2049 |
| 5 | 2406 | 4226 | 0.57 (0.22 to 0.60) | 0.56 | 1 / 2049 |

Invocation 1 is from a second set of 6 rounds taken after the publish gained its fsyncs, and invocations 2 to 5 from the
first set, whose hits do not touch that code; the first set's invocation 1 read 0.54 wall and 0.74 CPU. Over invocations
1 to 5 the persistent arm took 12.9 s against 21.3 s of wall time and 11.9 s against 19.7 s of CPU, 39% less of each. A
hit costs 27 ms (the digests, the key and the checks) against 860 ms to build, twice per suite. The default path
did not slow down: per-invocation against the #84 checkout is 0.95 to 0.98 of its wall time and 0.95 to 0.99 of its CPU
by invocation index.

After the single-flock rewrite, a paired re-run (4 rounds, 5 invocations, `load1` median 5.0, no third arm) gave wall ratios
of 0.79, 0.59, 0.52, 0.52 and 0.54 for invocations 1 to 5 and CPU ratios of 0.79, 0.58, 0.49, 0.51 and 0.54, so invocations 2
to 5 took 49% of the per-invocation arm's wall time in total. Its per-invocation arm no longer fsyncs.

**Disk.** An entry is 1 GiB: `memory` is dense (1024 MiB of data) and `state` is 34 KiB. The default keeps 2 keys, so at
most 2 GiB, plus a 1 GiB staging directory while one is built. The per-invocation arm writes 2 GiB per suite and
deletes it with the test.

**Recommendation.** Adopt it as the opt-in for repeated local runs of the restore suite, and leave the default and CI
unchanged: the gain is about 40% of suite wall time and CPU, well over the 10% bar, and the safety cost is a module of
372 lines, 243 lines of its tests plus a 46-line publisher fixture and one lock per key, with no service. It does nothing on a cold runner, and a store holds snapshots for one CPU
model, kernel and harness revision at a time. Limits: a hit is checked by its record and file sizes, not by a digest
of the 1 GiB memory file (about 2 s); the store must be on a local filesystem; and entries are not shared between hosts.

`make test-components-integration` runs `make test` and the canonical Ghostty
profile. The profile needs the infrastructure described in [QEMU](QEMU.md)
and [Tinyland](TINYLAND.md). This distribution integration gate is separate
from `make verify`.

Use `cargo -j 4` for Rust checks. `make mirror-test` checks the mirror and its
POSIX deployment scripts; on Linux it runs Cargo offline in `xsh-test`.
`make verify` is the full host proof from a clean build, with logs and a timing
table under `.out/verify/`; reserve it for an explicit full verification run.

The aarch64 world builds, and its maintained profile and offline clock proofs
pass under HVF on macOS. `make installer-qemu-test ARCH=aarch64` passes there too
(2026-12-22, M5 Max, QEMU 11.1.4): it installs the composed generation, checks the
grown root and a 24 GiB grow with the packaged `e2fsck` and `resize2fs`, which macOS
runs in package-tools, and boots the installed disk to the profile's ready marker.
`qemu-maintained` is the aarch64
profile proof target; the Ghostty graph has no recorded run there. On
2026-11-30 the same host built the aarch64 seed and ran `make build PKGS=musl`;
the packaged regcomp, GB18030, floatscan and resolver regressions and the
guard-page floatscan reference passed. The zlib, libpng, freetype and mandoc
proofs and the zlib-rs differential gate also pass there. See [QEMU](QEMU.md).

The standalone Linux x86_64 Docker authority check uses a local image with
an existing `/bin` and `/usr/lib/xsh/core`, plus a native static XSH seed
directory containing `xsh`, `xshi`, `xsht`, and `core/`:

```bash
TMPDIR="$PWD/.work/tmp" "$XSH_HOST" tests/docker/profile_network.xsh -- xsh-test:latest "$PWD/.out/seed/x86_64"
```

Create `.work/tmp` before running the check. The image is an explicit trusted
test substrate; the check does not fetch or build package-tools. A bridged
control must accept a UDP route lookup without sending packets. The profile
adapter must reject the same lookup with `ENETUNREACH` under `--network none`.
The check also verifies that host poison variables stay outside the container,
host sentinels survive, the checkout mount rejects writes, and `/output` remains
writable. It does not qualify C, Rust, or XSH package builds or a per-package
input closure. The default native suites do not require Docker for this check.

The clock-service privilege boundary can be checked without changing the host
clock. This uses a fake daemon in a disposable Docker container and requires
Docker to grant `CAP_SYS_TIME`:

```bash
bash tests/docker/ntpd_privileges.sh laputa-package-tools:TAG "$PWD/.out/seed/x86_64"
```

It checks the launched identity and capability sets and refuses a conflicting
UID before changing the runtime directory. It does not qualify clock steering.

### Run the desktop sound proof

`xsh tests/integration/audio_guest.xsh` needs the built `qemu-tinyland-audio` image and KVM.
[Desktop sound](AUDIO.md#proof) says what it covers.

### Run the DHCP lifecycle proof

`xsh tests/integration/dhcp_lifecycle.xsh` needs the built `qemu-maintained` image, KVM
and the host's iproute2 `ip`, which every tap drill uses to make its tap inside the namespace.
Run it, and the other drills named `dhcp_lifecycle`, `ssh_network_recovery`, `dhcp6_lease`,
`dhcp_host_route`, `backup_recovery`, `backup_schedule`, `timers_guest` and `maintained_ntp_offline`, from the checkout root with
`XSH_MODULE_PATH="$PWD:$PWD/.out/seed/x86_64/core"`. It owns one unprivileged user and network namespace, a tap, a scripted DHCPv4/DNS
server, and a virtio-serial control agent installed only on the disposable state disk, so
lease expiry and link loss never cut the control channel. Pass `--xsh` and `--core` for
the seed that built the image. It walks renewal, rebind, NAK, expiry, restart, link loss,
NIC reappearance, and pause/resume, then boots offline.

### Run the SSH network-recovery proof

`xsh tests/integration/ssh_network_recovery.xsh` needs the same built image and
KVM, a seed `xsh` with the native SSH client, and `oxish-keygen` (pass
`--oxish-keygen`, or let it extract one from `--artifact-store`). It owns one
unprivileged user and network namespace, one tap, and a scripted DHCPv4 server
that declares `192.0.2.100/24` on the tap address `192.0.2.1`; the virtio-serial
control agent is installed only on the disposable state disk. Unlike the DHCP
lifecycle proof, administration travels over the network under test: XSH's
native SSH client connects to the declared address inside the namespace with
the OxiSH host key provisioned on the state disk. After link loss, lease
expiry and re-acquisition, a supervised `dhcp-eth0` restart, and NIC
reappearance on a new ifindex, the test requires a fresh verified connection to
recover on the declared address and reads `xinit status dhcp-eth0` over it.

The same run asserts the maintained profile's IPv6 policy on a network with no
IPv6 router. laputa-net-ipv6's `/usr/lib/sysctl.d/30-ipv6-autoconf.conf`,
applied after laputa-net's IPv6-off `20-ipv6.conf`, turns IPv6 on with router
advertisements and SLAAC, also for the re-enumerated interface;
the control agent observes no global IPv6 address and no IPv6 default route,
and `ra-eth0`'s status over SSH reports `ipv6=waiting policy=installed
sysctl=disable_ipv6:0,forwarding:0,accept_ra:1,autoconf:1,accept_ra_mtu:1
slaac=0 ... routes=0 ... enumerated=1`. Any other state is a failure.

### Run the IPv6 SLAAC proof

`xsh tests/integration/ipv6_slaac.xsh` needs the same built image, KVM and the
host's iproute2 `ip`. Run it from the checkout root with
`XSH_MODULE_PATH="$PWD:$PWD/.out/seed/x86_64/core"`. It owns
one unprivileged user and network namespace, one tap with no DHCPv4 server, and
a scripted IPv6 router and resolver (`tests/integration/fixtures/ipv6-router.xsh`)
that advertises `2001:db8:6::/64`, MTU 1460, RDNSS and DNSSL every second and
answers AAAA queries. Through the same control agent as the DHCP drills it
requires, in order: the SLAAC address, the advertised default route and IPv6
MTU, the advertised resolver and search name in `/etc/resolv.conf` and
`ipv6=autoconfigured` from `ra-eth0`; a name resolved over IPv6 through the
advertised resolver; IPv4 left unconfigured with `dhcp-eth0` running and
armed; TCP 22 admitted and TCP 2222 dropped by the IPv6 firewall; resolver
renumbering (lifetime zero withdraws); router withdrawal and return; resolver
expiry; and `xinit stop ra-eth0`, after which the advertised resolver is gone
from `/etc/resolv.conf` before anything restarts the listener, then
`xinit start ra-eth0`, after which a new listener relearns it.
It prints `PASS ipv6 slaac` on success.

### Run the DHCPv6 lease proof

`xsh tests/integration/dhcp6_lease.xsh` needs what the SSH network-recovery proof
needs, `oxish-keygen` included. Its network has no DHCPv4 server; the scripted
router advertises M=1, a prefix without the autonomous flag and no resolver; and a
scripted DHCPv6 server (`tests/integration/fixtures/dhcp6-server.xsh`), which has a
codec of its own, grants 40 s leases. The guest can therefore get an address and
resolvers only from DHCPv6. It requires, in order: a boot that a silent server
does not hold back; a Decline for an address already in use; the leased /128 with
its lifetimes and resolvers; a renewal in place that changes the resolver; Renew,
Rebind, expiry and re-acquisition around a lost server; a Confirm after link loss;
SSH to the leased address; an SSH session that survives a stop and start of
`dhcp6-eth0`; and the IPv6 firewall. IPv4 has its own line, which must read
unconfigured.

### Run the IPv4 host-route proof

`xsh tests/integration/dhcp_host_route.xsh` gives the same image the IPv4 lease a
Google Cloud VM gets: a /32 address, a gateway outside it that only the classless
routes (option 121) reach, and MTU 1460 (option 26). It requires the on-link route
to the gateway before the default route through it, the link MTU, a name lookup
through the gateway, and a renewal that changes none of them. IPv6 has its own line.

### Run the cloud image proof

`tests/integration/cloud_image.xsh` packs the built `qemu-maintained` image the way Google
Cloud takes one: a `disk.tar.gz` that holds a sparse `disk.raw` with an ESP, the root
and a state partition on one GPT disk. The state has a trust store and one operator,
`laputa`, whose public key is an argument. `tests/integration/cloud_network.xsh` boots
that archive in QEMU with UEFI, virtio-scsi and virtio-net on the scripted networks of
the DHCPv6 lease and IPv4 host-route proofs, and runs `guest/cloud-network-check.xsh`
in it over SSH:

```sh
export XSH_MODULE_PATH="$PWD:$PWD/.out/seed/x86_64/core"
xsh tests/integration/cloud_image.xsh -- --key KEY.pub --output DIRECTORY
xsh tests/integration/cloud_network.xsh -- --archive DIRECTORY/disk.tar.gz --key KEY
```

The second command also needs `socat`, `ssh` and a route to the Internet, because the guest
verifies the real certificate of `www.googleapis.com` through a relay. Run the check on a
cloud guest with `ssh GUEST xsh /dev/stdin <guest/cloud-network-check.xsh`. It restarts the
guest's network clients, reports IPv4 and IPv6 separately, prints a `DIFFERENCE` line for
each value that is not what the scripted networks give, and exits 1 only if something
does not work. A renewal that is not due within four minutes is printed as `NOT OBSERVED`.

The image passed both families on Google Cloud on 2026-12-24 (e2-standard-2, us-west1). Both
leases were renewed there: IPv4 while the check watched, and IPv6 between two checks, where the
same client process held a lease 34 s old. After a restart each client had its address back and
reached `www.googleapis.com` within 1.1 s. What Google gives, beside the scripted networks:

| | Google Cloud | Scripted |
| --- | --- | --- |
| Lease, both families | 3600 s, renewed after 1800 s | 20 s and 40 s, to watch a renewal |
| IPv4 server and resolver | `169.254.169.254` | documentation addresses |
| Router advertisement flags | managed | managed and other |
| Router lifetime | 69 and 84 s in two readings | 1800 s |
| Advertised prefix | none | an on-link /64 without autoconfiguration |
| DHCPv6 resolvers and search list | none; IPv4's resolver answers AAAA queries | one of each |

An IPv6-only guest there would have no resolver from the network.

### Run the backup recovery drill

`xsh tests/integration/backup_recovery.xsh` needs the built `qemu-maintained` image and
KVM, owns a user and network namespace and a tap with no DHCP server, and talks to the guest
through the same virtio-serial agent style as the timers drill
(`tests/integration/fixtures/backup_recovery_agent.xsh`, installed only on the disposable state
disk). It starts timer jobs that quiesce `logger` and `dhcp-eth0` and then block, loses each
attempt (timeout, cancellation, SIGKILL of its leader, scheduler restart), and requires the
services back within the bound [BACKUP](BACKUP.md#verification) publishes, a previously stopped
service still down, a later operator stop preserved, no new attempt after the cancellation, and a repeated recovery that moves
nothing. Pass `--xsh`, `--core` and `--bundle` for a seed other than `.out/seed/x86_64`.
The same VM then interrupts jobs at six durable helper boundaries and pauses
the scanner to exercise a failed release and its bounded retry. The helper
copy must match the installed module byte for byte; these cases use the real
guest filesystem and xinit. A paused scanner is resumed even when the case fails.

### Run the maintained clock drill

`xsh tests/integration/maintained_ntp.xsh` needs the built `qemu-maintained` image,
KVM and outbound network access from the guest, and it never touches the host clock. The
state disk is seeded with the ca-certificates trust store (the image's `/etc` and `/var`
live on the state disk, so NTS has no roots without it). Boot one (`LAPUTA_NTP_DRILL=sync`)
checks that readiness reports stratum 16, that all three NTS operators answer with no
missed polls, that a SIGKILLed daemon restarts and resynchronizes, then reboots through PID 1.
Boot two (`offline`) resynchronizes after the reboot, inserts a rule with `nfcrt` that drops
UDP 123 and TCP 4460, and requires the daemon to stay alive and the wall clock minus the
monotonic clock to move less than 20 ms in 120 seconds with no logged jump. On 2026-11-01
the sync boot reached stratum 2 and the offline boot saw a one-millisecond change. The
drill uses real operators, so a failure can be an operator outage; rerun before concluding.

### Run the offline clock-readiness guest

`xsh tests/integration/maintained_ntp_offline.xsh` needs the built `qemu-maintained`
image and KVM but no outbound network. It owns a user and network namespace, a tap with no
DHCP server, and the DHCP lifecycle control agent, so the guest has `eth0` without an
address, default route or resolver and cannot reach any NTS-KE server. The disposable state
disk leaves `/var/lib/ntpd-rs` absent, as the maintained provisioning does, so the launcher
creates it with UID/GID 123 and mode 0700; a provisioner that pre-creates it with other
ownership is refused by design. The daemon must report `running`, `ready` with no restarts,
print stratum 16 through `ntp-ctl`, and keep the same process and readiness for 120 seconds.
Unlike the maintained clock drill, this never contacts a real operator.

### Run the disposable NTP guest

With the x86_64 seed, package-tools image and artifact closure already built,
run the controlled startup cases in both directions, the sub-second `slew` case and the
external-backstep case separately:

```bash
bash tests/integration/ntp-clock-guest.sh behind /absolute/path/to/xsh /absolute/path/to/seed /absolute/path/to/artifacts PACKAGE_TOOLS_IMAGE
bash tests/integration/ntp-clock-guest.sh ahead /absolute/path/to/xsh /absolute/path/to/seed /absolute/path/to/artifacts PACKAGE_TOOLS_IMAGE
bash tests/integration/ntp-clock-guest.sh jump /absolute/path/to/xsh /absolute/path/to/seed /absolute/path/to/artifacts PACKAGE_TOOLS_IMAGE
bash tests/integration/ntp-clock-guest.sh pause /absolute/path/to/xsh /absolute/path/to/seed /absolute/path/to/artifacts PACKAGE_TOOLS_IMAGE
bash tests/integration/ntp-clock-guest.sh nts /absolute/path/to/xsh /absolute/path/to/seed /absolute/path/to/artifacts PACKAGE_TOOLS_IMAGE
bash tests/integration/ntp-clock-guest.sh frequency /absolute/path/to/xsh /absolute/path/to/seed /absolute/path/to/artifacts PACKAGE_TOOLS_IMAGE
```

The runner needs writable KVM, host Rust and kache, `jaq`, and `mkfs.ext4`. It
builds a receipt-bound disposable profile under `.work/`, with two vCPUs and
4 GiB; it does not modify a shipped profile. The source uses a loopback server
whose time comes from `CLOCK_MONOTONIC_RAW`. The startup case requires a clock
step and supervisor restart. The jump case checks restart and source reselection;
it does not establish convergence after the jump. The pause case checks source
reselection after QMP stop and resume; its loopback source pauses with the guest.
The NTS case uses a test CA and local NTS-KE server, rejects tampered NTS
replies, and then requires authenticated clock convergence. The NTS fixture build
needs the locked Rust dependencies available offline. These cases do not
qualify external sources or the authenticated clock-floor policy. The bundled
NTS test certificate expires on 27 February 2027.

The slew case starts the guest clock 80 ms behind the controlled source, below the
step threshold, and requires convergence within 15 ms inside five minutes without
the daemon logging a jump and without any one 500 ms sample changing the offset by
30 ms or more. ntpd-rs corrects at roughly half a millisecond per second and
converged in about four minutes on 2026-11-01. The matching `chrony-slew` runner
(build chrony as described below) also converges without stepping the clock, but
corrects about 32 ms in a single sample; its rate is recorded and not bounded, so
the two daemons agree on the no-step outcome and differ in slew rate.

The frequency case uses a controlled source with a 100 ppm rate bias. It
requires a learned nonzero calibration, stops the source, and checks the
kernel frequency after a supervised restart. It then starts a fresh guest with
the same state disk, verifies that the kernel starts without the saved
correction, and checks restoration while unsynchronized before reselecting the
source. The frequency case also needs Linux musl GCC and mold for its read-only
kernel frequency probe. This checks a cold boot, not physical power-loss
durability or hardware-specific oscillator stability. The complete frequency
runner passed both boots on x86_64/KVM on 2026-11-01. Supply an artifact closure
that includes the current ntpd-rs package; the runner does not copy the host
source cache into its exported checkout.

To qualify a separately operated NTS server, use a hostname whose certificate
chains to the guest system trust store. The guest needs a plausible initial clock
for certificate validation and outbound DNS, TCP NTS-KE and UDP NTP access.
The external mode uses QEMU user networking and leaves the host clock untouched.
It requires synchronization with an NTS source, restarts the supervised daemon,
and requires NTS synchronization again. It does not compare clock accuracy to
an independent oracle. The endpoint receives real NTS and NTP requests.

```bash
bash tests/integration/ntp-clock-guest.sh external-nts /absolute/path/to/xsh /absolute/path/to/seed /absolute/path/to/artifacts PACKAGE_TOOLS_IMAGE nts.example.org
```

The endpoint may include a port as `hostname:port`. On 2026-11-01, the x86_64
KVM guest selected `time.cloudflare.com` with NTS and stratum 4 before and after
supervised restart. The default controlled NTS case remains network-restricted
and uses its test CA.

For the optional chrony comparison, build the official chrony 4.9 source in
scratch using GCC targeting Linux musl, mold, and GNU make. The command below
uses the Alpine musl GCC toolchain and disables features outside the controlled
NTP comparison:

```bash
mkdir -p .work/tmp/chrony-oracle
curl -fsSL https://chrony-project.org/releases/chrony-4.9.tar.gz -o .work/tmp/chrony-oracle/chrony-4.9.tar.gz
printf '%s  %s\n' 4924c6f530105bcd5b9e9e33c48a2ae1bfd889222c8480bc41601110efc864d0 .work/tmp/chrony-oracle/chrony-4.9.tar.gz | sha256sum -c -
tar -xf .work/tmp/chrony-oracle/chrony-4.9.tar.gz -C .work/tmp/chrony-oracle
(cd .work/tmp/chrony-oracle/chrony-4.9 && CC='gcc -fuse-ld=mold' LDFLAGS=-static ./configure --disable-readline --disable-sechash --disable-nts --disable-refclock --disable-rtc --disable-privdrop --disable-timestamping --with-user=root && make -j2 chronyd chronyc)
bash tests/integration/ntp-clock-guest.sh chrony-behind /absolute/path/to/xsh /absolute/path/to/seed /absolute/path/to/artifacts PACKAGE_TOOLS_IMAGE .work/tmp/chrony-oracle/chrony-4.9/chronyd .work/tmp/chrony-oracle/chrony-4.9/chronyc
bash tests/integration/ntp-clock-guest.sh chrony-ahead /absolute/path/to/xsh /absolute/path/to/seed /absolute/path/to/artifacts PACKAGE_TOOLS_IMAGE .work/tmp/chrony-oracle/chrony-4.9/chronyd .work/tmp/chrony-oracle/chrony-4.9/chronyc
bash tests/integration/ntp-clock-guest.sh chrony-slew /absolute/path/to/xsh /absolute/path/to/seed /absolute/path/to/artifacts PACKAGE_TOOLS_IMAGE .work/tmp/chrony-oracle/chrony-4.9/chronyd .work/tmp/chrony-oracle/chrony-4.9/chronyc
```

Chrony uses `makestep 1.0 3` and the controlled source's two-second polling
interval. Each case checks readiness while unsynchronized, a clock step, and
convergence against `CLOCK_MONOTONIC_RAW`; it does not use chrony in a profile.

To renew the test-only localhost certificate, run from the repository root:

```bash
mkdir -p .work/tmp
work=$(mktemp -d "$PWD/.work/tmp/nts-cert.XXXXXXXX")
cp ntpd-rs/ntp-proto/test-keys/{gen-cert.sh,testca.pem,testca.key} "$work/"
(cd "$work" && sh gen-cert.sh localhost testca end)
cp "$work"/{end.key,end.pem,end.fullchain.pem} ntpd-rs/ntp-proto/test-keys/
```

### Run the VM storage publication fault cases

Use a built x86_64 self-hosting kernel and root disk with writable KVM on a
Linux x86_64 host. The runner needs `qemu-system-x86_64`, `mkfs.ext4`, and a
musl-linked `/sbin/e2fsck` with `libext2fs.so.2`, `libcom_err.so.2`,
`libblkid.so.1`, `libuuid.so.1`, `libe2p.so.2`, and `libeconf.so.0` in
`/usr/lib`. It copies the checker and libraries into the disposable input disk.

```bash
xsh tests/integration/storage_fault.xsh /absolute/path/to/vmlinuz /absolute/path/to/disk.img
```

The runner kills each owned QEMU after a selected publication point and boots
again to run `e2fsck` and read the record from the detached ext4 disk. The
x86_64/KVM run recovered `old` after staging, `old` after rename without a
directory fsync, and `new` after directory fsync. The unsynced rename accepts
either complete record. The recovery checker returned 1 in all three cases.
This fixture models a file publication; it does not call the activation API or
simulate loss of the host storage cache. See [QEMU activation](QEMU.md#maintained-vm-activation)
for the activation-specific fault and SSH checks.

### Lose power and fail writes under durable state

Use a Linux x86_64 host with `qemu-system-x86_64`, `mkfs.ext4` and `mkfs.xfs`
(6.0 or later), an x86_64 kernel with ext4, xfs, virtio-blk, devtmpfs and a
serial console built in, and a statically linked `xsh`. The drill uses KVM
where `/dev/kvm` exists and emulates the processor otherwise.

```bash
XSH_MODULE_PATH=$PWD xsh tests/integration/store_fault.xsh /absolute/path/to/bzImage /absolute/path/to/xsh
```

Name one or more parts after the arguments to run only those, side by side if
the host has the processors: `artifact`, `activation`, `accepted` or `trust`,
each with `-ext4` or `-xfs`. A name such as `trust-xfs/stopped-flip` picks one
of the recorded runs below; `whole` brings the failed writes with it. Emulated,
a part takes 5 to 20 minutes on four processors.

Each part has one writer, `tests/integration/fixtures/store-fault-KIND.xsh`,
that changes a state which exists already:

- `artifact` publishes a second artifact into a package store.
- `activation` publishes a generation's image, admits it and stages it for the
  next boot, in the order `activate_bundle` does it.
- `accepted` advances the newest package list that a machine has accepted.
- `trust` updates the certificate store from its package's certificates to a
  signed release.

QEMU's `blklogwrites` driver records each write and flush of the guest in the
format of Linux's `dm-log-writes`. The drill then rebuilds the states a power
cut could have left: after each write, everything before the last completed
flush plus all of the later writes, and the same plus two repeatable random
picks of them. In each state the old content must be whole, the new content
whole or absent, no activation record may admit an image that does not verify,
and the new content must be there if the writer had reported success. Running
the writer again must then finish the work and leave no temporary behind.

Each writer is recorded running through, and stopped right after each of its
renames and run again. Those must survive every state. A stopped run is checked
from the start of the run that finishes it, because the states before are those
of a run that goes through. Changed copies of the sources that miss a flush are
recorded too, and must fail.

Then QEMU's `blkdebug` driver fails one write or one flush of the writer, or
that one and every later one, at each point in turn. After a restart the same
rules hold.

On December 27, 2026, with Linux 6.8 and no KVM, these states were wrong:

| Recorded run | ext4 | xfs |
| --- | --- | --- |
| `artifact`, through / stopped and run again | 0 of 61 / 0 of 30 | 0 of 42 / 0 of 26 |
| `activation`, through | 0 of 68 | 0 of 82 |
| `activation`, stopped after the image, the policy, the stage | 0 of 46, 0 of 44, 0 of 36 | 0 of 37, 0 of 38, 0 of 26 |
| `accepted`, through / stopped and run again | 0 of 33 / 0 of 30 | 0 of 24 / 0 of 22 |
| `trust`, through | 0 of 113 | 0 of 127 |
| `trust`, stopped after the staging, the commit | 0 of 110, 0 of 63 | 0 of 94, 0 of 40 |
| `trust`, stopped after the committed journal, the flip | 0 of 62, 0 of 59 | 0 of 40, 0 of 38 |
| `trust`, stopped after the activated journal, the accepted number | 0 of 59, 0 of 58 | 0 of 38, 0 of 38 |
| `trust`, stopped after the floor, the signed time | 0 of 52, 0 of 51 | 0 of 32, 0 of 32 |
| `trust`, stopped after the clearing of the journal | 0 of 34 | 0 of 25 |
| `trust`, stopped again while it removed the staging, and after | 0 of 108, 0 of 106 | 0 of 90, 0 of 89 |
| artifact files not flushed | 22 of 45 | 7 of 49 |
| store directory not flushed | 15 of 58 | 2 of 53 |
| image files not flushed | 32 of 73 | 0 of 52, not visible |
| record directory not flushed | 9 of 66 | 2 of 47 |
| accepted list not flushed after its rename | 6 of 33 | 2 of 23 |
| certificate bundle not flushed | 57 of 121 | 29 of 83 |

Every disk was right after a failed write or flush, 642 in all. Some writers on
xfs reported success all the same, and their disks held the new content.

The drill led to these fixes:

- An update stopped after the stage and run again reported success and lost the
  stage, in 2 states on xfs (`activation_settled_status`).
- The same happened to an artifact, in 15 states on ext4 (`store.reuse`).
- A power cut while an update removed the staging of an earlier one made each
  later update of the certificate store refuse, at two points
  (`trust_store_remove_owned_staging`, `trust_recover`).

The drill does not see every missing flush. In these runs both filesystems had
sent the content of a small file that replaces another one to the disk before
the rename was durable, so a record written without its own flush survived all
states too. Neither promises that, so [writers must sync](INSTALLER.md#state-filesystem).
ext4 commits a staging directory together with the store directory. The drill
covers neither torn sectors nor a disk that lies about its flushes. It does
not write the boot partition or the firmware's variables, which
`activate_bundle` does as well. An update of the certificate store that is cut
before its journal exists leaves its staging directory, which `trust status`
names and nothing removes; the drill accepts that.

### Use the fixed xinit tool snapshot

The independent checks use frozen `bin/{xsh,xshi,xsht}` and matching `core/`
inputs. The supplied `xinit-optional-condition` verification build contains
XSH `7261b0420` plus the user's optional-condition verifier repair.
It compiles xinit and passes the native and disposable-container lifecycle tests.
Point `XSH_HOST`, `XSHT`, and `XSH_ROOT` at that snapshot. Set
`XSH_MODULE_PATH` to this checkout. Do not rebuild a moving sibling checkout
while comparing results.

The earlier XSH `7577228454b70be816066fe20d97443dd05dae11` and `f286c59e4`
builds reject this minimized case before any function executes:

```xsh
type ReadyService = module {
  export optional proc ready() [fs, process, env, time, error] -> Result[Bool, Error]
}

proc wait_ready(service_path: Path) -> Result[Bool] {
  let loaded = module.load(service_path)?.require(ReadyService)?
  return true when "ready" not in loaded.keys()
  return true when loaded.ready()
  false
}

print "checked"
```

Their diagnostic is `compact.indexed-build`, with `condition producer has no
checked contract` at `ExprTry`. Both implicit propagation and an explicit `?`
now pass in the supplied repaired build. This was a compiler regression,
not a service-file change.

### Run the independent operational checks

The [closed cohort](DEVELOPMENT.md#closed-cohort-qualification) builds three
actual C, Rust, and XSH packages in two restricted containers. The x86_64 run
passed authority probes and matched all three artifact keys, payload digests,
and archive bytes across different checkout paths and ambient environments.
The native suites do not require Docker.

Follow the [xinit guest instructions](../xinit/tests/README.md) for seeded
scanner actions and the reduced leader-crash replay. These checks use actual
Linux process groups in disposable Docker PID namespaces. The separate PID 1
mode verifies all five signal dispatches and cleanup with zero capabilities.
It expects EPERM from final machine-control syscalls. Controlled startup and
finish-hook interruptions and a bounded failure reducer cover additional
boundaries. Asterinas, aarch64, SIGKILL of the scanner, and disk power loss
remain separate qualification.

The [installed-successor drill](SELF-HOSTING.md#build-and-activate-a-successor-on-an-installed-disk)
boots an installed Developer disk under KVM. The system builds XSH and a complete
profile bundle, activates it, confirms it, rolls back, and falls back from a
broken one. `tests/integration/guest_replay.xsh` qualifies wall-clock jumps, QMP
pause/resume, and the reduced leader-crash counterexample in a disposable guest.
Both are opt-in. Neither qualifies a complete self-hosted package world.

Run `bash tests/system/network_policy_docker.sh TOOL_SNAPSHOT` to capture a
bounded real virtual-interface observation and reproduce its ownership conflict
offline. This read-only check does not mutate host networking or qualify
reconciliation after partial kernel operations.

The real manual-index check is opt-in:

```bash
(cd packages/mandoc && \
  LAPUTA_MANUAL_INDEX_TOOL_ROOT=/absolute/path/to/mandoc-root \
  "$XSHT" test --jobs 1 tests/manual_index.xsh)
```

Use an absolute `XSHT` path. The package-local configuration discovers this
opt-in test without adding it to the default native suite. Supply a root containing the target's pinned musl mandoc programs and loader.
The check composes two generations, queries original and overlaid manual pages,
compares index bytes, detects alteration or deletion, and preserves the prior
generation when index creation fails. It does not use host `makewhatis`.

## Run bounded PM and kernel cases

```bash
$XSHT test --jobs 1 tests/pm/pyramid_cases.xsh
$XSHT test --jobs 1 packages/linux/tests/pyramid.xsh
```

The PM cases resolve three fixture packages and check the exact node, action,
and dependency inventory. The execution case prepares two dependencies in a
disposable store, builds one fresh application, and reuses all three on rerun.
Each fixture build fails if executed twice. Root composition checks the exact
path owners, package manifests, symlink target, and runtime payloads.
The executor requires sibling `xsh` and `xsht` products and links `xshi` to `xsh` itself.

The kernel stop cases discover and plan one synthetic object without compiling it.
`packages/linux/kbuild_verify.xsh::linux_kbuild_verify_stopped` accepts the
recipe's `linux-kbuild-stopped` error only for the requested stage.
Preparation requires nonempty `.config` and `include/generated/autoconf.h`.
Discovery also requires a readable report with a root directory, selected
objects, and no unsupported inputs. Planning also requires a complete,
nonempty archive task report. Other error families retain their original cause.

The kernel graph cases cover four objects in two directories and 32 objects
in eight directories. Their exact graphs contain seven and 41 tasks.
Each case first executes one archive closure, then the complete synthetic graph.
A no-op rerun executes nothing. Changing one source executes its object task,
its directory archive, and the root archive. Another no-op rerun executes nothing.
XSH fixture commands replace compiler and archiver argv while preserving the
Kbuild task inputs, outputs, dependencies, working directories, and stamps.
The fixtures use explicit inputs without compiler depfiles and set deterministic
file timestamps. They check scheduler work and output contents, without measuring
compiler behavior or performance.

These commands do not run a world build, a real kernel build, or a VM.
Real pinned discovery and planning require a separately selected scenario.
Fresh world construction, full kernel compilation and linking, and VM proofs
require an explicit manual request.

## Run explicit pinned kernel discovery

```bash
xsh packages/linux/discover_case.xsh -- PREPARED_SOURCE
```

Run this explicit discovery command from the checkout root. `PREPARED_SOURCE`
is a fresh source tree under this checkout's `.work/tmp`. Before preparing that
tree, verify the recipe's archive pin and enforce a 256 MiB archive cap and a
2 GiB expanded-source cap. Keep exclusive ownership of the prepared tree until
the command returns. Source acquisition and extraction stay with the existing
PM source and archive owners. This command accepts prepared inputs.
It performs no fetch, extraction, host preparation, compilation, or linking.

The command loads typed Linux metadata through `pm.recipe`, verifies the
selected x86 configuration checksum, and rejects symlinked output paths before
writing. It writes `.config`, generated configuration headers, and the existing
`.xsh-kbuild-plan.json` inventory. Discovery uses one worker, no plan cache,
and the exact `linux-kbuild-stopped` discovery oracle. The controller still
owns source freshness, expected inventory, resource admission, and result binding.

Run the focused preparation controls with matching compiler products:

```bash
$XSHT test --jobs 1 test_pyramid_prepared_discovery
```

These controls check the exact synthetic inventory, configuration checksum,
output symlinks, source confinement, and restoration of the stop environment.
Compiler preparation must succeed before a test body can establish behavior.
A named stop, an arbitrary nonzero exit, or a report's presence cannot establish
successful discovery.

The command preserves the caller's source tree on failure. Configuration,
headers, or a discovery report can remain for diagnosis. After consuming the
result, remove the controller-owned tree and prepare a fresh tree for another
run. Container and reservation cleanup remain with the controller. Functional
discovery evidence does not establish P0 timing or qualify a kernel build.

## Benchmarks

`make bench-list` lists the registered workloads. `make bench-check TIER=change`
checks readiness without running them; `make bench DRY_RUN=1 TIER=change`
prints the selection without writing files. `make bench TIER=edit` exercises
selection, and `make bench TIER=change WORKLOADS="pm-catalog make-graph"`
runs the bounded change workloads. `TIER` is a ceiling: edit, change, scenario,
full. `WORKLOADS` and `SKIP` take workload names; `AREAS` takes area names.
Unknown names and empty selections fail. Exclusions are printed. Full requires
`FULL=1` and an explicit manual request for the named workload; Full workloads include package build, mirror build, installer size, and profile proof. The default ceiling is change.

The driver needs verification XSH and XSHT binaries, the checkout fixtures,
64 MiB free space and `perf-gate-ready`. Override `XSH_ROOT`, `BENCH_XSH_ROOT`,
`BENCH_XSH`, and `BENCH_XSHT` for a different checkout or binary. Each run
writes logs and `summary.txt` under `.work/bench/`, including the checkout
commit and dirty state, XSH checkout HEAD, binary hashes, host identity, and
readiness output before and after each workload. A busy host makes a comparison
inconclusive. The catalog workload checks the x86_64-musl recipe names against
`bench/catalog-x86_64-musl.txt`; update that inventory when recipes change.
`make test-bench` fails when it is out of date.
`pm-check` checks the PM source; `make-graph` exercises synthetic graph
execution and reuse. Neither proves a real build.

The scenario workloads `tree-memory`, `artifact-sizes`, `world-plan`,
`warm-rebuild`, `root-compose`, and `mirror-publish` require Docker, Git,
Bash, jaq, sha256sum and the x86_64 seed. The artifact size, rebuild, compose,
and mirror workloads also require package artifacts. Before they
run, admission verifies that the seed manifest is clean, its XSH commit
contains `XSH_COMMIT` in `infra/asterinas/inputs.lock`, the four product
hashes match, and its XSH commit is exactly the intended candidate: the
`BENCH_XSH_ROOT` checkout's HEAD, or `BENCH_XSH_COMMIT` when that is set. An older
seed that merely descends from the pin cannot stand in for a newer candidate. `artifact-sizes`, `warm-rebuild`, `root-compose`, and
`mirror-publish` check selected package payload hashes
as well. Missing or
stale inputs fail; `BENCH_SEED` can point at another seed. The driver reports
live process groups recorded by earlier benchmark runs and Docker containers
with the benchmark label before running anything. Inspect and stop those
processes or containers before retrying. The verification binaries' hashes and
XSH HEAD are recorded, but their source freshness is not established by the
seed check.


### Post-stabilization seed baseline, 2026-12-04

The measured x86_64 seed uses format `laputa-xsh-seed-1` and records XSH `ae9c0c31f4c6bb02a31f8cc1cf58c8aaac578176` with `xsh_dirty=false`. Product SHA-256 values are `5486eae1cbb5d703e8ec7e3770f1aee4b77adb842f5f6b5f62968027c2021054` for `xsh` (47.2 MiB), `1cd6a835cf624f53573a52cc608b02df881adac0d600e2f3e0b73ba015fee9c9` for `xshi` (563.3 KiB), `0c6a1fe47a772187d8c5ba9a21ec28f63f5ea51a5a8de6d67cc8a1ad45bb21ea` for `xsht` (56.4 MiB), and `8fe8ab74c4e4d38a33930d45408088c77d7052cd5f2959907ac80a362b0632fb` for `core.tar.xz` (977.9 KiB). The seed was built offline in the pinned package-tools image `sha256:ade6252b60b0b339cf47a2386cfcee2016952c9dc7a2aa249b8043fef751ace3`; all manifest hashes and the seed smoke output were verified.

After the seed-dependent `xsh` artifact and current baselayout proof cache were built outside the measured window, the warm two-artifact rebuild reused both artifacts and started zero builds in every round. Five rounds took 260, 270, 250, 250 and 240 ms, a 250 ms median with a 30 ms range at 10 ms clock resolution. Host-wide readiness passed before and after; the workload-level busy flag was zero. Laputa was `2c1a87600d9ce4a924f30156e4f39e72afa47bb5`; XSH HEAD was the docs-descendant `5a0d1758fb01591a831698f5a8ff3d5cd88872c6`, while admission explicitly matched the seed to XSH `ae9c0c31f4c6bb02a31f8cc1cf58c8aaac578176`. The verification executables were the seed `xsh` and `xsht` above. This is a combined XSH/Laputa measurement, not a fixed-Laputa XSH comparison.

`tree-memory` runs an offline baselayout package plan in the package-tools
image pinned by digest in `seed/images.lock`. It extracts the hashed
seed core archive inside the container and requires a plan containing
baselayout before reading `memory.peak`. The value is the container cgroup's
peak in bytes: it includes the shell, extraction, plan process tree and
charged cache, but excludes the Docker daemon. `artifact-sizes` reports file
lengths and SHA-256 for the four seed products and the compressed payloads of
the selected baselayout, musl and linux-headers artifacts. It verifies each
payload against its artifact manifest. Docker image `Size` is the image's
uncompressed virtual size, with image ID and layer diff IDs recorded; it is
not a compressed transfer size. The installer ISO is excluded because it is
not built in this setup. Different package artifact keys or image IDs represent
different inputs and must be compared deliberately.

`world-plan` times an offline plan of every x86_64-musl package without an
artifact store and checks the frozen catalog inventory and identical plan digest
in all five rounds. `warm-rebuild`
times PM's build of the already-built baselayout and xsh closure, checks both
artifact payload hashes before starting, and requires two reused artifacts with
no build starts. Its store is mounted read-only. `root-compose` composes that
closure from the same verified store and checks the installed artifact inventory
and nonempty receipt. Each round has its own readiness checks; any busy round
makes the result inconclusive. The median duration and full range are reported
in nanoseconds at 10 ms clock resolution, including container startup. For example:

```sh
BENCH_SEED=/path/to/.out/seed/x86_64 BENCH_STORE=/path/to/.out/artifacts/x86_64 \
  make bench XSH_ROOT=/path/to/xsh TIER=scenario WORKLOADS="world-plan warm-rebuild root-compose"
```

`mirror-publish` publishes the baselayout and xsh plan to a fresh private
loopback mirror for each round. It fetches the index, payloads, metadata and
proofs and checks every plan artifact and payload against the store. It times
the publish command, excluding server startup and verification. Set
`BENCH_MIRROR` to the built mirror executable.

`profile-ready` starts the existing x86_64 tinyland profile with KVM and virgl
using the profile proof’s QEMU argument builder and times QEMU startup to the
`LAPUTA_TINYLAND_GHOSTTY_PROOF_READY` serial marker, observed by polling the serial log every 10 ms. `BENCH_PROFILE_IMAGE`
selects the built profile's `current` directory.
Each round terminates QEMU and verifies that its process group is gone.
`xinit-service-start` runs the production scanner in a disposable container
using the locally built `xsh-test` image tagged with the first 16 hex digits of
the XSH checkout’s `Dockerfile.test` SHA-256. It stops a notify service, then
times a start request to the service’s notification. It requires a new running, ready service with the notifier's PID
and checks scanner and container cleanup. It uses a private tmpfs and runs as
root with only the CHOWN capability for the production control directory.

`bench/scenario.xsh`, run by `BENCH_XSH`, drives each round of these three
workloads; inside the container the same script is also the notify service.
These three workloads bracket each of five rounds with host readiness checks;
their nanosecond metrics use the median and full range. For example:

```sh
BENCH_SEED=/path/to/.out/seed/x86_64 BENCH_STORE=/path/to/.out/artifacts/x86_64 \
  BENCH_MIRROR=/path/to/.out/host/x86_64/laputa-mirror \
  make bench XSH_ROOT=/path/to/xsh TIER=scenario WORKLOADS=mirror-publish
BENCH_PROFILE_IMAGE=/path/to/target/laputa/qemu-tinyland-ghostty/current \
  make bench XSH_ROOT=/path/to/xsh TIER=scenario WORKLOADS=profile-ready
make bench XSH_ROOT=/path/to/xsh TIER=scenario WORKLOADS=xinit-service-start
```

`bench/anchors.tsv` holds the accepted anchors, captured on `threadripper` at
`b09bb6c6` on 2026-11-20 with every round's readiness checks quiet. Timed
tolerances are twice the largest full range seen across two quiet runs plus
the drift between their medians; byte metrics allow 5% (at least 4096 bytes)
and `tree-memory` 20 MB, about 1.6 times its spread across three runs.
Each tab-separated line contains metric name, value, absolute tolerance, Laputa
commit, host name, and UTC date. Size metrics use bytes; timing metric names end
in `-ns` and use nanoseconds. The limit is value plus
tolerance, matched by metric and host. Results are `within budget`,
`regression`, `inconclusive: no anchor`, `inconclusive: host busy`, or
`inconclusive: spread`; a busy host takes precedence. For timed metrics the
full range is the spread: median minus anchor minus spread must exceed the
tolerance for a regression, while median minus anchor plus spread must be at
most the tolerance for a pass. On a quiet host, after choosing a justified tolerance,
capture candidates without overwriting the committed file:

```sh
XSH_ROOT=/path/to/xsh ANCHOR_TOLERANCE_BYTES=10485760 bash bench/capture.sh > .work/tmp/anchors.tsv
```

The command requires a clean checkout and quiet readiness checks before,
during, and after the two workloads. Review the measurements, inputs,
tolerance, host and date before replacing `bench/anchors.tsv` and committing
anchors. The example tolerance is illustrative, not an accepted budget.

The audit maps paid outcomes to available evidence. A gap means that evidence
is not an accepted representative benchmark with an output oracle.

| Outcome | Workload and oracle | Attribution and gap |
| --- | --- | --- |
| Package build throughput and rebuild cost | `warm-rebuild` checks reuse of the baselayout and xsh closure with no builds | five-round elapsed median and spread against its `bench/anchors.tsv` anchor; no throughput benchmark |
| Plan time | `world-plan` checks the complete package inventory and stable plan digest | five-round elapsed median and spread against its anchor |
| Mirror publish time | `mirror-publish` verifies the published plan artifacts through a private mirror | five-round elapsed median and spread against its anchor |
| Image and package size | `artifact-sizes` checks seed and three package payloads and records image size | comparable bytes and identities against their anchors; installer ISO excluded |
| Boot to usable system | `profile-ready` checks the profile proof readiness marker on the serial console | five-round elapsed median and spread against its anchor |
| xinit service start | `xinit-service-start` checks a supervised service notification and ready state | five-round elapsed median and spread against its anchor |
| PM install, remove, generation switch | `root-compose` checks the baselayout and xsh root inventory; PM and activation tests check other operations | five-round composition median and spread against its anchor; no latency benchmark for install, remove, and generation switch |
| gluon configure/build | `gluon/tests/benchmarks/run.sh` exercises synthetic graphs and setup | CPU sampling and syscall counts; synthetic corpus, incomplete output checks and no accepted baseline |
| Memory footprint | `tree-memory` checks an offline baselayout plan and reads the container cgroup peak | whole container tree, including cache, against its anchor |

`make verify` records elapsed seconds, not a regression gate. The gluon script
uses three samples for setup, skips some command failures and has no established
comparison anchor; its host checks precede the corpus rather than bracket the
measurement. Neither establishes a reliable performance verdict. Instrumented
runs should be separate from timings: `perf` samples CPU, `strace -c` counts
syscalls with overhead, cgroup counters bound process-tree memory, and network
and filesystem counters expose bytes and I/O. Guest work needs guest-side
instrumentation as well as QEMU host attribution. Timing needs matched inputs,
cache and concurrency, interleaved baseline runs, and readiness checks before
and after each measurement. No stale performance threshold was identified in
these harnesses; missing budgets are gaps rather than passes. The highest risks
are missing representative end-to-end comparisons and accepted anchors, followed
by weak gluon oracles.
