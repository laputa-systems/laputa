use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

struct TempDir(PathBuf);
impl Drop for TempDir {
    fn drop(&mut self) { let _ = fs::remove_dir_all(&self.0); }
}

// The same test can use the pinned standalone reference tool; the normal
// workspace test runs the candidate's actual CLI in a subprocess.
#[test]
fn setup_child() {
    if let Some(args) = std::env::var_os("GLUON_CUSTOM_INTRO_ARGS") {
        std::process::exit(meson::Cli::parse_args_from(args.to_str().unwrap().split('\n').map(str::to_owned).collect()).run());
    }
}

fn setup(source: &Path, build: &Path) {
    let args = ["setup", build.to_str().unwrap(), source.to_str().unwrap(), "--prefix=/opt/glu35"];
    let output = if let Some(reference) = std::env::var_os("GLUON_CUSTOM_INTRO_MESON") {
        Command::new(reference).args(args).output().unwrap()
    } else {
        Command::new(std::env::current_exe().unwrap()).args(["--exact", "setup_child", "--nocapture"])
            .env("GLUON_CUSTOM_INTRO_ARGS", format!("meson\n{}", args.join("\n"))).output().unwrap()
    };
    assert!(output.status.success(), "{output:?}");
}

fn values(value: &deser_value::Value) -> Vec<&str> {
    value.as_seq().unwrap().iter().map(|item| item.as_str().unwrap()).collect()
}

fn check_target(target: &deser_value::Value, id: &str, name: &str, subdir: &str,
                outputs: &[&str], default: bool, installed: bool, source: &Path, build: &Path) {
    assert_eq!(target["type"].as_str(), Some("custom"));
    assert_eq!(target["id"].as_str(), Some(id));
    assert_eq!(target["name"].as_str(), Some(name));
    assert_eq!(target["defined_in"].as_str(), source.join(subdir).join("meson.build").to_str());
    let filenames = outputs.iter().map(|output| build.join(subdir).join(output).to_string_lossy().into_owned()).collect::<Vec<_>>();
    assert_eq!(values(&target["filename"]), filenames);
    assert_eq!(target["build_by_default"].as_bool(), Some(default));
    assert_eq!(target["installed"].as_bool(), Some(installed));
    if installed {
        let install = outputs.iter().map(|output| format!("/opt/glu35/share/intro/{output}")).collect::<Vec<_>>();
        assert_eq!(values(&target["install_filename"]), install);
    } else {
        assert!(!target.as_map().unwrap().contains_key("install_filename"));
    }
}

fn ninja(build: &Path, args: &[&str]) -> String {
    let output = Command::new("ninja").arg("-C").arg(build).args(args).output().unwrap();
    assert!(output.status.success(), "{output:?}");
    String::from_utf8_lossy(&output.stdout).into_owned()
}

