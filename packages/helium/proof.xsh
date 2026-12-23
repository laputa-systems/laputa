##! Artifact proof for the Helium package: release identity, bundled closure,
##! launcher and runtime version from the staged musl loader.
use pm.proof
use pm.util as pm_util

const bundle = p"usr/lib/helium"
const musl_loader = "libc.musl-x86_64.so.1"

# RUNPATH entries as directories under root; an entry not relative to $ORIGIN is a failure.
proc search_dirs(root: Path, file: Path, runpath: Str) [error] -> Result[List[Path], Error] {
  let rel = file.relative_to(root)
  return [] when runpath == ""
  collect {
    for entry in runpath.split(":") {
      proof.ensure(entry == r"$ORIGIN" or entry.starts_with(r"$ORIGIN/"), "proof-helium", f"{rel} has the RUNPATH entry {entry}, which is not relative to its own directory")
      yield fp"{entry.replace(r"$ORIGIN", with: file.parent.display())}".normalize()
    }
  }
}

proc verify_bundle_closure(root: Path) [fs, error] -> Result[Int, Error] {
  let bundle_root = fp"{root}/{bundle}".normalize()
  var inspected = 0
  for entry in fs.walk(bundle_root, gitignore: false)? {
    continue unless entry.kind == "file"
    let info = elf.inspect(entry.path)?
    continue when info.type == "not-elf"
    inspected += 1
    let rel = entry.path.relative_to(root)
    proof.ensure(info.rpath == "", "proof-helium", f"{rel} has the RPATH {info.rpath}")
    let dirs = search_dirs(root, entry.path, info.runpath)?
    for name in info.needed {
      continue when name == musl_loader
      var resolved = false
      for dir in dirs {
        resolved = resolved or (dir.starts_with(bundle_root) and (fp"{dir}/{name}".is_file() ?? false))
      }
      proof.ensure(resolved, "proof-helium", f"{rel} needs {name}, which its RUNPATH '{info.runpath}' does not find in the bundle")
    }
  }
  inspected
}

proc main(root = p"/rootfs") [fs, process, env, error] {
  proof.package_metadata(root, "helium")
  proof.target_elf(root, p"usr/lib/helium/helium", "helium")

  let manifest = json.read(fp"{root}/usr/lib/helium/package-manifest.json")?.require(Record)?
  proof.ensure(manifest.get("product")?.require(Str)? == "helium", "proof-helium", "release manifest is not the Helium product")
  proof.ensure(manifest.get("product_version")?.require(Str)? == proof.package_version(root, "helium")?, "proof-helium", "release manifest version differs from the recipe")
  proof.ensure(manifest.get("architecture")?.require(Str)? == "amd64", "proof-helium", "release manifest is not amd64")

  let browser = elf.inspect(fp"{root}/{bundle}/helium")?
  let needed = browser.needed
  let listed = needed.join(" ")
  proof.ensure(musl_loader in needed, "proof-helium", f"helium does not link the musl loader: {listed}")
  proof.ensure(browser.runpath == r"$ORIGIN/lib", "proof-helium", f"helium has the RUNPATH '{browser.runpath}'")
  let elf_files = verify_bundle_closure(root)?
  for forbidden in ["libc.so.6", "libstdc++.so.6", "libgcc_s.so.1", "libgtk-3.so", "libX11.so.6", "libdbus-1.so.3", "libpulse.so.0", "libpipewire-0.3.so.0"] {
    proof.ensure(! (forbidden in needed), "proof-helium", f"helium directly needs {forbidden}: {listed}")
  }

  let sandbox_mode = fp"{root}/usr/lib/helium/chrome_sandbox".metadata()?.mode % 4096
  proof.ensure(sandbox_mode == 0o4755, "proof-helium", f"chrome_sandbox mode is {sandbox_mode}, expected 4755")

  let launcher = fp"{root}/usr/bin/helium"
  proof.ensure(launcher.exists()?, "proof-helium", "missing /usr/bin/helium launcher")
  let script = launcher.read_text()?
  proof.ensure(script.starts_with("#!/bin/xsh\n"), "proof-helium", "launcher is not an XSH script")
  proof.ensure("/usr/lib/helium" in script and "FONTCONFIG_FILE" in script, "proof-helium", "launcher does not select the bundle")
  proof.ensure("GBM_BACKENDS_PATH" in script, "proof-helium", "launcher lets the bundled libgbm load the system's Mesa backend")
  proof.ensure("LD_LIBRARY_PATH" not in script, "proof-helium", "launcher sets a library search path")

  let manifest_files: List[Str] = json.read(fp"{root}/var/lib/xsh-pm/packages/helium/manifest.json")?.require()?
  for file in manifest_files {
    proof.ensure(! file.starts_with("etc/"), "proof-helium", f"package installs etc file {file}")
  }

  if pm_util.build_arch()? != pm_util.target_arch()? {
    print f"helium ok: cross-built {pm_util.target_arch()?}"
    return
  }

  let binary = fp"{root}/usr/lib/helium/helium"
  let os = system.uname()?
  let dynlinker = fp"{root}/usr/lib/ld-musl-{os.machine}.so.1"
  env ({
    FONTCONFIG_FILE: fp"{root}/usr/lib/helium/fontconfig/helium.conf".display(),
    FONTCONFIG_PATH: fp"{root}/usr/lib/helium/fontconfig".display(),
  }) {
    let version = run.text $dynlinker $binary "--version"
    proof.ensure("Helium 0.20.3.1" in version and "Chromium 156.0.8078.79" in version, "proof-helium", f"unexpected helium --version: {version.trim()}")
  }
  print f"helium ok: Helium 0.20.3.1, {elf_files} ELF files need only musl and the bundle, XSH launcher sets no library path"
}
