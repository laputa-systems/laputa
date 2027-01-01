##! Build the production generations that supply one installer.
use installer.installation_profile as installation
use system.cli as laputa_cli

## Return the required profiles in build order.
export pure candidates(profile: Str) -> List[Str] {
  if profile == "combined" {
    [installation.installation_profile_candidate(.Server), installation.installation_profile_candidate(.Desktop)]
  } else {
    [profile]
  }
}

proc main(...argv: List[Str]) [fs, process, net, env, time, error] {
  guard argv.len() == 1 else { fail "usage: build_profiles.xsh PROFILE" }
  for profile in candidates(argv[0]) {
    laputa_cli.dispatch(["build", profile])
  }
}
