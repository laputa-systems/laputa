##! Resolve today's graphics consumers without confusing build inputs with installed packages.
use pm.catalog
use pm.graph
use pm.types as pm_types
use system.profile
use system.types

proc runtime(value: pm_types.PackageCatalog, roots: List[Str]) -> Result[List[Str]] {
  graph.runtime_closure(value, roots)?
}

test test_current_targets_resolve_candidate_and_existing_profiles [fs, env, error] {
  let terminal = profile.load_system_profile("qemu-tinyland-terminal", p"profiles")?
  let xtty = profile.load_system_profile("qemu-xtty", p"profiles")?
  let workstation = profile.load_system_profile("qemu-workstation", p"profiles")?
  for target in [pm_types.X86_64LinuxMusl, pm_types.Aarch64LinuxMusl] {
    let arch = pm_types.pm_target_arch(target)
    let packages = catalog.load_for_target(p".", target)?
    let terminal_closure = runtime(packages, profile.runtime_roots(terminal, arch))?
    let xtty_closure = runtime(packages, profile.runtime_roots(xtty, arch))?
    let workstation_closure = runtime(packages, profile.runtime_roots(workstation, arch))
    let candidate = runtime(packages, [@profile.runtime_roots(xtty, arch), "tinyland-launcher"])?
    assert "mesa" in terminal_closure, arch
    if arch == "x86_64" {
      assert "mesa" in workstation_closure?, arch
    } else {
      match workstation_closure {
        Err(error) => assert "graph root chromium is unavailable" in error.message
        Ok(_) => fail "aarch64 workstation unexpectedly resolved"
      }
      assert "chromium" not in catalog.package_names(packages)
    }
    assert "mesa" not in xtty_closure, arch
    assert "tinyland-launcher" not in xtty_closure, arch
    for name in ["tinyland", "xtty", "tinyland-launcher"] {
      assert name in candidate, f"{arch}: {name}"
    }
    for name in ["mesa", "mesa-venus", "ghostty-custom", "chromium", "play"] {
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
  let launcher_proof = p"packages/tinyland-launcher/proof.xsh".read_text()?
  assert "image.interpreter == \"\"" in launcher_proof
  assert "image.needed.is_empty()" in launcher_proof
  assert "\"img\"" in launcher_proof
  let browser_proof = p"packages/chromium/proof.xsh".read_text()?
  for evidence in ["libgbm.so.1", "libEGL.so.1", "libGLESv2.so.2", "verify_bundle_closure(root)", "verify_one_mesa(root)"] {
    assert evidence in browser_proof, evidence
  }
  let mesa_proof = p"packages/mesa/proof.xsh".read_text()?
  assert "usr/share/vulkan/icd.d/lvp_icd.json" in mesa_proof
  assert "libvulkan_lvp.so" in mesa_proof
}

test test_current_profile_gates_do_not_claim_to_exclude_mesa [fs, error] {
  let value = profile.load_system_profile("qemu-xtty", p"profiles")?
  assert profile.forbidden_runtime_packages(value, ["mesa", "mesa-venus"]) == []
  for soname in ["libEGL.so.1", "libGLESv2.so.2", "libgbm.so.1", "libvulkan_lvp.so", "libvulkan_virtio.so"] {
    assert !profile.soname_is_forbidden(value, soname), soname
  }
  # A proposed policy can detect those package and SONAME names; this does not
  # detect arbitrary bundled libraries, ICD manifests, dlopen or host rendering.
  let guarded = {...value, forbidden_packages: [@value.forbidden_packages, "mesa", "mesa-venus"], forbidden_sonames: [@value.forbidden_sonames, "libEGL", "libvulkan_lvp"]}
  profile.validate_system_profile(guarded)
  assert profile.forbidden_runtime_packages(guarded, ["mesa", "mesa-venus"]) == ["mesa", "mesa-venus"]
  assert profile.soname_is_forbidden(guarded, "libEGL.so.1")
  assert profile.soname_is_forbidden(guarded, "libvulkan_lvp.so")
  assert value.qemu_gpu == .Virtio2d
}
