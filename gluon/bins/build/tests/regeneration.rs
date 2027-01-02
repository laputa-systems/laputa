//! Edits to files that setup read regenerate the build once, and commands that
//! are always out of date run in every build. Custom targets run after an edit
//! of what they name.
//! `tests/differential/regeneration.py` compares more edits with pinned Meson.

use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, Output};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

struct Project {
    dir: PathBuf,
}

impl Project {
    fn new(name: &str, files: &[(&str, &str)]) -> Self {
        let nonce = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos();
        let dir = std::env::temp_dir().join(format!("gluon-regeneration-{name}-{}-{nonce}", std::process::id()));
        for (path, contents) in files {
            let path = dir.join(path);
            fs::create_dir_all(path.parent().unwrap()).unwrap();
            fs::write(path, contents).unwrap();
        }
        Self { dir }
    }

    fn tool(&self, args: &[&str], env: &[(&str, &str)]) -> Output {
        let mut command = Command::new(env!("CARGO_BIN_EXE_gluon-build"));
        for name in ["CC", "CFLAGS", "CPPFLAGS", "LDFLAGS"] {
            command.env_remove(name);
        }
        command.args(args).envs(env.iter().copied()).current_dir(&self.dir).output().unwrap()
    }

    fn setup(&self, env: &[(&str, &str)]) {
        let output = self.tool(&["meson", "setup", "build"], env);
        assert!(output.status.success(), "{output:?}");
    }

    /// Build and report whether build.ninja was rewritten.
    fn build(&self) -> bool {
        let written = || fs::metadata(self.dir.join("build/build.ninja")).unwrap().modified().unwrap();
        let before = written();
        let output = self.tool(&["ninja", "-C", "build"], &[]);
        assert!(output.status.success(), "{output:?}");
        written() != before
    }

    fn edit(&self, path: &str, contents: &str) {
        std::thread::sleep(Duration::from_millis(20));
        fs::write(self.dir.join(path), contents).unwrap();
    }

    fn built(&self, path: &str) -> String {
        fs::read_to_string(Path::new(&self.dir).join("build").join(path)).unwrap()
    }
}

impl Drop for Project {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.dir);
    }
}

#[test]
fn definition_edits_regenerate_once() {
    let project = Project::new("definitions", &[
        ("meson.build", "project('m')\nsubdir('sub')\nsubproject('sp')\n"),
        ("meson.options", "option('top', type: 'string', value: 'a')\n"),
        ("sub/meson.build", "configure_file(output: 'sub.h', configuration: {'VALUE': 1})\n"),
        ("subprojects/sp/meson.build", "project('sp')\n"),
        ("subprojects/sp/meson_options.txt", "option('nested', type: 'boolean')\n"),
        ("unused.txt", ""),
    ]);
    project.setup(&[]);
    assert!(!project.build());

    project.edit("sub/meson.build", "configure_file(output: 'sub.h', configuration: {'VALUE': 2})\n");
    assert!(project.build());
    assert!(project.built("sub/sub.h").contains("#define VALUE 2"));
    assert!(!project.build());

    for path in ["meson.build", "meson.options", "subprojects/sp/meson.build", "subprojects/sp/meson_options.txt"] {
        project.edit(path, &fs::read_to_string(project.dir.join(path)).unwrap());
        assert!(project.build(), "{path} did not regenerate");
        assert!(!project.build(), "{path} regenerated twice");
    }
    project.edit("unused.txt", "");
    assert!(!project.build());

    project.edit("meson.build", "project('m')\n");
    fs::remove_dir_all(project.dir.join("sub")).unwrap();
    assert!(project.build());
    assert!(!project.build());
}

