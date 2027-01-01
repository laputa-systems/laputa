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
to the package in the candidate below, and the fresh generation records the
same package and runtime artifacts. I confirm the applicability of the existing
public U5 approval to the installed service artifacts on virtual x86-64. This
is an independent reconciliation of that approval, not a new security
investigation or a claim of general incumbent equivalence. The observed
compatibility differences do not block the shipped virtual policies and uses
described below; they do limit custom policies. LAP-254 and promotion remain
held pending their separate requirements.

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

`b3a98612` merges later master changes after `57e0f431`, including installed
lifecycle modules and installer changes. A fresh build and installed run at
`b3a98612` produced generation
`e2c8659cee1643cfe29c9317b0dedf61292aec89e96b9aff9492cb2debb55eae`.
All five files in its `SHA256SUMS` verified, including disk image SHA-256
`0744babea239d1088aee7ef42c6a3a244080c01812b28e4e90b1804d43d207f8`
and generation receipt SHA-256
`496c3a4586970bae44585727016c3b2a695dd6d0a12dfb59eca9dc888817e5af`.
The installer log reports that same receipt verified and installation complete.
The fresh generation manifest records the same privilege and XSH artifact keys
as the previous generation. The privilege payload SHA-256 is
`05bb906b24e466554676510a3fecabde551ea8630ed0bdbe40187304bd4e7818`;
the old and new package payloads hash identically, as do the baselayout,
xinit and XSH payloads. Package metadata's service file hashes match the
candidate source. I compared the extracted root filesystem byte for byte with
the installed target's root partition, then independently hashed its extracted
files against package payloads: all 15 checked files match, including the eight
privilege scripts, their xinit service, XSH, xinit and the seat files. The
installed `doas` symlink has the packaged target. This does not compare every
file in the installation.

The fresh installed run reported a locked start, refusal of a wrong password,
unlock and a terminal. Its `workstation_doas` drill passed in 89,102 ms,
including the refusals, confinement, terminal, policy, password and restart
checks described below. The fresh census identifies the new generation,
records the service and unlock helper executing, and reports 115,243 KiB idle
PSS. These runs were performed by the integrator; I checked their output and
the referenced generation, not a separate guest run.

Against the candidate source, the pinned release's `xsht test
tests/system/doas.xsh` passed 15/15 on Linux x86-64. The host XSH release
stamp matches the pinned x86-64 release archive checksum in
`ci/xsh-release.sums`. This test is a regression control; it is not an
installed proof or a substitute for the independent security review.

## Boundaries and compatibility

The client is unprivileged; a root xinit service accepts wheel socket callers,
uses kernel identity, checks root-controlled policy and authenticates when
required before launch. Unlock uses a separate socket and is independent of
command policy.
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

The incumbent recipe pins `doas-rs` `cb97bed0ab617c73f272f7a6794e442ac54cc9a9`.
Its source and documented behavior provide this comparison. Both use last matching policy rules and ordered supplementary
files. The incumbent supports quoted and escaped policy words, `persist`,
`keepenv`, `setenv`, `nolog` and `-L`; the candidate does not implement those
effects, accepts no policy quoting and has no `-L`. The incumbent rejects an
existing supplementary policy directory with no matching files; the candidate
accepts an empty directory. The incumbent uses the sanitized caller PATH for
unrestricted rules and refuses interactive execution when the kernel leaves
TIOCSTI enabled; the candidate uses system search directories and a separate
terminal when appropriate. These are compatibility differences, not evidence
of equivalent behavior for all policies and callers.

I ran unprivileged `-C` comparisons with the incumbent package key
`4405b1e83d7331737928017d6fa92e099aa13be9c8e06135ee12f30fd8f52ccc`
and binary SHA-256
`2a5e8df560e0726c917830cd8be341faf9ba1521dc16bd26439faa70b8c3f77c`.
As a wheel user, both returned `permit nopass` for `id`, drives and Wi-Fi under
the shipped base policy; under the installer's password policy both returned
`permit` for `id` and `permit nopass` for the two exact root helpers. Controls
also matched on no-match, rule order, target, numeric identity, password,
exact arguments, extra arguments, comments and malformed input. Diagnostics
for malformed input differ. A quoted command was accepted by the incumbent
and rejected by the candidate; a rule combining `persist` and `nopass` was
rejected by the incumbent but accepted by the candidate. The latter is an
authorization difference for such a custom policy. Neither form appears in
the shipped base or installer policy. These checks evaluate policy only; they
do not exercise the incumbent's privileged execution or its installed session.

Compatibility is deliberately narrower than a general `doas-rs` replacement:
only wheel members can reach the command socket; `persist`, `keepenv`,
`setenv` and `nolog` are accepted but do not grant their usual effects; each
command authenticates anew when required and receives a restricted environment;
logging has the known exception described above. Commands use a separate
terminal when appropriate, preserve exit status, and survive service restart;
client termination sends TERM. The lock can be delayed by another program of
the same user. The virtual profile calls the two root helpers with `-n` and
no arguments; the installed drill exercised both, interactive authentication,
unlock, refusals, confinement and restart. The `-C` comparisons and installed
drill support those bounded uses; they do not demonstrate behavior for arbitrary
administrator policies or a paired incumbent execution. Within that stated
virtual scope I find no remaining U5 compatibility blocker. LAP-265 remains
open for the identified test coverage and logging limits.

The approval and guest evidence cover virtual x86-64 only. They do not
cover aarch64, real hardware, or a compositor losing a real display device.
LAP-254 retains both service approvals, incumbent compatibility, installed
drills, fresh census, DHCP and memory gates, plus the existing install, audio
and font holds. Any package, runtime or candidate change requires the relevant
review and evidence to be refreshed; no deployment is authorized here.
