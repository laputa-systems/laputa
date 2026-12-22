##! Print the pinned XSH commit's source snapshot and its build-inputs digest, one per line, for `make test-ci` and the Asterinas scripts.
use xsh_source

cli main() [fs, process, env, error] {
  let root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  let prepared = xsh_source.prepare(root)?
  print $prepared.snapshot
  print $prepared.build_inputs_sha256
}
