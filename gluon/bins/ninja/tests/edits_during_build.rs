//! An input edited after its command read it, and before the command ended, is
//! built by the next run. The commands wait for the edit, so no clock decides.
//! `tests/differential/edits.py` compares more edges with pinned Ninja.

use std::fs::{self, File, FileTimes};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Output, Stdio};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

fn scratch(name: &str, manifest: &str) -> PathBuf {
    let nonce = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos();
    let dir = std::env::temp_dir().join(format!("gluon-edits-{name}-{}-{nonce}", std::process::id()));
    fs::create_dir(&dir).unwrap();
    fs::write(dir.join("build.ninja"), manifest).unwrap();
    for source in ["source", "header"] {
        set_time(&dir.join(source), "old", SystemTime::now() - Duration::from_secs(60));
    }
    dir
}

fn set_time(path: &Path, contents: &str, modified: SystemTime) {
    fs::write(path, contents).unwrap();
    File::open(path).unwrap().set_times(FileTimes::new().set_modified(modified)).unwrap();
}

fn ninja(dir: &Path) -> Command {
    let mut command = Command::new(env!("CARGO_BIN_EXE_ninja"));
    command.env_remove("NINJA_STATUS").current_dir(dir);
    command
}

/// Build and report whether any command ran.
fn build(dir: &Path) -> bool {
    let output: Output = ninja(dir).output().unwrap();
    assert!(output.status.success(), "{output:?}");
    output.stdout != b"ninja: no work to do.\n"
}

/// A command that reads `path`, waits for the edit in the first build, and then
/// writes `out`.
fn slow_copy(path: &str) -> String {
    format!("cp {path} read && while [ ! -e edited ]; do sleep 0.01; done && cp read out")
}

/// Start a build, edit `path` once its command has read it, and let it end.
fn build_with_edit(dir: &Path, path: &str) -> bool {
    let mut child: Child = ninja(dir).stdout(Stdio::null()).spawn().unwrap();
    let limit = Instant::now() + Duration::from_secs(30);
    while fs::read_to_string(dir.join("read")).unwrap_or_default() != "old" {
        assert!(Instant::now() < limit, "the command did not start");
        std::thread::sleep(Duration::from_millis(1));
    }
    // Later than the start on a file system with whole-second times.
    let whole_seconds = fs::metadata(dir.join("read")).unwrap().modified().unwrap()
        .duration_since(UNIX_EPOCH).unwrap().subsec_nanos() == 0;
    std::thread::sleep(Duration::from_millis(if whole_seconds { 1100 } else { 20 }));
    fs::write(dir.join(path), "new").unwrap();
    std::thread::sleep(Duration::from_millis(if whole_seconds { 1100 } else { 20 }));
    fs::write(dir.join("edited"), "").unwrap();
    child.wait().unwrap().success()
}

#[test]
fn an_input_edited_while_its_command_runs_is_built_next() {
    let copy_source = slow_copy("source");
    let copy_header = slow_copy("header");
    let report = "printf 'out: header\\n' > out.d";
    let manifests = [
        ("source", format!("rule copy\n  command = {copy_source}\nbuild out: copy source\n")),
        ("source", format!("rule copy\n  command = {copy_source}\nbuild out: copy | source\n")),
        ("header", format!("rule copy\n  command = {copy_header} && {report}\n  depfile = out.d\nbuild out: copy source\n")),
        ("header", format!("rule copy\n  command = {copy_header} && {report}\n  depfile = out.d\n  deps = gcc\nbuild out: copy source\n")),
        ("source", format!("rule copy\n  command = {copy_source} && touch other\nbuild out other: copy source\n")),
    ];
    for (index, (edited, manifest)) in manifests.iter().enumerate() {
        let dir = scratch(&format!("input-{index}"), manifest);
        assert!(build_with_edit(&dir, edited));
        assert_eq!(fs::read_to_string(dir.join("out")).unwrap(), "old");
        assert!(build(&dir), "the edit was ignored:\n{manifest}");
        assert_eq!(fs::read_to_string(dir.join("out")).unwrap(), "new");
        assert!(!build(&dir), "the build was not idle:\n{manifest}");
        fs::remove_dir_all(dir).unwrap();
    }
}

#[test]
fn a_restat_output_left_alone_does_not_hide_an_edit() {
    let command = format!("{} && true", slow_copy("source").replace("cp read out", "cmp -s read out || cp read out"));
    let dir = scratch("restat", &format!("rule copy\n  command = {command}\n  restat = 1\nbuild out: copy source\n"));
    set_time(&dir.join("out"), "old", SystemTime::now() - Duration::from_secs(120));
    assert!(build_with_edit(&dir, "source"));
    assert!(build(&dir));
    assert_eq!(fs::read_to_string(dir.join("out")).unwrap(), "new");
    assert!(!build(&dir));
    fs::remove_dir_all(dir).unwrap();
}

