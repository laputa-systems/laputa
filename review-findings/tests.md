### Require successful positive fixtures in differential parity
- Priority: P2
- Area: gluon differential tests
- Where: `gluon/tests/differential/run.sh:111`, `gluon/tests/differential/run.sh:124`, `gluon/tests/differential/run.sh:140`, `gluon/tests/differential/run.sh:284`, `gluon/tests/differential/fixtures/meson/trivial/meson.build:1`
- Problem: The harness declares matching nonzero setup or build exits a pass, including for positive fixtures such as the trivial executable. A missing compiler or a shared environmental failure can therefore make both implementations fail before their outputs are compared while the parity gate reports success. The same early return applies to Ninja fixtures.
- Recommendation: Distinguish explicitly expected failures from positive fixtures and require successful reference and candidate execution for the latter. Acceptance: a controlled failure of both compilers makes a positive fixture and the overall harness fail, while a named negative fixture still verifies its expected error.
- Fix with: test-audit
- Effort: M

### Check the actual no-op rebuild work
- Priority: P2
- Area: gluon differential tests
- Where: `gluon/tests/differential/run.sh:210`, `gluon/tests/differential/run.sh:218`, `gluon/tests/differential/run.sh:295`, `gluon/docs/testing.md:3`
- Problem: The Meson comparison runs both no-op builds but then counts edges in the original `build.log` and `cand_build.log` again, not the no-op logs. The Ninja comparison checks only exit codes. A candidate that rebuilds every edge on every invocation can pass, despite the documented no-op behavior contract and the cost to every incremental build.
- Recommendation: Compare the actual no-op work and outputs at both boundaries. Acceptance: a candidate that reruns a successful edge on the second invocation fails its fixture, while a true no-op passes.
- Fix with: test-audit
- Effort: S

### Fail package parity when the reference cannot run
- Priority: P2
- Area: gluon Laputa package parity
- Where: `gluon/tests/laputa/run.sh:31`, `gluon/tests/laputa/run.sh:43`, `gluon/tests/laputa/run.sh:52`, `gluon/tests/laputa/run.sh:62`, `gluon/tests/laputa/run.sh:67`
- Problem: A reference setup, build, or install failure is printed as SKIP without changing the overall status. If reference dependencies or tools are unavailable for every selected package, the command can exit zero having compared no installed tree. The package list includes the Mesa and Wayland consumers this check is intended to qualify.
- Recommendation: Treat an unavailable reference as an unsuccessful qualification, including when other packages pass, and report the affected package and stage. Acceptance: forcing reference setup to fail for a selected package produces a nonzero overall exit; a matching pair of successful installs still passes.
- Fix with: test-audit
- Effort: S

## Not covered

- No package builds, VM boots, network access, full suites, or performance measurements were run. Hot-path scans in `pm/plan.xsh` suggest repeated edge traversal but do not establish its share of a representative workflow; no speedup is claimed.
- Sampled PM plan, archive fingerprint, task cancellation, publication and gluon differential and package parity tests; did not exhaust all tests or run mutation or coverage analysis. The history sample includes recurring build parity and fingerprint repairs, but did not establish another unguarded class at the finding bar.
- Comment-cleanup was review-only: no comments were removed, and sampled comments did not establish a separate consequential workaround finding.

## Tickets observed fixed or drifted

- None established in the sampled open Laputa and gluon backlogs.
