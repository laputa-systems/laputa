##! Print the XSH commit infra/asterinas/inputs.lock pins. Usage: xsh seed/locked-xsh.xsh -- REPO_ROOT
use seed.xsh_seed

cli main(root: Path) [fs, error] {
  print (xsh_seed.locked_xsh_commit(root)?)
}
