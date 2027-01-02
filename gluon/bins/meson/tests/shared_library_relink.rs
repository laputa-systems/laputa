//! A program is linked again only when the interface of a shared library that it uses changes.
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

struct TempDir(PathBuf);

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

/// Builds and returns what ninja printed for each step.
fn build(directory: &Path) -> String {
    let built = Command::new("ninja").arg("-C").arg(directory).output().unwrap();
    assert!(built.status.success(), "{built:?}");
    String::from_utf8(built.stdout).unwrap()
}

#[test]
fn only_a_changed_interface_links_the_program_again() {
    let root = TempDir(std::env::temp_dir().join(format!("gluon-relink-{}", std::process::id())));
    fs::create_dir(&root.0).unwrap();
    let source = |name: &str, text: &str| fs::write(root.0.join(name), text).unwrap();
    source("meson.build", "project('relink', 'c')\nvalue = shared_library('value', 'value.c')\nexecutable('program', 'main.c', link_with: value)\n");
    source("main.c", "int value(void);\nint main(void) { return value(); }\n");
    source("value.c", "int table[2];\nint value(void) { return 0; }\n");
    let directory = root.0.join("build");
    let setup = Command::new(env!("CARGO_BIN_EXE_meson")).arg("setup").arg(&directory).arg(&root.0).output().unwrap();
    assert!(setup.status.success(), "{setup:?}");
    let links = |output: &str| output.contains("Linking target program");
    assert!(links(&build(&directory)));

    let edits = [
        ("the body of a function", "int table[2];\nint value(void) { return table[0] * 2; }\n", false),
        ("a function that isn't exported", "int table[2];\nstatic int twice(int x) { return x * 2; }\nint value(void) { return twice(table[0]); }\n", false),
        ("a new function", "int table[2];\nint value(void) { return table[0]; }\nint more(void) { return 1; }\n", true),
    ];
    for (edit, text, relinks) in edits {
        // Ninja compares modification times, which some file systems keep in whole seconds.
        std::thread::sleep(std::time::Duration::from_millis(1100));
        source("value.c", text);
        let output = build(&directory);
        assert!(output.contains("Generating symbol file"), "{edit}: {output}");
        assert_eq!(links(&output), relinks, "{edit}: {output}");
        assert!(build(&directory).contains("no work to do"), "{edit}");
        assert!(Command::new(directory.join("program")).status().unwrap().success(), "{edit}");
    }

    // Without a way to read the symbols, every change links the program again.
    std::thread::sleep(std::time::Duration::from_millis(1100));
    source("value.c", "int value(void) { return 0; }\nint more(void) { return 2; }\n");
    let built = Command::new("ninja").arg("-C").arg(&directory).env("NM", "no-such-nm").output().unwrap();
    let output = String::from_utf8(built.stdout).unwrap();
    assert!(built.status.success() && links(&output), "{output}");
}
