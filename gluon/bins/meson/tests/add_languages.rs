use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, Output};

struct Project(PathBuf);

impl Project {
    fn new(name: &str, definition: &str) -> Self {
        let p = Self(std::env::temp_dir().join(format!("gluon-add-languages-{}-{name}", std::process::id())));
        p.write("meson.build", definition);
        p.write("meson.options", "option('off',type:'feature',value:'disabled')\n");
        p.write("main.c", "#include <stdio.h>\nint main(void){puts(\"late-c-ok\");return 0;}\n");
        p.write("main.cpp", "#include <iostream>\nint main(){std::cout << \"late-cpp-ok\" << std::endl;return 0;}\n");
        p
    }

    fn write(&self, path: &str, content: &str) {
        let path = self.0.join("src").join(path);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(path, content).unwrap();
    }

    fn setup(&self, missing_cpp: bool) -> PathBuf {
        let build = self.0.join("build");
        let mut cmd = Command::new(env!("CARGO_BIN_EXE_meson"));
        cmd.arg("setup").arg(&build).arg(self.0.join("src"));
        if missing_cpp { cmd.env("CXX", self.0.join("nonexistent-cxx")); }
        let output = cmd.output().unwrap();
        succeeds(&output);
        build
    }

    fn child(&self, definition: &str) {
        self.write("subprojects/child/meson.build", definition);
        self.write("subprojects/child/child.cpp", "#include <iostream>\nint main(){std::cout << \"late-cpp-ok\" << std::endl;return 0;}\n");
    }
}

impl Drop for Project {
    fn drop(&mut self) { let _ = fs::remove_dir_all(&self.0); }
}

fn succeeds(output: &Output) {
    assert!(output.status.success(), "{output:?}");
}

fn build_run(build: &Path, exe: &str, expected: &str) {
    succeeds(&Command::new("ninja").arg("-C").arg(build).arg("-j2").output().unwrap());
    let output = Command::new(build.join(exe)).output().unwrap();
    succeeds(&output);
    assert_eq!(String::from_utf8_lossy(&output.stdout).trim(), expected);
}

fn compiler_rule_count(manifest: &str, language: &str) -> usize {
    let rule = format!("rule {language}_COMPILER");
    manifest.lines().filter(|line| *line == rule.as_str()).count()
}

#[test]
fn successfully_added_languages_have_exactly_one_compile_rule() {
    for (name, call) in [
        ("late", "assert(add_languages('cpp',required:true))"),
        ("repeated", "assert(add_languages('cpp',required:true))\nassert(add_languages('cpp',required:true))"),
        ("optional-found", "assert(add_languages('cpp',required:false))"),
        ("array", "assert(add_languages(['cpp'],required:true))"),
    ] {
        let p = Project::new(name, &format!("project('late-cpp','c')\n{call}\nexecutable('program','main.cpp')\n"));
        let build = p.setup(false);
        let manifest = fs::read_to_string(build.join("build.ninja")).unwrap();
        assert_eq!(compiler_rule_count(&manifest, "cpp"), 1, "{manifest}");
        build_run(&build, "program", "late-cpp-ok");
    }
    let p = Project::new("late-c", "project('late-c')\nassert(add_languages('c',required:true))\nexecutable('program','main.c')\n");
    let build = p.setup(false);
    let manifest = fs::read_to_string(build.join("build.ninja")).unwrap();
    assert_eq!(compiler_rule_count(&manifest, "c"), 1, "{manifest}");
    assert_eq!(compiler_rule_count(&manifest, "cpp"), 0, "{manifest}");
    build_run(&build, "program", "late-c-ok");
}

#[test]
fn optional_and_disabled_languages_do_not_emit_a_rule() {
    for (name, call, missing) in [
        ("disabled", "assert(not add_languages('cpp',required:get_option('off')))", false),
        ("optional-missing", "assert(not add_languages('cpp',required:false))", true),
    ] {
        let p = Project::new(name, &format!("project('late-c','c')\n{call}\nexecutable('program','main.c')\n"));
        let build = p.setup(missing);
        let manifest = fs::read_to_string(build.join("build.ninja")).unwrap();
        assert_eq!(compiler_rule_count(&manifest, "cpp"), 0, "{manifest}");
        build_run(&build, "program", "late-c-ok");
    }
}

#[test]
fn subproject_languages_are_kept_only_for_successful_subprojects() {
    let p = Project::new("child", "project('outer','c')\nsubproject('child')\n");
    p.child("project('child','c')\nassert(add_languages('cpp',required:true))\nexecutable('child-program','child.cpp')\n");
    let build = p.setup(false);
    let manifest = fs::read_to_string(build.join("build.ninja")).unwrap();
    assert_eq!(compiler_rule_count(&manifest, "cpp"), 1, "{manifest}");
    build_run(&build, "subprojects/child/child-program", "late-cpp-ok");

    let p = Project::new("failed-child", "project('outer','c')\nsub = subproject('child',required:false)\nassert(not sub.found())\nexecutable('program','main.c')\n");
    p.child("project('child','c')\nassert(add_languages('cpp',required:true))\nexecutable('not-built','child.cpp')\nerror('deliberate optional subproject failure')\n");
    let build = p.setup(false);
    let manifest = fs::read_to_string(build.join("build.ninja")).unwrap();
    assert_eq!(compiler_rule_count(&manifest, "cpp"), 0, "{manifest}");
    assert!(!manifest.contains("not-built"), "{manifest}");
    build_run(&build, "program", "late-c-ok");
}
