use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, Output};

struct Project(PathBuf);
impl Project {
    fn new(name: &str) -> Self {
        Self(std::env::temp_dir().join(format!("gluon-absolute-include-{}-{name}", std::process::id())))
    }
    fn write(&self, path: &str, content: &str) {
        let path = self.0.join(path);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(path, content).unwrap();
    }
    fn setup(&self) -> Output {
        Command::new(env!("CARGO_BIN_EXE_meson")).arg("setup").arg(self.0.join("build")).arg(self.0.join("src")).output().unwrap()
    }
}
impl Drop for Project { fn drop(&mut self) { let _ = fs::remove_dir_all(&self.0); } }

fn success(output: Output) -> String {
    assert!(output.status.success(), "{}\n{}", String::from_utf8_lossy(&output.stdout), String::from_utf8_lossy(&output.stderr));
    String::from_utf8_lossy(&output.stdout).into_owned()
}

#[test]
fn nested_absolute_declaration_is_not_prefixed_with_the_source_subdir() {
    let p = Project::new("external");
    let outside = p.0.join("outside");
    p.write("outside/external.h", "#define EXTERNAL_VALUE 42\n");
    p.write("src/sub/inc/local.h", "#define LOCAL_VALUE 7\n");
    p.write("src/meson.build", "project('nested-absolute', 'c')\ncc = meson.get_compiler('c')\nsubdir('sub')\n");
    p.write("src/sub/meson.build", &format!(r#"inc = include_directories('inc', '{}')
assert(cc.get_define('EXTERNAL_VALUE', prefix: '#include "external.h"', include_directories: inc) == '42', 'external macro')
assert(cc.get_define('LOCAL_VALUE', prefix: '#include "local.h"', include_directories: inc) == '7', 'local macro')
executable('app', 'main.c', include_directories: inc)
"#, outside.display()));
    p.write("src/sub/main.c", "#include \"external.h\"\n#include \"local.h\"\nint main(void){return EXTERNAL_VALUE != 42 || LOCAL_VALUE != 7;}\n");
    success(p.setup());
    let build = p.0.join("build");
    let ninja = fs::read_to_string(build.join("build.ninja")).unwrap();
    let args = ninja.lines().find(|line| line.trim_start().starts_with("ARGS = ")).unwrap();
    assert!(args.split_whitespace().any(|arg| arg == format!("-I{}", outside.display())), "{args}");
    success(Command::new("ninja").arg("-C").arg(&build).output().unwrap());
    success(Command::new(build.join("sub/app")).output().unwrap());
    assert!(success(Command::new("ninja").arg("-C").arg(&build).output().unwrap()).contains("no work to do"));
}

#[test]
fn nested_source_absolute_declaration_remains_rejected() {
    let p = Project::new("source");
    p.write("src/sub/inc/header.h", "\n");
    p.write("src/meson.build", "project('nested-source', 'c')\nsubdir('sub')\n");
    let contained = fs::canonicalize(p.0.join(Path::new("src/sub/inc"))).unwrap();
    p.write("src/sub/meson.build", &format!("inc = include_directories('{}')\n", contained.display()));
    let output = p.setup();
    assert!(!output.status.success(), "{output:?}");
    let text = format!("{}{}", String::from_utf8_lossy(&output.stdout), String::from_utf8_lossy(&output.stderr));
    assert!(text.contains("absolute path to a dir in the source tree"), "{text}");
}
