use std::fs;
use std::path::PathBuf;
use std::process::{Command, Output};

struct Project(PathBuf);
impl Project {
    fn new(name: &str) -> Self {
        let p = Self(std::env::temp_dir().join(format!("gluon-header-probe-{}-{name}", std::process::id())));
        p.write("meson.options", "option('off', type:'feature', value:'disabled')\n");
        p.write("direct/choice.h", "#define DIRECT_OK 1\n");
        p.write("explicit/choice.h", "#error explicit must not win over direct\n");
        p.write("dep/choice.h", "#error dependency must not win over direct or explicit\n");
        p.write("explicit/explicit-choice.h", "#define EXPLICIT_OK 1\n");
        p.write("dep/explicit-choice.h", "#error dependency must not win over explicit\n");
        p.write("dep/dependency-only.h", "#define DEP_OK 1\n");
        p.write("direct/guarded.h", "#if !defined(DEP_MACRO) || DEP_MACRO != 2 || !defined(PREFIX_ONE) || !defined(PREFIX_TWO)\n#error macro order or prefix missing\n#endif\n");
        p.write("direct/poison.h", "#error deliberately unusable existing header\n");
        p.write("direct/bad-syntax.h", "this is not a valid declaration !!!\n");
        p
    }

    fn write(&self, path: &str, content: &str) {
        let path = self.0.join("src").join(path);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(path, content).unwrap();
    }

    fn setup(&self, script: &str) -> Output {
        self.write("meson.build", script);
        Command::new(env!("CARGO_BIN_EXE_meson"))
            .arg("setup").arg(self.0.join("build")).arg(self.0.join("src"))
            .output().unwrap()
    }
}

impl Drop for Project {
    fn drop(&mut self) { let _ = fs::remove_dir_all(&self.0); }
}

fn text(output: &Output) -> String {
    format!("{}\n{}", String::from_utf8_lossy(&output.stdout), String::from_utf8_lossy(&output.stderr))
}

#[test]
fn c_and_cpp_header_probes_distinguish_existence_from_usability() {
    let p = Project::new("valid");
    let output = p.setup(r#"project('header-order', ['c','cpp'], meson_version:'>=1.12')
dep = declare_dependency(include_directories:'dep', compile_args:['-DDEP_MACRO=1'])
dep_flags = declare_dependency(compile_args:['-I' + (meson.current_source_dir() / 'dep')])
explicit = '-I' + (meson.current_source_dir() / 'explicit')
direct = include_directories('direct')
foreach lang : ['c','cpp']
  cc = meson.get_compiler(lang)
  assert(cc.check_header('choice.h', include_directories:direct, args:[explicit], dependencies:dep), 'direct before explicit and dep')
  assert(cc.check_header('explicit-choice.h', args:[explicit], dependencies:dep), 'explicit before dep')
  assert(cc.check_header('explicit-choice.h', args:[explicit], dependencies:dep_flags), 'explicit before dep compile include')
  assert(cc.check_header('dependency-only.h', dependencies:dep_flags), 'dependency compile include')
  assert(cc.check_header('dependency-only.h', dependencies:dep), 'dependency check')
  assert(cc.has_header('dependency-only.h', dependencies:dep), 'dependency has')
  assert(cc.check_header('guarded.h', include_directories:[['direct'],[direct]], dependencies:dep, args:['-DDEP_MACRO=2'], prefix:['#define PREFIX_ONE','#define PREFIX_TWO']), 'prefix list and explicit macro override')
  assert(not cc.check_header('guarded.h', include_directories:'direct', dependencies:dep, prefix:['#define PREFIX_ONE','#define PREFIX_TWO']), 'without explicit macro override')
  assert(cc.has_header('poison.h', include_directories:'direct'), 'poison exists')
  assert(not cc.check_header('poison.h', include_directories:'direct'), 'poison unusable')
  assert(not cc.has_header('poison.h', include_directories:'direct', args:['-U__has_include']), 'preprocess fallback observes error')
  assert(cc.has_header('bad-syntax.h', include_directories:'direct', args:['-U__has_include']), 'preprocess fallback accepts syntax-only defect')
  assert(not cc.check_header('bad-syntax.h', include_directories:'direct', args:['-U__has_include']), 'compile rejects syntax defect')
  assert(not cc.has_header('missing.h', include_directories:'direct'), 'missing has')
  assert(not cc.check_header('missing.h', include_directories:'direct'), 'missing check')
  assert(not cc.has_header('poison.h', include_directories:'absent', required:get_option('off')), 'disabled before raw include validation')
  assert(not cc.check_header('choice.h', include_directories:'direct', required:get_option('off')), 'disabled usable header')
endforeach
"#);
    assert!(output.status.success(), "{}", text(&output));
}

#[test]
fn required_and_invalid_header_probes_report_the_operation() {
    for (case, expr, diagnostic) in [
        ("required-missing", "cc.has_header('missing.h', include_directories:'direct', required:true)", "C header 'missing.h' not found"),
        ("required-poison", "cc.check_header('poison.h', include_directories:'direct', required:true)", "C header 'poison.h' not usable"),
        ("invalid-raw", "cc.has_header('missing.h', include_directories:'absent')", "Include dir absent does not exist."),
        ("invalid-check-raw", "cc.check_header('missing.h', include_directories:[7])", "include_directories"),
        ("wrong-required-type", "cc.check_header('missing.h', required:'bad')", "compiler.check_header keyword argument 'required' was of type str but should have been one of: bool, Feature"),
    ] {
        let p = Project::new(case);
        let output = p.setup(&format!("project('header-negative','c', meson_version:'>=1.12')\ncc=meson.get_compiler('c')\n{expr}\n"));
        let detail = text(&output);
        assert!(!output.status.success() && detail.contains(diagnostic), "{case}: {detail}");
    }
    for (case, expr, diagnostic) in [
        ("cpp-required-missing", "cc.has_header('missing.h', include_directories:'direct', required:true)", "C++ header 'missing.h' not found"),
        ("cpp-required-poison", "cc.check_header('poison.h', include_directories:'direct', required:true)", "C++ header 'poison.h' not usable"),
    ] {
        let p = Project::new(case);
        let output = p.setup(&format!("project('header-negative-cpp','cpp', meson_version:'>=1.12')\ncc=meson.get_compiler('cpp')\n{expr}\n"));
        let detail = text(&output);
        assert!(!output.status.success() && detail.contains(diagnostic), "{case}: {detail}");
    }
}
