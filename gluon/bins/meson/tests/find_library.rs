// GCC's -B option adds a real compiler-managed search directory. This fixture
// qualifies the Unix ELF path; Darwin SDK/stub lookup needs its own oracle.
#![cfg(target_os = "linux")]

use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, Output};

struct TempDir(PathBuf);
impl Drop for TempDir {
    fn drop(&mut self) { let _ = fs::remove_dir_all(&self.0); }
}

fn success(output: Output) -> String {
    assert!(output.status.success(), "{output:?}");
    format!("{}{}", String::from_utf8_lossy(&output.stdout), String::from_utf8_lossy(&output.stderr))
}

fn shared(source: &Path, output: &Path) {
    success(Command::new("gcc").args(["-fPIC", "-shared"]).arg(source).arg("-o").arg(output).output().unwrap());
}

fn archive(source: &Path, output: &Path) {
    let object = output.with_extension("o");
    success(Command::new("gcc").arg("-c").arg(source).arg("-o").arg(&object).output().unwrap());
    success(Command::new("ar").arg("rcs").arg(output).arg(object).output().unwrap());
}

#[test]
fn find_library_checks_candidates_and_searches_real_compiler_directories() {
    let guard = TempDir(std::env::temp_dir().join(format!("gluon-find-library-{}", std::process::id())));
    let source = guard.0.join("src");
    let build = guard.0.join("build");
    for dir in ["invalid", "valid", "archive", "system", "empty"] {
        fs::create_dir_all(source.join(dir)).unwrap();
    }
    fs::write(source.join("choice.c"), "int choice(void) { return 42; }\n").unwrap();
    fs::write(source.join("sys.c"), "int system_choice(void) { return 7; }\n").unwrap();
    fs::write(source.join("underlinked.c"), "int absent(void); int underlinked(void) { return absent(); }\n").unwrap();
    fs::write(source.join("main.c"), "int choice(void); int system_choice(void); int main(void) { return (choice() == 42 && system_choice() == 7) ? 0 : 1; }\n").unwrap();
    fs::write(source.join("invalid/libglu26_choice.so"), "invalid object\n").unwrap();
    fs::write(source.join("invalid/libglu26_choice.a"), "invalid archive\n").unwrap();
    shared(&source.join("choice.c"), &source.join("valid/libglu26_choice.so"));
    shared(&source.join("choice.c"), &source.join("valid/libm.so"));
    shared(&source.join("underlinked.c"), &source.join("valid/libglu26_underlinked.so"));
    archive(&source.join("choice.c"), &source.join("archive/libglu26_choice.a"));
    archive(&source.join("sys.c"), &source.join("system/libglu26_system.a"));
    let compiler_dir = source.join("system");
    let compiler = format!("gcc -B{}/", compiler_dir.display());
    let search = success(Command::new("gcc").arg(format!("-B{}/", compiler_dir.display())).arg("-print-search-dirs").output().unwrap());
    assert!(search.lines().any(|line| line.starts_with("libraries:") && line.contains(compiler_dir.to_str().unwrap())));
    fs::write(source.join("meson.build"), r#"project('find-library', 'c')
cc = meson.get_compiler('c')
invalid = meson.current_source_dir() / 'invalid'
valid = meson.current_source_dir() / 'valid'
archives = meson.current_source_dir() / 'archive'
empty = meson.current_source_dir() / 'empty'
bad = cc.find_library('glu26_choice', dirs: [invalid], required: false)
assert(not bad.found(), 'invalid library accepted')
good = cc.find_library('glu26_choice', dirs: [invalid, valid], required: true)
system = cc.find_library('glu26_system', dirs: [empty], required: true)
math = cc.find_library('m', dirs: [valid], required: true)
underlinked = cc.find_library('glu26_underlinked', dirs: [valid], required: true)
static = cc.find_library('glu26_choice', dirs: [invalid, archives], static: true, required: true)
shared_only = cc.find_library('glu26_choice', dirs: [archives], static: false, required: false)
assert(not shared_only.found(), 'shared-only lookup selected an archive')
executable('app', 'main.c', dependencies: [good, system, math])
executable('static-only', 'main.c', dependencies: [static], build_by_default: false)
"#).unwrap();
    success(Command::new(env!("CARGO_BIN_EXE_meson")).arg("setup").arg(&build).arg(&source).env("CC", &compiler).output().unwrap());
    let manifest = fs::read_to_string(build.join("build.ninja")).unwrap();
    for expected in ["valid/libglu26_choice.so", "system/libglu26_system.a", "invalid/libglu26_choice.a", "-lm"] {
        assert!(manifest.contains(expected), "missing {expected} in {manifest}");
    }
    assert!(!manifest.contains("invalid/libglu26_choice.so"));
    assert!(!manifest.contains("valid/libm.so"));
    success(Command::new("ninja").arg("-C").arg(&build).output().unwrap());
    success(Command::new(build.join("app")).env("LD_LIBRARY_PATH", source.join("valid")).output().unwrap());
    let clean = success(Command::new("ninja").arg("-C").arg(&build).output().unwrap());
    assert!(clean.contains("no work to do"), "{clean}");
    fs::write(source.join("meson.build"), "project('required', 'c')\ncc = meson.get_compiler('c')\ncc.find_library('glu26_choice', dirs: [meson.current_source_dir() / 'invalid'], required: true)\n").unwrap();
    let missing = Command::new(env!("CARGO_BIN_EXE_meson")).arg("setup").arg(guard.0.join("required-build")).arg(&source).env("CC", &compiler).output().unwrap();
    assert!(!missing.status.success(), "{missing:?}");
    let text = format!("{}{}", String::from_utf8_lossy(&missing.stdout), String::from_utf8_lossy(&missing.stderr));
    assert!(text.contains("glu26_choice") && text.contains("not found"), "{text}");
}
