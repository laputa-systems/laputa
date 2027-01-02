//! When a build notices that a file's time changed. Ninja reads each time once,
//! before the first command, and again only for what a finished command writes.
//! The expected commands are those that Ninja 1.13.2 runs.

use std::fs::{self, File, FileTimes, OpenOptions};
use std::io::Write;
use std::path::PathBuf;
use std::process::Command;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

const RULES: &str = "\
rule run
  command = echo $out >> runs; $do
rule restat
  command = echo $out >> runs; $do
  restat = 1
rule report
  command = echo $out >> runs; $do; echo '$out: $reports' > $out.d
  depfile = $out.d
  deps = gcc
";

struct Project {
    dir: PathBuf,
}

impl Project {
    fn new(name: &str, edges: &str) -> Self {
        let nonce = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos();
        let dir = std::env::temp_dir().join(format!("gluon-times-{name}-{}-{nonce}", std::process::id()));
        fs::create_dir(&dir).unwrap();
        fs::write(dir.join("build.ninja"), format!("{RULES}{edges}")).unwrap();
        let project = Self { dir };
        for source in ["source", "other", "header.h"] {
            project.write_old(source, "old\n");
        }
        project
    }

    fn write_old(&self, path: &str, contents: &str) {
        fs::write(self.dir.join(path), contents).unwrap();
        let modified = SystemTime::now() - Duration::from_secs(60);
        File::open(self.dir.join(path)).unwrap().set_times(FileTimes::new().set_modified(modified)).unwrap();
    }

    fn edit(&self, path: &str) {
        std::thread::sleep(Duration::from_millis(20));
        OpenOptions::new().append(true).open(self.dir.join(path)).unwrap().write_all(b"new\n").unwrap();
        std::thread::sleep(Duration::from_millis(20));
    }

    /// The commands that one build ran, sorted, and whether it succeeded.
    fn build(&self, jobs: &str) -> (String, bool) {
        let _ = fs::remove_file(self.dir.join("runs"));
        let output = Command::new(env!("CARGO_BIN_EXE_ninja")).args([jobs, "all"]).current_dir(&self.dir).output().unwrap();
        let runs = fs::read_to_string(self.dir.join("runs")).unwrap_or_default();
        let mut runs: Vec<_> = runs.split_whitespace().collect();
        runs.sort_unstable();
        (runs.join(" "), output.status.success())
    }

    fn read(&self, path: &str) -> String {
        fs::read_to_string(self.dir.join(path)).unwrap()
    }
}

impl Drop for Project {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.dir);
    }
}

/// Build until idle, edit `source`, and check what each later build runs.
fn after_an_edit(name: &str, edges: &str, expected: &[&str]) {
    for jobs in ["-j1", "-j4"] {
        let project = Project::new(name, edges);
        assert!(project.build(jobs).1);
        assert_eq!(project.build(jobs), (String::new(), true), "{name} {jobs}: warm build");
        project.edit("source");
        for (index, runs) in expected.iter().enumerate() {
            assert_eq!(project.build(jobs), ((*runs).to_owned(), true), "{name} {jobs}: build {index} after the edit");
        }
    }
}

#[test]
fn a_header_that_a_command_writes_is_read_again_for_every_reader() {
    let readers: Vec<_> = (0..20).map(|index| format!("reader{index:02}")).collect();
    let mut edges = "build made.h: run source\n  do = cp source made.h\n".to_owned();
    for reader in &readers {
        edges += &format!("build {reader}: report || made.h\n  do = cp made.h {reader}\n  reports = made.h header.h\n");
    }
    edges += &format!("build all: phony {}\n", readers.join(" "));
    after_an_edit("shared", &edges, &[&format!("made.h {}", readers.join(" ")), ""]);

    let project = Project::new("shared-contents", &edges);
    project.build("-j4");
    project.edit("source");
    project.build("-j4");
    assert!(readers.iter().all(|reader| project.read(reader) == "old\nnew\n"));
}

