#![cfg(unix)]

#[cfg(target_os = "linux")]
use std::ffi::OsString;
use std::fs;
#[cfg(target_os = "linux")]
use std::os::unix::ffi::OsStringExt;
use std::os::unix::fs::{PermissionsExt, symlink};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::atomic::{AtomicUsize, Ordering};

static NEXT: AtomicUsize = AtomicUsize::new(0);

struct Fixture(PathBuf);

impl Fixture {
    fn new() -> Self {
        let path = std::env::temp_dir().join(format!(
            "gluon-tool-lookup-{}-{}", std::process::id(), NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir(&path).unwrap();
        Self(path)
    }
}

impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn script(path: &Path, text: &str, mode: u32) {
    fs::write(path, format!("#!/bin/sh\n{text}\n")).unwrap();
    fs::set_permissions(path, fs::Permissions::from_mode(mode)).unwrap();
}

#[test]
fn meson_resolves_ninja_and_python_without_which() {
    let fixture = Fixture::new();
    let source = fixture.0.join("source");
    // Darwin filesystems may reject raw non-UTF-8 names. Linux exercises
    // a real directory with those bytes; every target retains a first entry.
    #[cfg(target_os = "linux")]
    let first = fixture.0.join(OsString::from_vec(b"first-\xff".to_vec()));
    #[cfg(not(target_os = "linux"))]
    let first = fixture.0.join("first");
    let second = fixture.0.join("second");
    let third = fixture.0.join("third");
    for dir in [&source, &first, &second, &third] {
        fs::create_dir(dir).unwrap();
        assert!(!dir.join("which").exists());
    }
    fs::create_dir(first.join("ninja")).unwrap();
    script(&second.join("ninja"), "exit 97", 0o644);
    script(&second.join("samu"), "exit 0", 0o755);
    script(&third.join("samu"), "exit 0", 0o755);

    script(&first.join("python3"), "exit 97", 0o644);
    let interpreter = second.join("python-real");
    script(&interpreter, "printf 'Python 3.15\\n'", 0o755);
    symlink("python-real", second.join("python3")).unwrap();
    script(&third.join("python3"), "exit 96", 0o755);
    let expected = second.join("python3");
    fs::write(source.join("meson.build"), format!(
        "project('lookup')\npy = import('python')\nmessage('PATH_RESULT=' + py.find_installation().full_path())\nmessage('EXPLICIT_RESULT=' + py.find_installation('{}').full_path())\n",
        interpreter.display()
    )).unwrap();

    let output = Command::new(env!("CARGO_BIN_EXE_meson"))
        .current_dir(&fixture.0)
        .args(["setup", "out", "source"])
        .env_clear()
        .env("PATH", std::env::join_paths([first, second, third]).unwrap())
        .output().unwrap();
    let stdout = String::from_utf8_lossy(&output.stdout);
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert!(output.status.success(), "{stdout}\n{stderr}");
    assert!(stderr.contains("Found ninja at: samu"), "{stderr}");
    let messages = format!("{stdout}\n{stderr}");
    assert!(messages.contains(&format!("PATH_RESULT={}", expected.display())), "{messages}");
    assert!(messages.contains(&format!("EXPLICIT_RESULT={}", interpreter.display())), "{messages}");
}

#[test]
fn meson_hashes_files_without_checksum_utilities() {
    let fixture = Fixture::new();
    let tool_path = fixture.0.join("tool-path");
    fs::create_dir(&tool_path).unwrap();
    script(&tool_path.join("samu"), "exit 0", 0o755);
    // Crosses several streaming buffers and has no trailing newline.
    fs::write(fixture.0.join("payload"), b"abc".repeat(30_000)).unwrap();
    let cases = [
        ("md5", "49bf0958e86831159b78b825699ec48e"),
        ("sha1", "06db002c37a0c255b638356da168229ff287e1e3"),
        ("sha256", "cf64a9f6d9d0ccf4c87cd1257a925f4e9c5b65bb5e2d5ecf87dd7a69232e78c6"),
        ("sha512", "3d05bf827466fabff214365bdc5d2d8d42027fcc2087863bf33f9cf884596a28607fa3b5e9709423c27344ef51de889e74b17153b36f024e04a71566bc2dd855"),
    ];
    let mut build = "project('hash')\nf = import('fs')\n".to_string();
    for (name, expected) in cases {
        build.push_str(&format!("assert(f.hash('payload', '{name}') == '{expected}')\n"));
    }
    build.push_str(&format!("assert(f.hash('payload') == '{}')\n", cases[2].1));
    let run = |contents: &str, out: &str| {
        fs::write(fixture.0.join("meson.build"), contents).unwrap();
        Command::new(env!("CARGO_BIN_EXE_meson"))
            .current_dir(&fixture.0)
            .args(["setup", out])
            .env_clear()
            .env("PATH", &tool_path)
            .output()
            .unwrap()
    };
    let good = run(&build, "good");
    assert!(good.status.success(), "{good:?}");
    let unknown = run(&(build.clone() + "f.hash('payload', 'unknown')\n"), "unknown");
    assert!(!unknown.status.success());
    assert!(String::from_utf8_lossy(&unknown.stderr).contains("fs.hash: unsupported algorithm 'unknown'"));
    let missing = run(&(build + "f.hash('missing')\n"), "missing");
    assert!(!missing.status.success());
    assert!(String::from_utf8_lossy(&missing.stderr).contains("fs.hash: cannot read"));
}
