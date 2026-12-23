##! A composed profile links to another profile's overlay entries, and a profile may ship links whose targets come from packages.
use system.container_build

proc copied(ctx: TestContext, source: Path) -> Result[Path, Error] {
  let dest = fp"{test.temp_dir(ctx, name: "overlay copy")?}/overlay"
  container_build.container_copy_overlay(source, dest)
  dest
}

test overlay_copy_resolves_links_into_other_profiles_and_keeps_the_rest [fs, error] { |ctx|
  let profiles = test.temp_dir(ctx, name: "profiles")?
  let base = fp"{profiles}/base"
  let composed = fp"{profiles}/composed"
  fp"{base}/usr/bin".mkdir()
  fp"{base}/usr/bin/tool".write("tool", mode: 0o755)
  fp"{base}/usr/bin/from-package".symlink(to: p"../lib/package/program")
  fp"{composed}/etc".mkdir()
  fp"{composed}/usr".mkdir()
  fp"{composed}/etc/own".write("own")
  fp"{composed}/etc/absolute".symlink(to: p"/run/absolute")
  fp"{composed}/etc/tool".symlink(to: p"../../base/usr/bin/tool")
  fp"{composed}/usr/bin".symlink(to: p"../../base/usr/bin")

  let overlay = copied(ctx, composed)?
  assert fp"{overlay}/etc/own".read_text()? == "own"
  assert fp"{overlay}/etc/absolute".readlink()? == p"/run/absolute"
  assert ! fp"{overlay}/etc/tool".is_symlink()?
  assert ! fp"{overlay}/usr/bin".is_symlink()?
  assert fp"{overlay}/usr/bin/tool".read_text()? == "tool"
  assert fp"{overlay}/usr/bin/tool".metadata()?.mode.bit_and(0o777) == 0o755
  assert fp"{overlay}/usr/bin/from-package".readlink()? == p"../lib/package/program"
}

test overlay_copy_rejects_a_link_that_leaves_the_profiles [fs, error] { |ctx|
  let profiles = test.temp_dir(ctx, name: "profiles")?
  let profile = fp"{profiles}/profile"
  profile.mkdir()
  fp"{profile}/outside".symlink(to: p"../../outside")
  match copied(ctx, profile) {
    Ok(_) => test.fail("a link out of the profiles was copied")
    Err(problem) => assert "leaves the profiles" in problem.message
  }
}

test the_workstation_overlay_carries_the_desktop_and_the_developer_links [fs, error] { |ctx|
  let overlay = copied(ctx, p"profiles/qemu-workstation")?
  assert fp"{overlay}/usr/bin/sh".readlink()? == p"epsh"
  assert ! fp"{overlay}/etc/inittab".is_symlink()?
  assert fp"{overlay}/etc/inittab".read_text()? == p"profiles/qemu-tinyland-ghostty/etc/inittab".read_text()?
}
