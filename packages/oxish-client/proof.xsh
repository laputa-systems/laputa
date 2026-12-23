##! Artifact proof for the oxish-client package: target ELF checks and the options git and usr pass to `ssh`.
##! The oxish package's proof runs this client against a server.
use pm.proof
use pm.util as pm_util

proc main(rootfs = p"/rootfs") [fs, process, env, error] {
  proof.package_metadata(rootfs, "oxish-client")
  for tool in ["ssh", "oxish-scp", "oxish-sftp"] {
    proof.target_elf(rootfs, fp"usr/bin/{tool}", "oxish-client")
  }

  if pm_util.build_arch()? != pm_util.target_arch()? {
    print f"oxish-client ok: cross-built {pm_util.target_arch()?}"
    return
  }

  let resolved = run.text fp"{rootfs}/usr/bin/ssh" "-F" none "-o" "SendEnv=GIT_PROTOCOL" "-o" "BatchMode=yes" "-p" 2222 "-G" "git@host.example"
  for line in ["user git", "hostname host.example", "port 2222"] {
    proof.ensure(line in resolved.lines(), "proof-oxish-client", f"ssh -G lacks {line}: {resolved.trim()}")
  }

  print "oxish-client ok: ssh accepts git's options and resolves user, host and port"
}