#[test]
fn explicit_custom_targets_have_reference_ids_and_actual_output_paths() {
    let guard = TempDir(std::env::temp_dir().join(format!("gluon-custom-introspection-{}", std::process::id())));
    fs::create_dir_all(&guard.0).unwrap();
    let root = guard.0.canonicalize().unwrap();
    let source = root.join("src");
    let build = root.join("build");
    fs::create_dir_all(source.join("sub/deep")).unwrap();
    fs::write(source.join("meson.build"), "project('intro', 'c')\ntouch = find_program('touch')\nexecutable('app', 'main.c')\ncustom_target('copy', output: 'data.out', command: [touch, '@OUTPUT@'], build_by_default: true)\ncustom_target(output: ['unnamed-a', 'unnamed-b'], command: [touch, '@OUTPUT0@', '@OUTPUT1@'], build_by_default: true)\nsubdir('sub')\n").unwrap();
    fs::write(source.join("main.c"), "int main(void) { return 0; }\n").unwrap();
    fs::write(source.join("sub/meson.build"), "custom_target('copy', output: ['sub-a.out', 'sub-b.out'], command: [touch, '@OUTPUT0@', '@OUTPUT1@'], install: true, install_dir: 'share/intro')\nsubdir('deep')\n").unwrap();
    fs::write(source.join("sub/deep/meson.build"), "custom_target('nested', output: 'deep.out', command: [touch, '@OUTPUT@'])\n").unwrap();
    setup(&source, &build);
    let raw = fs::read_to_string(build.join("meson-info/intro-targets.json")).unwrap();
    let targets: Vec<deser_value::Value> = deser_json::from_str(&raw).unwrap();
    assert_eq!(targets.len(), 5, "{raw}");
    assert_eq!(targets.iter().filter(|target| target["name"].as_str() == Some("app") && target["type"].as_str() == Some("executable")).count(), 1);
    let lookup = |id| {
        let records = targets.iter().filter(|target| target["id"].as_str() == Some(id)).collect::<Vec<_>>();
        assert_eq!(records.len(), 1, "duplicate or missing {id}: {raw}");
        records[0]
    };
    check_target(lookup("copy@cus"), "copy@cus", "copy", "", &["data.out"], true, false, &source, &build);
    check_target(lookup("unnamed-a@cus"), "unnamed-a@cus", "unnamed-a", "", &["unnamed-a", "unnamed-b"], true, false, &source, &build);
    check_target(lookup("ddc6e2b@@copy@cus"), "ddc6e2b@@copy@cus", "copy", "sub", &["sub-a.out", "sub-b.out"], true, true, &source, &build);
    check_target(lookup("9ea08fe@@nested@cus"), "9ea08fe@@nested@cus", "nested", "sub/deep", &["deep.out"], false, false, &source, &build);
    ninja(&build, &[]);
    for output in ["data.out", "unnamed-a", "unnamed-b", "sub/sub-a.out", "sub/sub-b.out"] {
        assert!(build.join(output).is_file(), "missing {output}");
    }
    assert!(!build.join("sub/deep/deep.out").exists());
    ninja(&build, &["sub/deep/deep.out"]);
    assert!(build.join("sub/deep/deep.out").is_file());
    assert!(Command::new(build.join("app")).status().unwrap().success());
    assert!(ninja(&build, &[]).contains("no work to do"));
}

#[test]
fn custom_target_install_metadata_tracks_actual_plan_slots() {
    let guard = TempDir(std::env::temp_dir().join(format!("gluon-custom-introspection-install-{}", std::process::id())));
    fs::create_dir_all(&guard.0).unwrap();
    let root = guard.0.canonicalize().unwrap();
    let source = root.join("src");
    let build = root.join("build");
    fs::create_dir_all(&source).unwrap();
    fs::write(source.join("meson.build"), "project('install-intro')\nt=find_program('touch')\ncustom_target('distinct', output: ['a','b'], command: [t,'@OUTPUT0@','@OUTPUT1@'], install: true, install_dir: ['share/one','share/two'])\ncustom_target('mixed', output: ['c','d'], command: [t,'@OUTPUT0@','@OUTPUT1@'], install: true, install_dir: [false,'share/two'])\ncustom_target('disabled', output: 'e', command: [t,'@OUTPUT@'], install: false, install_dir: 'share/one')\n").unwrap();
    setup(&source, &build);
    let targets: Vec<deser_value::Value> = deser_json::from_str(&fs::read_to_string(build.join("meson-info/intro-targets.json")).unwrap()).unwrap();
    let installed: deser_value::Value = deser_json::from_str(&fs::read_to_string(build.join("meson-info/intro-installed.json")).unwrap()).unwrap();
    assert_eq!(targets.len(), 3);
    let find = |name| targets.iter().find(|target| target["name"].as_str() == Some(name)).unwrap();
    let distinct = find("distinct");
    assert_eq!(values(&distinct["install_filename"]), ["/opt/glu35/share/one/a", "/opt/glu35/share/two/b"]);
    // The existing selective-install parser and the reference may differ in
    // whether the first output is installed. The metadata must describe the
    // actual installation plan, never invent a destination or lose a slot.
    let mixed = find("mixed");
    let outputs = mixed["filename"].as_seq().unwrap();
    let slots = mixed["install_filename"].as_seq().unwrap();
    assert_eq!(outputs.len(), 2);
    assert_eq!(slots.len(), outputs.len());
    for (output, slot) in outputs.iter().zip(slots.iter()) {
        let expected = installed.as_map().unwrap().get(output.as_str().unwrap()).and_then(|value| value.as_str());
        assert_eq!(slot.as_str(), expected);
        if expected.is_none() { assert!(slot.is_null()); }
    }
    let disabled = find("disabled");
    assert_eq!(disabled["installed"].as_bool(), Some(false));
    assert!(!disabled.as_map().unwrap().contains_key("install_filename"));
    assert!(!installed.as_map().unwrap().contains_key(disabled["filename"].as_seq().unwrap()[0].as_str().unwrap()));
}
