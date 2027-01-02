##! Artifact proof for the epsh package: a static executable and the ulimit-then-exec wrapper XSH's fd-limit tests run.
use pm.proof
use pm.util as pm_util

proc main(rootfs = p"/rootfs") [fs, process, env, error] {
  proof.package_metadata(rootfs, "epsh")
  proof.target_elf(rootfs, p"usr/bin/epsh", "epsh")
  let epsh = fp"{rootfs}/usr/bin/epsh"
  let image = elf.inspect(epsh)?
  proof.ensure(image.interpreter == "", "epsh-static", f"epsh requests {image.interpreter}")
  proof.ensure(image.needed.is_empty(), "epsh-static", f"epsh needs {image.needed.join(" ")}")

  if pm_util.build_arch()? != pm_util.target_arch()? {
    print f"epsh ok: cross-built {pm_util.target_arch()?}"
    return
  }

  let limits = run.text $epsh "-c" "ulimit -Sn 27 && ulimit -Hn 27 && exec \"$@\"" "limited" $epsh "-c" "ulimit -Sn; ulimit -Hn"
  proof.ensure(limits == "27\n27\n", "epsh-ulimit", f"ulimit did not survive exec: {limits}")
  let started = run.text $epsh "-c" "unset PWD && exec \"\$@\"" "unset" $epsh "-ulc" "printf '%s %s' \"\$PWD\" \"\$1\"" login argument
  proof.ensure(started == f"{fs.cwd()?} argument", "epsh-startup", f"a login command without PWD in its environment printed {started}")
  print "epsh ok: ulimit then exec, PWD at startup, login command"
}