#[test]
fn regeneration_keeps_the_environment_of_the_first_setup() {
    let project = Project::new("environment", &[
        ("meson.build", "project('m', 'c')\nexecutable('app', 'app.c')\n"),
        ("app.c", "int main(void) { return VALUE; }\n"),
    ]);
    project.setup(&[("CC", "cc"), ("CFLAGS", "-DVALUE=0")]);
    let configured = project.built("build.ninja");
    assert!(configured.contains("-DVALUE=0"));
    assert!(!project.build());

    // Without the saved flags this fails to compile.
    project.edit("meson.build", "project('m', 'c')\nexecutable('app', 'app.c')\n");
    assert!(project.build());
    assert_eq!(project.built("build.ninja"), configured);
    assert!(!project.build());
}

#[test]
fn always_stale_targets_run_in_every_build() {
    let project = Project::new("always-stale", &[
        ("meson.build", "project('m')
tag = vcs_tag(command: [files('tag.sh'), 'tag'], input: files('tag.in'), output: 'tag.h', install: true, install_dir: 'share')
custom_target('copy', input: tag, output: 'copy', command: ['sh', '-c', 'cp \"$1\" \"$2\"; echo run >> copies', 'sh', '@INPUT@', '@OUTPUT@'], build_by_default: true)
custom_target('always', output: 'always', command: ['sh', '-c', 'touch \"$1\"; echo run >> always-runs', 'sh', '@OUTPUT@'], build_always_stale: true, build_by_default: true)
"),
        ("tag.in", "tag @VCS_TAG@\n"),
        ("tag.sh", "#!/bin/sh\ncat \"$1\"\n"),
        ("tag", "first"),
    ]);
    project.setup(&[]);
    project.build();
    project.edit("tag", "second");
    fs::remove_file(project.dir.join("build/copies")).unwrap();
    project.build();
    assert_eq!(project.built("copy"), "tag second\n");

    // The tag is read again, but what uses it stays as it is.
    project.edit("tag.in", "tag @VCS_TAG@\n");
    project.build();
    project.build();
    assert_eq!(project.built("copies"), "run\n");
    assert_eq!(project.built("always-runs"), "run\n".repeat(4));

    project.edit("tag.sh", "#!/bin/sh\necho third\n");
    project.build();
    assert_eq!(project.built("copy"), "tag third\n");
    let installed = project.dir.join("installed");
    let output = project.tool(&["meson", "install", "-C", "build", "--destdir", installed.to_str().unwrap()], &[]);
    assert!(output.status.success(), "{output:?}");
    assert_eq!(fs::read_to_string(installed.join("usr/local/share/tag.h")).unwrap(), "tag third\n");
}

#[test]
fn custom_targets_follow_the_files_and_programs_they_name() {
    let project = Project::new("named-inputs", &[
        ("meson.build", "project('m', 'c')
tool = executable('tool', 'tool.c')
both = both_libraries('both', 'both.c')
custom_target('out', output: 'out', command: ['sh', '-c', 'touch \"$1\"; echo run >> runs', 'sh', '@OUTPUT@'], input: 'in put.txt', depend_files: ['one.txt', [files('two words.txt', 'a:b$c.txt')]], depends: [[tool], [[both]]], build_by_default: true)
"),
        ("tool.c", "int main(void) { return 0; }\n"),
        ("both.c", "int both(void) { return 0; }\n"),
        ("in put.txt", ""),
        ("one.txt", ""),
        ("two words.txt", ""),
        ("a:b$c.txt", ""),
    ]);
    project.setup(&[]);
    project.build();
    let edits = [
        ("in put.txt", "edited"),
        ("one.txt", "edited"),
        ("two words.txt", "edited"),
        ("a:b$c.txt", "edited"),
        ("tool.c", "int main(void) { return 1; }\n"),
        ("both.c", "int both(void) { return 1; }\n"),
    ];
    for (path, contents) in edits {
        fs::remove_file(project.dir.join("build/runs")).unwrap();
        project.edit(path, contents);
        project.build();
        project.build();
        assert_eq!(fs::read_to_string(project.dir.join("build/runs")).unwrap_or_default(), "run\n", "{path}");
    }
}
