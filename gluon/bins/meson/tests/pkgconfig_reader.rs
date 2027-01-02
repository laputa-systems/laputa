use std::fs;
use std::path::PathBuf;
use std::process::Command;

struct TempDir(PathBuf);
impl Drop for TempDir { fn drop(&mut self) { let _ = fs::remove_dir_all(&self.0); } }

#[test]
fn dependency_reads_pc_without_invoking_pkg_config() {
    let root = TempDir(std::env::temp_dir().join(format!("gluon-pc-reader-{}", std::process::id())));
    let pc = root.0.join("pc"); let src = root.0.join("src"); let bin = root.0.join("bin");
    for dir in [&pc, &src, &bin] { fs::create_dir_all(dir).unwrap(); }
    fs::write(pc.join("root.pc"), "prefix=/opt/example\ncustom=${prefix}/share\nName: root\nDescription: fixture\nVersion: 1.2\nRequires.private: private >= 2\nCflags: -DROOT -I /x -include /a.h -include /b.h -idirafter /d -idirafter /e\nLibs: -L /x -l root\nLibs.private: -lhidden\n").unwrap();
    fs::write(pc.join("private.pc"), "Name: private\nDescription: fixture\nVersion: 2\nCflags: -DPRIVATE\nLibs: -lprivate\n").unwrap();
    fs::write(src.join("meson.build"), "project('pc-reader', 'c')\ns = dependency('root', method: 'pkg-config', static: true, version: ['>=1.0', '<2'])\nassert(s.get_variable(pkgconfig: 'custom') == '/opt/example/share')\nassert(dependency('root', method: 'pkg-config', static: true, version: '>=1.1').found())\nassert(not dependency('root', method: 'pkg-config', static: true, version: '>9', required: false).found())\nassert(s.get_pkgconfig_variable('custom') == '/opt/example/share')\nexecutable('app', 'main.c', dependencies: s)\n").unwrap();
    fs::write(src.join("main.c"), "int main(void) { return 0; }\n").unwrap();
    // Prove both traps are executable and fail before placing them on PATH.
    // Each writes its own sentinel and a diagnostic if Gluon invokes it.
    for name in ["pkg-config", "pkgconf"] {
        let trap = bin.join(name);
        let sentinel = root.0.join(format!("called-{name}"));
        fs::write(&trap, format!("#!/bin/sh\necho 'unexpected {name} invocation' >&2\necho called > '{}'\nexit 97\n", sentinel.display())).unwrap();
        #[cfg(unix)] { use std::os::unix::fs::PermissionsExt; fs::set_permissions(&trap, fs::Permissions::from_mode(0o755)).unwrap(); }
        let control = Command::new(&trap).output().unwrap();
        assert_eq!(control.status.code(), Some(97));
        assert!(String::from_utf8_lossy(&control.stderr).contains("unexpected"));
        assert!(sentinel.is_file());
        fs::remove_file(sentinel).unwrap();
    }
    let path = std::env::join_paths(std::iter::once(bin).chain(std::env::split_paths(&std::env::var_os("PATH").unwrap()))).unwrap();
    let build = root.0.join("build");
    let output = Command::new(env!("CARGO_BIN_EXE_meson")).arg("setup").arg(&build).arg(&src)
        .env("PATH", path).env("PKG_CONFIG_PATH", "").env("PKG_CONFIG_LIBDIR", &pc).output().unwrap();
    assert!(output.status.success(), "{output:?}");
    for name in ["pkg-config", "pkgconf"] {
        assert!(!root.0.join(format!("called-{name}")).exists(), "{name} was invoked");
    }
    let manifest = fs::read_to_string(build.join("build.ninja")).unwrap();
    for flag in ["-DROOT", "-DPRIVATE", "-I/x", "-L/x", "-lroot", "-lhidden", "-lprivate",
        "-include /a.h -include /b.h -idirafter /d -idirafter /e"] { assert!(manifest.contains(flag), "{flag}: {manifest}"); }
}

