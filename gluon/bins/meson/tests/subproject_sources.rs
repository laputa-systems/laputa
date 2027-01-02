use std::fs;
use std::path::PathBuf;
use std::process::Command;

struct TempDir(PathBuf);

impl Drop for TempDir {
    fn drop(&mut self) { let _ = fs::remove_dir_all(&self.0); }
}

/// The parent has every file that the subproject names and does not have.
#[test]
fn a_file_missing_from_a_subproject_is_not_taken_from_its_parent() {
    let root = TempDir(std::env::temp_dir().join(format!("gluon-subproject-sources-{}", std::process::id())));
    let subproject = root.0.join("subprojects/sub");
    fs::create_dir_all(&subproject).unwrap();
    fs::write(root.0.join("meson.build"), "project('p', 'c')\nsubproject('sub')\n").unwrap();
    fs::write(root.0.join("main.c"), "int main(void) { return 0; }\n").unwrap();
    for (number, statement) in [
        "executable('e', 'main.c')",
        "files('main.c')",
        "custom_target('c', input: 'main.c', output: 'o', command: ['cp', '@INPUT@', '@OUTPUT@'])",
        "generator(find_program('cp'), output: 'o', arguments: ['@INPUT@', '@OUTPUT@']).process('main.c')",
        "declare_dependency(sources: 'main.c')",
        "install_data('main.c')",
    ].iter().enumerate() {
        fs::write(subproject.join("meson.build"), format!("project('sub', 'c')\n{statement}\n")).unwrap();
        let output = Command::new(env!("CARGO_BIN_EXE_meson"))
            .arg("setup").arg(root.0.join(format!("build{number}"))).arg(&root.0).output().unwrap();
        let errors = String::from_utf8_lossy(&output.stderr);
        assert_eq!(output.status.code(), Some(1), "{statement}: {errors}");
        assert!(errors.contains("File subprojects/sub/main.c does not exist."), "{statement}: {errors}");
    }
}
