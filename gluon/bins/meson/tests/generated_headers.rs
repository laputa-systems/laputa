use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, Output};

struct TempDir(PathBuf);

impl Drop for TempDir {
    fn drop(&mut self) { let _ = fs::remove_dir_all(&self.0); }
}

fn project(name: &str, files: &[(&str, &str)]) -> TempDir {
    let root = TempDir(std::env::temp_dir().join(format!("gluon-generated-headers-{name}-{}", std::process::id())));
    for (path, contents) in files {
        let path = root.0.join(path);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(path, contents).unwrap();
    }
    root
}

fn setup(root: &TempDir, name: &str) -> PathBuf {
    let build = root.0.join(name);
    let output = Command::new(env!("CARGO_BIN_EXE_meson")).arg("setup").arg(&build).arg(&root.0).output().unwrap();
    assert!(output.status.success(), "{output:?}");
    build
}

fn ninja(build: &Path, args: &[&str]) -> Output {
    Command::new("ninja").arg("-C").arg(build).args(args).output().unwrap()
}

fn succeeds(build: &Path, args: &[&str]) -> String {
    let output = ninja(build, args);
    let text = String::from_utf8_lossy(&output.stdout).into_owned();
    assert!(output.status.success(), "ninja {args:?}: {text}");
    text
}

/// `main.c` reads a header of `outer`, which includes one that the build makes for `inner`.
/// Its target doesn't name that header, and only links to the library.
const LINKED: &[(&str, &str)] = &[
    ("meson.build", "project('p', 'c')\nsubdir('api')\nsubdir('use')\n"),
    ("api/meson.build", "\
slow = find_program('slow.sh')
api = include_directories('.')
value_h = custom_target('value.h', input: 'value.in', output: 'value.h', command: [slow, '@INPUT@', '@OUTPUT@'])
inner = static_library('inner', 'inner.c', value_h)
outer = static_library('outer', 'outer.c', link_with: inner)
"),
    ("api/value.in", "#define VALUE 7\n"),
    ("api/outer.h", "#include <value.h>\nint outer(void);\n"),
    ("api/inner.c", "#include <value.h>\nint inner(void) { return VALUE; }\n"),
    ("api/outer.c", "#include \"outer.h\"\nint inner(void);\nint outer(void) { return inner(); }\n"),
    ("use/meson.build", "executable('use', 'main.c', 'plain.c', include_directories: api, link_with: outer)\n"),
    ("use/main.c", "#include <outer.h>\nint plain(void);\nint main(void) { return outer() == VALUE ? plain() : 1; }\n"),
    ("use/plain.c", "int plain(void) { return 0; }\n"),
];

fn linked(name: &str) -> TempDir {
    let root = project(name, LINKED);
    let script = root.0.join("api/slow.sh");
    fs::write(&script, "#!/bin/sh\nsleep 1\ncp \"$1\" \"$2\"\n").unwrap();
    use std::os::unix::fs::PermissionsExt;
    fs::set_permissions(&script, fs::Permissions::from_mode(0o755)).unwrap();
    root
}

fn object(build: &Path, source: &str) -> String {
    let manifest = fs::read_to_string(build.join("build.ninja")).unwrap();
    let edge = manifest.lines().find(|line| line.starts_with("build ") && line.contains(source) && line.contains("_COMPILER"));
    edge.unwrap().strip_prefix("build ").unwrap().split(':').next().unwrap().to_string()
}

#[test]
fn a_compile_waits_for_the_generated_headers_of_linked_libraries() {
    let root = linked("order");
    // Asked for alone, the object is built first in any schedule that doesn't wait.
    let build = setup(&root, "alone");
    succeeds(&build, &[&object(&build, "main.c")]);
    for jobs in ["-j1", "-j16"] {
        let build = setup(&root, &format!("build{jobs}"));
        succeeds(&build, &[jobs]);
        assert!(succeeds(&build, &[]).contains("no work to do"));
    }
}

#[test]
fn a_changed_header_rebuilds_only_the_sources_that_include_it() {
    let root = linked("rebuild");
    let build = setup(&root, "build");
    succeeds(&build, &[]);
    fs::write(root.0.join("api/value.in"), "#define VALUE 8\n").unwrap();
    // The sources that include the header may only be compiled by the build after the one that
    // makes it, so this looks at both.
    let output = succeeds(&build, &["-v"]) + &succeeds(&build, &["-v"]);
    for (source, compiled) in [("inner.c", 1), ("outer.c", 1), ("main.c", 1), ("plain.c", 0)] {
        let runs = output.lines().filter(|line| line.ends_with(&format!("/{source}"))).count();
        assert_eq!(runs, compiled, "{source}: {output}");
    }
    assert!(succeeds(&build, &[]).contains("no work to do"));
}

/// The first setup already searches the build directory that a later command fills.
#[test]
fn a_first_setup_searches_directories_of_headers_that_are_not_made_yet() {
    let root = project("directories", &[
        ("meson.build", "project('p', 'c')\napi = include_directories('api')\nsubdir('api/gen')\nsubdir('use')\n"),
        ("api/gen/meson.build", "value_h = custom_target('value.h', input: 'value.in', output: 'value.h', command: [find_program('cp'), '@INPUT@', '@OUTPUT@'])\n"),
        ("api/gen/value.in", "#define VALUE 0\n"),
        ("use/meson.build", "executable('use', 'main.c', value_h, include_directories: api)\n"),
        ("use/main.c", "#include <gen/value.h>\nint main(void) { return VALUE; }\n"),
    ]);
    succeeds(&setup(&root, "build"), &[]);
}
