use std::path::{Path, PathBuf};
use std::process::Command;

#[test]
fn cli_child() {
    if let Some(args) = std::env::var_os("GLUON_RELATIVE_SOURCES_ARGS") {
        let args = args.to_str().unwrap().split('\n').map(str::to_owned).collect();
        std::process::exit(meson::Cli::parse_args_from(args).run());
    }
}

fn setup(source: &Path, build: &Path) {
    let output = Command::new(std::env::current_exe().unwrap())
        .args(["--exact", "cli_child", "--nocapture"])
        .env("GLUON_RELATIVE_SOURCES_ARGS", format!("meson\nsetup\n{}\n{}", build.display(), source.display()))
        .output().unwrap();
    assert!(output.status.success(), "{}\n{}", String::from_utf8_lossy(&output.stdout), String::from_utf8_lossy(&output.stderr));
}

fn project(root: &Path) -> PathBuf {
    let source = root.join("src");
    std::fs::create_dir_all(source.join("sub")).unwrap();
    std::fs::write(source.join("meson.build"), "project('p', 'c')
shared = files('shared.c')
subdir('sub')
custom_target('paths', input: 'shared.c', output: 'paths.txt', build_by_default: true,
  command: ['sh', '-c', 'echo \"$@\" > \"$0\"', '@OUTPUT@', '@INPUT@', '@SOURCE_ROOT@', '@BUILD_ROOT@', '@CURRENT_SOURCE_DIR@'])
").unwrap();
    std::fs::write(source.join("sub/meson.build"), "executable('app', 'main.c', shared)\n").unwrap();
    std::fs::write(source.join("sub/main.c"), "#include <stdio.h>\nconst char *shared(void);\nint main(void) { printf(\"%s %s\", __FILE__, shared()); return 0; }\n").unwrap();
    std::fs::write(source.join("shared.c"), "const char *shared(void) { return __FILE__; }\n").unwrap();
    source
}

fn build_and_check(build: &Path) {
    let output = Command::new("ninja").arg("-C").arg(build).output().unwrap();
    assert!(output.status.success(), "{}\n{}", String::from_utf8_lossy(&output.stdout), String::from_utf8_lossy(&output.stderr));
    let names = Command::new(build.join("sub/app")).output().unwrap();
    assert_eq!(String::from_utf8(names.stdout).unwrap(), "../src/sub/main.c ../src/shared.c");
    assert_eq!(std::fs::read_to_string(build.join("paths.txt")).unwrap(), "../src/shared.c ../src . ../src/\n");
}

#[test]
fn sources_reach_tools_relative_to_the_build_directory() {
    let root = std::env::temp_dir().join(format!("gluon-relative-sources-{}", std::process::id()));
    std::fs::create_dir_all(&root).unwrap();
    let source = project(&root);
    setup(&source, &root.join("build"));
    build_and_check(&root.join("build"));
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn a_symlinked_build_directory_still_reaches_its_sources() {
    let root = std::env::temp_dir().join(format!("gluon-relative-symlink-{}", std::process::id()));
    std::fs::create_dir_all(root.join("elsewhere/deep")).unwrap();
    let source = project(&root);
    std::fs::create_dir(root.join("build")).unwrap();
    std::os::unix::fs::symlink(root.join("build"), root.join("elsewhere/deep/build")).unwrap();
    setup(&source, &root.join("elsewhere/deep/build"));
    build_and_check(&root.join("elsewhere/deep/build"));
    std::fs::remove_dir_all(root).unwrap();
}
