//! Setup reads option files as Meson 1.12.1 does: it stops at the first
//! statement Meson rejects, and otherwise yields the same values.

use std::fs;
use std::path::PathBuf;
use std::process::{Command, Output};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

struct Project {
    dir: PathBuf,
}

impl Project {
    fn new(files: &[(&str, &[u8])]) -> Self {
        // Tests that start in the same tick of the clock need different names.
        static CREATED: AtomicUsize = AtomicUsize::new(0);
        let created = CREATED.fetch_add(1, Ordering::Relaxed);
        let nonce = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos();
        let dir = std::env::temp_dir().join(format!("gluon-options-{}-{nonce}-{created}", std::process::id()));
        for (path, contents) in files {
            let path = dir.join(path);
            fs::create_dir_all(path.parent().unwrap()).unwrap();
            fs::write(path, contents).unwrap();
        }
        Self { dir }
    }

    fn setup(&self) -> Output {
        Command::new(env!("CARGO_BIN_EXE_meson")).args(["setup", "build"]).current_dir(&self.dir).output().unwrap()
    }

    fn succeeds(&self) -> String {
        let output = self.setup();
        let stderr = String::from_utf8_lossy(&output.stderr).into_owned();
        assert!(output.status.success(), "{stderr}");
        format!("{}{stderr}", String::from_utf8_lossy(&output.stdout))
    }

    fn fails_with(&self, expected: &str) {
        let output = self.setup();
        let stderr = String::from_utf8_lossy(&output.stderr);
        assert_eq!(output.status.code(), Some(1), "{stderr}");
        assert!(stderr.contains(expected), "missing {expected:?} in {stderr}");
        assert!(!self.dir.join("build/build.ninja").exists());
    }
}

impl Drop for Project {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.dir);
    }
}

const PROJECT: (&str, &[u8]) = ("meson.build", b"project('m')\n");

#[test]
fn projects_made_at_the_same_time_have_their_own_directories() {
    let projects = std::thread::scope(|scope| {
        let made: Vec<_> = (0..64).map(|_| scope.spawn(|| Project::new(&[("meson.build", b"project('m')")]))).collect();
        made.into_iter().map(|project| project.join().unwrap()).collect::<Vec<_>>()
    });
    let directories: std::collections::HashSet<_> = projects.iter().map(|project| &project.dir).collect();
    assert_eq!(directories.len(), projects.len());
}

#[test]
fn a_rejected_option_file_fails_setup_at_its_position() {
    let cases: &[(&[u8], &str)] = &[
        (b"option(", "1:8"),
        (b"option('a', type: 'string'))\n", "1:28"),
        (b"option('a', type: 'string')\n$\n", "2:1"),
        (b"option('a', type: 'string', value: 'x)\n", "1:36"),
        (b"\n\nx = 1\n", "3:1"),
        (b"if true\nendif\n", "1:1"),
        (b"message('x')\n", "1:1"),
        (b"option('a', type: 'string')\n  option('b', type: 'strin')\n", "2:3"),
        (b"option('a')\n", "1:1"),
        (b"option(1, type: 'string')\n", "1:1"),
        (b"option('a.b', type: 'string')\n", "1:1"),
        (b"option('prefix', type: 'string')\n", "1:1"),
        (b"option('c_flags', type: 'string')\n", "1:1"),
        (b"option('a', type: 'string', vale: 'x')\n", "1:1"),
        (b"option('a', type: 'string', value: 1)\n", "1:1"),
        (b"option('a', type: 'string', value: other)\n", "1:1"),
        (b"option('a', type: 'boolean', value: 'maybe')\n", "1:1"),
        (b"option('a', type: 'integer', value: 9, max: 5)\n", "1:1"),
        (b"option('a', type: 'combo', choices: ['x'], value: 'y')\n", "1:1"),
        (b"option('a', type: 'array', choices: ['x'], value: ['y'])\n", "1:1"),
        (b"option('a', type: 'feature', value: 'on')\n", "1:1"),
        (b"# comment\n# caf\xe9\n", "2:6"),
    ];
    for name in ["meson.options", "meson_options.txt"] {
        for (source, position) in cases {
            Project::new(&[PROJECT, (name, source)]).fails_with(&format!("/{name}:{position}: "));
        }
    }
}

#[test]
fn accepted_options_have_meson_values() {
    let options = "option('text', type: 'string', value: 'a' + 'b', description: 'two\nlines')
option('flag', type: 'boolean', value: not true)
option('plain-flag', type: 'boolean')
option('number', type: 'integer', value: '-4', min: -5, max: 5)
option('no_number', type: 'integer')
option('pick', type: 'combo', choices: ['x', 'y'])
option('list', type: 'array', choices: ['x', 'y'], value: ['y'])
option('old_list', type: 'array', value: '[\\'p\\', \\'q r\\']')
option('feature', type: 'feature', value: 'disabled', yield: true, deprecated: {'true': 'enabled'})
option('twice', type: 'string', value: 'first')
option('twice', type: 'string', value: 'last')
";
    let names = ["text", "flag", "plain-flag", "number", "no_number", "pick", "list", "old_list", "twice"];
    let mut build = "project('m')\n".to_string();
    for name in names {
        build.push_str(&format!("message('{name} is', get_option('{name}'))\n"));
    }
    build.push_str("message('feature is', get_option('feature').disabled())\n");
    let output = Project::new(&[("meson.build", build.as_bytes()), ("meson.options", options.as_bytes())]).succeeds();
    for expected in [
        "text is ab", "flag is false", "plain-flag is true", "number is -4", "no_number is 1", "pick is x",
        "list is ['y']", "old_list is ['p', 'q r']", "twice is last", "feature is true",
    ] {
        assert!(output.contains(expected), "missing {expected:?} in {output}");
    }
}

#[test]
fn absent_and_empty_option_files_are_accepted() {
    Project::new(&[PROJECT]).succeeds();
    Project::new(&[PROJECT, ("meson.options", b"")]).succeeds();
    Project::new(&[PROJECT, ("meson_options.txt", b"\n# nothing\n")]).succeeds();
}

#[test]
fn two_different_option_files_are_rejected() {
    let project = Project::new(&[PROJECT, ("meson.options", b""), ("meson_options.txt", b"")]);
    project.fails_with("not the same file");
    fs::remove_file(project.dir.join("meson_options.txt")).unwrap();
    std::os::unix::fs::symlink("meson.options", project.dir.join("meson_options.txt")).unwrap();
    project.succeeds();
}

#[test]
fn a_subproject_with_a_rejected_option_file_fails_only_when_required() {
    let subproject: [(&str, &[u8]); 2] =
        [("subprojects/sp/meson.build", b"project('sp')\n"), ("subprojects/sp/meson.options", b"option(\n")];
    let required = Project::new(&[("meson.build", b"project('m')\nsubproject('sp')\n"), subproject[0], subproject[1]]);
    required.fails_with("subprojects/sp/meson.options:");

    let build = b"project('m')\nsp = subproject('sp', required: false)\nmessage('found', sp.found())\nmessage('in', meson.project_name())\n";
    let output = Project::new(&[("meson.build", build), subproject[0], subproject[1]]).succeeds();
    assert!(output.contains("found false"), "{output}");
    assert!(output.contains("in m"), "{output}");
    assert!(output.contains("subprojects/sp/meson.options:"), "{output}");
}
