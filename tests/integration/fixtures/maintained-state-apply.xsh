##! Provision a maintained state staging tree through first_boot.apply.
##! The harness formats the result as the state disk. The authorized key is
##! a test-only public key; no secret ever enters the tree.
use system.first_boot

proc main(root: Str, repo_key: Str = "") {
  let document = fp"{path.absolute(process.script_path()?)?.parent()}/first-boot.document".read_text()?
  let provisioned = if repo_key == "" { document } else { document + f"\nrepo-key {repo_key}\n" }
  first_boot.apply(Path(root), provisioned)
  print "applied"
}