#[test]
fn an_output_that_a_dyndep_file_adds_is_read_again() {
    let edges = "\
build made: run source || dd
  do = cp source made; cp source added.h
  dyndep = dd
build reader: run added.h || made
  do = cp added.h reader
build all: phony made reader
";
    for jobs in ["-j1", "-j4"] {
        let project = Project::new("dyndep", edges);
        project.write_old("dd", "ninja_dyndep_version = 1\nbuild made | added.h: dyndep\n");
        assert_eq!(project.build(jobs), ("made reader".to_owned(), true));
        assert_eq!(project.build(jobs), (String::new(), true));
        project.edit("source");
        assert_eq!(project.build(jobs), ("made reader".to_owned(), true));
        assert_eq!(project.read("reader"), "old\nnew\n");
        assert_eq!(project.build(jobs), (String::new(), true));
    }
}

#[test]
fn an_output_that_restat_leaves_alone_keeps_its_readers_clean() {
    let edges = "\
build made.h: restat source
  do = cmp -s other made.h || cp other made.h
build reader: report || made.h
  do = cp made.h reader
  reports = made.h
build all: phony reader
";
    after_an_edit("restat", edges, &["made.h", ""]);
}

#[test]
fn a_command_that_fails_partway_runs_again_and_blocks_its_readers() {
    let edges = "\
build made.h: run source
  do = cp source made.h; test ! -e broken
build reader: report || made.h
  do = cp made.h reader
  reports = made.h
build all: phony reader
";
    for jobs in ["-j1", "-j4"] {
        let project = Project::new("failure", edges);
        assert!(project.build(jobs).1);
        fs::write(project.dir.join("broken"), "").unwrap();
        project.edit("source");
        for _ in 0..2 {
            assert_eq!(project.build(jobs), ("made.h".to_owned(), false));
            assert_eq!(project.read("reader"), "old\n");
        }
        fs::remove_file(project.dir.join("broken")).unwrap();
        assert_eq!(project.build(jobs), ("made.h reader".to_owned(), true));
        assert_eq!(project.read("reader"), "old\nnew\n");
        assert_eq!(project.build(jobs), (String::new(), true));
    }
}

#[test]
fn times_are_read_again_after_build_ninja_is_rewritten() {
    // The regeneration also writes `other`, which it does not declare.
    let edges = "\
rule regenerate
  command = echo build.ninja >> runs; cp source other; touch build.ninja
  generator = 1
build build.ninja: regenerate source
build declared: run other
  do = cp other declared
build recorded: report
  do = cp other recorded
  reports = other
build all: phony declared recorded
";
    after_an_edit("generator", edges, &["build.ninja declared recorded", ""]);
}

#[test]
fn a_source_that_an_unrelated_command_rewrites_is_noticed_by_the_next_build() {
    let edges = "\
build writer: run source
  do = cp source writer; cp source other
build declared: run other || writer
  do = cp other declared
build recorded: report || writer
  do = cp other recorded
  reports = other
build all: phony declared recorded
";
    after_an_edit("undeclared", edges, &["writer", "declared recorded", ""]);
}

#[test]
fn a_header_missing_when_the_build_starts_counts_as_missing() {
    // The writer brings the header back with a time older than the reader.
    let edges = "\
build writer: run source
  do = cp source writer; touch -t 200101010000 header.h
build reader: report || writer
  do = cp source reader
  reports = header.h
build all: phony reader
";
    for jobs in ["-j1", "-j4"] {
        let project = Project::new("missing", edges);
        assert!(project.build(jobs).1);
        project.edit("source");
        fs::remove_file(project.dir.join("header.h")).unwrap();
        assert_eq!(project.build(jobs), ("reader writer".to_owned(), true));
        assert_eq!(project.build(jobs), (String::new(), true));
    }
}
