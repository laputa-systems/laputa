##! Run make targets with XSH_ROOT set to the source snapshot of the pinned XSH commit.
##!
##!     .out/host/ARCH/xsh ci/with-snapshot.xsh -- TARGET...
use infra.asterinas.xsh_source

cli main(...targets: List[Str]) [fs, process, env, error] {
  let root = fs.cwd()?
  let snapshot = xsh_source.prepare(root)?.snapshot
  let argv = ["make", "--no-print-directory", f"XSH_ROOT={snapshot}", @targets]
  let status = process.run(process.command_argv(process.which("make")?, argv, root))?
  fail f"make {targets.join(" ")} failed" unless status.ok
}
