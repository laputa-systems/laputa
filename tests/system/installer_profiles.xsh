use installer.installation_profile as installation
use installer.payload
use system.profile

test test_candidate_selection_matches_real_profile_inputs [fs, error] {
  for entry in [
    {selection: "server", candidate: "qemu-maintained"},
    {selection: "desktop", candidate: "qemu-workstation"},
  ] {
    let selected = installation.installation_profile_parse(entry.selection)?
    assert installation.installation_profile_name(selected) == entry.selection
    assert installation.installation_profile_candidate(selected) == entry.candidate
    let actual = profile.load_system_profile(entry.candidate, p"profiles")?
    assert actual.name == entry.candidate
    installation.installation_profile_require_candidate(selected, actual.name)
  }
}

test test_payload_manifest_identity_must_match_selection [fs, error] { |ctx|
  let file = test.temp_dir(ctx, name: "installer-profile")? / "payload.json"
  let manifest: payload.PayloadManifest = {
    format: payload.payload_format,
    profile: "qemu-workstation",
    image_bytes: 1,
    image_sha256: "image",
    receipt_sha256: "receipt",
    pack: null,
  }
  payload.payload_write(file, manifest)
  let read = payload.payload_read(file)?
  installation.installation_profile_require_candidate(installation.installation_profile_parse("desktop")?, read.profile)
  assert installation.installation_profile_require_candidate(installation.installation_profile_parse("server")?, read.profile) is Err(_)
}

test test_selection_rejects_unknown_and_mismatched_manifest_identity [error] {
  for invalid in ["", "Server", "qemu-maintained", "desktop ", "other"] {
    assert installation.installation_profile_parse(invalid) is Err(installation.InstallationProfileError.Unknown {..}), invalid
  }
  let server = installation.installation_profile_parse("server")?
  let desktop = installation.installation_profile_parse("desktop")?
  assert installation.installation_profile_require_candidate(server, "qemu-workstation") is Err(installation.InstallationProfileError.Mismatch {..})
  assert installation.installation_profile_require_candidate(desktop, "qemu-maintained") is Err(installation.InstallationProfileError.Mismatch {..})
  assert installation.installation_profile_require_candidate(server, "other") is Err(installation.InstallationProfileError.Mismatch {..})
}
