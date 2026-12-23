##! Artifact proof for the Chromium package: release identity, library closure,
##! one system Mesa, launcher and runtime version from the staged musl loader.
use pm.proof
use pm.util as pm_util

const bundle = p"usr/lib/chromium"
const musl_loader = "libc.musl-x86_64.so.1"
const linked_mesa = "libgbm.so.1"
const opened_mesa = ["libEGL.so.1", "libGLESv2.so.2"]
const angle = ["usr/lib/chromium/libEGL.so", "usr/lib/chromium/libGLESv2.so"]
const graphics_names = ["libgbm", "libEGL", "libGLES", "libgallium", "libglapi", "libGLdispatch", "libGLX", "libOpenGL", "libGL.", "dri_gbm"]

# RUNPATH entries as directories under root; an entry not relative to $ORIGIN is a failure.
proc search_dirs(root: Path, file: Path, runpath: Str) [error] -> Result[List[Path], Error] {
  let rel = file.relative_to(root)
  return [] when runpath == ""
  collect {
    for entry in runpath.split(":") {
      proof.ensure(entry == r"$ORIGIN" or entry.starts_with(r"$ORIGIN/"), "proof-chromium", f"{rel} has the RUNPATH entry {entry}, which is not relative to its own directory")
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
    proof.ensure(info.rpath == "", "proof-chromium", f"{rel} has the RPATH {info.rpath}")
    let dirs = search_dirs(root, entry.path, info.runpath)?
    for name in info.needed {
      continue when name == musl_loader
      var bundled = false
      for dir in dirs {
        bundled = bundled or (dir.starts_with(bundle_root) and (fp"{dir}/{name}".is_file() ?? false))
      }
      if name == linked_mesa and rel == fp"{bundle}/chrome" {
        proof.ensure(! bundled, "proof-chromium", f"the bundle holds its own {name}")
      } else {
        proof.ensure(bundled, "proof-chromium", f"{rel} needs {name}, which its RUNPATH '{info.runpath}' does not find in the bundle")
      }
    }
  }
  inspected
}

proc package_files(root: Path, name: Str) [fs, error] -> Result[List[Str], Error] {
  json.read(fp"{root}/var/lib/xsh-pm/packages/{name}/manifest.json")?.require()?
}

# Two Mesa builds in one process load each other's drivers, and a GLVND dispatcher would pick a vendor by itself.
proc verify_one_mesa(root: Path) [fs, error] {
  let owned = package_files(root, "mesa")?
  for name in [linked_mesa, @opened_mesa] {
    proof.ensure(f"usr/lib/{name}" in owned and fp"{root}/usr/lib/{name}".exists()?, "proof-chromium", f"Mesa does not provide /usr/lib/{name}")
  }
  for entry in fs.walk(fp"{root}/usr", gitignore: false)? {
    continue when entry.kind == "dir"
    let base = entry.path.name
    continue unless ".so" in base and ! [prefix for prefix in graphics_names if base.starts_with(prefix)].is_empty()
    let rel = entry.path.relative_to(root).display()
    proof.ensure(rel in owned or rel in angle, "proof-chromium", f"{rel} is a graphics library outside the mesa package")
  }
}

# The release manifest lists every file the archive carries, so a text that was dropped or left in the bundle fails here.
proc verify_notices(root: Path, manifest: Record) [fs, error] {
  var texts = 0
  for file in manifest.get("files")?.require(List[Record])? {
    let name = file.get("path")?.require(Str)?
    continue unless name in ["NOTICES.txt", "CORRESPONDING-SOURCE.txt"] or name.starts_with("licenses/")
    let installed = fp"{root}/usr/share/licenses/chromium/{name}"
    proof.ensure(installed.is_file() ?? false, "proof-chromium", f"{name} is not installed under /usr/share/licenses/chromium")
    proof.ensure(hash.sha256(installed)?.hex() == file.get("sha256")?.require(Str)?, "proof-chromium", f"{name} differs from the release")
    texts += 1
  }
  for name in ["NOTICES.txt", "CORRESPONDING-SOURCE.txt", "licenses/chromium/LICENSE"] {
    proof.ensure(fp"{root}/usr/share/licenses/chromium/{name}".is_file() ?? false, "proof-chromium", f"the release has no {name}")
  }
  print f"chromium: {texts} licence files"
}

proc main(root = p"/rootfs") [fs, process, env, error] {
  proof.package_metadata(root, "chromium")
  proof.target_elf(root, p"usr/lib/chromium/chrome", "chromium")

  let version = proof.package_version(root, "chromium")?
  let manifest = json.read(fp"{root}/{bundle}/package-manifest.json")?.require(Record)?
  proof.ensure(manifest.get("product")?.require(Str)? == "chromium", "proof-chromium", "release manifest is not the Chromium product")
  proof.ensure(manifest.get("product_version")?.require(Str)? == version, "proof-chromium", "release manifest version differs from the recipe")
  proof.ensure(manifest.get("architecture")?.require(Str)? == "amd64", "proof-chromium", "release manifest is not amd64")
  proof.ensure(manifest.get("host_requirements")?.require(List[Str])? == [musl_loader, linked_mesa], "proof-chromium", "the release links other host libraries")
  proof.ensure(manifest.get("system_graphics")?.require(List[Str])? == opened_mesa, "proof-chromium", "the release opens other graphics libraries")

  verify_notices(root, manifest)
  let elf_files = verify_bundle_closure(root)?
  verify_one_mesa(root)

  let sandbox_mode = fp"{root}/{bundle}/chrome_sandbox".metadata()?.mode % 4096
  proof.ensure(sandbox_mode == 0o4755, "proof-chromium", f"chrome_sandbox mode is {sandbox_mode}, expected 4755")

  let launcher = fp"{root}/usr/bin/chromium"
  proof.ensure(launcher.exists()?, "proof-chromium", "missing /usr/bin/chromium launcher")
  let script = launcher.read_text()?
  proof.ensure(script.starts_with("#!/bin/xsh\n"), "proof-chromium", "launcher is not an XSH script")
  proof.ensure("/usr/lib/chromium" in script and "FONTCONFIG_FILE" in script, "proof-chromium", "launcher does not select the bundle")
  for name in ["GBM_BACKENDS_PATH", "LD_LIBRARY_PATH", "sandbox"] {
    proof.ensure(name not in script, "proof-chromium", f"launcher mentions {name}")
  }

  for file in package_files(root, "chromium")? {
    proof.ensure(! file.starts_with("etc/"), "proof-chromium", f"package installs etc file {file}")
  }

  if pm_util.build_arch()? != pm_util.target_arch()? {
    print f"chromium ok: cross-built {pm_util.target_arch()?}"
    return
  }

  let binary = fp"{root}/{bundle}/chrome"
  let os = system.uname()?
  let dynlinker = fp"{root}/usr/lib/ld-musl-{os.machine}.so.1"
  env ({
    FONTCONFIG_FILE: fp"{root}/{bundle}/fontconfig/laputa.conf".display(),
    FONTCONFIG_PATH: fp"{root}/{bundle}/fontconfig".display(),
  }) {
    let reported = run.text $dynlinker "--library-path" fp"{root}/usr/lib" $binary "--version"
    proof.ensure(f"Chromium {version}" in reported, "proof-chromium", f"unexpected chrome --version: {reported.trim()}")
  }
  print f"chromium ok: Chromium {version}, {elf_files} ELF files need only musl, the bundle and one Mesa"
}
