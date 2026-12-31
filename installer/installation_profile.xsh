##! Explicit installer choices and their current candidate profile identities.

## The two candidate systems offered by the combined installer.
export enum InstallerProfile { Server, Desktop }

## The selection or its payload identity is invalid.
export error InstallationProfileError = Unknown(value: Str) | Mismatch(expected: Str, actual: Str)

## Parse an explicit installer choice.
export pure installation_profile_parse(value: Str) -> Result[InstallerProfile, Error] {
  match value {
    "server" => Ok(Server)
    "desktop" => Ok(Desktop)
    else => Err(InstallationProfileError.Unknown(value:))
  }
}

## Return the external spelling of a choice.
export pure installation_profile_name(selection: InstallerProfile) -> Str {
  match selection {
    Server => "server"
    Desktop => "desktop"
  }
}

## Return the existing profile used to build the chosen candidate.
export pure installation_profile_candidate(selection: InstallerProfile) -> Str {
  match selection {
    Server => "qemu-maintained"
    Desktop => "qemu-workstation"
  }
}

## Require the selected candidate's profile identity in the payload manifest.
export pure installation_profile_require_candidate(selection: InstallerProfile, profile: Str) -> Result[Unit, Error] {
  let expected = installation_profile_candidate(selection)
  if profile != expected {
    return Err(InstallationProfileError.Mismatch(expected:, actual: profile))
  }
}
