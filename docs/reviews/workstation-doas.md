# Workstation privilege service: public review and candidate reconciliation

Reviewer: Codex, independent reconciliation on 2027-01-01. Scope: the public U5
approval and its applicability to the virtual Linux x86-64 candidate in
[#286](https://github.com/laputa-systems/laputa/pull/286), not a new security
investigation or a promotion decision.

## Disposition

The [independent U5 review](https://github.com/laputa-systems/laputa/pull/286#issuecomment-8244090356)
approved `laputa-doas` at `5aee6bbb90d3c146136dc195376399aae821e924` with no
blocking findings. A different independent reviewer subsequently
[confirmed U5](https://github.com/laputa-systems/laputa/pull/286#issuecomment-8254024389)
at `3cc7d21c7e6273757367caa02c759decb7498662` with XSH
`086ec50a9bb82feea909bd6fce8f08732afc6029`. Those are reviewer approvals,
not an owner approval. I confirm that the reviewed package source is identical
to the package in the candidate below. The existing review remains meaningful
for that source and runtime; it does not establish qualification of a new
merged image. I do not issue a new U5 security approval for the merged image
on the evidence here. LAP-253 and LAP-254 remain open, and promotion remains
held pending their exact-candidate requirements.

## Identity and evidence

The candidate commit is `b3a9861209a4b85ddfcba51d86d6e18d6790ce39`, tree
`0be1c43aea789bdad717831d0f5d180a6d8983ca`. The `packages/laputa-doas` tree
is `5d74374aa931a36bca3a3ed946988979c0829e99` at that commit, the original
U5 approval, `3cc7d21c`, and `57e0f431d1b867c8303f19a5fe3f36d03b74e060`.
The `xinit` and `packages/baselayout` trees match from `3cc7d21c` through
`b3a98612`, as do `tests/system/doas.xsh` and
`tests/integration/workstation_doas.xsh`. The first approval used XSH
`a8516f74b31f8fff0d319269da0f8411634a0184`; the later confirmation and
candidate pin use `086ec50a9bb82feea909bd6fce8f08732afc6029`.

The recorded `57e0f431` generation is
`7082cd29f2cfe02e2b3bfe4d6f902c7eadfe44fd513c554cc2c9e8aa79c45fb6`.
Its generation manifest identifies `laputa-doas-1-5` by artifact key
`14926d50e3f36ab3d1e0404240e866f51c37e7938221234a7980b63b54fa09de`
and `xsh-0.0.0-20` by artifact key
`a7ae6f9975e2b323440949bbda8568e56c1d33d66e8a8b1f125444abf9281c4c`.
These are manifest artifact keys, not independently recomputed archive hashes.
The census records the doas service and unlock helper running and 115,546 KiB
idle PSS. The PR reports the installed drill, census and lock/terminal checks
passing on x86-64 KVM at `57e0f431`. This is prior evidence, not a fresh
installed run by this reviewer.

`b3a98612` merges later master changes after `57e0f431`; among them,
`system/container_build.xsh` adds installed lifecycle modules and an update
command, and installer setup changes. Thus the earlier generation and drill
cannot be represented as the exact `b3a98612` image. Fresh installed evidence
and reviewer confirmation must bind the actual candidate and generation.

Against the candidate source, the pinned release's `xsht test
tests/system/doas.xsh` passed 15/15 on Linux x86-64. The host XSH release
stamp matches the pinned x86-64 release archive checksum in
`ci/xsh-release.sums`. This test is a regression control; it is not an
installed proof or a substitute for the independent security review.

## Boundaries and compatibility

The client is unprivileged; a root xinit service accepts wheel socket callers,
uses kernel identity, checks root-controlled policy and authenticates when
required before launch. Unlock uses a separate socket and is independent of command policy.
The service refuses callers whose confinement differs in the checked process
properties, and commands inherit the caller's cgroup. The root interpreter,
its trusted modules, service and policy files remain in the trusted computing
base. See [DOAS.md](../DOAS.md) for the exact boundary and its limits.

The unit tests cover last-match rules, invalid and writable policy refusal,
confinement, command search, request limits and package proof. The installed
drill exercises allowed administration, refused commands and shells, wrong and
right passwords, unlock, terminal handling, confined callers, service restart
and command survival. The public review reports nine single-protection
negative controls; not all were caught, and LAP-265 tracks missing coverage and
an unknown-user logging discrepancy. The public record reports no unresolved
promotion-blocking finding; it does not publish individual severities or the
private details of fixed findings.

Compatibility is deliberately narrower than a general `doas-rs` replacement:
only wheel members can reach the command socket; `persist`, `keepenv`,
`setenv` and `nolog` are accepted but do not grant their usual effects; each
command authenticates anew when required and receives a restricted environment;
logging has the known exception described above. Commands use a separate terminal when appropriate, preserve
exit status, and survive service restart; client termination sends TERM. The
lock can be delayed by another program of the same user. The reviewed tests
are candidate tests: this reconciliation did not run a side-by-side incumbent
oracle, so it does not establish full `doas-rs` equivalence.

The approval and prior guest evidence cover virtual x86-64 only. They do not
cover aarch64, real hardware, or a compositor losing a real display device.
LAP-254 retains both service approvals, incumbent compatibility, installed
drills, fresh census, DHCP and memory gates, plus the existing install, audio
and font holds. Any package, runtime or candidate change requires the relevant
review and evidence to be refreshed; no deployment is authorized here.
