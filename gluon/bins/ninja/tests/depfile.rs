//! Header names and depfile shapes that decide whether a warm build is idle.
//! `tests/differential/depfiles.py` compares more shapes with pinned Ninja.

use std::ffi::OsStr;
use std::fs::{self, File, FileTimes};
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Output};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

fn scratch(name: &str, manifest: &str) -> PathBuf {
    let nonce = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos();
    let dir = std::env::temp_dir().join(format!("gluon-depfile-{name}-{}-{nonce}", std::process::id()));
    fs::create_dir(&dir).unwrap();
    fs::write(dir.join("build.ninja"), manifest).unwrap();
    dir
}

fn ninja(dir: &Path) -> Output {
    Command::new(env!("CARGO_BIN_EXE_ninja")).env_remove("NINJA_STATUS").current_dir(dir).output().unwrap()
}

/// Build and report whether any command ran.
fn build(dir: &Path) -> bool {
    let output = ninja(dir);
    assert!(output.status.success(), "{output:?}");
    output.stdout != b"ninja: no work to do.\n"
}

/// Write a source that is older than any output built from it.
fn write_old(path: &Path, contents: &[u8]) {
    fs::write(path, contents).unwrap();
    let modified = SystemTime::now() - Duration::from_secs(60);
    File::open(path).unwrap().set_times(FileTimes::new().set_modified(modified)).unwrap();
}

/// Write a source after the clock has moved past the last output's time.
fn edit(path: &Path, contents: &[u8]) {
    std::thread::sleep(Duration::from_millis(20));
    fs::write(path, contents).unwrap();
}

#[test]
fn compiled_header_names_idle_and_rebuild_after_an_edit() {
    for deps in ["", "  deps = gcc\n"] {
        for header in ["café.h", "name#part.h", "a b.h", "a$b.h", "a%b.h"] {
            let dir = scratch(
                "compiled",
                &format!("rule cc\n  command = cc -MMD -MF $out.d $in -o $out\n  depfile = $out.d\n{deps}build app: cc app.c\n"),
            );
            write_old(&dir.join("app.c"), format!("#include \"{header}\"\nint main(void) {{ return VALUE; }}\n").as_bytes());
            write_old(&dir.join(header), b"#define VALUE 3\n");
            assert!(build(&dir));
            assert!(!build(&dir), "{header} {deps:?}: warm build ran");

            edit(&dir.join(header), b"#define VALUE 7\n");
            assert!(build(&dir), "{header} {deps:?}: header edit was ignored");
            assert_eq!(Command::new(dir.join("app")).status().unwrap().code(), Some(7));
            assert!(!build(&dir), "{header} {deps:?}: warm build ran after the edit");
            fs::remove_dir_all(dir).unwrap();
        }
    }
}

/// An edge that copies `depfile` into place and touches its output.
fn reporting(depfile: &[u8], bindings: &str) -> PathBuf {
    let dir = scratch(
        "reported",
        &format!("rule report\n  command = cp report out.d && touch out\n  depfile = out.d\n{bindings}build out: report\n"),
    );
    write_old(&dir.join("report"), depfile);
    dir
}

#[test]
fn reported_header_edits_rebuild_however_the_depfile_spells_them() {
    let mut cases: Vec<(&[u8], &[u8], &str)> = vec![
        (b"./out: a.h\n", b"a.h", ""),
        (b"./out: a.h\n", b"a.h", "  deps = gcc\n"),
        (b"other: a.h\n", b"a.h", "  deps = gcc\n"),
        (b"out: ./d/../a.h\n", b"a.h", ""),
        (b"out: a\\:b.h\n", b"a:b.h", ""),
        (b"out: a\\\\\\ b.h\n", b"a\\ b.h", "  deps = gcc\n"),
    ];
    // APFS rejects names that are not UTF-8.
    if cfg!(target_os = "linux") {
        cases.push((b"out: caf\xe9.h\n", b"caf\xe9.h", ""));
        cases.push((b"out: caf\xe9.h\n", b"caf\xe9.h", "  deps = gcc\n"));
    }
    for (depfile, header, bindings) in cases {
        let name = depfile.escape_ascii();
        let dir = reporting(depfile, bindings);
        fs::create_dir(dir.join("d")).unwrap();
        let header = dir.join(OsStr::from_bytes(header));
        write_old(&header, b"");
        assert!(build(&dir));
        assert!(!build(&dir), "{name} {bindings:?}: warm build ran");
        edit(&header, b"");
        assert!(build(&dir), "{name} {bindings:?}: header edit was ignored");
        assert!(!build(&dir), "{name} {bindings:?}: warm build ran after the edit");
        fs::remove_dir_all(dir).unwrap();
    }
}

#[test]
fn an_empty_depfile_reports_nothing_only_to_the_deps_log() {
    let dir = reporting(b"", "  deps = gcc\n");
    assert!(build(&dir));
    assert!(!build(&dir));
    fs::remove_dir_all(dir).unwrap();

    let dir = reporting(b"", "");
    assert!(build(&dir));
    assert!(build(&dir));
    fs::remove_dir_all(dir).unwrap();
}

