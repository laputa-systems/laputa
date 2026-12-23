##! PM's pkg-config environment as the C build module's settings.
use pm.env as pm_env
use vmlib.c_build as make

proc xsh_runner() -> Result[Path] {
  let configured = e"XSH_HOST" ?? ""
  return fp"{configured}" when configured != ""
  process.which("xsh")?
}

test pkg_config_flags_come_from_the_target_root_the_pm_environment_names [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "pkg config flags")?
  let runner = xsh_runner()?
  let record = fp"{root}/record"
  fp"{root}/pkg-config".write(
    f"""#!{runner}
fp"{record}".write(f"{{e"PKG_CONFIG_LIBDIR" ?? ""}}\\n{{e"PKG_CONFIG_SYSROOT_DIR" ?? ""}}\\n")
if args == ["--cflags", "libone", "libtwo"] {{
  print "-I/usr/include/example -DEXAMPLE=1"
}} else if args == ["--libs", "libone", "libtwo"] {{
  print "-L/usr/lib/example -lexample"
}} else {{
  error.fail("unexpected pkg-config arguments")?
}}
""",
    mode: 0o755,
  )
  for {target_root, libdir} in [
    {target_root: "", libdir: f"{pm_env.libdir}/pkgconfig:/usr/share/pkgconfig"},
    {target_root: "/target", libdir: "/target/usr/lib/pkgconfig:/target/usr/share/pkgconfig"},
  ] {
    env ({PATH: f"{root}:{e"PATH" ?? ""}", LAPUTA_ROOT: target_root}) {
      let flags = make.pkg_config_flags(pm_env.pkg_config_context()?, ["libone", "libtwo"])?
      assert flags.cflags == ["-I/usr/include/example", "-DEXAMPLE=1"]
      assert flags.libs == ["-L/usr/lib/example", "-lexample"]
    }
    assert record.read_text()? == f"{libdir}\n{target_root}\n"
  }
}
