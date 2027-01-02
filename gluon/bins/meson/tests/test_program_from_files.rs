use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::PathBuf;
use std::process::Command;

struct TempDir(PathBuf);

impl Drop for TempDir {
    fn drop(&mut self) { let _ = fs::remove_dir_all(&self.0); }
}

/// Linux-PAM runs all its tests this way.
#[test]
fn a_script_named_with_files_runs_as_a_test() {
    let root = TempDir(std::env::temp_dir().join(format!("gluon-test-program-from-files-{}", std::process::id())));
    fs::create_dir_all(root.0.join("aux")).unwrap();
    let script = root.0.join("aux/run.sh");
    fs::write(&script, "#!/bin/sh\nexec \"$@\"\n").unwrap();
    fs::set_permissions(&script, fs::Permissions::from_mode(0o755)).unwrap();
    fs::write(root.0.join("meson.build"), "project('p')
run = files('aux' / 'run.sh')
test('succeeds', run, args: [find_program('true')])
test('fails', run, args: [find_program('false')], should_fail: true)
").unwrap();
    let build = root.0.join("build");
    let meson = || Command::new(env!("CARGO_BIN_EXE_meson"));
    let setup = meson().arg("setup").arg(&build).arg(&root.0).output().unwrap();
    assert!(setup.status.success(), "{setup:?}");
    let tests = meson().args(["test", "--no-rebuild", "-C"]).arg(&build).output().unwrap();
    assert!(tests.status.success(), "{tests:?}");
    let log = fs::read_to_string(build.join("meson-logs/testlog.json")).unwrap();
    assert_eq!(log.lines().count(), 2, "{log}");
}
