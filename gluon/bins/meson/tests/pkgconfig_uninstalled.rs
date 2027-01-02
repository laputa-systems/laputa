use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, Output};

struct Project(PathBuf);
impl Project {
    fn new(name: &str) -> Self {
        let dir = Self(std::env::temp_dir().join(format!("gluon-uninstalled-pc-{}-{name}", std::process::id())));
        fs::create_dir_all(dir.0.join("src")).unwrap();
        dir
    }
    fn write(&self, path: &str, text: &str) {
        let path = self.0.join("src").join(path);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(path, text).unwrap();
    }
    fn setup(&self) {
        success(Command::new(env!("CARGO_BIN_EXE_meson")).arg("setup").arg(self.0.join("build")).arg(self.0.join("src")).args(["--prefix=/opt/glu24", "--libdir=lib"]).output().unwrap());
    }
    fn pc(&self, name: &str, uninstalled: bool) -> String {
        let path = if uninstalled { format!("meson-uninstalled/{name}-uninstalled.pc") } else { format!("meson-private/{name}.pc") };
        fs::read_to_string(self.0.join("build").join(path)).unwrap()
    }
}
impl Drop for Project { fn drop(&mut self) { let _ = fs::remove_dir_all(&self.0); } }

fn success(output: Output) -> String {
    assert!(output.status.success(), "{output:?}");
    String::from_utf8_lossy(&output.stdout).into_owned()
}

fn field<'a>(pc: &'a str, name: &str) -> &'a str {
    pc.lines().find_map(|line| line.strip_prefix(name)).unwrap_or_else(|| panic!("missing {name}: {pc}"))
}

fn build(project: &Path) {
    success(Command::new("ninja").arg("-C").arg(project.join("build")).output().unwrap());
}

#[test]
fn uninstalled_flags_retain_root_relative_and_dependency_includes() {
    let p = Project::new("nested");
    p.write("meson.build", "project('uninstalled', 'c', version: '1.0')\nroot_inc = include_directories('include')\ninner_dep = declare_dependency(include_directories: include_directories('depinc'))\nsubdir('helper')\nsubdir('sub')\nimport('pkgconfig').generate(top, filebase: 'glu24', description: 'uninstalled fixture', version: '1.0')\n");
    p.write("helper/meson.build", "helper = static_library('helper', 'helper.c', include_directories: include_directories('helperinc'), install: true)\n");
    p.write("sub/meson.build", "top = static_library('top', 'top.c', include_directories: [root_inc, include_directories('localinc')], dependencies: inner_dep, link_with: helper, install: true)\n");
    p.write("include/top.h", "int top(void);\n");
    p.write("depinc/dep.h", "#define DEP 7\n");
    p.write("sub/localinc/local.h", "#define LOCAL 3\n");
    p.write("helper/helperinc/helper.h", "int helper(void);\n");
    p.write("helper/helper.c", "int helper(void) { return 32; }\n");
    p.write("sub/top.c", "#include \"dep.h\"\n#include \"local.h\"\nint helper(void); int top(void) { return helper()+DEP+LOCAL; }\n");
    p.write("consumer.c", "#include \"top.h\"\n#include \"dep.h\"\n#include \"local.h\"\n#include \"helper.h\"\nint main(void) { return top()==42 && helper()==32 && DEP==7 && LOCAL==3 ? 0 : 1; }\n");
    p.setup();
    let installed = p.pc("glu24", false);
    assert_eq!(installed, "prefix=/opt/glu24\nincludedir=${prefix}/include\nlibdir=${prefix}/lib\n\nName: top\nDescription: uninstalled fixture\nVersion: 1.0\nLibs: -L${libdir} -ltop -lhelper\nCflags: -I${includedir}\n");
    let pc = p.pc("glu24", true);
    let cflags = field(&pc, "Cflags: ");
    assert_eq!(cflags, "-I${prefix}/include -I${srcdir}/include -I${prefix}/sub/localinc -I${srcdir}/sub/localinc -I${prefix}/depinc -I${srcdir}/depinc -I${prefix}/sub -I${srcdir}/sub -I${prefix}/helper/helperinc -I${srcdir}/helper/helperinc -I${prefix}/helper -I${srcdir}/helper");
    let libs = field(&pc, "Libs: ");
    assert_eq!(libs, "-L${prefix}/sub -ltop -L${prefix}/helper -lhelper");
    build(&p.0);
    // The exact emitted flags are resolved relative to the pc's directories
    // and used by a real compiler; no additional pkg-config binary is needed
    // for this regression on the hosted platform.
    let args = cflags.split_whitespace().chain(libs.split_whitespace()).map(|arg| {
        arg.replace("${prefix}", p.0.join("build").to_str().unwrap()).replace("${srcdir}", p.0.join("src").to_str().unwrap())
    });
    success(Command::new("cc").arg(p.0.join("src/consumer.c")).args(args).arg("-o").arg(p.0.join("consumer")).output().unwrap());
    success(Command::new(p.0.join("consumer")).output().unwrap());
}

