##! The reviewed static producers name the recipes this tree builds.
use pm.fingerprint
use pm.recipe
use pm.root
use pm.types
use pm.util

test test_reviewed_static_producers_match_their_recipes [fs, env, error] {
  let repository = fs.cwd()?
  var unmatched = root.static_outputs.keys()
  for row in fs.children(p"packages") {
    continue unless row.kind == "dir"
    for target in [types.X86_64LinuxMusl, types.Aarch64LinuxMusl] {
      if let Ok(pkg) = recipe.load_package_for_target(row.path, target) {
        let id = util.package_id(pkg.name, pkg.ver, pkg.rel)
        if let Ok(producer) = root.static_outputs.get(id) {
          unmatched = [key for key in unmatched if key != id]
          # The digest of xsh covers the built seed, which a source checkout lacks.
          continue when pkg.name == "xsh"
          let arch = types.pm_target_arch(target)
          if let Ok(reviewed) = producer.recipes.get(arch) {
            assert f"{id} {arch} {fingerprint.package_build_input(repository, pkg, target)?}" == f"{id} {arch} {reviewed}"
          }
        }
      }
    }
  }
  assert unmatched == []
}
