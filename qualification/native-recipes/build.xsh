##! Rebuild the selected PM plan in a new artifact store with each build child confined.
use pm.execute
use pm.plan_json
use pm.store
use pm.types
use seed.images
use seed.world
use seed.xsh_seed

const roots = [
  "vulkan-headers", "zlib", "utf8proc", "expat", "libpng",
  "freetype", "harfbuzz", "libevent", "vulkan-loader",
]

cli main ci(arch: Str) {
  let paths = [
    ".github/workflows/ci.yml", "qualification/native-recipes", "pm/native_build.xsh", "packages/pkgconf",
    @[f"packages/{name}" for name in roots],
  ]
  let changed = run.text git diff --name-only --no-renames "HEAD^1" HEAD "--" @paths
  if changed.is_empty() {
    print "no native recipe changes"
    return
  }
  run make fetch-seed seed
  compare(arch, true)
}

cli main qualify(arch: Str, fetch = false) {
  compare(arch, fetch)
}

proc compare(arch: Str, fetch: Bool) {
  let root = fs.cwd()?
  let selection: List[Str] = collect {
    for name in roots {
      yield @["--package", name]
    }
  }
  world.world_command(root, world.parse_world_args(["plan", "--arch", arch, @selection])?)
  let output = world.world_dir(root, arch)
  let plan = plan_json.read(fp"{output}/plan.json")?
  guard types.pm_target_arch(plan.target) == arch else { fail "wrong native build target" }
  if fetch {
    let xsh = applet.current_exe()?
    let packages = [node.name for node in plan.nodes]
    run $xsh pm.xsh -- sources fetch --repo . --target types.target_text(plan.target) @packages
  }
  let scratch = fp"{root}/.work/tmp"
  scratch.mkdir()
  let handle = fs.tempdir_in(scratch)?
  let work = handle.host_path()?
  let first = fp"{work}/first"
  let second = fp"{work}/second"
  build_once(root, arch, first)
  build_once(root, arch, second)
  for node in plan.nodes {
    let a = store.verify_artifact(first, node.artifact_key)?
    let b = store.verify_artifact(second, node.artifact_key)?
    guard a.payload_sha256 == b.payload_sha256 else { fail f"unreproducible payload {node.name}" }
    print f"reproduced {a.package_id} {a.payload_sha256}"
  }
}

proc build_once(root: Path, arch: Str, location: Path) {
  let value = xsh_seed.xsh_seed_arch(arch)?
  let docker = images.docker_program()?
  let seed = xsh_seed.xsh_seed_require(root, arch)?
  let tag = images.ensure_package_tools(docker, root, value)?
  let id = unix.id()?
  location.mkdir()
  let args = world.world_container_argv(
    docker, root, seed, value, tag, world.world_dir(root, arch), location,
    {uid: id.uid, gid: id.gid},
    ["/bin/xsh", "/src/laputa/qualification/native-recipes/build.xsh", "--", "guest"],
  )
  let status = process.run(process.command_argv(docker, args, root))?
  guard status.ok else { fail "confined build failed" }
}

cli main guest() {
  if let Ok(tool) = process.which("cmake") {
    fail f"unexpected CMake executable {tool}"
  }
  let plan = plan_json.read(p"/output/plan.json")?
  for node in plan.nodes {
    guard node.name != "cmake" and node.remote == null else { fail f"unexpected package input {node.name}" }
  }
  let root = p"/src/laputa"
  let access = types.BuildConfinement(
    read: [
      p"/bin", p"/usr", p"/lib", p"/proc", p"/dev/null", p"/dev/urandom",
      fp"{root}/pm", fp"{root}/packages", fp"{root}/vmlib",
    ],
    write: [],
    tcp: false,
  )
  let built = execute.build_plan(plan, root, p"/artifacts", "", 1, confinement: access)?
  assert built.artifacts.len() == plan.nodes.len()
  print f"confined source build passed for {built.artifacts.len()} packages"
}
