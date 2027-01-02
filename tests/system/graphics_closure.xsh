##! Resolve today's graphics consumers without confusing build inputs with installed packages.
use pm.catalog
use pm.graph
use pm.types as pm_types
use system.container_build
use system.profile
use system.types

proc runtime(value: pm_types.PackageCatalog, roots: List[Str]) -> Result[List[Str]] {
  graph.runtime_closure(value, roots)?
}

test test_current_targets_resolve_candidate_and_existing_profiles [fs, env, error] {
  let terminal = profile.load_system_profile("qemu-tinyland-terminal", p"profiles")?
  let xtty = profile.load_system_profile("qemu-xtty", p"profiles")?
  let workstation = profile.load_system_profile("qemu-workstation", p"profiles")?
  let reference = profile.load_system_profile("qemu-tinyland-2d", p"profiles")?
  for target in [pm_types.X86_64LinuxMusl, pm_types.Aarch64LinuxMusl] {
    let arch = pm_types.pm_target_arch(target)
    let packages = catalog.load_for_target(p".", target)?
    let terminal_closure = runtime(packages, profile.runtime_roots(terminal, arch))?
    let xtty_closure = runtime(packages, profile.runtime_roots(xtty, arch))?
    let workstation_closure = runtime(packages, profile.runtime_roots(workstation, arch))
    let candidate = runtime(packages, profile.runtime_roots(reference, arch))?
    container_build.container_require_no_forbidden_packages(reference, candidate)
    for name in ["mesa", "mesa-venus", "llvm-static", @if arch == "aarch64" { ["mesa-aurora"] } else { [] }] {
      let added = runtime(packages, [@profile.runtime_roots(reference, arch), name])?
      match container_build.container_require_no_forbidden_packages(reference, added) {
        Ok(_) => fail f"{arch}: accepted {name}"
        Err(problem) => {
          assert name in problem.message, problem.message
          print f"{arch} rejected {name}: {problem.message}"
        }
      }
    }
    assert "mesa" in terminal_closure, arch
    if arch == "x86_64" {
      assert "mesa" in workstation_closure?, arch
    } else {
      match workstation_closure {
        Err(pm_types.PmError.MissingDependency {message}) => assert "chromium" in message, message
        Err(problem) => fail problem.message
        Ok(_) => fail "aarch64 workstation unexpectedly resolved"
      }
      assert "chromium" not in catalog.package_names(packages)
    }
    assert "mesa" not in xtty_closure, arch
    assert "tinyland-launcher" not in xtty_closure, arch
    for name in ["tinyland", "xtty", "tinyland-launcher"] {
      assert name in candidate, f"{arch}: {name}"
    }
    for name in ["mesa", "mesa-venus", "mesa-aurora", "ghostty-custom", "chromium", "play"] {
      assert name not in candidate, f"{arch}: {name}"
    }
    # Adding either known Mesa consumer to the same roots must reveal Mesa.
    assert "mesa" in runtime(packages, [@candidate, "ghostty-custom"])?, arch
    if arch == "x86_64" {
      assert "mesa" in runtime(packages, [@candidate, "chromium"])?, arch
    }
    assert "laputa-efi-stub" in candidate == (arch == "x86_64")
    print f"{arch} candidate runtime: {candidate.join(", ")}"
  }
}

test test_real_package_ownership_and_late_loader_boundaries [fs, env, error] {
  for target in [pm_types.X86_64LinuxMusl, pm_types.Aarch64LinuxMusl] {
    let packages = catalog.load_for_target(p".", target)?
    let by_name = catalog.package_map(packages)
    let launcher = by_name.get("tinyland-launcher")?
    let xtty = by_name.get("xtty")?
    let tinyland = by_name.get("tinyland")?
    let player = by_name.get("play")?
    for program in [p"usr/bin/view", p"usr/bin/see", p"usr/bin/tinyland-launcher"] {
      assert program in [entry.path for entry in launcher.filetree]
    }
    assert p"usr/bin/xtty" in [entry.path for entry in xtty.filetree]
    assert p"usr/bin/tinyland" in [entry.path for entry in tinyland.filetree]
    assert "font-ttf-dejavu-sans" in launcher.runtime_only_deps
    assert "xkeyboard-config" in xtty.runtime_only_deps
    if pm_types.pm_target_arch(target) == "x86_64" {
      assert "mesa" in by_name.get("chromium")?.deps
    }
    assert "vulkan-loader" in player.deps
    # Play needs a separately selected ICD even though its declared package graph
    # does not select Mesa. Absence from the graph does not prove it can render.
    assert "mesa" not in runtime(packages, ["play"])?
  }
}

test test_composed_root_rejects_icd_files_and_driver_names [fs, error] { |ctx|
  let value = profile.load_system_profile("qemu-tinyland-2d", p"profiles")?
  let root = test.temp_dir(ctx, name: "graphics-root")?
  let dir = fp"{root}/usr/share/vulkan/icd.d"
  dir.mkdir()
  container_build.container_require_no_forbidden_sonames(root, value)
  let lib = root / "usr/lib"
  lib.mkdir()
  (dir / "lvp_icd.json").write("{}")
  (lib / "libvulkan_lvp.so").write("fixture driver")
  assert container_build.container_require_no_forbidden_sonames(root, value) is Err(_)
  (dir / "lvp_icd.json").remove()
  (lib / "libvulkan_lvp.so").remove()
  (root / ".gitignore").write("*\n")
  for name in ["lvp_icd.json", "virtio_icd.json", "libvulkan_lvp.so", "libvulkan_virtio.so", "libgallium-26.2.4.so", "libEGL.so.1", "libGLESv2.so.2", "libgbm.so.1"] {
    let file = dir / name
    file.write("fixture, not ELF")
    match container_build.container_require_no_forbidden_sonames(root, value) {
      Ok(_) => fail f"accepted {name}"
      Err(problem) => assert name in problem.message, problem.message
    }
    file.remove()
  }
  # Neither file name is forbidden, so only the ELF metadata can reject these.
  for row in [{fixture: "elf-needs-absolute-libgallium.so", name: "libgallium-26.2.4.so"}, {fixture: "elf-soname-libgbm.so", name: "libgbm.so.1"}] {
    let file = lib / "harmless.so"
    fp"tests/system/fixtures/{row.fixture}".copy(to: file)
    match container_build.container_require_no_forbidden_sonames(root, value) {
      Ok(_) => fail f"accepted {row.fixture}"
      Err(problem) => assert row.name in problem.message, problem.message
    }
    file.remove()
  }
  let link = dir / "libEGL.so.1"
  link.symlink(to: p"missing")
  assert container_build.container_require_no_forbidden_sonames(root, value) is Err(_)
}
