use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

struct TempDir(PathBuf);

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn assert_link(manifest: &str, output: &str, language: &str, flag: &str, other: &str) {
    let mut lines = manifest.lines();
    let edge = lines
        .find(|line| line.starts_with("build ") && line.split(':').next().unwrap() == format!("build {output}"))
        .unwrap_or_else(|| panic!("missing link edge: {output}"));
    assert_eq!(edge.split_whitespace().nth(2).unwrap(), format!("{language}_LINKER"), "{edge}");
    let args = lines.next().unwrap().strip_prefix("  LINK_ARGS = ").unwrap();
    assert!(args.split_whitespace().any(|arg| arg == flag), "{output}: {args}");
    assert!(!args.split_whitespace().any(|arg| arg == other), "{output}: {args}");
}

#[test]
fn extracted_cpp_sources_choose_cpp_linker_and_arguments() {
    let root = TempDir(std::env::temp_dir().join(format!("gluon-extracted-link-{}", std::process::id())));
    fs::create_dir(&root.0).unwrap();
    let source = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../tests/differential/fixtures/meson/extracted-cpp-link-language");
    let build = root.0.join("build");
    let setup = Command::new(env!("CARGO_BIN_EXE_meson"))
        .arg("setup").arg(&build).arg(&source).output().unwrap();
    assert!(setup.status.success(), "{setup:?}");
    let manifest = fs::read_to_string(build.join("build.ninja")).unwrap();
    let shared = if cfg!(target_os = "macos") {
        "libcpp_shared.dylib"
    } else {
        "libcpp_shared.so"
    };
    for output in ["cpp_extract", "cpp_link", "cpp_own", shared] {
        assert_link(&manifest, output, "cpp", "-L..", "-L.");
    }
    // Pinned Meson classifies the direct producer's own sources, rather
    // than propagating the languages of nested or absorbed objects.
    for output in ["c_extract", "c_nonrecursive", "cpp_nested", "cpp_whole"] {
        assert_link(&manifest, output, "c", "-L.", "-L..");
    }
    let built = Command::new("ninja").arg("-C").arg(&build).output().unwrap();
    assert!(built.status.success(), "{built:?}");
    for output in ["cpp_extract", "cpp_link", "cpp_own", "c_extract", "c_nonrecursive"] {
        let status = Command::new(build.join(output)).status().unwrap();
        assert!(status.success(), "{output}: {status}");
    }
}
