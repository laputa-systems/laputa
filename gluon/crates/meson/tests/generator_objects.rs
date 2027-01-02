use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::atomic::{AtomicUsize, Ordering};

static NEXT: AtomicUsize = AtomicUsize::new(0);

#[test]
fn cli_child() {
    if let Some(args) = std::env::var_os("GLUON_GENERATOR_OBJECTS_ARGS") {
        let args = args.to_str().unwrap().split('\n').map(str::to_owned).collect();
        std::process::exit(meson::Cli::parse_args_from(args).run());
    }
}

fn fixture() -> PathBuf {
    let dir = std::env::temp_dir().join(format!(
        "gluon-generator-objects-{}-{}",
        std::process::id(),
        NEXT.fetch_add(1, Ordering::Relaxed)
    ));
    std::fs::create_dir_all(dir.join("lib")).unwrap();
    dir.canonicalize().unwrap()
}

fn setup(dir: &Path) {
    let output = Command::new(std::env::current_exe().unwrap())
        .args(["--exact", "cli_child", "--nocapture"])
        .current_dir(dir)
        .env("GLUON_GENERATOR_OBJECTS_ARGS", "meson\nsetup\nbuild\n.")
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "{}\n{}",
        String::from_utf8_lossy(&output.stdout),
        String::from_utf8_lossy(&output.stderr)
    );
}

/// dav1d assembles its x86 sources with `generator(nasm, output: '@BASENAME@.obj')`
/// in `src/` and passes the outputs to `library()` as sources. The test links an
/// executable: a static archive edge would run the test binary as `meson --internal`.
#[test]
fn generator_objects_in_a_subdir_link_into_their_target() {
    let dir = fixture();
    std::fs::write(dir.join("meson.build"), "project('p', 'c')\nsubdir('lib')\n").unwrap();
    std::fs::write(
        dir.join("lib/meson.build"),
        "objgen = generator(find_program('cc'), output: '@BASENAME@.obj', depfile: '@BASENAME@.obj.d',\n  arguments: ['-c', '-MD', '-MF', '@DEPFILE@', '@EXTRA_ARGS@', '@INPUT@', '-o', '@OUTPUT@'])\nexecutable('use', 'main.c', 'wrap.c', objgen.process('value.c', extra_args: '-DVALUE=41'))\n",
    )
    .unwrap();
    std::fs::write(dir.join("lib/main.c"), "int wrapped(void);\nint main(void) { return wrapped() != 42; }\n").unwrap();
    std::fs::write(dir.join("lib/wrap.c"), "int value(void);\nint wrapped(void) { return value() + 1; }\n").unwrap();
    std::fs::write(dir.join("lib/value.h"), "#define OFFSET 0\n").unwrap();
    std::fs::write(dir.join("lib/value.c"), "#include \"value.h\"\nint value(void) { return VALUE + OFFSET; }\n").unwrap();
    setup(&dir);

    let manifest = std::fs::read_to_string(dir.join("build/build.ninja")).unwrap();
    let link = manifest
        .lines()
        .find(|line| line.starts_with("build lib/use: c_LINKER "))
        .unwrap();
    assert!(link.split_whitespace().any(|input| input == "lib/value.obj"), "{link}");
    let compile = manifest
        .lines()
        .find(|line| line.starts_with("build lib/use.p/"))
        .unwrap();
    assert!(!compile.contains("value.obj"), "{compile}");
    // The command writes the depfile Ninja reads: both name lib/value.obj.d.
    let generate: Vec<&str> = manifest
        .lines()
        .skip_while(|line| !line.starts_with("build lib/value.obj: CUSTOM_COMMAND_DEP "))
        .take(4)
        .collect();
    assert!(generate.iter().any(|line| line.contains(" -MF lib/value.obj.d -DVALUE=41 ")), "{generate:?}");
    assert!(generate.contains(&"  DEPFILE = lib/value.obj.d"), "{generate:?}");

    let output = Command::new("ninja").arg("-C").arg(dir.join("build")).output().unwrap();
    assert!(
        output.status.success(),
        "{}\n{}",
        String::from_utf8_lossy(&output.stdout),
        String::from_utf8_lossy(&output.stderr)
    );
    assert!(Command::new(dir.join("build/lib/use")).status().unwrap().success());
    std::fs::remove_dir_all(dir).unwrap();
}
