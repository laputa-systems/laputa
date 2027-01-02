use std::fs;
use std::path::PathBuf;
use std::process::{Command, Output};

struct Project(PathBuf);
impl Project {
    fn new(name: &str) -> Self {
        let p = Self(std::env::temp_dir().join(format!("gluon-raw-include-probe-{}-{name}", std::process::id())));
        p.write("src/meson.build", "project('raw-inc-control','c')\ncc=meson.get_compiler('c')\nrootinc=include_directories('inc')\nsubdir('sub')\n");
        p.write("src/inc/order.h", "#define VALUE 71\n");
        p.write("src/sub/inc/order.h", "#define VALUE 17\n");
        p.write("outside/external.h", "#define EXTERNAL 42\n");
        p.write("src/sub/file", "not a directory\n");
        p.write("build/sub/inc/order.h", "#define VALUE 29\n");
        p.write("build/sub/generated-inc/generated.h", "#define GEN_ONLY 61\n");
        p
    }
    fn write(&self, path: &str, content: &str) {
        let path = self.0.join(path);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(path, content).unwrap();
    }
    fn setup(&self, script: &str) -> Output {
        self.write("src/sub/meson.build", script);
        Command::new(env!("CARGO_BIN_EXE_meson")).arg("setup").arg(self.0.join("build")).arg(self.0.join("src")).output().unwrap()
    }
}
impl Drop for Project { fn drop(&mut self) { let _ = fs::remove_dir_all(&self.0); } }

fn text(output: &Output) -> String {
    format!("{}\n{}", String::from_utf8_lossy(&output.stdout), String::from_utf8_lossy(&output.stderr))
}

#[test]
fn raw_compiler_probe_includes_use_call_site_and_preserve_declared_order() {
    let p = Project::new("valid");
    let external = p.0.join("outside");
    let output = p.setup(&format!(r#"assert(cc.get_define('VALUE', prefix: '#include "order.h"', include_directories: 'inc') == '17', 'raw caller source first')
assert(cc.has_header_symbol('order.h', 'VALUE', include_directories: 'inc'), 'raw header symbol')
assert(cc.get_define('EXTERNAL', prefix: '#include "external.h"', include_directories: '{0}') == '42', 'raw external absolute')
assert(cc.get_define('GEN_ONLY', prefix: '#include "generated.h"', include_directories: 'generated-inc') == '61', 'raw build-only')
assert(cc.get_define('VALUE', prefix: '#include "order.h"', include_directories: rootinc) == '71', 'typed root declaration')
assert(cc.get_define('VALUE', prefix: '#include "order.h"', dependencies: declare_dependency(include_directories: 'inc')) == '29', 'dependency build first')
assert(cc.get_define('VALUE', prefix: '#include "order.h"', include_directories: [['inc'], [rootinc]]) == '17', 'nested raw first')
assert(cc.get_define('VALUE', prefix: '#include "order.h"', include_directories: [[rootinc], ['inc']]) == '71', 'nested typed first')
assert(cc.compiles('#include "order.h"\n#include "external.h"\nint main(void){{return 0;}}', include_directories: [[rootinc], ['{0}']]), 'mixed nested array')
"#, external.display()));
    assert!(output.status.success(), "{}", text(&output));
}

#[test]
fn invalid_raw_compiler_probe_includes_are_not_silently_dropped() {
    for case in ["missing", "non-directory", "absolute-missing", "absolute-file", "source-contained", "source-dot", "integer", "mixed-invalid"] {
        let p = Project::new(case);
        let root = p.0.canonicalize().unwrap();
        // Construct the dotted lexical spelling explicitly; do not resolve it.
        let (value, diagnostic) = match case {
            "missing" => ("'missing-dir'".to_string(), "Include dir"),
            "non-directory" => ("'file'".to_string(), "Include dir"),
            "absolute-missing" => (format!("'{}/outside/missing'", root.display()), "Include dir"),
            "absolute-file" => (format!("'{}/outside/external.h'", root.display()), "Include dir"),
            "source-contained" => (format!("'{}/src/sub/inc'", root.display()), "absolute path to a dir in the source tree"),
            "source-dot" => (format!("'{}/./src/sub/inc'", root.display()), "absolute path to a dir in the source tree"),
            "integer" => ("7".to_string(), "include_directories"),
            "mixed-invalid" => ("[rootinc, [7]]".to_string(), "include_directories"),
            _ => unreachable!(),
        };
        let output = p.setup(&format!("message(cc.compiles('int main(void){{return 0;}}', include_directories: {value}))\n"));
        let detail = text(&output);
        assert!(!output.status.success() && detail.contains(diagnostic), "{case}: {detail}");
    }
}
