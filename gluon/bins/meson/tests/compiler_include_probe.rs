use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

struct TempDir(PathBuf);
impl Drop for TempDir { fn drop(&mut self) { let _ = fs::remove_dir_all(&self.0); } }

fn write(root: &Path, path: &str, content: &str) {
    let path = root.join(path);
    fs::create_dir_all(path.parent().unwrap()).unwrap();
    fs::write(path, content).unwrap();
}

#[test]
fn compiler_probes_resolve_declared_absolute_and_dependency_includes() {
    let guard = TempDir(std::env::temp_dir().join(format!("gluon-compiler-include-probe-{}", std::process::id())));
    let src = guard.0.join("src");
    let build = guard.0.join("build");
    let outside = guard.0.join("outside");
    write(&outside, "outside.h", "#define OUTSIDE_VALUE 43\n");
    write(&src, "rootinc/root.h", "#define ROOT_VALUE 71\n");
    write(&src, "sub/inc/order.h", "#define ORDER_VALUE 17\n");
    write(&src, "sub/helper.c", "int helper(void) { return 1; }\n");
    write(&build, "sub/inc/order.h", "#define ORDER_VALUE 29\n");
    write(&build, "sub/inc/generated.h", "#define GENERATED_VALUE 61\n");
    write(&build, "sub/libhelper.a.p/private.h", "#define PRIVATE_VALUE 89\n");
    write(&src, "meson.build", &format!(r#"project('probe-paths', 'c')
cc = meson.get_compiler('c')
abs_inc = include_directories('{}')
root_inc = include_directories('rootinc')
assert(cc.compiles('#include "outside.h"\nint main(void){{return OUTSIDE_VALUE != 43;}}', include_directories: abs_inc), 'absolute compiles')
assert(cc.has_header_symbol('outside.h', 'OUTSIDE_VALUE', include_directories: abs_inc), 'absolute symbol')
assert(cc.get_define('OUTSIDE_VALUE', prefix: '#include "outside.h"', include_directories: abs_inc) == '43', 'absolute define')
subdir('sub')
"#, outside.display()));
    write(&src, "sub/meson.build", r#"inc = include_directories('inc')
dep = declare_dependency(include_directories: inc)
helper = static_library('helper', 'helper.c')
private_inc = helper.private_dir_include()
assert(cc.compiles('#include "order.h"\nint main(void){return ORDER_VALUE != 17;}', include_directories: inc), 'subdir compiles')
assert(cc.has_header_symbol('order.h', 'ORDER_VALUE', include_directories: inc), 'subdir symbol')
assert(cc.get_define('ORDER_VALUE', prefix: '#include "order.h"', include_directories: inc) == '17', 'direct source first')
assert(cc.get_define('ORDER_VALUE', prefix: '#include "order.h"', dependencies: dep) == '29', 'dependency build first')
assert(cc.get_define('GENERATED_VALUE', prefix: '#include "generated.h"', include_directories: inc) == '61', 'direct generated header')
assert(cc.get_define('GENERATED_VALUE', prefix: '#include "generated.h"', dependencies: dep) == '61', 'dependency generated header')
assert(cc.get_define('ROOT_VALUE', prefix: '#include "root.h"', include_directories: root_inc) == '71', 'cross-directory declaration')
assert(cc.get_define('OUTSIDE_VALUE', prefix: '#include "outside.h"', include_directories: abs_inc) == '43', 'cross-directory absolute')
assert(cc.get_define('PRIVATE_VALUE', prefix: '#include "private.h"', include_directories: private_inc) == '89', 'private build path')
"#);
    let output = Command::new(env!("CARGO_BIN_EXE_meson")).arg("setup").arg(&build).arg(&src).output().unwrap();
    assert!(output.status.success(), "{}\n{}", String::from_utf8_lossy(&output.stdout), String::from_utf8_lossy(&output.stderr));
}
