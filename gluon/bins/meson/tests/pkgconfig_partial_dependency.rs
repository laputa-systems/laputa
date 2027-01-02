use std::fs;
use std::path::PathBuf;
use std::process::Command;

struct TempDir(PathBuf);
impl Drop for TempDir {
    fn drop(&mut self) { let _ = fs::remove_dir_all(&self.0); }
}

fn expected(name: &str, description: &str, requirement: Option<(&str, &str)>, library: Option<&str>) -> String {
    let mut pc = String::from("prefix=/usr/local\nincludedir=${prefix}/include\n");
    if library.is_some() {
        pc.push_str("libdir=${prefix}/lib\n");
    }
    pc.push_str(&format!("\nName: {name}\nDescription: {description}\nVersion: 2.0\n"));
    if let Some((field, value)) = requirement {
        pc.push_str(&format!("{field}: {value}\n"));
    }
    if let Some(lib) = library {
        pc.push_str(&format!("Libs: -L${{libdir}} -l{lib}\n"));
    }
    pc.push_str("Cflags: -I${includedir}\n");
    pc
}

#[test]
fn partial_pkgconfig_dependencies_keep_origin_and_version_requirements() {
    let root = TempDir(std::env::temp_dir().join(format!("gluon-pkgconfig-partial-{}", std::process::id())));
    let source = root.0.join("src");
    let pc_path = root.0.join("pc");
    let include = root.0.join("include");
    let build = root.0.join("build");
    for dir in [&source, &pc_path, &include] {
        fs::create_dir_all(dir).unwrap();
    }
    fs::write(pc_path.join("glu61-local.pc"), format!(
        "prefix={}\nincludedir=${{prefix}}/include\nName: glu61-local\nDescription: synthetic local partial dependency\nVersion: 1.2.3\nLibs: -lm\nCflags: -I${{includedir}} -DGLU61_LOCAL=7\n",
        root.0.display(),
    )).unwrap();
    fs::write(include.join("witness.h"), "#define GLU61_LOCAL 7\n").unwrap();
    fs::write(source.join("lib.c"), "int local(void) { return 0; }\n").unwrap();
    fs::write(source.join("meson.build"), r#"project('partial-pkgconfig','c',version:'2.0')
dep = dependency('glu61-local',method:'pkg-config',version:'>=1.2')
partial = dep.partial_dependency(includes:true)
linkpartial = dep.partial_dependency(link_args:true)
second = partial.partial_dependency(includes:true)
missing = dependency('glu61-does-not-exist',method:'pkg-config',required:false)
missingpartial = missing.partial_dependency(includes:true)
assert(partial.found() and partial.name() == 'glu61-local' and partial.version() == '1.2.3')
assert(not missingpartial.found())
pkg = import('pkgconfig')
pkg.generate(name:'full-control',description:'control',version:'2.0',requires:dep)
pkg.generate(name:'public-requires',description:'partial req',version:'2.0',requires:partial)
pkg.generate(name:'private-requires',description:'partial req',version:'2.0',requires_private:partial)
pkg.generate(name:'public-library',description:'partial lib',version:'2.0',libraries:partial)
pkg.generate(name:'private-library',description:'partial lib',version:'2.0',libraries_private:partial)
pkg.generate(name:'link-partial',description:'partial link',version:'2.0',libraries_private:linkpartial)
pkg.generate(name:'second-partial',description:'nested partial',version:'2.0',requires_private:second)
pkg.generate(name:'dedup',description:'dedup',version:'2.0',requires:[partial,dep],requires_private:[dep,partial])
pkg.generate(name:'missing-partial',description:'absent',version:'2.0',requires_private:missingpartial)
shared = shared_library('sample','lib.c',dependencies:partial,install:true)
pkg.generate(shared,name:'target-partial',description:'partial shared dependency',version:'2.0')
lib = library('consumer','lib.c',dependencies:partial,install:true)
pkg.generate(lib,name:'target-library',description:'partial target dependency',version:'2.0',libraries:lib)
"#).unwrap();
    let output = Command::new(env!("CARGO_BIN_EXE_meson"))
        .arg("setup").arg(&build).arg(&source).arg("--libdir=lib")
        .env("PKG_CONFIG_LIBDIR", &pc_path).env("PKG_CONFIG_PATH", "")
        .output().unwrap();
    assert!(output.status.success(), "{output:?}");

    let req = Some(("Requires", "glu61-local >= 1.2"));
    let private = Some(("Requires.private", "glu61-local >= 1.2"));
    for (name, description, requirement, library) in [
        ("full-control", "control", req, None),
        ("public-requires", "partial req", req, None),
        ("private-requires", "partial req", private, None),
        ("public-library", "partial lib", req, None),
        ("private-library", "partial lib", private, None),
        ("link-partial", "partial link", private, None),
        ("second-partial", "nested partial", private, None),
        ("dedup", "dedup", req, None),
        ("missing-partial", "absent", None, None),
        ("target-partial", "partial shared dependency", None, Some("sample")),
        ("target-library", "partial target dependency", private, Some("consumer")),
    ] {
        let actual = fs::read_to_string(build.join(format!("meson-private/{name}.pc"))).unwrap();
        assert_eq!(actual, expected(name, description, requirement, library), "{name}");
    }
}
