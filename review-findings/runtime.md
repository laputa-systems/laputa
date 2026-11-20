# Runtime review

### Make immutable object admission atomic
- Priority: P2
- Area: Mirror publication
- Where: `mirror/src/packages.rs:293`, `mirror/src/packages.rs:305`, `mirror/src/packages.rs:374`, `mirror/src/packages.rs:414`, `mirror/src/s3.rs:427`, `mirror/src/s3.rs:443`, `mirror/src/lib.rs:47`, `pm/remote.xsh:92`
- Problem: Direct and chunked uploads implement `If-None-Match: *` as a separate existence check and unconditional write. Two workers can both observe absence, then both write and receive 201; the latter replaces the first object. The file backend renames over the destination and S3 receives an unconditional PUT. The publisher accepts 201 without comparing bytes, so conflicting concurrent uploads can silently change an allegedly immutable package object and leave an index pointing to different bytes. Existing sequential checks (`mirror/tests/api.rs:830`) do not exercise this interleaving.
- Recommendation: Make conditional creation one atomic storage operation for every backend and both upload paths; report a conflict to the loser. Acceptance: concurrent different-byte conditional uploads to the same absent key yield exactly one success, one conflict, and the winning bytes persist for both direct and chunked uploads.
- Fix with: durable-state
- Effort: M

### Prevent concurrent publishers from losing index updates
- Priority: P2
- Area: Package repository publication
- Where: `pm/repo.xsh:250`, `pm/repo.xsh:253`, `pm/repo.xsh:274`, `mirror/src/packages.rs:525`, `mirror/src/packages.rs:544`, `docs/PM.md:392`
- Problem: Each publisher reads the whole index, merges its own entries, then replaces the whole index. The mirror lock serializes only the final writes, not the read/merge/write transaction. If two publishers read the same starting index and add different packages, both can report success while the second index erases the first package's row. The same race can undo the documented refusal to move a version backwards. Uploaded objects remain, but subsequent working-index consumers and snapshot signing lose the first publication.
- Recommendation: Serialize or condition the whole index update against the version read and retry the merge on conflict, including file remotes. Acceptance: two publishers starting from the same index preserve both disjoint updates and cannot overwrite a newer version with an older one.
- Fix with: durable-state
- Effort: M

### Clean up a direct service start when readiness or status recording fails
- Priority: P2
- Area: xinit service ownership
- Where: `xinit/xinit.xsh:1254`, `xinit/xinit.xsh:1371`, `xinit/xinit.xsh:1399`, `xinit/xinit.xsh:1419`, `xinit/xinit.xsh:1429`, `xinit/xinit.xsh:1444`
- Problem: A direct start spawns the service process group before loading and polling readiness and before reading its start time and writing its status. An error in any of those steps returns without stopping the new group or recording its PID. A subsequent start can launch a second instance, while the original is no longer controlled by its status record. This differs from scanner children, whose session is swept by PID 1 on scanner death (`xinit/xinit.xsh:191`, `xinit/xinit.xsh:616`).
- Recommendation: Retain ownership of the spawned group until status is successfully recorded, and terminate and reap it on each intervening error. Acceptance: inject a readiness or status-write failure after spawn in direct-start mode and verify no service process survives and a later start produces exactly one instance.
- Fix with: lifecycle-concurrency
- Effort: M

## Not covered

- No package builds, VM boots, network operations, root operations, or full suites were run. Findings are based on source and contract inspection; concurrency interleavings and service failure injection were not executed.
- Sampled xinit supervision, QEMU ownership, backup, PM publication and mirror storage; did not exhaustively review all install/remove, guest, infra, xinfra, or on-disk state paths.
- The implicit-state-machine lens produced no ticket with the required checker witness and rejection. Service lifecycle model: `xinit/docs/SUPERVISION.md:23`; publication model: `docs/PM.md:407`; backup model: `docs/BACKUP.md:40`.
- Interrupted snapshot publication has a documented manual retry window (`docs/PM.md:477`); its broader availability tradeoff was not assessed as an additional finding.

## Tickets observed fixed or drifted

- None established from `TODO.md`.
