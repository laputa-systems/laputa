##! Build the production generations that supply one installer.
use installer.installation_profile as installation
use installer.media_host
use system.cli as laputa_cli

## Return the required profiles in build order.
export pure candidates(selection: media_host.MediaSelection) -> List[Str] {
  match selection {
    media_host.CombinedMedia => [installation.installation_profile_candidate(.Server), installation.installation_profile_candidate(.Desktop)]
    media_host.NamedProfile(name) => [name]
  }
}

proc main(...argv: List[Str]) [fs, process, net, env, time, error] {
  guard argv.len() == 1 else { fail "usage: build_profiles.xsh PROFILE" }
  for profile in candidates(media_host.media_selection(argv[0])) {
    laputa_cli.dispatch(["build", profile])
  }
}
