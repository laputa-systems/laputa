##! Store fault drill, the certificate store: update a machine from its package's certificates,
##! generation 1, to a signed release, generation 2. The verbs are those of
##! store-fault-artifact.xsh; `new` means that the update is finished, `old` that it is not,
##! and either way the machine must have one whole set of certificates and policy to use.
use trust.release as trust_release
use trust.store as trust_store
use trust.update as trust_update

proc issued_at(stage: Path) -> Result[Int] {
  trust_release.release_parse_metadata(fp"{stage}/trust/release/metadata".read_bytes()?)?.issued_at
}

proc seed(root: Path, stage: Path) {
  let bundle = trust_store.seed_bundle_path(root)
  let policy = trust_store.seed_policy_path(root)
  let key = trust_store.provisioned_key_path(root)
  for parent in [bundle.parent, key.parent, trust_store.canonical_bundle_path(root).parent] { parent.mkdir() }
  let _ = fs.copy_file(fp"{stage}/trust/seed-bundle", bundle)?
  let _ = fs.copy_file(fp"{stage}/trust/seed-policy", policy)?
  let _ = fs.copy_file(fp"{stage}/trust/key", key)?
  trust_store.canonical_bundle_path(root).symlink(to: p"../../../var/lib/laputa/trust/active/ca-certificates.crt")
  trust_store.canonical_policy_path(root).symlink(to: p"../../var/lib/laputa/trust/active/trust-policy")
  let _ = trust_store.trust_store_bootstrap_from_seeds(root)?
}

proc check(root: Path, stage: Path) -> Result[Str] {
  let paths = trust_store.trust_store_paths(root)
  let active = trust_store.trust_store_read_active(paths)?
  let source = if active == "2" { fp"{stage}/trust/release/ca-certificates.crt" } else { fp"{stage}/trust/seed-bundle" }
  let policy = if active == "2" { fp"{stage}/trust/release/trust-policy" } else { fp"{stage}/trust/seed-policy" }
  let _ = trust_store.trust_store_reobserve(paths, active, hash.sha256(source)?.hex(), hash.sha256(policy)?.hex())?
  let accepted = trust_store.trust_store_read_accepted(paths)?
  let floor = trust_store.trust_store_read_signed_floor(paths)?
  fail f"accepted generation {accepted} is ahead of active generation {active}" when accepted == "2" and active != "2"
  fail f"signed floor is {floor}" unless floor == 0 or floor == issued_at(stage)?
  if active == "2" and accepted == "2" and floor != 0 { "new" } else { "old" }
}

proc main(verb: Str, root: Path, stage: Path = p"/stage") [fs, process, time, error, io] {
  match verb {
    "seed" => seed(root, stage)
    "write" => {
      let _ = trust_update.trust_update_from_dir_at(root, fp"{stage}/trust/release", issued_at(stage)? + 1)?
    }
    "check" => print f"{check(root, stage)?}"
    "settled" => {
      let status = trust_update.trust_status_at(root, issued_at(stage)? + 1)?
      fail f"an update is pending: {status.pending.require(Str)?}" unless status.pending == "none"
      print f"{check(root, stage)?}"
    }
    else => fail f"unknown verb {verb}"
  }
}

main(@args)?
