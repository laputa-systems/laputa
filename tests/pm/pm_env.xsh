##! PM's pkg-config environment for Meson builds.
use pm.env as pm_env

test pkg_config_context_reads_the_target_root_and_runs_tools_from_the_build_root [env, error] {
  let system = f"{pm_env.libdir}/pkgconfig:/usr/share/pkgconfig"
  for {target_root, path, libdir, sysroot, libraries} in [
    {target_root: "", path: system, libdir: system, sysroot: "", libraries: "/build/usr/lib"},
    {target_root: "/", path: system, libdir: system, sysroot: "", libraries: "/build/usr/lib"},
    {
      target_root: "/target",
      path: f"/target/usr/lib/pkgconfig:/target/usr/share/pkgconfig:{system}",
      libdir: "/target/usr/lib/pkgconfig:/target/usr/share/pkgconfig",
      sysroot: "/target",
      libraries: "/target/usr/lib:/build/usr/lib",
    },
  ] {
    env ({LAPUTA_ROOT: target_root, XSH_PM_BUILD_ROOT: "/build"}) {
      let context = pm_env.pkg_config_context()
      assert context.pkg_config_path == path
      assert context.pkg_config_libdir == libdir
      assert context.pkg_config_sysroot == sysroot
      assert context.ld_library_path == libraries
    }
  }
}
