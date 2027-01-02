use std::fs::{self, File, FileTimes};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::{Duration, SystemTime};

struct TempDir(PathBuf);
impl Drop for TempDir {
    fn drop(&mut self) { let _ = fs::remove_dir_all(&self.0); }
}

fn ninja(build: &Path) -> String {
    let output = Command::new("ninja").arg("-C").arg(build).output().unwrap();
    assert!(output.status.success(), "{output:?}");
    String::from_utf8_lossy(&output.stdout).into_owned()
}

fn mtime(path: &Path) -> SystemTime { fs::metadata(path).unwrap().modified().unwrap() }

fn edit(path: &Path, contents: &str, manifest: &Path) {
    let newer = mtime(manifest) + Duration::from_millis(1);
    while SystemTime::now() <= newer { std::thread::sleep(Duration::from_millis(1)); }
    fs::write(path, contents).unwrap();
    File::open(path).unwrap().set_times(FileTimes::new().set_modified(newer)).unwrap();
    assert!(mtime(path) > mtime(manifest));
}

fn idle(build: &Path) {
    let before = mtime(&build.join("build.ninja"));
    let output = ninja(build);
    assert!(output.contains("no work to do"), "{output}");
    assert!(!output.contains("Regenerating build files"), "{output}");
    assert_eq!(mtime(&build.join("build.ninja")), before);
}

fn regenerated_once(build: &Path) {
    let output = ninja(build);
    assert_eq!(output.matches("Regenerating build files").count(), 1, "{output}");
    idle(build);
}

fn conf(value: u32) -> String {
    format!("configure_file(output: 'value.h', configuration: {{'VALUE': {value}}})\n")
}

fn value(build: &Path, subdir: &str, expected: u32) {
    let contents = fs::read_to_string(build.join(subdir).join("value.h")).unwrap();
    assert!(contents.lines().any(|line| line == format!("#define VALUE {expected}")), "{contents}");
}

#[test]
fn processed_definitions_regenerate_once_and_removed_definitions_are_rechecked() {
    let guard = TempDir(std::env::temp_dir().join(format!("gluon-regeneration-{}", std::process::id())));
    let source = guard.0.join("source with space");
    let build = guard.0.join("build with space");
    fs::create_dir_all(source.join("sub")).unwrap();
    fs::create_dir_all(source.join("unused")).unwrap();
    fs::create_dir_all(source.join("subprojects/tiny")).unwrap();
    let root = source.join("meson.build");
    let sub = source.join("sub/meson.build");
    let sp = source.join("subprojects/tiny/meson.build");
    let options = source.join("meson.options");
    let legacy = source.join("subprojects/tiny/meson_options.txt");
    let unused = source.join("unused/meson.build");
    let root_program = |n| format!("project('demo')\nsubdir('sub')\nsubproject('tiny')\n{}", conf(n));
    fs::write(&root, root_program(1)).unwrap();
    fs::write(&sub, conf(1)).unwrap();
    fs::write(&sp, format!("project('tiny')\n{}", conf(1))).unwrap();
    fs::write(&options, "option('flag', type: 'boolean', value: true)\n").unwrap();
    fs::write(&legacy, "option('spflag', type: 'boolean', value: true)\n").unwrap();
    fs::write(&unused, "ignored\n").unwrap();
    let setup = Command::new(env!("CARGO_BIN_EXE_meson")).arg("setup").arg(&build).arg(&source).output().unwrap();
    assert!(setup.status.success(), "{setup:?}");
    let manifest = build.join("build.ninja");
    idle(&build);
    value(&build, "", 1);
    value(&build, "sub", 1);
    value(&build, "subprojects/tiny", 1);
    edit(&unused, "still ignored\n", &manifest);
    idle(&build);
    edit(&root, &root_program(2), &manifest);
    regenerated_once(&build);
    value(&build, "", 2);
    edit(&sub, &conf(3), &manifest);
    regenerated_once(&build);
    value(&build, "sub", 3);
    edit(&sp, &format!("project('tiny')\n{}", conf(4)), &manifest);
    regenerated_once(&build);
    value(&build, "subprojects/tiny", 4);
    edit(&options, "option('flag', type: 'boolean', value: true, description: 'changed')\n", &manifest);
    regenerated_once(&build);
    edit(&legacy, "option('spflag', type: 'boolean', value: true, description: 'changed')\n", &manifest);
    regenerated_once(&build);
    fs::remove_file(&options).unwrap();
    regenerated_once(&build);
    edit(&root, &format!("project('demo')\nsubproject('tiny')\n{}", conf(5)), &manifest);
    fs::remove_file(sub).unwrap();
    regenerated_once(&build);
    value(&build, "", 5);
}
