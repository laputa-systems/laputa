# Trust-update test fixtures

Disposable fixtures for the signed trust-update tests. Nothing here is
trusted by production: production trusts only the provisioned key at
`/etc/laputa/trust-update-key` and releases it verifies.

- `keys/*.public.base64` — disposable Ed25519 verification keys. The matching
  private seeds are deliberately NOT committed; they exist only in the
  generator's scratch directory. `rotation-key` is the rotated package
  key for the LAP-41 rotation proof; it never signs releases under the
  superseded `signing-key`.
- `release-b/`, `release-c/` — signed generations 2 and 3 over modified
  bundles/policies (test roots added, one removed). `metadata.sig` files
  are raw 64-byte Ed25519 signatures.
- `release-d/` — signed generation 4 under `rotation-key` over the seed
  bundle plus both test roots. The simulated OS package update ships the
  rotated key plus these bytes as new seeds, then `trust update` converges
  to generation 4. Releases carry no keys: exactly four files with the same
  metadata, signature, bundle, and policy shape as every other release.
- `release-expired/`, `release-too-far/`, `release-future/`, and
  `release-boundary/` exercise signed validity interval boundaries.
- `release-b-wrongsigned/` — release B metadata signed by the wrong key.
- `release-a-stale/` — signed generation-1 re-statement for replay tests.
- `tls/` — disposable TLS PKI for fixture HTTPS servers (test CAs, server
  certificates, a cross-signed intermediate pair sharing one SPKI, and an
  unblocked control pair). `server-guest.crt` carries an IP SAN for
  10.0.2.2 so QEMU user-mode guests can validate the host fixture server.
  Private `*.key` files ARE committed because the fixture servers need
  them at test time; they are random test-only keys with no production
  relationship. `chain-*.pem` files are server chains (end-entity plus
  intermediates) for the fixture server. `inter.spki-sha256` is the SHA-256
  of the cross-signed intermediate's DER SubjectPublicKeyInfo, which the
  release policies block.

The fixture server is `tests/pm/fixtures/trust-server/fixture-tls`. `make test-pm` builds it in its independent workspace and names it in `LAPUTA_TLS_FIXTURE_BIN`; tests start it through
`tests/pm/fixtures/tls_fixture.xsh`.

`generate-fixtures.sh` makes the signing keys and signs every release with
the Graviola fixture signer in `tests/pm/fixtures/trust-server/fixture-signing`; it rotates all three
keys and rewrites every release together. Rerun it to refresh release
expiries (releases expire at most 90 days after generation);
`TRUST_FIXTURE_NOW=<unix time>` reproduces the metadata of an earlier run.
Never commit a private *signing* seed.

To rotate the test PKI, run:

```sh
cargo test --manifest-path tests/pm/fixtures/trust-server/Cargo.toml -p trust-fixture-pki --test trust_fixture_pki generate_trust_fixture_pki -- --ignored --exact
sh tests/pm/fixtures/trust-update/generate-fixtures.sh
```

The first command uses rcgen and Graviola P-256 keys. The second regenerates
the releases that embed the test roots and pin `tls/inter.spki-sha256`.