#[test]
fn a_chain_of_commands_is_idle_after_one_build() {
    // Each command starts in the clock tick in which its input was written.
    let mut manifest = String::from("rule copy\n  command = cp $in $out\nbuild out0: copy source\n");
    for index in 1..40 {
        manifest += &format!("build out{index}: copy out{}\n", index - 1);
    }
    let dir = scratch("chain", &manifest);
    assert!(build(&dir));
    assert!(!build(&dir));
    assert!(!dir.join(".ninja_lock").exists());
    fs::remove_dir_all(dir).unwrap();
}

/// Rewrite the log as earlier versions did, with the output's own time.
fn write_old_log(dir: &Path) {
    let log = fs::read_to_string(dir.join(".ninja_log")).unwrap();
    let written = fs::metadata(dir.join("out")).unwrap().modified().unwrap();
    let written = written.duration_since(UNIX_EPOCH).unwrap().as_nanos().to_string();
    let lines = log.lines().map(|line| {
        let mut columns: Vec<&str> = line.split('\t').collect();
        if columns.len() == 5 {
            columns[2] = &written;
        }
        columns.join("\t") + "\n"
    });
    fs::write(dir.join(".ninja_log"), lines.collect::<String>()).unwrap();
}

#[test]
fn a_log_from_an_earlier_version_neither_hides_an_edit_nor_forces_a_build() {
    let manifest = format!("rule copy\n  command = {}\nbuild out: copy source\n", slow_copy("source"));
    let dir = scratch("old-log", &manifest);
    assert!(build_with_edit(&dir, "source"));
    write_old_log(&dir);
    assert!(build(&dir), "the old log hid the edit");
    assert_eq!(fs::read_to_string(dir.join("out")).unwrap(), "new");
    write_old_log(&dir);
    assert!(!build(&dir), "the old log forced a build");
    fs::remove_dir_all(dir).unwrap();
}

#[test]
fn an_output_that_a_failed_command_wrote_is_built_again() {
    // Ninja 1.13.2 takes the half-written output for a finished one.
    for bindings in ["", "  restat = 1\n", "  generator = 1\n", "  depfile = $out.d\n"] {
        let manifest = format!(
            "rule copy\n  command = echo half > $out; test ! -e broken && cp source $out && echo '$out: source' > $out.d\n{bindings}build out: copy source\n"
        );
        let dir = scratch("failed", &manifest);
        assert!(build(&dir));
        fs::remove_file(dir.join("out")).unwrap();
        fs::write(dir.join("broken"), "").unwrap();
        assert!(!ninja(&dir).output().unwrap().status.success());
        fs::remove_file(dir.join("broken")).unwrap();
        assert!(build(&dir), "kept the half-written output{bindings}");
        assert_eq!(fs::read_to_string(dir.join("out")).unwrap(), "old");
        assert!(!build(&dir));
        fs::remove_dir_all(dir).unwrap();
    }
}

#[test]
fn a_failed_command_that_wrote_nothing_leaves_its_output_current() {
    let manifest = "rule copy\n  command = test ! -e broken && cp source $out\nbuild out: copy source\n";
    let dir = scratch("untouched", manifest);
    assert!(build(&dir));
    fs::write(dir.join("broken"), "").unwrap();
    fs::write(dir.join("build.ninja"), manifest.replace("cp ", "cp -f ")).unwrap();
    assert!(!ninja(&dir).output().unwrap().status.success());
    fs::write(dir.join("build.ninja"), manifest).unwrap();
    assert!(!build(&dir));
    fs::remove_dir_all(dir).unwrap();
}

#[test]
fn an_output_that_another_edge_or_a_person_changes_stays_current() {
    let manifest = "\
rule first
  command = cp source first
rule second
  command = sleep 0.02 && echo more >> first && cp first second
build first: first source
build second: second || first
";
    let dir = scratch("two-writers", manifest);
    assert!(build(&dir));
    for _ in 0..2 {
        assert!(!build(&dir), "the second command's edit forced a build");
    }
    fs::write(dir.join("second"), "by hand").unwrap();
    assert!(!build(&dir));
    assert_eq!(fs::read_to_string(dir.join("second")).unwrap(), "by hand");
    fs::remove_dir_all(dir).unwrap();
}
