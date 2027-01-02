use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Output, Stdio};
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

fn scratch(name: &str, manifest: &str) -> PathBuf {
    let nonce = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos();
    let dir = std::env::temp_dir().join(format!("gluon-{name}-{}-{nonce}", std::process::id()));
    fs::create_dir(&dir).unwrap();
    fs::write(dir.join("build.ninja"), manifest).unwrap();
    dir
}

fn wait_until(what: &str, mut ready: impl FnMut() -> bool) {
    let deadline = Instant::now() + Duration::from_secs(20);
    while !ready() {
        assert!(Instant::now() < deadline, "timed out waiting for {what}");
        thread::sleep(Duration::from_millis(10));
    }
}

/// Starts `script` with the `ninja` path as `$0`.
fn start(dir: &Path, script: &str) -> Child {
    Command::new("sh")
        .args(["-c", script, env!("CARGO_BIN_EXE_ninja")])
        .env_remove("NINJA_STATUS")
        .env_remove("MAKEFLAGS")
        .current_dir(dir)
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap()
}

fn signal(pid: &str, name: &str) -> bool {
    Command::new("kill").args(["-s", name, pid]).stderr(Stdio::null()).status().unwrap().success()
}

/// Interrupts `ninja` once each command has written its pid file.
fn interrupt(dir: &Path, script: &str, name: &str, pid_files: &[&str]) -> Output {
    let ninja = start(dir, script);
    wait_until("the commands", || {
        pid_files.iter().all(|file| fs::read_to_string(dir.join(file)).is_ok_and(|pid| pid.ends_with('\n')))
    });
    let begun = Instant::now();
    assert!(signal(&ninja.id().to_string(), name));
    let output = ninja.wait_with_output().unwrap();
    assert!(begun.elapsed() < Duration::from_secs(15), "ninja waited for the commands to finish");
    for file in pid_files {
        let pid = fs::read_to_string(dir.join(file)).unwrap();
        wait_until("the commands to stop", || !signal(pid.trim(), "0"));
    }
    output
}

fn assert_interrupted(output: &Output) {
    assert_eq!(output.status.code(), Some(130), "{output:?}");
    assert!(
        String::from_utf8_lossy(&output.stdout).ends_with("ninja: build stopped: interrupted by user.\n"),
        "{output:?}"
    );
}

#[test]
fn a_signal_stops_the_commands_and_removes_what_they_wrote() {
    for name in ["TERM", "INT", "HUP"] {
        let dir = scratch(
            "interrupt",
            "rule r\n  command = printf partial > $out && echo $$$$ > $out.pid && exec sleep 30\nrule after\n  command = touch $out\nbuild a: r\nbuild b: r\nbuild c: after a b\n",
        );
        assert_interrupted(&interrupt(&dir, "exec \"$0\" -j2", name, &["a.pid", "b.pid"]));
        for file in ["a", "b", "c"] {
            assert!(!dir.join(file).exists(), "{file} after {name}");
        }
        fs::remove_dir_all(dir).unwrap();
    }
}

#[test]
fn an_inherited_ignored_signal_still_interrupts() {
    let dir = scratch("ignored", "rule r\n  command = echo $$$$ > pid && exec sleep 30\nbuild a: r\n");
    assert_interrupted(&interrupt(&dir, "trap '' INT; exec \"$0\"", "INT", &["pid"]));
    fs::remove_dir_all(dir).unwrap();
}

#[test]
fn an_unchanged_output_survives_unless_the_edge_has_a_depfile() {
    let dir = scratch(
        "unchanged",
        "rule r\n  command = echo $$$$ > $out.pid && exec sleep 30\nrule d\n  command = echo $$$$ > $out.pid && exec sleep 30\n  depfile = $out.d\nbuild kept: r\nbuild removed: d\n",
    );
    for file in ["kept", "removed", "removed.d"] {
        fs::write(dir.join(file), "").unwrap();
    }
    assert_interrupted(&interrupt(&dir, "exec \"$0\" -j2", "TERM", &["kept.pid", "removed.pid"]));
    assert!(dir.join("kept").exists());
    assert!(!dir.join("removed").exists());
    assert!(!dir.join("removed.d").exists());
    fs::remove_dir_all(dir).unwrap();
}

#[test]
fn a_command_killed_by_a_signal_reports_it() {
    for (name, code) in [("KILL", 137), ("ABRT", 134), ("TERM", 130), ("INT", 130)] {
        let dir = scratch("killed", &format!("rule r\n  command = kill -s {name} $$$$\nbuild a: r\n"));
        let output = start(&dir, "exec \"$0\"").wait_with_output().unwrap();
        assert_eq!(output.status.code(), Some(code), "{name}: {output:?}");
        fs::remove_dir_all(dir).unwrap();
    }
}
