##! A target root without trust state seeds its trust store from pinned package seeds.
use trust.store as trust_store
use trust.update as trust_update

proc stage_target(ctx: TestContext, name: Str) -> Result[Path, Error] {
  let root = test.temp_dir(ctx, name:)?
  let seed_bundle = fp"{root}/usr/share/laputa/trust/seed/ca-certificates.crt"
  let seed_policy = fp"{root}/usr/share/laputa/trust/seed/trust-policy"
  let key_path = fp"{root}/etc/laputa/trust-update-key"
  for parent in [seed_bundle.parent, key_path.parent, fp"{root}/etc/ssl/certs"] {
    parent.mkdir()
  }

  seed_bundle.write(p"packages/ca-certificates/files/cacert.pem".read_bytes()?)
  seed_policy.write(p"packages/ca-certificates/files/trust-policy".read_bytes()?)
  key_path.write(bytes.from_text("0123456789abcdef0123456789abcdef"))
  fp"{root}/etc/ssl/certs/ca-certificates.crt".symlink(to: p"../../../var/lib/laputa/trust/active/ca-certificates.crt")
  fp"{root}/etc/laputa/trust-policy".symlink(to: p"../../var/lib/laputa/trust/active/trust-policy")
  root
}

test trust_bootstrap_seeds_fresh_target_trust_from_package_seeds [fs, error] { |ctx|
  let root = stage_target(ctx, "trust seed")?
  let generation = trust_store.trust_store_bootstrap_from_seeds(root)?
  assert generation == "1"
  assert trust_store.trust_store_read_active(trust_store.trust_store_paths(root))? == "1"
  assert fp"{root}/var/lib/laputa/trust/accepted".read_text()? == "1\n"
}

test trust_bootstrap_reports_functional_generation_one_status [fs, time, error] { |ctx|
  let root = stage_target(ctx, "trust status")?
  let _ = trust_store.trust_store_bootstrap_from_seeds(root)?
  let status = trust_update.trust_status(root)?
  assert status.generation == "1"
  assert status.provenance == "package-seed"
}

test trust_bootstrap_refuses_and_keeps_a_damaged_accepted_generation [fs, error] { |ctx|
  let root = stage_target(ctx, "trust damaged accepted")?
  let generation = trust_store.trust_store_bootstrap_from_seeds(root)?
  let paths = trust_store.trust_store_paths(root)
  assert trust_store.trust_store_read_accepted(paths)? == generation
  let bundle = fp"{trust_store.trust_store_generation_dir(paths, generation)}/{trust_store.TRUST_BUNDLE_NAME}"
  bundle.write("damaged\n")
  paths.active.remove()

  assert trust_store.trust_store_bootstrap_from_seeds(root) is Err(_)
  assert bundle.read_text()? == "damaged\n"
}