#[test]
fn uninstalled_private_library_is_recorded_but_whole_library_is_not() {
    let p = Project::new("private");
    p.write("meson.build", "project('whole', 'c', version: '1.0')\nsubdir('hidden')\nsubdir('priv')\nsubdir('main')\nimport('pkgconfig').generate(top, filebase: 'whole', description: 'whole fixture', version: '1.0', libraries_private: priv)\n");
    p.write("hidden/meson.build", "hidden = static_library('hidden', 'hidden.c', include_directories: include_directories('hinc'), implicit_include_directories: false, install: false)\n");
    p.write("priv/meson.build", "priv = static_library('priv', 'priv.c', include_directories: include_directories('pinc'), install: true)\n");
    p.write("main/meson.build", "top = static_library('top', 'main.c', include_directories: include_directories('minc'), link_whole: hidden, implicit_include_directories: false, install: true)\n");
    for (dir, inc) in [("hidden", "hinc"), ("priv", "pinc"), ("main", "minc")] {
        p.write(&format!("{dir}/{dir}.c"), &format!("int {dir}_value(void) {{ return 1; }}\n"));
        p.write(&format!("{dir}/{inc}/header.h"), "\n");
    }
    p.setup();
    let pc = p.pc("whole", true);
    assert_eq!(field(&pc, "Cflags: "), "-I${prefix}/main/minc -I${srcdir}/main/minc -I${prefix}/main -I${srcdir}/main -I${prefix}/priv/pinc -I${srcdir}/priv/pinc -I${prefix}/priv -I${srcdir}/priv");
    assert_eq!(field(&pc, "Libs: "), "-L${prefix}/main -ltop");
    assert_eq!(field(&pc, "Libs.private: "), "-L${prefix}/priv -lpriv");
    assert_eq!(p.pc("whole", false), "prefix=/opt/glu24\nincludedir=${prefix}/include\nlibdir=${prefix}/lib\n\nName: top\nDescription: whole fixture\nVersion: 1.0\nLibs: -L${libdir} -ltop\nLibs.private: -L${libdir} -lpriv\nCflags: -I${includedir}\n");
}

#[test]
fn uninstalled_direct_dependency_preserves_relative_and_absolute_includes() {
    let p = Project::new("direct");
    let outside = p.0.join("outside");
    fs::create_dir_all(&outside).unwrap();
    p.write("include/header.h", "\n");
    p.write("meson.build", &format!("project('direct', version: '1.0')\ninc = include_directories('include', '{}')\ndep = declare_dependency(include_directories: inc, compile_args: ['-DDIRECT'])\nimport('pkgconfig').generate(name: 'direct', filebase: 'direct', description: 'direct fixture', libraries: dep)\n", outside.display()));
    p.setup();
    let pc = p.pc("direct", true);
    assert_eq!(field(&pc, "Cflags: "), format!("-I${{prefix}}/include -I${{srcdir}}/include -I{0} -I{0} -DDIRECT", outside.display()));
    assert_eq!(field(&p.pc("direct", false), "Cflags: "), "-I${includedir} -DDIRECT");
}

