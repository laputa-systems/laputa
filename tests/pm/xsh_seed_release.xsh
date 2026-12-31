##! Checks the release-backed seed's asset names and sidecar parsing.
use seed.xsh_seed as xsh_seed

test release_asset_names_follow_the_published_layout [error] { |ctx|
  let tagged = "release-086ec50a9bb82feea909bd6fce8f08732afc6029"
  assert xsh_seed.xsh_seed_release_asset_names(xsh_seed.xsh_seed_arch("aarch64")?, tagged) == [f"xsh-{tagged}-aarch64-linux-musl", f"xsht-{tagged}-aarch64-linux-musl", f"core-{tagged}.tar.xz"]
  assert xsh_seed.xsh_seed_release_asset_names(xsh_seed.xsh_seed_arch("x86_64")?, tagged) == [f"xsh-{tagged}-x86_64-linux-musl", f"xsht-{tagged}-x86_64-linux-musl", f"core-{tagged}.tar.xz"]
}

test release_sidecar_names_follow_the_published_layout [error] { |ctx|
  assert xsh_seed.xsh_seed_release_sidecar_name("xsh-release-t-aarch64-linux-musl") == "xsh-release-t-aarch64-linux-musl.sha256"
  assert xsh_seed.xsh_seed_release_sidecar_name("core-release-t.tar.xz") == "core-release-t.sha256"
}

test sidecar_digest_takes_the_recorded_hash [error] { |ctx|
  assert xsh_seed.xsh_seed_sidecar_digest("abc123  xsh-release-t-aarch64-linux-musl\n") == "abc123"
  assert xsh_seed.xsh_seed_sidecar_digest("") == ""
}
