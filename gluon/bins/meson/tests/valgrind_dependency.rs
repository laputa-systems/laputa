use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, Output};

struct Project(PathBuf);
impl Project {
    fn new() -> Self {
        let p = Self(std::env::temp_dir().join(format!("gluon-valgrind-pc-{}", std::process::id())));
        p.write("include/valgrind-fixture.h", "#define VALGRIND_FIXTURE 37\n");
        for name in ["valgrind", "glu49-otherfixture"] {
            p.write(&format!("pc/{name}.pc"), &format!("prefix={}\nincludedir=${{prefix}}/include\nsentinel=glu49\nName: {name}\nDescription: dependency fixture\nVersion: 3.99.0\nCflags: -I${{includedir}} -DGLU49_FLAG=5\nLibs: -L${{prefix}}/missing -lgluon49_missing_library\n", p.0.display()));
        }
        fs::create_dir_all(p.0.join("empty-pc")).unwrap();
        p
    }
    fn write(&self, path: &str, content: &str) {
        let path = self.0.join(path);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(path, content).unwrap();
    }
    fn setup(&self, name: &str, pc_dir: &str) -> Output {
        let pc = self.0.join(pc_dir);
        Command::new(env!("CARGO_BIN_EXE_meson"))
            .arg("setup").arg(self.0.join(format!("{name}-build"))).arg(self.0.join(name))
            .env("PKG_CONFIG_PATH", &pc).env("PKG_CONFIG_LIBDIR", &pc).output().unwrap()
    }
}
impl Drop for Project { fn drop(&mut self) { let _ = fs::remove_dir_all(&self.0); } }

fn text(output: &Output) -> String {
    format!("{}\n{}", String::from_utf8_lossy(&output.stdout), String::from_utf8_lossy(&output.stderr))
}
fn success(output: Output) -> String {
    let text = text(&output);
    assert!(output.status.success(), "{text}");
    text
}
fn build(path: &Path) -> Output { Command::new("ninja").arg("-C").arg(path).output().unwrap() }

fn expected_link_args(manifest: &str, valgrind: bool) -> bool {
    // The backend omits LINK_ARGS when it has no flags (e.g. on macOS).
    let flags = manifest.lines().find(|line| line.trim_start().starts_with("LINK_ARGS =")).unwrap_or("");
    if valgrind { !flags.contains("gluon49_missing_library") } else { flags.contains("-lgluon49_missing_library") }
}

#[test]
fn omitted_link_args_are_valid_only_for_the_valgrind_fixture() {
    assert!(expected_link_args("build app: c_LINKER app.p/main.c.o", true));
    assert!(!expected_link_args("build app: c_LINKER app.p/main.c.o", false));
    assert!(!expected_link_args("  LINK_ARGS = -lgluon49_missing_library", true));
    assert!(expected_link_args("  LINK_ARGS = -lgluon49_missing_library", false));
}

#[test]
fn valgrind_keeps_compile_arguments_and_metadata_but_does_not_link_libraries() {
    let p = Project::new();
    for (name, dependency) in [("valgrind", "valgrind"), ("ordinary", "glu49-otherfixture")] {
        p.write(&format!("{name}/meson.build"), &format!(r#"project('glu49', 'c')
        dep = dependency('{dependency}', method: 'pkg-config', version: '>=3.90')
        assert(dep.version() == '3.99.0', 'version')
        assert(dep.get_variable(pkgconfig: 'sentinel') == 'glu49', 'variable')
        executable('app', 'main.c', dependencies: dep)
"#));
        p.write(&format!("{name}/main.c"), "#include \"valgrind-fixture.h\"\nint main(void){return VALGRIND_FIXTURE != 37 || GLU49_FLAG != 5;}\n");
        success(p.setup(name, "pc"));
        let path = p.0.join(format!("{name}-build"));
        let manifest = fs::read_to_string(path.join("build.ninja")).unwrap();
        assert!(expected_link_args(&manifest, name == "valgrind"), "unexpected link args for {name}: {manifest}");
        if name == "valgrind" {
            success(build(&path));
            success(Command::new(path.join("app")).output().unwrap());
            assert!(success(build(&path)).contains("no work to do"));
        } else {
            let output = build(&path);
            assert!(!output.status.success() && text(&output).contains("gluon49_missing_library"), "{output:?}");
        }
    }
    for (name, pc_dir, requirement) in [("too-old", "pc", ">=100"), ("missing", "empty-pc", ">=3.90")] {
        p.write(&format!("{name}/meson.build"), &format!("project('glu49', 'c')\ndep = dependency('valgrind', method: 'pkg-config', version: '{requirement}', required: false)\nassert(not dep.found(), 'unexpected dependency')\n"));
        success(p.setup(name, pc_dir));
    }
}