#[test]
fn private_dir_include_uses_the_producing_targets_build_directory() {
    for (name, include) in [("private-dir-direct", "include_directories: own"), ("private-dir-dep", "dependencies: declare_dependency(include_directories: own)")] {
        let p = Project::new(name);
        p.write("meson.build", &format!("project('private-dir', 'c', version: '1.0')\nsubdir('sub')\nown = helper.private_dir_include()\nconsumer = static_library('consumer', 'library.c', {include}, install: true)\nimport('pkgconfig').generate(consumer, filebase: 'consumer')\n"));
        p.write("sub/meson.build", "helper = static_library('helper', 'helper.c')\n");
        p.write("sub/helper.c", "int helper(void) { return 1; }\n");
        p.write("library.c", "#include \"private.h\"\nint consumer(void) { return PRIVATE; }\n");
        p.write("consumer.c", "#include \"private.h\"\nint consumer(void);\nint main(void) { return consumer() != PRIVATE; }\n");
        // A source-tree directory with the same relative path is not the
        // producer's private build directory and must not be searched.
        p.write("sub/libhelper.a.p/private.h", "#error private header came from the source tree\n");
        p.setup();
        // The CLI preserves the absolute build path supplied to setup.
        let build_root = p.0.join("build");
        let private_dir = build_root.join("sub/libhelper.a.p");
        // Simulate a generated header in the producer's actual private output.
        fs::create_dir_all(&private_dir).unwrap();
        fs::write(private_dir.join("private.h"), "#define PRIVATE 42\n").unwrap();
        build(&p.0);
        let manifest = fs::read_to_string(build_root.join("build.ninja")).unwrap();
        let edge = manifest.lines().skip_while(|line| !line.starts_with("build libconsumer.a.p/library.c.o:"))
            .find(|line| line.trim_start().starts_with("ARGS = ")).unwrap();
        assert!(edge.split_whitespace().any(|arg| arg == "-Isub/libhelper.a.p"), "{edge}");
        assert!(!edge.contains("../src/sub/libhelper.a.p"), "{edge}");
        let pc = p.pc("consumer", true);
        let cflags = field(&pc, "Cflags: ");
        assert_eq!(cflags, "-I${prefix}/sub/libhelper.a.p -I${srcdir}/sub/libhelper.a.p -I${prefix} -I${srcdir}");
        assert!(!cflags.contains("@private"), "{cflags}");
        assert_eq!(field(&p.pc("consumer", false), "Cflags: "), "-I${includedir}");
        let libs = field(&pc, "Libs: ");
        let args = cflags.split_whitespace().chain(libs.split_whitespace()).map(|arg| {
            arg.replace("${prefix}", build_root.to_str().unwrap()).replace("${srcdir}", p.0.join("src").to_str().unwrap())
        });
        success(Command::new("cc").arg(p.0.join("src/consumer.c")).args(args).arg("-o").arg(p.0.join("consumer")).output().unwrap());
        success(Command::new(p.0.join("consumer")).output().unwrap());
    }
}

#[test]
fn uninstalled_private_dir_retains_producer_provenance() {
    let base = "${prefix}/subprojects/child/libhelper.a.p";
    let src = "${srcdir}/subprojects/child/libhelper.a.p";
    let relative = format!("-I{base} -I{src}");
    let root = "-I${prefix} -I${srcdir}";
    for (name, includes, expected, compile) in [
        ("subproject-private", "include_directories: own", "private", true),
        ("subproject-explicit", "include_directories: explicit", "explicit", true),
        ("subproject-private-dep", "dependencies: declare_dependency(include_directories: own)", "private", true),
        ("subproject-explicit-dep", "dependencies: declare_dependency(include_directories: explicit)", "explicit", true),
        ("subproject-mixed", "include_directories: [own, explicit]", "mixed", true),
        ("subproject-explicit-first", "include_directories: [explicit, own]", "reversed", true),
        ("subproject-partial", "dependencies: declare_dependency(include_directories: own).partial_dependency(includes: true)", "private", true),
        ("subproject-no-partial", "dependencies: declare_dependency(include_directories: own).partial_dependency(includes: false)", "omitted", false),
    ] {
        let p = Project::new(name);
        let build_root = p.0.join("build");
        let private_dir = build_root.join("subprojects/child/libhelper.a.p");
        fs::create_dir_all(&private_dir).unwrap();
        fs::write(private_dir.join("private.h"), "#define PRIVATE 42\n").unwrap();
        p.write("meson.build", &format!("project('private-dir', 'c', version: '1.0')\nparent = static_library('helper', 'helper.c')\nsp = subproject('child')\nown = sp.get_variable('helper').private_dir_include()\nexplicit = include_directories(meson.project_build_root() / 'subprojects/child/libhelper.a.p')\nconsumer = static_library('consumer', 'library.c', {includes}, install: true)\nimport('pkgconfig').generate(consumer, filebase: 'consumer')\n"));
        p.write("helper.c", "int helper(void) { return 1; }\n");
        p.write("subprojects/child/meson.build", "project('child', 'c')\nhelper = static_library('helper', 'helper.c')\n");
        p.write("subprojects/child/helper.c", "int helper(void) { return 2; }\n");
        p.write("libhelper.a.p/private.h", "#error header came from parent helper\n");
        p.write("subprojects/child/libhelper.a.p/private.h", "#error header came from source tree\n");
        p.write("library.c", if compile { "#include \"private.h\"\nint consumer(void) { return PRIVATE; }\n" } else { "int consumer(void) { return 42; }\n" });
        p.write("consumer.c", "#include \"private.h\"\nint consumer(void);\nint main(void) { return consumer() != PRIVATE || PRIVATE != 42; }\n");
        p.setup();
        let absolute = format!("-I{0} -I{0}", private_dir.display());
        let expected = match expected {
            "private" => format!("{relative} {root}"),
            "explicit" => format!("{absolute} {root}"),
            "mixed" => format!("{relative} {absolute} {root}"),
            "reversed" => format!("{absolute} {relative} {root}"),
            "omitted" => root.to_owned(),
            _ => unreachable!(),
        };
        let pc = p.pc("consumer", true);
        let flags = field(&pc, "Cflags: ");
        assert_eq!(flags, expected, "{name}");
        assert_eq!(p.pc("consumer", false), "prefix=/opt/glu24\nincludedir=${prefix}/include\nlibdir=${prefix}/lib\n\nName: consumer\nDescription: private-dir: consumer\nVersion: 1.0\nLibs: -L${libdir} -lconsumer\nCflags: -I${includedir}\n");
        let manifest = fs::read_to_string(build_root.join("build.ninja")).unwrap();
        let edge = manifest.lines().skip_while(|line| !line.starts_with("build libconsumer.a.p/library.c.o:"))
            .find(|line| line.trim_start().starts_with("ARGS = ")).unwrap();
        assert_eq!(edge.split_whitespace().any(|arg| arg == "-Isubprojects/child/libhelper.a.p"), compile, "{name}: {edge}");
        assert!(!edge.contains("../src/subprojects/child/libhelper.a.p"), "{name}: {edge}");
        build(&p.0);
        if compile {
            let args = flags.split_whitespace().chain(field(&pc, "Libs: ").split_whitespace()).map(|arg| {
                arg.replace("${prefix}", build_root.to_str().unwrap()).replace("${srcdir}", p.0.join("src").to_str().unwrap())
            });
            success(Command::new("cc").arg(p.0.join("src/consumer.c")).args(args).arg("-o").arg(p.0.join("consumer")).output().unwrap());
            success(Command::new(p.0.join("consumer")).output().unwrap());
        }
    }
}

