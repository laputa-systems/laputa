##! The SSH drill's inputs for a guest: its program and the server of the release the packages pin.
use packages.upstream_pins

## Put git_over_ssh.xsh and the unpacked ssh-build release into STAGING. The release must be in the source cache of the checkout ROOT.
export proc stage_git_over_ssh(root: Path, staging: Path) [fs, error] -> Result[Unit, Error] {
  let sha256 = [item.sha256 for item in upstream_pins.oxish_release_source.checksums if item.arch == "x86_64"][0]
  let cached = fp"{root}/.cache/sources/sha256/{sha256}"
  guard cached.exists()? and hash.sha256(cached)?.hex() == sha256 else { fail "the source cache lacks the pinned oxish release" }
  archive.extract(cached, fp"{staging}/oxish", .Tar)
  fp"{root}/tests/integration/fixtures/git_over_ssh.xsh".copy(to: fp"{staging}/git_over_ssh.xsh")
}
