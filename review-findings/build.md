# Build, release, dependencies, and operability review

### Bind the host-tools image identity to its package inputs
- Priority: P2
- Area: Build and dependencies
- Where: `seed/Dockerfile.host-tools:1`, `seed/Dockerfile.host-tools:10`, `seed/images.xsh:62`, `seed/images.xsh:100`, `seed/images.xsh:159`, `docs/DEVELOPMENT.md:109`
- Problem: The Alpine base is pinned, but `apk add` resolves unpinned packages from a live repository. The host-tools key hashes only the Dockerfile and platform, and the package-tools key uses that tag, so independent clean fetches at different times can produce different toolchains under the same identities. The saved local image stabilizes one cache but does not identify or distribute its bytes to another builder. That can change package outputs under the same build identity and cause immutable publication to reject a differing payload (`docs/PM.md:398`).
- Recommendation: Pin or distribute the complete host-tools image as a verifiable input and bind downstream identity to its actual content. Acceptance: two clean builders obtain the same verified host-tools image identity from the same declared inputs, and a changed host-tools image changes the package-tools identity.
- Fix with: single-source-of-truth
- Effort: M

### Prevent concurrent publishers from losing index updates
- Priority: P2
- Area: Release publication
- Where: `pm/repo.xsh:250`, `pm/repo.xsh:265`, `pm/repo.xsh:274`, `pm/remote.xsh:355`, `mirror/src/packages.rs:525`, `mirror/src/packages.rs:544`
- Problem: Each publisher reads the complete index, merges locally, then unconditionally replaces it after uploading objects. The mirror mutex serializes individual writes but does not bind a write to the index version read by that publisher. If two publishers read the same index and publish different packages, both can report success while the last index drops the other's row; an offline signer can subsequently sign that incomplete working index. Immutable objects remain, but the dropped release is unavailable through the new signed index until republished.
- Recommendation: Make index updates conditional on the version read, with a conflict and retry or equivalent serialization spanning read and write. Acceptance: two overlapping publishers of different packages either both appear in the final index or one receives a conflict; a retry preserves both rows.
- Fix with: durable-state
- Effort: M

## Not covered

- Package builds, network publication, VM boot, and root operations were outside the lane; reproducibility and recovery were assessed from source and documentation, not exercised.
- Dependency maintenance and transitive weight were sampled from declared manifests and lockfile handling; upstream maintenance and registry availability were not verified offline.
- Standalone firmware installer boot is outside hardware scope (`docs/ROADMAP.md:96`); the documented direct-kernel installer path was sampled (`docs/INSTALLER.md:10`).
- The backup and remote administration paths were sampled, not exhaustively audited; the documented restore drill requires a matching trusted generation (`docs/BACKUP.md:3`, `docs/BACKUP.md:22`).

## Tickets observed fixed or drifted

- None established in this lane. `TODO.md:32` retains the deferred aarch64 bootstrap qualification; this review did not run it.
