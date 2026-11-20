# Core review findings

### Include proof input mode in the profile identity
- Priority: P3
- Area: Profile identity
- Where: `system/types.xsh:15`, `system/profile.xsh:115`, `system/qemu.xsh:556`, `system/cli.xsh:122`, `tests/system/profile.xsh:148`
- Problem: The profile digest claims to cover all semantic fields and is printed with `laputa plan`, but omits `proof.input_mode`. Two otherwise identical profiles with `ProofPlain` and `ProofModifiers` therefore print the same identity even though the QEMU proof injects different input. This makes the reported identity unable to distinguish different proof behavior; the existing digest test changes CPU and GPU only.
- Recommendation: Include a stable representation of the input mode in the canonical digest and check that changing only that mode changes the digest. Acceptance: a focused profile test proves the two modes have different digests while repeated digesting of the same profile remains deterministic.
- Fix with: single-source-of-truth
- Effort: S

## Not covered

- Review sampled PM recipe and catalog boundaries, profile validation and identity, installer disk identity and package source metadata; it did not exhaust every recipe, service, installer path, or historical consumer.
- No package build, VM boot, network operation, root operation, or full test suite was run. No runtime proof of multi-disk installer behavior was attempted.
- The accepted `source_mirror` recipe field is carried into `Package` but no production reader was found (`pm/recipe.xsh:253`, `pm/types.xsh:440`); its historical or external consumers were not established, so it is not filed as dead code.

## Tickets observed fixed or drifted

- None established in the sampled areas.
