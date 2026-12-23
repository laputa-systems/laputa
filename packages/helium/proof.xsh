##! Artifact proof for the Helium package: release identity, bundled closure,
##! launcher and runtime version from the staged musl loader.
use pm.proof
use pm.util as pm_util

proc needed_of(root: Path, rel: Path) [fs, process, env, error] -> Result[List[Str], Error] {
  let info = elf.inspect(fp"{root}/{rel}")?
  Ok(info.needed)
}

proc main(root = p"/rootfs") [fs, process, env, error] {
  proof.package_metadata(root, "helium")
  proof.target_elf(root, p"usr/lib/helium/helium", "helium")

  let manifest = json.read(fp"{root}/usr/lib/helium/package-manifest.json")?.require(Record)?
  proof.ensure(manifest.get("product")?.require(Str)? == "helium", "proof-helium", "release manifest is not the Helium product")
  proof.ensure(manifest.get("product_version")?.require(Str)? == proof.package_version(root, "helium")?, "proof-helium", "release manifest version differs from the recipe")
  proof.ensure(manifest.get("architecture")?.require(Str)? == "amd64", "proof-helium", "release manifest is not amd64")

  let needed = needed_of(root, p"usr/lib/helium/helium")?
  let listed = needed.join(" ")
  proof.ensure("libc.musl-x86_64.so.1" in needed, "proof-helium", f"helium does not link the musl loader: {listed}")
  for forbidden in ["libc.so.6", "libstdc++.so.6", "libgcc_s.so.1", "libgtk-3.so", "libX11.so.6", "libdbus-1.so.3", "libpulse.so.0", "libpipewire-0.3.so.0"] {
    proof.ensure(! (forbidden in needed), "proof-helium", f"helium directly needs {forbidden}: {listed}")
  }

  let readelf = proof.readelf_tool()?
  let sandbox_mode = fp"{root}/usr/lib/helium/chrome_sandbox".metadata()?.mode % 4096
  proof.ensure(sandbox_mode == 0o4755, "proof-helium", f"chrome_sandbox mode is {sandbox_mode}, expected 4755")

  let dynamic = run.text $readelf "-d" fp"{root}/usr/lib/helium/helium"
  proof.ensure("(RPATH)" not in dynamic and "(RUNPATH)" not in dynamic, "proof-helium", "helium has a private library search path")

  let launcher = fp"{root}/usr/bin/helium"
  proof.ensure(launcher.exists()?, "proof-helium", "missing /usr/bin/helium launcher")
  let script = launcher.read_text()?
  proof.ensure(script.starts_with("#!/bin/xsh\n"), "proof-helium", "launcher is not an XSH script")
  proof.ensure("/usr/lib/helium" in script and "LD_LIBRARY_PATH" in script and "FONTCONFIG_FILE" in script, "proof-helium", "launcher does not select the bundle environment")

  let loader_path = fp"{root}/etc/ld-musl-x86_64.path"
  proof.ensure(loader_path.exists()?, "proof-helium", "missing musl loader path entry")
  proof.ensure("/usr/lib/helium/lib" in loader_path.read_text()?, "proof-helium", "loader path does not name the bundled library directory")

  if pm_util.build_arch()? != pm_util.target_arch()? {
    print f"helium ok: cross-built {pm_util.target_arch()?}"
    return
  }

  let binary = fp"{root}/usr/lib/helium/helium"
  let os = system.uname()?
  let dynlinker = fp"{root}/usr/lib/ld-musl-{os.machine}.so.1"
  env ({
    LD_LIBRARY_PATH: fp"{root}/usr/lib/helium/lib".display(),
    FONTCONFIG_FILE: fp"{root}/usr/lib/helium/fontconfig/helium.conf".display(),
    FONTCONFIG_PATH: fp"{root}/usr/lib/helium/fontconfig".display(),
  }) {
    let version = run.text $dynlinker $binary "--version"
    proof.ensure("Helium 0.20.3.1" in version and "Chromium 156.0.8078.79" in version, "proof-helium", f"unexpected helium --version: {version.trim()}")
  }
  print "helium ok: Helium 0.20.3.1 links musl and its bundled closure, XSH launcher selects the bundle"
}
