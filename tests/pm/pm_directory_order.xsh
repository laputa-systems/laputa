##! A payload must not depend on the order in which a filesystem lists a directory. A tmpfs lists the newest entry first, so one tree copied there forwards and backwards has two orders.
use pm.build
use pm.fingerprint
use pm.local
use pm.payload_archive
use pm.recipe
use pm.sources
use pm.types

const SHARED_MEMORY = p"/dev/shm"

type Built = {input: Str, payload: Str, entries: List[types.ArtifactEntry]}

# Copy the tree FROM to TO and create the entries of every directory in the order of their names, or the other way round.
proc copy_in_order(from: Path, to: Path, reversed: Bool) {
  to.mkdir(parents: true)
  let entries = fs.children(from)? |> collect
  for index in range(entries.len()) {
    let entry = entries[if reversed { entries.len() - 1 - index } else { index }]
    let target = fp"{to}/{entry.name}"
    if entry.kind == "dir" {
      copy_in_order(entry.path, target, reversed)
      target.chmod(entry.path.metadata()?.mode.bit_and(0o7777))
    } else if entry.kind == "symlink" {
      target.symlink(to: entry.path.readlink()?)
    } else {
      entry.path.copy(to: target)
      target.chmod(entry.path.metadata()?.mode.bit_and(0o7777))
    }
  }
}

proc listing(directory: Path) -> Result[List[Str], Error] {
  [entry.name for entry in fs.children(directory, stat: false, ordered: false)?]
}

# Build the recipe at RECIPE_DIR below WORK, with the recipe and its sources in one of the two orders.
proc build_in_order(recipe_dir: Path, work: Path, reversed: Bool) -> Result[Built, Error] {
  let pkg_dir = fp"{work}/packages/{recipe_dir.name}"
  copy_in_order(recipe_dir, pkg_dir, reversed)
  let pkg = recipe.load_package(pkg_dir)?
  let input = fingerprint.package_build_input(fs.cwd()?, pkg, types.X86_64LinuxMusl)?
  let staged = fp"{work}/staged"
  staged.mkdir()
  sources.stage_package_sources(pkg, staged)
  let src = fp"{work}/src"
  copy_in_order(staged, src, reversed)
  let dest = fp"{work}/dest"
  let payload = fp"{work}/payload.tar.gz"
  build.build_prepared_package(pkg_dir, src, dest, payload)
  let built = local.load_built_package_from_dest(pkg, f"{pkg.name}-{pkg.ver}-{pkg.rel}", payload, dest)?
  # A recipe creates its output in one order of its own, so PM's own listing of that needs a copy.
  let turned = fp"{work}/turned"
  let packed = fp"{work}/turned.tar.gz"
  copy_in_order(dest, turned, true)
  payload_archive.create(packed, turned, local.collect_archive_paths(turned, pkg.filetree)?)
  assert hash.sha256(packed)?.hex() == hash.sha256(payload)?.hex(), "PM packed the listed order"
  assert local.collect_artifact_entries(turned, pkg.filetree)? == built.metadata_files, "PM recorded the listed order"
  Built(input:, payload: hash.sha256(payload)?.hex(), entries: built.metadata_files)
}

# RECIPE_DIR built in both orders, once the filesystem was seen to list the two copies differently.
proc built_in_both_orders(recipe_dir: Path) -> Result[List[Built], Error] {
  if ! SHARED_MEMORY.is_dir()? { test.skip("there is no /dev/shm to list a directory in two orders") }
  let work = fp"{SHARED_MEMORY}/laputa-directory-order-{random.bytes(8)?.hex()}"
  work.mkdir()
  defer work.remove()
  let forwards = build_in_order(recipe_dir, fp"{work}/forwards", false)?
  let backwards = build_in_order(recipe_dir, fp"{work}/backwards", true)?
  assert listing(fp"{work}/forwards/src")? != listing(fp"{work}/backwards/src")?, "both copies list their entries in one order"
  [forwards, backwards]
}

test test_a_generated_package_does_not_depend_on_directory_order [fs, net, process, env, error] {
  let built = built_in_both_orders(p"packages/baselayout")?
  assert built[0] == built[1]
}

test test_a_c_package_does_not_depend_on_directory_order [fs, net, process, env, error] {
  if process.which("clang") is Err(_) { test.skip("clang is not installed") }
  let built = built_in_both_orders(p"tests/pm/fixtures/directory-order")?
  assert built[0] == built[1]
}

test test_a_recipe_that_uses_the_listed_order_is_seen [fs, net, process, env, error] { |ctx|
  let careless = fp"{test.temp_dir(ctx, name: "careless-recipe")?}/directory-order"
  let _ = fs.copy_tree(p"tests/pm/fixtures/directory-order", careless, parents: true)?
  let text = fp"{careless}/PKGBUILD.xsh".read_text()?
  let start = text.split("export proc build")[0]
  fp"{careless}/PKGBUILD.xsh".write(f"""{start}export proc build(dest: Path) [fs, error] -> Result[Unit, Error] {{
  let sources = [entry.name for entry in fs.children(p".", stat: false, ordered: false)?]
  fp"{{dest}}/usr/lib".mkdir()
  fp"{{dest}}/usr/lib/liborder.a".write(sources.join(" "))
}}
""")
  let built = built_in_both_orders(careless)?
  assert built[0].input == built[1].input
  assert built[0].payload != built[1].payload
}