#[test]
fn prefer_static_controls_pkgconfig_private_flags() {
    let root = TempDir(std::env::temp_dir().join(format!("gluon-pc-static-{}", std::process::id())));
    let pc = root.0.join("pc"); let src = root.0.join("src");
    fs::create_dir_all(&pc).unwrap(); fs::create_dir_all(&src).unwrap();
    fs::write(pc.join("p.pc"), "Name: p\nDescription: fixture\nVersion: 1\nLibs: -lpublic\nLibs.private: -lprivate\n").unwrap();
    fs::write(src.join("main.c"), "int main(void) { return 0; }\n").unwrap();
    for (name, option, keyword, private) in [("default", "-Ddefault_library=static", "", false),
        ("prefer", "-Dprefer_static=true", "", true),
        ("forced-shared", "-Dprefer_static=true", ", static: false", false),
        ("forced-static", "-Ddefault_library=shared", ", static: true", true)] {
        fs::write(src.join("meson.build"), format!("project('pc-static', 'c')\np = dependency('p', method: 'pkg-config'{keyword})\nexecutable('app', 'main.c', dependencies: p)\n")).unwrap();
        let build = root.0.join(name);
        let output = Command::new(env!("CARGO_BIN_EXE_meson")).arg("setup").arg(&build).arg(&src).arg(option)
            .env("PKG_CONFIG_PATH", "").env("PKG_CONFIG_LIBDIR", &pc).output().unwrap();
        assert!(output.status.success(), "{output:?}");
        let manifest = fs::read_to_string(build.join("build.ninja")).unwrap();
        assert!(manifest.contains("-lpublic"));
        assert_eq!(manifest.contains("-lprivate"), private, "{option}: {manifest}");
    }
}

#[test]
fn cached_provider_uses_advertised_version_for_constraints() {
    let root = TempDir(std::env::temp_dir().join(format!("gluon-pc-provider-{}", std::process::id())));
    let src = root.0.join("src"); let pc = root.0.join("pc");
    fs::create_dir_all(&src).unwrap(); fs::create_dir_all(&pc).unwrap();
    fs::write(pc.join("actual.pc"), "Name: actual\nDescription: fixture\nVersion: 1\nProvides: virtual = 4\n").unwrap();
    fs::write(src.join("meson.build"), "project('pc-provider', 'c')\np = dependency('virtual', method: 'pkg-config')\nassert(p.version() == '1')\nassert(dependency('virtual', method: 'pkg-config', version: '>= 4').found())\nassert(not dependency('virtual', method: 'pkg-config', version: '> 4', required: false).found())\nassert(dependency('virtual', method: 'pkg-config', version: '>= 4').found())\n").unwrap();
    let output = Command::new(env!("CARGO_BIN_EXE_meson")).arg("setup").arg(root.0.join("build")).arg(&src)
        .env("PKG_CONFIG_PATH", "").env("PKG_CONFIG_LIBDIR", &pc).output().unwrap();
    assert!(output.status.success(), "{output:?}");
}

#[test]
fn overridden_pkg_config_is_not_silently_ignored() {
    let root = TempDir(std::env::temp_dir().join(format!("gluon-pc-override-{}", std::process::id())));
    let src = root.0.join("src"); let pc = root.0.join("pc");
    fs::create_dir_all(&src).unwrap(); fs::create_dir_all(&pc).unwrap();
    fs::write(pc.join("p.pc"), "Name: p\nDescription: fixture\nVersion: 1\n").unwrap();
    fs::write(src.join("meson.build"), "project('pc-override', 'c')\nmeson.override_find_program('pkg-config', find_program('true'))\ndependency('p', method: 'pkg-config')\n").unwrap();
    let output = Command::new(env!("CARGO_BIN_EXE_meson")).arg("setup").arg(root.0.join("build")).arg(&src)
        .env("PKG_CONFIG_PATH", "").env("PKG_CONFIG_LIBDIR", &pc).output().unwrap();
    let text = format!("{}{}", String::from_utf8_lossy(&output.stdout), String::from_utf8_lossy(&output.stderr));
    assert!(!output.status.success() && text.contains("in-process") && text.contains("overridden pkg-config"), "{output:?}");
}
