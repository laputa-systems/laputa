##! Point REPO_ROOT/.out/xsh-target at the build directory for one source snapshot. Usage: xsh infra/asterinas/select-xsh-target.xsh -- REPO_ROOT SOURCE_INPUTS_SHA256
use xsh_source

cli main(repo_root: Path, inputs_sha256: Str) [fs, error] {
  xsh_source.select_target(repo_root.resolve()?, inputs_sha256)
}
