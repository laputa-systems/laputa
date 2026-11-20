# OS boundaries and security review

### Verify Meson wrap source and patch hashes before extraction
- Priority: P1
- Area: gluon / supply-chain security
- Where: `gluon/crates/meson/src/builtins/functions.rs:3178`, `gluon/crates/meson/src/wrap.rs:111`, `gluon/crates/meson/src/wrap.rs:131`, `gluon/crates/meson/src/wrap.rs:175`, `gluon/crates/meson/src/wrap.rs:235`
- Problem: A subproject without a pre-extracted build file automatically invokes wrap download. The file-wrap path downloads or copies an archive and extracts it without checking the wrap's `source_hash`; patch archives likewise bypass `patch_hash`. An attacker controlling a source server, a network path to an HTTP source, or a poisoned cache can supply different build inputs despite a pinned wrap hash, potentially executing attacker-controlled build instructions and contaminating artifacts.
- Recommendation: Require and verify the declared hashes for source and patch archives before extracting either downloaded or cached bytes, and fail closed on mismatch. Acceptance: a subproject wrap with a mismatched source or patch hash fails before extraction and a valid pinned archive succeeds.
- Fix with: security
- Effort: M

### Bound and expire unauthenticated authentication sessions
- Priority: P2
- Area: mirror / availability
- Where: `mirror/src/packages.rs:190`, `mirror/src/webauthn_handlers.rs:142`, `mirror/src/webauthn_handlers.rs:178`, `mirror/src/db.rs:327`, `mirror/src/db.rs:336`
- Problem: Anyone who can reach the production mirror and knows an allowed username can repeatedly call authentication options; each successful request inserts a session and challenge into SQLite. The ten-minute expiry is only a read predicate, and the database code contains no session deletion. Repeated requests grow durable storage indefinitely, eventually exhausting the database filesystem and interrupting authentication or other services on that filesystem.
- Recommendation: Bound outstanding unauthenticated challenges and reclaim expired sessions with their dependent records. Acceptance: repeated options requests cannot grow the session table without bound, and expired challenges are removed while valid challenges remain usable.
- Fix with: security
- Effort: M

### Remove bearer tokens from completed authentication sessions
- Priority: P2
- Area: mirror / credential storage
- Where: `mirror/src/db.rs:141`, `mirror/src/db.rs:149`, `mirror/src/db.rs:155`, `mirror/src/db.rs:358`, `mirror/src/db.rs:366`, `mirror/src/webauthn_handlers.rs:124`, `mirror/src/webauthn_handlers.rs:273`
- Problem: Registration stores the newly issued API bearer token in plaintext in the session row while also returning it directly to the browser; authentication does the same when issuing a replacement. It is cleared only if the optional polling endpoint consumes it, and expired rows are not deleted. A reader of the auth database or its backups can recover a still-valid upload credential even though the token table stores only hashes. The session ID expiry does not revoke the token.
- Recommendation: Eliminate persistent plaintext token storage or implement a bounded, explicitly consumed handoff that cannot leave usable tokens in the database. Acceptance: after either registration or authentication, including abandoned polling and session expiry, the database and its normal persistent records contain no usable bearer token.
- Fix with: security
- Effort: M

## Not covered

- No package builds, VM boots, network access, root operations, or full suites were run. Review sampled source and callers; it did not exhaust every installer, trust, recipe, mirror, or ntpd path. A path-race exploit and crash durability were not exercised.
- All nine `unsafe` blocks found in gluon's Rust sources are in `gluon/crates/ninja/src/build/jobserver.rs:169` through `:258` and are test-only. The two `mkfifo` calls require valid NUL-terminated C strings for the duration of the call; the live `CString` values uphold that invariant. The seven environment mutations require no concurrent environment access by any thread: the local mutex serializes these tests' mutations, but does not establish that no other test or library reads the process environment, so that invariant is unproven. No production gluon unsafe blocks were found. The sampled Laputa ntpd daemon crate forbids unsafe code (`ntpd-rs/ntpd/src/lib.rs:1`); other ntpd changes were not exhaustively audited.
- The requested `../xsh/AGENTS.md` is absent at this worktree location; the sibling repository's guide was read at `/home/josh/repos/laputa-systems/xsh/AGENTS.md` instead. No XSH files were edited.

## Tickets observed fixed or drifted

- None established in this sample.
