#![cfg(unix)]

use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::time::{Duration, Instant};

struct Project(PathBuf);

impl Project {
    /// Two tests that each leave a child behind and never end, then one that
    /// waits for their number and one that is quick.
    fn configured(name: &str) -> Self {
        let dir = std::env::temp_dir().join(format!("gluon-test-signals-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(
            dir.join("meson.build"),
            "project('p')\n\
             sh = find_program('sh')\n\
             hang = 'sleep 300 >/dev/null 2>&1 & echo $! >$0.tmp && mv $0.tmp $0.pid; wait'\n\
             test('first', sh, args: ['-c', hang, 'first'])\n\
             test('second', sh, args: ['-c', hang, 'second'])\n\
             test('third', find_program('true'))\n",
        )
        .unwrap();
        let setup = Command::new(env!("CARGO_BIN_EXE_meson")).arg("setup").arg(dir.join("build")).arg(&dir).output();
        assert!(setup.as_ref().unwrap().status.success(), "{setup:?}");
        Self(dir)
    }

    fn build(&self) -> PathBuf {
        self.0.join("build")
    }

    /// Runs `meson test` as an interactive shell does, leading its own process
    /// group, or in the group of its parent.
    fn test(&self, leads_group: bool) -> Child {
        let mut command = Command::new(env!("CARGO_BIN_EXE_meson"));
        command.args(["test", "--no-rebuild", "-j2", "-C"]).arg(self.build());
        if leads_group {
            command.process_group(0);
        }
        command.stdout(Stdio::null()).spawn().unwrap()
    }

    fn child(&self, test: &str) -> String {
        let path = self.build().join(format!("{test}.pid"));
        wait_until(&format!("{test} to start"), || path.exists());
        std::fs::read_to_string(path).unwrap().trim().to_string()
    }

    fn results(&self) -> Vec<String> {
        let log = std::fs::read_to_string(self.build().join("meson-logs/testlog.json")).unwrap();
        let field = |line: &str, name: &str| {
            line.split(&format!("\"{name}\":\"")).nth(1).unwrap().split('"').next().unwrap().to_string()
        };
        let mut results: Vec<String> =
            log.lines().map(|line| format!("{} {}", field(line, "name"), field(line, "result"))).collect();
        results.sort();
        results
    }
}

impl Drop for Project {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

fn wait_until(what: &str, done: impl Fn() -> bool) {
    let start = Instant::now();
    while !done() {
        assert!(start.elapsed() < Duration::from_secs(30), "waited too long for {what}");
        std::thread::sleep(Duration::from_millis(10));
    }
}

fn signal(pid: &str, name: &str) -> bool {
    Command::new("kill").args([&format!("-{name}"), pid]).stderr(Stdio::null()).status().unwrap().success()
}

/// Whether the process runs. An orphan can stay a zombie for a while.
fn runs(pid: &str) -> bool {
    let state = Command::new("ps").args(["-o", "stat=", "-p", pid]).output().unwrap();
    let state = String::from_utf8_lossy(&state.stdout).trim().to_string();
    !state.is_empty() && !state.starts_with('Z')
}

#[test]
fn ctrl_c_interrupts_the_oldest_test_and_the_others_go_on() {
    let project = Project::configured("one");
    let mut meson = project.test(true);
    let (first, second) = (project.child("first"), project.child("second"));
    assert!(signal(&meson.id().to_string(), "INT"));
    wait_until("the first test to stop", || !runs(&first));
    wait_until("the third test to run", || project.results().iter().any(|line| line == "p:third OK"));
    assert!(runs(&second));
    assert!(meson.try_wait().unwrap().is_none());
    assert!(signal(&meson.id().to_string(), "INT"));
    assert_eq!(meson.wait().unwrap().code(), Some(1));
    wait_until("the second test to stop", || !runs(&second));
    assert_eq!(project.results(), ["p:first INTERRUPT", "p:second INTERRUPT", "p:third OK"]);
}

#[test]
fn a_termination_stops_every_test_and_starts_no_more() {
    // Under ninja, Ctrl-C reaches a process that doesn't lead its group.
    for (label, leads_group, name) in [("term", true, "TERM"), ("hup", true, "HUP"), ("int", false, "INT")] {
        let project = Project::configured(label);
        let mut meson = project.test(leads_group);
        let children = [project.child("first"), project.child("second")];
        assert!(signal(&meson.id().to_string(), name));
        assert_eq!(meson.wait().unwrap().code(), Some(1), "{name}");
        for child in children {
            wait_until("the tests to stop", || !runs(&child));
        }
        assert_eq!(project.results(), ["p:first INTERRUPT", "p:second INTERRUPT"], "{name}");
    }
}

#[test]
fn maxfail_stops_the_running_tests() {
    let project = Project::configured("maxfail");
    std::fs::write(
        project.0.join("meson.build"),
        "project('p')\n\
         sh = find_program('sh')\n\
         test('hangs', sh, args: ['-c', 'sleep 300 & echo $! >first.tmp && mv first.tmp first.pid; wait'])\n\
         test('fails', sh, args: ['-c', 'while ! test -e first.pid; do sleep 0.01; done; exit 1'])\n\
         test('never', find_program('true'))\n",
    )
    .unwrap();
    let meson = |args: &[&str]| {
        Command::new(env!("CARGO_BIN_EXE_meson")).args(args).arg(project.build()).output().unwrap()
    };
    assert!(meson(&["setup", "--reconfigure"]).status.success());
    assert_eq!(meson(&["test", "--no-rebuild", "-j2", "--maxfail=1", "-C"]).status.code(), Some(1));
    let child = project.child("first");
    wait_until("the hanging test to stop", || !runs(&child));
    assert_eq!(project.results(), ["p:fails FAIL", "p:hangs INTERRUPT"]);
}

#[test]
fn a_closed_stdout_doesnt_stop_the_run() {
    let project = Project::configured("closed");
    let path: &Path = &project.build();
    let mut meson = Command::new(env!("CARGO_BIN_EXE_meson"))
        .args(["test", "--no-rebuild", "third", "third", "-C"])
        .arg(path)
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    drop(meson.stdout.take());
    assert_eq!(meson.wait().unwrap().code(), Some(0));
    assert_eq!(project.results(), ["p:third OK"]);
}
