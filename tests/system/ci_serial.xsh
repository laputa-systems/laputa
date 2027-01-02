##! Negative controls for the serial release boundary.
use ci.serial_release
use pm.catalog
use pm.generation
use pm.plan
use pm.policy
use pm.types

proc serial_plan(repo: Path) [fs, env, error] -> Result[types.BuildPlan, Error] {
  let remote: types.RemoteSnapshot = {target: types.Aarch64LinuxMusl, index_sha256: "serial-remote", packages: []}
  plan.resolve(catalog.load(repo)?, remote, policy.aarch64_docker(), ["execute-app"], false)?
}

test a_serial_release_is_named_by_its_contents_and_not_by_the_commit [fs, env, error] { |ctx|
  let repo = test.temp_dir(ctx, name: "serial-repo")?
  let _ = fs.copy_tree(p"tests/pm/fixtures/execute/packages", fp"{repo}/packages", parents: true, overwrite: true)?
  fp"{repo}/pm".mkdir()
  p"pm/proof.xsh".copy(to: fp"{repo}/pm/proof.xsh")
  let seed = fp"{repo}/manifest.json"
  seed.write("seed 1")
  let empty = generation.overlay_digest(fp"{repo}/no-overlay")?
  let first = serial_plan(repo)?
  let tag = serial_release.release_tag(first, generation.plan(first, ["execute-app"], empty)?, [seed])?

  let _ = fs.copy_tree(fp"{repo}/packages/execute-tool", fp"{repo}/packages/unrelated", parents: true)?
  fp"{repo}/packages/unrelated/PKGBUILD.xsh".write(fp"{repo}/packages/execute-tool/PKGBUILD.xsh".read_text()?.replace("\"execute-tool\"", with: "\"unrelated\""))
  let second = serial_plan(repo)?
  assert second.plan_sha256 != first.plan_sha256
  let second_generation = generation.plan(second, ["execute-app"], empty)?
  assert serial_release.release_tag(second, second_generation, [seed])? == tag

  let overlay = fp"{repo}/overlay"
  overlay.mkdir()
  fp"{overlay}/motd".write("changed")
  assert serial_release.release_tag(second, generation.plan(second, ["execute-app"], generation.overlay_digest(overlay)?)?, [seed])? != tag
  seed.write("seed 2")
  assert serial_release.release_tag(second, second_generation, [seed])? != tag
  seed.write("seed 1")

  let recipe = fp"{repo}/packages/execute-app/PKGBUILD.xsh"
  recipe.write(recipe.read_text()? + "\n# rebuilt\n")
  let third = serial_plan(repo)?
  assert serial_release.release_tag(third, generation.plan(third, ["execute-app"], empty)?, [seed])? != tag
}

test serial_rejects_corrupt_assets_before_upload [fs, process, env, error] { |ctx|
  let dir = test.temp_dir(ctx, name: "release")?
  let entry = path.absolute(p"ci/serial.xsh")?
  let xsh = e"XSH_HOST"?
  cd (dir) {
    p"dist".mkdir()
    for name in ["qemu-serial.tar.xz", "pm-tree.tar.xz", "manifest.json", "inputs.lock", "SHA256SUMS"] {
      fp"dist/{name}".write("damaged")
    }
    env ({GITHUB_SHA: "fixture", SERIAL_TAG: "fixture", GITHUB_REF: "refs/heads/master", PATH: ""}) {
      let result = run.capture --text $xsh $entry -- publish
      assert !result.status.ok
      assert "serial release checksum mismatch" in result.stderr, result.stderr
    }
  }
}
