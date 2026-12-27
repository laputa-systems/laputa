##! Fixture whose recipe finds its C sources by listing a directory, as recipes of small C packages do.
use vmlib.c_build as make

## Package name.
export let name = "directory-order"
## Payload kind.
export let package_kind = "payload"
## Package version.
export let ver = "1.0.0"
## Package release.
export let rel = "1"
## No runtime dependencies.
export let deps = []
## No build-host dependencies.
export let mkdeps_host = []
## No build-target dependencies.
export let mkdeps_target = []
## The C sources.
export let upstream_sources = [{source: p"files", kind: "auto", architectures: ["all"], checksums: [{arch: "all", sha256: "SKIP"}]}]
## Declared output.
export let filetree = [{path: p"usr/lib/liborder.a", kind: "file"}]

## Compile every C source and archive the objects in the order of the listing.
export proc build(dest: Path) [fs, process, env, error] -> Result[Unit, Error] {
  let sources = make.discover_sources(p".", ["c"])?
  let compiled = make.compile_c_tasks(process.which("clang")?, "x86_64-linux-gnu", ["-O2", "-ffreestanding"], [], [], p".", sources, p"obj")
  let library = make.link_archive_task(p"ar", compiled.objects, p"obj/liborder.a", compiled.deps)
  make.run_tasks([@compiled.tasks, library], 2)?
  fs.install(library.outputs[0], fp"{dest}/usr/lib/liborder.a", 0o644, parents: true, overwrite: true)
}
