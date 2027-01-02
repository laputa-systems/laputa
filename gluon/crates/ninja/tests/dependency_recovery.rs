use std::fs::{self, File, FileTimes};
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode, Output};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

#[test]
#[ignore]
fn ninja_child() {
    let args: Vec<String> = std::env::var("NINJA_TEST_ARGS").unwrap().split_whitespace().map(str::to_owned).collect();
    let mut argv = vec!["ninja".to_owned()];
    argv.extend(args);
    if ninja::main_from(argv) != ExitCode::SUCCESS { std::process::exit(1); }
}

fn scratch_path(timestamp: u128) -> PathBuf {
    // Parallel tests can observe the same clock tick, particularly on macOS.
    static NEXT: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);
    let sequence = NEXT.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
    std::env::temp_dir().join(format!("gluon-recovery-{}-{timestamp}-{sequence}", std::process::id()))
}

fn scratch() -> PathBuf {
    let dir = scratch_path(SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos());
    fs::create_dir(&dir).unwrap();
    fs::write(dir.join("build.ninja"), "rule copy\n  command = cp -p header app && printf 'app: header\\n' > app.d\n  depfile = app.d\n  deps = gcc\n  restat = 1\nbuild app: copy\n").unwrap();
    source(&dir, "first", 1_700_000_000);
    dir
}

fn source(dir: &Path, contents: &str, seconds: u64) {
    source_at(dir, contents, UNIX_EPOCH + Duration::from_secs(seconds));
}

fn source_at(dir: &Path, contents: &str, modified: SystemTime) {
    let path = dir.join("header");
    fs::write(&path, contents).unwrap();
    File::open(path).unwrap().set_times(FileTimes::new().set_modified(modified)).unwrap();
}

fn run(dir: &Path, args: &str) -> Output {
    Command::new(std::env::current_exe().unwrap()).args(["--exact", "ninja_child", "--ignored", "--nocapture"]).env("NINJA_TEST_ARGS", args).env_remove("NINJA_STATUS").current_dir(dir).output().unwrap()
}

fn build(dir: &Path) {
    let result = run(dir, "");
    assert!(result.status.success(), "{result:?}");
}

#[test]
fn parallel_scratch_paths_are_distinct_at_same_clock_tick() {
    let timestamp = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos();
    let paths = std::thread::scope(|scope| {
        let handles = (0..8).map(|_| scope.spawn(move || scratch_path(timestamp))).collect::<Vec<_>>();
        handles.into_iter().map(|handle| handle.join().unwrap()).collect::<Vec<_>>()
    });
    let distinct = paths.iter().collect::<std::collections::HashSet<_>>();
    assert_eq!(distinct.len(), paths.len(), "parallel fixtures reused a directory");
    for path in &paths { fs::create_dir(path).unwrap(); }
    for path in paths { fs::remove_dir(path).unwrap(); }
}

#[test]
fn rolled_back_dependency_record_rebuilds_output() {
    let dir = scratch();
    build(&dir);
    let old_log = fs::read(dir.join(".ninja_deps")).unwrap();
    // A restat edge compares its inputs with the start of its last run.
    std::thread::sleep(Duration::from_millis(20));
    let edited = SystemTime::now();
    source_at(&dir, "second", edited);
    build(&dir);
    assert_eq!(fs::read_to_string(dir.join("app")).unwrap(), "second");
    fs::write(dir.join(".ninja_deps"), old_log).unwrap();
    source_at(&dir, "third", edited);
    build(&dir);
    assert_eq!(fs::read_to_string(dir.join("app")).unwrap(), "third");
    fs::remove_dir_all(dir).unwrap();
}

#[test]
fn pending_depfile_forces_retry() {
    let dir = scratch();
    build(&dir);
    fs::write(dir.join("app.d"), "app: header\n").unwrap();
    source(&dir, "second", 1_700_000_000);
    build(&dir);
    assert_eq!(fs::read_to_string(dir.join("app")).unwrap(), "second");
    assert!(!dir.join("app.d").exists());
    fs::remove_dir_all(dir).unwrap();
}

#[test]
fn dependency_log_failure_keeps_depfile_and_drains_commands() {
    let dir = scratch();
    fs::write(dir.join("build.ninja"), "rule copy\n  command = while [ ! -f started ]; do sleep 0.01; done; cp -p header app && printf 'app: header\\n' > app.d\n  depfile = app.d\n  deps = gcc\nrule slow\n  command = touch started; sleep 0.3; touch finished\nrule finish\n  command = cp $in $out\nbuild app: copy\nbuild done: finish app\nbuild finished: slow\ndefault done finished\n").unwrap();
    fs::create_dir(dir.join(".ninja_deps")).unwrap();
    let failed = run(&dir, "-j2 -k0");
    assert!(!failed.status.success(), "{failed:?}");
    assert!(String::from_utf8_lossy(&failed.stderr).contains(".ninja_deps"), "{failed:?}");
    assert_eq!(fs::read_to_string(dir.join("app.d")).unwrap(), "app: header\n");
    assert!(!dir.join("done").exists());
    assert!(dir.join("finished").exists());
    fs::remove_dir(dir.join(".ninja_deps")).unwrap();
    build(&dir);
    assert_eq!(fs::read_to_string(dir.join("done")).unwrap(), "first");
    assert!(!dir.join("app.d").exists());
    fs::remove_dir_all(dir).unwrap();
}

fn validation_scratch(name: &str, command: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("gluon-validation-{}-{}-{}", name, std::process::id(), SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos()));
    fs::create_dir(&dir).unwrap();
    fs::write(dir.join("build.ninja"), format!("rule make\n  command = printf artifact > artifact && printf x >> artifact.count\nrule check\n  command = {command}\nbuild artifact: make |@ artifact.validate\nbuild artifact.validate: check artifact\n")).unwrap();
    dir
}

#[test]
fn validation_depending_on_product_is_top_level_not_cycle() {
    let dir = validation_scratch("success", "test -e artifact && printf checked > artifact.validate");
    build(&dir);
    assert_eq!(fs::read_to_string(dir.join("artifact")).unwrap(), "artifact");
    assert_eq!(fs::read_to_string(dir.join("artifact.validate")).unwrap(), "checked");
    assert_eq!(fs::read_to_string(dir.join("artifact.count")).unwrap(), "x");
    let clean = run(&dir, "artifact");
    assert!(clean.status.success(), "{clean:?}");
    assert!(String::from_utf8_lossy(&clean.stdout).contains("no work to do"), "{clean:?}");
    fs::remove_file(dir.join("artifact.validate")).unwrap();
    build(&dir);
    assert_eq!(fs::read_to_string(dir.join("artifact.validate")).unwrap(), "checked");
    assert_eq!(fs::read_to_string(dir.join("artifact.count")).unwrap(), "x");
    fs::remove_dir_all(dir).unwrap();
}

#[test]
fn validation_failure_fails_build() {
    let dir = validation_scratch("failure", "false");
    let result = run(&dir, "artifact");
    assert!(!result.status.success(), "{result:?}");
    assert_eq!(fs::read_to_string(dir.join("artifact")).unwrap(), "artifact");
    fs::remove_dir_all(dir).unwrap();
}
