use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::PathBuf;
use std::process::{Command, Output};

struct TempDir(PathBuf);
impl Drop for TempDir {
    fn drop(&mut self) { let _ = fs::remove_dir_all(&self.0); }
}

fn success(output: Output) {
    assert!(output.status.success(), "{output:?}");
}

#[test]
fn configure_file_install_mode_is_applied_only_to_installed_outputs() {
    let guard = TempDir(std::env::temp_dir().join(format!("gluon-configure-install-mode-{}", std::process::id())));
    let src = guard.0.join("src");
    let build = guard.0.join("build");
    let dest = guard.0.join("dest");
    fs::create_dir_all(&src).unwrap();
    fs::write(src.join("input.txt"), "copy bytes\n").unwrap();
    fs::write(src.join("meson.build"), r#"project('modes')
configure_file(output: 'private.h', configuration: {'PRIVATE': 1}, install: true, install_dir: 'share/modes', install_mode: 'rw-------')
configure_file(input: 'input.txt', output: 'copy.txt', copy: true, install: true, install_dir: 'share/modes', install_mode: ['rw-r-----', false, false])
configure_file(output: 'captured.txt', command: [find_program('printf'), 'captured'], capture: true, install: true, install_dir: 'share/modes', install_mode: 'rw-rw----')
configure_file(output: 'default.h', configuration: {'DEFAULT': 1}, install: true, install_dir: 'share/modes')
configure_file(output: 'disabled.h', configuration: {'DISABLED': 1}, install: false, install_dir: 'share/modes', install_mode: 'rw-------')
"#).unwrap();
    success(Command::new(env!("CARGO_BIN_EXE_meson")).arg("setup").arg(&build).arg(&src).args(["--prefix=/opt/glu20", "--install-umask=022"]).output().unwrap());
    // Setup-time products need no build. Install only to the private test
    // destination, never to the configured absolute prefix itself.
    success(Command::new(env!("CARGO_BIN_EXE_meson")).arg("install").arg("-C").arg(&build).arg("--no-rebuild").arg("--destdir").arg(&dest).output().unwrap());
    let installed = dest.join("opt/glu20/share/modes");
    for (file, mode) in [("private.h", 0o600), ("copy.txt", 0o640), ("captured.txt", 0o660), ("default.h", 0o644)] {
        let path = installed.join(file);
        assert_eq!(fs::metadata(&path).unwrap().permissions().mode() & 0o777, mode, "{path:?}");
        assert_eq!(fs::read(&path).unwrap(), fs::read(build.join(file)).unwrap(), "{path:?}");
    }
    assert_eq!(fs::read(installed.join("copy.txt")).unwrap(), b"copy bytes\n");
    assert_eq!(fs::read(installed.join("captured.txt")).unwrap(), b"captured");
    assert!(fs::read_to_string(installed.join("private.h")).unwrap().contains("#define PRIVATE 1"));
    assert!(fs::read_to_string(installed.join("default.h")).unwrap().contains("#define DEFAULT 1"));
    assert!(build.join("disabled.h").is_file());
    assert!(!installed.join("disabled.h").exists());
}
