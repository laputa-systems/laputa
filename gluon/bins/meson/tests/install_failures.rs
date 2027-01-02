use std::fs;
use std::path::PathBuf;
use std::process::{Command, Output};

struct Project(PathBuf);

impl Drop for Project {
    fn drop(&mut self) { let _ = fs::remove_dir_all(&self.0); }
}

impl Project {
    fn new(name: &str, definition: &str) -> Self {
        let project = Self(std::env::temp_dir().join(format!("gluon-install-{name}-{}", std::process::id())));
        let _ = fs::remove_dir_all(&project.0);
        fs::create_dir_all(project.0.join("src")).unwrap();
        project.write("src/meson.build", definition);
        project.write("src/data.txt", "data\n");
        project.write("src/main.c", &format!("static int {SYMBOL}(void) {{ return 1; }}\nint main(void) {{ return {SYMBOL}() - 1; }}\n"));
        let output = project.meson(&["setup", "build", "src", "--prefix=/usr"]);
        assert!(output.status.success(), "{output:?}");
        project
    }

    fn write(&self, path: &str, content: &str) { fs::write(self.0.join(path), content).unwrap(); }

    fn meson(&self, args: &[&str]) -> Output {
        Command::new(env!("CARGO_BIN_EXE_meson")).args(args).current_dir(&self.0).output().unwrap()
    }

    /// Installs what is already built to `dest` and returns the exit status and what was printed.
    fn install(&self, args: &[&str]) -> (Option<i32>, String) {
        let dest = self.dest();
        let mut all = vec!["install", "-C", "build", "--no-rebuild", "--destdir", dest.to_str().unwrap()];
        all.extend(args);
        let output = self.meson(&all);
        let printed = [output.stdout, output.stderr].concat();
        (output.status.code(), String::from_utf8(printed).unwrap())
    }

    fn dest(&self) -> PathBuf { self.0.join("dest") }

    fn compile(&self, output: &str) {
        let status = Command::new("cc").args(["-o", output, "src/main.c"]).current_dir(&self.0).status().unwrap();
        assert!(status.success());
    }
}

const SYMBOL: &str = "only_in_the_symbol_table";
const PROGRAM: &str = "project('p', 'c')\nexecutable('program', 'main.c', install: true)\ninstall_data('data.txt', install_dir: 'share')\n";

#[test]
fn a_program_that_was_not_built_fails_the_install() {
    let project = Project::new("unbuilt", PROGRAM);
    let (status, printed) = project.install(&[]);
    assert_eq!(status, Some(1), "{printed}");
    assert!(printed.contains("program"), "{printed}");
    assert!(!project.dest().join("usr/share/data.txt").exists(), "went on after the failure");
    project.compile("build/program");
    assert_eq!(project.install(&[]).0, Some(0));
    assert!(project.dest().join("usr/share/data.txt").is_file());
}

#[test]
fn a_destination_that_is_a_directory_fails_the_install() {
    let project = Project::new("conflict", "project('p')\ninstall_data('data.txt', install_dir: 'share')\n");
    fs::create_dir_all(project.dest().join("usr/share/data.txt")).unwrap();
    let (status, printed) = project.install(&[]);
    assert_eq!(status, Some(1), "{printed}");
}

#[test]
fn a_dry_run_names_the_files_and_writes_none() {
    let project = Project::new("dry", "project('p')\ninstall_data('data.txt', install_dir: 'share')\ninstall_emptydir('empty')\n");
    let (status, printed) = project.install(&["--dry-run"]);
    assert_eq!(status, Some(0), "{printed}");
    assert!(printed.contains("data.txt"), "{printed}");
    assert!(!project.dest().exists());
}

#[test]
fn a_plan_of_another_version_is_refused() {
    let project = Project::new("plan", "project('p')\ninstall_data('data.txt', install_dir: 'share')\n");
    let plan = project.0.join("build/meson-private/install_plan.json");
    let text = fs::read_to_string(&plan).unwrap();
    let older = text.replacen("\"version\":2", "\"version\":1", 1).replacen("\"version\": 2", "\"version\": 1", 1);
    assert_ne!(text, older);
    fs::write(&plan, older).unwrap();
    let (status, printed) = project.install(&[]);
    assert_eq!(status, Some(1), "{printed}");
    assert!(printed.contains("--reconfigure"), "{printed}");
    assert!(!project.dest().exists());
}

#[test]
fn strip_removes_symbols_and_the_program_still_runs() {
    let project = Project::new("strip", PROGRAM);
    project.compile("build/program");
    let installed = project.dest().join("usr/bin/program");
    let has_symbol = || fs::read(&installed).unwrap().windows(SYMBOL.len()).any(|bytes| bytes == SYMBOL.as_bytes());
    assert_eq!(project.install(&[]).0, Some(0));
    assert!(has_symbol());
    let (status, printed) = project.install(&["--strip"]);
    assert_eq!(status, Some(0), "{printed}");
    assert!(!has_symbol(), "{printed}");
    assert!(Command::new(&installed).status().unwrap().success());
}
