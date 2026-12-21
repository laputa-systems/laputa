##! Artifact proof for the git package: target ELF checks and an offline repository round trip.
use pm.proof
use pm.util as pm_util

const executables = ["git", "git-shell", "scalar"]

proc git_output(git: Path, exec_path: Path, work: Path, arguments: List[Str]) [fs, process, env, error] -> Result[Str] {
  let environment = {
    HOME: f"{work}",
    GIT_CONFIG_NOSYSTEM: "1",
    GIT_AUTHOR_NAME: "proof",
    GIT_AUTHOR_EMAIL: "proof@laputa.invalid",
    GIT_COMMITTER_NAME: "proof",
    GIT_COMMITTER_EMAIL: "proof@laputa.invalid",
  }
  let argv = [f"{git}", @arguments]
  let out = cd (work) { env (environment) { run.text @argv }? }?
  out.trim()
}

proc main(rootfs = p"/rootfs") [fs, process, env, error] {
  proof.package_metadata(rootfs, "git")

  for tool in executables {
    proof.target_elf(rootfs, fp"usr/bin/{tool}", "git")
  }

  proof.target_elf(rootfs, p"usr/libexec/git-core/git-remote-http", "git")

  if pm_util.build_arch()? != pm_util.target_arch()? {
    print f"git ok: cross-built {pm_util.target_arch()?}"
    return
  }

  let git = fp"{rootfs}/usr/bin/git"
  let exec_path = fp"{rootfs}/usr/libexec/git-core"
  let version = run.text $git "--version"
  proof.ensure(version.trim() == "git version 2.56.0", "git-version", f"unexpected git --version: {version.trim()}")
  let reported = run.text $git "--exec-path"
  proof.ensure(reported.trim() == f"{exec_path}", "git-exec-path", f"git finds its helpers at {reported.trim()}, not {exec_path}")

  tempdir tmp at fp"{rootfs}/var/tmp/proof-git" {
    let source = fp"{tmp}/source"
    let clone = fp"{tmp}/clone"
    source.mkdir()
    clone.mkdir()
    let _ = git_output(git, exec_path, source, ["init", "--quiet", "--initial-branch=main"])?
    fp"{source}/hello.txt".write("hello\n")
    let _ = git_output(git, exec_path, source, ["add", "hello.txt"])?
    let _ = git_output(git, exec_path, source, ["commit", "--quiet", "--message", "proof"])?
    let _ = git_output(git, exec_path, tmp, ["clone", "--quiet", f"{source}", f"{clone}/work"])?
    let cloned = fp"{clone}/work/hello.txt".read_text()?
    proof.ensure(cloned == "hello\n", "git-clone", f"cloned file differs: {cloned}")
    let head = git_output(git, exec_path, fp"{clone}/work", ["rev-parse", "HEAD"])?
    let origin = git_output(git, exec_path, source, ["rev-parse", "HEAD"])?
    proof.ensure(head == origin, "git-clone-head", f"clone HEAD {head} differs from source {origin}")
    print "git ok: version, exec path, offline init, commit and clone"
  }
}