#[test]
fn a_depfile_ninja_rejects_fails_the_build() {
    let logged = reporting(b"out a.h\n", "  deps = gcc\n");
    let kept = reporting(b"out a.h\n", "");
    let undeclared = reporting(b"out extra: a.h\n", "");
    // Without `deps`, Ninja reads the depfile when the next build starts.
    assert!(build(&kept));
    assert!(build(&undeclared));
    for (dir, reason) in [(logged, "expected ':' in depfile"), (kept, "expected ':' in depfile"), (undeclared, "'extra'")] {
        let output = ninja(&dir);
        assert_eq!(output.status.code(), Some(1), "{output:?}");
        assert!(String::from_utf8_lossy(&output.stderr).contains(reason), "{output:?}");
        fs::remove_dir_all(dir).unwrap();
    }
}

#[test]
fn restat_output_kept_after_a_header_edit_stays_idle() {
    for deps in ["", "  deps = gcc\n"] {
        let dir = scratch(
            "restat",
            &format!("rule copy\n  command = cmp -s header out || cp header out; printf 'out: header\\n' > out.d\n  depfile = out.d\n  restat = 1\n{deps}build out: copy\n"),
        );
        write_old(&dir.join("header"), b"same");
        assert!(build(&dir));
        edit(&dir.join("header"), b"same");
        assert!(build(&dir));
        assert!(!build(&dir), "{deps:?}");
        fs::remove_dir_all(dir).unwrap();
    }
}

#[test]
fn a_regenerated_header_rebuilds_its_reader_in_the_same_build() {
    for spelling in ["gen.h", "./gen.h"] {
        for deps in ["", "  deps = gcc\n"] {
            let dir = scratch(
                "generated",
                &format!("rule copy\n  command = cp $in $out\nrule read\n  command = cp gen.h out; printf 'out: {spelling}\\n' > out.d\n  depfile = out.d\n{deps}build gen.h: copy source\nbuild out: read || gen.h\n"),
            );
            write_old(&dir.join("source"), b"first");
            assert!(build(&dir));
            assert!(!build(&dir));
            edit(&dir.join("source"), b"second");
            assert!(build(&dir));
            assert_eq!(fs::read(dir.join("out")).unwrap(), b"second", "{spelling} {deps:?}");
            assert!(!build(&dir));
            fs::remove_dir_all(dir).unwrap();
        }
    }
}

const GENERATED: &str = "\
rule copy
  command = echo $out >> runs && cat $in > $out
rule read
  command = echo $out >> runs && cat $reads > $out && echo '$out: $reports' > $out.d
  depfile = $out.d
";

/// The commands that a build of `target` ran, in order.
fn commands(dir: &Path, target: &str) -> Vec<String> {
    let _ = fs::remove_file(dir.join("runs"));
    let output = Command::new(env!("CARGO_BIN_EXE_ninja")).args(["-j4", target]).current_dir(dir).output().unwrap();
    assert!(output.status.success(), "{output:?}");
    fs::read_to_string(dir.join("runs")).unwrap_or_default().lines().map(str::to_owned).collect()
}

#[test]
fn a_generated_header_only_a_depfile_names_is_built_before_its_reader() {
    let edges = "\
build out: read
  reads = first.h
  reports = alias
build alias: phony first.h
build first.h: read
  reads = second.h
  reports = second.h
build second.h: copy source
";
    for deps in ["", "  deps = gcc\n"] {
        let dir = scratch("generated", &format!("{GENERATED}{deps}{edges}"));
        write_old(&dir.join("source"), b"old");
        for target in ["second.h", "first.h", "out"] {
            assert_eq!(commands(&dir, target), [target], "{deps:?}");
        }
        assert!(commands(&dir, "out").is_empty(), "{deps:?}: warm build ran");

        edit(&dir.join("source"), b"new");
        assert_eq!(commands(&dir, "out"), ["second.h", "first.h", "out"], "{deps:?}");
        assert_eq!(fs::read(dir.join("out")).unwrap(), b"new");
        assert!(commands(&dir, "out").is_empty(), "{deps:?}: warm build ran after the edit");

        fs::remove_file(dir.join("second.h")).unwrap();
        assert_eq!(commands(&dir, "out"), ["second.h", "first.h", "out"], "{deps:?}");
        fs::remove_dir_all(dir).unwrap();
    }
}

#[test]
fn a_cycle_through_a_reported_input_is_an_error() {
    let edges = "\
build out: read
  reads = source
  reports = generated
build generated: copy out
default generated
";
    for deps in ["", "  deps = gcc\n"] {
        let dir = scratch("cycle", &format!("{GENERATED}{deps}{edges}"));
        write_old(&dir.join("source"), b"");
        assert!(build(&dir));
        let output = ninja(&dir);
        assert_eq!(output.status.code(), Some(1), "{output:?}");
        let message = String::from_utf8_lossy(&output.stderr);
        assert!(message.contains("dependency cycle: generated -> out -> generated"), "{message}");
        fs::remove_dir_all(dir).unwrap();
    }
}
