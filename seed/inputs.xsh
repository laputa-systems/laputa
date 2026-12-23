##! Export the artifacts an installed system starts from, or admit them into this checkout's store.
use seed.bootstrap_inputs
use seed.xsh_seed
use system.docker

const usage = """usage: inputs.xsh export ARCH PLAN DIRECTORY [REBUILD...]
       inputs.xsh admit ARCH DIRECTORY SHA256

export writes the artifacts of the build plan PLAN from this checkout's store to
the new DIRECTORY, without those of the packages REBUILD names, and prints the
sha256 of its manifest. admit copies them into this checkout's store, and
refuses a manifest without that sha256 and any file the manifest does not name.
"""

proc main(command: Str, arch: Str, first: Path, second: Str, ...rebuild: List[Str]) [fs, error] {
  let root = fs.cwd()?
  let store = docker.artifact_store_root(root, xsh_seed.xsh_seed_arch(arch)?.arch)
  match command {
    "export" => print bootstrap_inputs.export_bootstrap_inputs(first, store, fp"{second}", rebuild)?
    "admit" => {
      guard rebuild.is_empty() else { return Err(xsh_seed.SeedError.Usage(usage)) }
      print f"admitted {bootstrap_inputs.admit_bootstrap_inputs(first, second, store)?.join(" ")}"
    }
    else => return Err(xsh_seed.SeedError.Usage(usage))
  }
}