#[test]
fn uninstalled_direct_dependency_retains_private_provenance() {
    let p = Project::new("direct-private-provenance");
    p.write("meson.build", "project('private-dir', 'c', version: '1.0')\nsubdir('sub')\nown = helper.private_dir_include()\ndep = declare_dependency(include_directories: own)\nimport('pkgconfig').generate(name: 'direct', filebase: 'direct', description: 'fixture', libraries: dep)\n");
    p.write("sub/meson.build", "helper = static_library('helper', 'helper.c')\n");
    p.write("sub/helper.c", "int helper(void) { return 1; }\n");
    p.setup();
    assert_eq!(field(&p.pc("direct", true), "Cflags: "), "-I${prefix}/sub/libhelper.a.p -I${srcdir}/sub/libhelper.a.p");
    assert_eq!(p.pc("direct", false), "prefix=/opt/glu24\nincludedir=${prefix}/include\n\nName: direct\nDescription: fixture\nVersion: 1.0\nCflags: -I${includedir}\n");
}

#[test]
fn external_dependency_includes_are_not_uninstalled_declarations() {
    let root_pair = "-I${prefix} -I${srcdir}";
    for (name, kwarg, kind, flags, requires, link, source_header) in [
        ("external", "dependencies: ext", "static", "root", true, false, true),
        ("nested-external", "dependencies: declare_dependency(dependencies: ext)", "static", "root", true, false, true),
        ("absolute-explicit", "include_directories: include_directories(external_dir), dependencies: ext", "static", "absolute", true, false, true),
        ("relative-explicit", "include_directories: include_directories('local'), dependencies: declare_dependency(dependencies: ext)", "static", "relative", true, false, true),
        ("internal-only", "dependencies: declare_dependency(include_directories: include_directories('local'))", "static", "relative", false, false, true),
        ("implicit-false", "dependencies: ext, implicit_include_directories: false", "static", "root", true, false, true),
        ("partial-compile", "dependencies: ext.partial_dependency(compile_args: true)", "static", "root", true, false, true),
        ("partial-includes", "dependencies: ext.partial_dependency(includes: true)", "static", "root", true, false, false),
        ("partial-explicit", "dependencies: ext.partial_dependency(compile_args: true), include_directories: include_directories(external_dir)", "static", "absolute", true, false, true),
        ("shared-external", "dependencies: ext", "shared", "root", false, false, true),
        ("nested-linked", "link_with: helper", "static", "linked", true, true, true),
        ("nested-linked-shared", "link_with: helper", "shared", "root", false, true, true),
    ] {
        let p = Project::new(name);
        let external = p.0.join("outside");
        let pc_dir = p.0.join("pc");
        let build_root = p.0.join("build");
        let src = p.0.join("src");
        fs::create_dir_all(&external).unwrap();
        fs::create_dir_all(&pc_dir).unwrap();
        fs::write(external.join("ext.h"), "#define EXT 42\n").unwrap();
        fs::write(pc_dir.join("external.pc"), format!("Name: external\nDescription: synthetic external fixture\nVersion: 1.0\nCflags: -I{}\n", external.display())).unwrap();
        p.write("local/ext.h", "#define EXT 42\n");
        let nested = if link { "subdir('nested')\n" } else { "" };
        p.write("meson.build", &format!("project('residual', 'c', version: '1.0')\nexternal_dir = '{}'\next = dependency('external', method: 'pkg-config')\n{nested}consumer = {kind}_library('consumer', 'library.c', {kwarg}, install: true)\nimport('pkgconfig').generate(consumer, filebase: 'consumer')\n", external.display()));
        p.write("nested/meson.build", "helper = static_library('helper', 'helper.c', dependencies: ext, install: true)\n");
        p.write("nested/helper.c", "#include \"ext.h\"\nint helper(void) { return EXT; }\n");
        p.write("library.c", if link {
            "int helper(void); int consumer(void) { return helper(); }\n"
        } else if source_header {
            "#include \"ext.h\"\nint consumer(void) { return EXT; }\n"
        } else {
            "int consumer(void) { return 42; }\n"
        });
        success(Command::new(env!("CARGO_BIN_EXE_meson")).arg("setup").arg(&build_root).arg(&src).args(["--prefix=/opt/glu24", "--libdir=lib"])
            .env("PKG_CONFIG_LIBDIR", &pc_dir).env("PKG_CONFIG_PATH", "").output().unwrap());
        let cflags = match flags {
            "root" => root_pair.to_owned(),
            "absolute" => format!("-I{0} -I{0} {root_pair}", external.display()),
            "relative" => format!("-I${{prefix}}/local -I${{srcdir}}/local {root_pair}"),
            "linked" => format!("{root_pair} -I${{prefix}}/nested -I${{srcdir}}/nested"),
            _ => unreachable!(),
        };
        let requires = if requires { "Requires: external\n" } else { "" };
        let linked = link && kind == "static";
        let installed_libs = if linked { " -lhelper" } else { "" };
        let uninstalled_libs = if linked { " -L${prefix}/nested -lhelper" } else { "" };
        let common = format!("Name: consumer\nDescription: residual: consumer\nVersion: 1.0\n{requires}");
        // Setup canonicalizes the source directory, but preserves the supplied build path.
        assert_eq!(p.pc("consumer", true), format!("prefix={}\nincludedir=${{prefix}}/include\nlibdir=${{prefix}}/lib\nsrcdir={}\n\n{common}Libs: -L${{prefix}} -lconsumer{uninstalled_libs}\nCflags: {cflags}\n", build_root.display(), fs::canonicalize(&src).unwrap().display()), "{name}");
        assert_eq!(p.pc("consumer", false), format!("prefix=/opt/glu24\nincludedir=${{prefix}}/include\nlibdir=${{prefix}}/lib\n\n{common}Libs: -L${{libdir}} -lconsumer{installed_libs}\nCflags: -I${{includedir}}\n"), "{name}");
        build(&p.0);
        // Shared-library implementation includes are not consumer headers.
        // Static consumers receive the external flags through Requires.
        if kind == "static" {
            p.write("consumer.c", "#include \"ext.h\"\nint consumer(void); int main(void) { return consumer() != EXT || EXT != 42; }\n");
            let paths = std::env::join_paths([build_root.join("meson-uninstalled"), pc_dir.clone()]).unwrap();
            let args = success(Command::new("pkg-config").args(["--static", "--cflags", "--libs", "consumer-uninstalled"])
                .env("PKG_CONFIG_LIBDIR", &pc_dir).env("PKG_CONFIG_PATH", paths).output().unwrap());
            success(Command::new("cc").arg(src.join("consumer.c")).args(args.split_whitespace()).arg("-o").arg(p.0.join("consumer")).output().unwrap());
            success(Command::new(p.0.join("consumer")).output().unwrap());
        }
    }
}
