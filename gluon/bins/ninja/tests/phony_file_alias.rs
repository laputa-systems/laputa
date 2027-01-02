use std::fs::{self, File, FileTimes};
use std::path::{Path, PathBuf};
use std::process::{Command, Output};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

fn run(dir: &Path, args: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_ninja"))
        .arg("-j1")
        .args(args)
        .env_remove("NINJA_STATUS")
        .current_dir(dir)
        .output()
        .unwrap()
}

fn build(dir: &Path, args: &[&str]) {
    let output = run(dir, args);
    assert!(
        output.status.success(),
        "{}\n{}",
        String::from_utf8_lossy(&output.stdout),
        String::from_utf8_lossy(&output.stderr)
    );
}

fn scratch(name: &str) -> PathBuf {
    let nonce = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos();
    let dir =
        std::env::temp_dir().join(format!("gluon-{name}-{}-{nonce}", std::process::id()));
    fs::create_dir(&dir).unwrap();
    dir
}

fn write_source(path: &Path, contents: &str, seconds: u64) {
    fs::write(path, contents).unwrap();
    File::open(path)
        .unwrap()
        .set_times(FileTimes::new().set_modified(UNIX_EPOCH + Duration::from_secs(seconds)))
        .unwrap();
}

#[test]
fn zero_input_phony_observes_existing_files_and_forces_missing_outputs() {
    let dir = scratch("phony-file-alias");
    fs::write(dir.join("build.ninja"), "rule copy\n  command = cp $in $out\nbuild input other: phony\nbuild out: copy input\ndefault out\n").unwrap();
    write_source(&dir.join("input"), "first", 1);
    write_source(&dir.join("other"), "another", 1);
    build(&dir, &[]);
    assert_eq!(fs::read_to_string(dir.join("out")).unwrap(), "first");
    assert!(String::from_utf8_lossy(&run(&dir, &[]).stdout).contains("no work to do"));
    let output_mtime = fs::metadata(dir.join("out")).unwrap().modified().unwrap();
    fs::write(dir.join("input"), "second").unwrap();
    let newer = output_mtime + Duration::from_millis(1);
    // The next command must start in a later tick of the file clock.
    std::thread::sleep(newer.duration_since(SystemTime::now()).unwrap_or_default() + Duration::from_millis(20));
    File::open(dir.join("input")).unwrap().set_times(FileTimes::new().set_modified(newer)).unwrap();
    assert!(String::from_utf8_lossy(&run(&dir, &["-n"]).stdout).contains("cp input out"));
    assert_eq!(fs::read_to_string(dir.join("out")).unwrap(), "first");
    build(&dir, &[]);
    assert_eq!(fs::read_to_string(dir.join("out")).unwrap(), "second");
    assert!(String::from_utf8_lossy(&run(&dir, &[]).stdout).contains("no work to do"));
    fs::remove_file(dir.join("other")).unwrap();
    for _ in 0..2 {
        let result = run(&dir, &[]);
        assert!(result.status.success(), "{result:?}");
        assert!(String::from_utf8_lossy(&result.stdout).contains("cp input out"));
    }
    fs::remove_dir_all(dir).unwrap();
}

#[test]
fn phony_with_inputs_reruns_its_dependents_only_as_ninja_does() {
    // (phony statement, whether its output exists, runs after: first build,
    // idle build, `source` edit, idle build), as Ninja 1.13.2 counts them.
    let cases = [
        ("build p: phony || source", false, [1, 1, 1, 1]),
        ("build p: phony || source", true, [1, 1, 1, 1]),
        ("build absent: phony\nbuild p: phony || absent", false, [1, 1, 1, 1]),
        ("build p: phony source", false, [1, 1, 2, 2]),
        ("build p: phony source", true, [1, 1, 1, 1]),
        ("build p: phony | source", true, [1, 1, 1, 1]),
        ("build p absent: phony", true, [1, 2, 3, 4]),
    ];
    for (index, (phony, exists, expected)) in cases.into_iter().enumerate() {
        let dir = scratch(&format!("phony-inputs-{index}"));
        fs::write(
            dir.join("build.ninja"),
            format!("rule count\n  command = echo run >> count && touch out\n{phony}\nbuild out: count p\ndefault out\n"),
        )
        .unwrap();
        write_source(&dir.join("source"), "", 1);
        if exists {
            write_source(&dir.join("p"), "", 1);
        }
        let runs = || {
            build(&dir, &[]);
            fs::read_to_string(dir.join("count")).unwrap().lines().count()
        };
        let (first, idle) = (runs(), runs());
        std::thread::sleep(Duration::from_millis(20));
        fs::write(dir.join("source"), "edited").unwrap();
        assert_eq!([first, idle, runs(), runs()], expected, "{phony}, output exists: {exists}");
        fs::remove_dir_all(dir).unwrap();
    }
}
