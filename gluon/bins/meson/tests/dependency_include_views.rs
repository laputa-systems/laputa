use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, Output};

struct TempDir(PathBuf);
impl Drop for TempDir {
    fn drop(&mut self) { let _ = fs::remove_dir_all(&self.0); }
}

fn success(output: Output) -> String {
    assert!(output.status.success(), "{output:?}");
    String::from_utf8_lossy(&output.stdout).into_owned()
}

#[test]
fn split_pkgconfig_include_views_compile_and_check_correctly() {
    let nonce = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos();
    let path = std::env::temp_dir().join(format!("gluon-split-pkgconfig-{}-{nonce}", std::process::id()));
    fs::create_dir(&path).unwrap();
    // Only clean up a directory we successfully created.
    let root = TempDir(path);
    let source = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../tests/differential/fixtures/meson/dependency-include-type");
    let build = root.0.join("build");
    let path = std::env::join_paths(std::iter::once(source.join("bin"))
        .chain(std::env::split_paths(&std::env::var_os("PATH").unwrap()))).unwrap();

    // Inspect Gluon's own compile arguments for both split and attached
    // provider spellings; the reference wrapper normalizes them for Meson.
    success(Command::new(env!("CARGO_BIN_EXE_meson")).arg("setup").arg(&build).arg(&source)
        .env("PATH", &path).env("PKG_CONFIG_PATH", source.join("pc"))
        .env("PKG_CONFIG_LIBDIR", source.join("pc")).output().unwrap());
    let manifest = fs::read_to_string(build.join("build.ninja")).unwrap();
    let args = manifest.lines().skip_while(|line| !line.starts_with("build split-system.p/main.c.o:"))
        .find(|line| line.trim_start().starts_with("ARGS = ")).expect("split-system compile arguments");
    for dir in ["ordinary", "native", "native2"] {
        let expected = format!("-isystem{}/pc/../{dir}", source.display());
        assert!(args.split_whitespace().any(|arg| arg == expected), "missing {expected}: {args}");
    }
    success(Command::new("ninja").arg("-C").arg(&build).output().unwrap());
    // The same full checker runs all 26 targets' positive/negative controls,
    // actual warning diagnostics, header choice, metadata and include argv.
    success(Command::new("python3").arg(source.join("check.py")).arg(&build).output().unwrap());
}
