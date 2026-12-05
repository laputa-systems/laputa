# LAP-112: Migrate package snapshot and trust release signing

Status: draft

## Summary

Laputa needs a migration plan for the keys that authorize package snapshots and certificate-trust releases. The migration must preserve rollback protection through cutover and offline recovery.

## Motivation

The [snapshot verifier](../../pm/repo_snapshot.xsh) accepts a signature from any provisioned Ed25519 key. The [trust release verifier](../../trust/release.xsh) accepts a signature from one provisioned Ed25519 key. The [trust key ceremony](../CERTIFICATE-TRUST.md#key-ceremony) provisions that key independently of signed releases. These authorization paths have their own keys and verification policy.

## Design

Provision the successor verifier and keys through an independently trusted path. The verifier enforces a locally configured minimum signing policy and authenticates the exact metadata bytes. A transition that claims hybrid authentication requires a valid signature from each required algorithm. Bound input sizes and bind each key to its algorithm.

Carry forward the accepted generation and time floors. Offline recovery restores a verifier and trusted keys that enforce at least the cutover policy. Qualify admission, rejection of legacy-only authorization after cutover, malformed or mismatched signatures, persistence through reboot, rollback rejection, and offline recovery.

## Alternatives considered

One option is a coordinated switch to a successor algorithm after provisioning all consumers. Another is a staged cutover with dual signatures during the transition. The staged option needs an explicit policy change because snapshot key rotation currently allows either provisioned key to authorize a release.

## Open questions

- Which independently trusted channel can provision verifier and key updates to installed systems?
- Which successor signature scheme and transition can the supported profiles qualify?
- Can PM and certificate trust share an envelope while retaining their independent keys and authorization policies?

## Decision

Pending review of provisioning and recovery. The signature format and algorithm remain open.
