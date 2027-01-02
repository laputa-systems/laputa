use std::fs;
use std::path::PathBuf;
use std::process::{Command, Output};
use std::sync::atomic::{AtomicUsize, Ordering};

static NEXT: AtomicUsize = AtomicUsize::new(0);
struct Fixture(PathBuf);
impl Drop for Fixture {
    fn drop(&mut self) { let _ = fs::remove_dir_all(&self.0); }
}

impl Fixture {
    fn new() -> Self {
        let path = std::env::temp_dir().join(format!("gluon-option-persistence-{}-{}", std::process::id(), NEXT.fetch_add(1, Ordering::Relaxed)));
        fs::create_dir(&path).unwrap();
        Self(path)
    }
    fn write(&self, file: &str, contents: &str) {
        let path = self.0.join(file);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(path, contents).unwrap();
    }
    fn cli(&self, args: &[&str]) -> Output {
        Command::new(env!("CARGO_BIN_EXE_meson")).current_dir(&self.0).args(args).output().unwrap()
    }
    fn run(&self, args: &[&str]) -> String {
        let result = self.cli(args);
        assert!(result.status.success(), "{args:?}: {result:?}");
        String::from_utf8_lossy(&[result.stdout, result.stderr].concat()).into_owned()
    }
    fn setup(&self, options: &[&str]) -> String {
        self.run(&[&["setup", "build", "."][..], options].concat())
    }
    fn reconfigure(&self, options: &[&str]) -> String {
        self.run(&[&["setup", "--reconfigure", "build", "."][..], options].concat())
    }
    fn command_line(&self) -> String {
        fs::read_to_string(self.0.join("build/meson-private/cmd_line.txt")).unwrap()
    }
}

#[test]
fn retained_types_reset_only_invalid_values_and_keep_fresh_overrides() {
    let f = Fixture::new();
    f.write("meson.build", "project('options', meson_version: '>=1.1')\nforeach n : ['probe', 'choice', 'number', 'flag', 'features', 'items']\n  message(n, get_option(n))\nendforeach\n");
    f.write("meson.options", "option('probe', type: 'string', value: 'x')\noption('choice', type: 'combo', choices: ['x', 'y'], value: 'x')\noption('number', type: 'integer', min: 1, max: 9, value: 5)\noption('flag', type: 'boolean', value: true)\noption('features', type: 'feature', value: 'enabled')\noption('items', type: 'array', value: ['a,b', 'q\"uote', 'true', ''])\n");
    let initial = f.setup(&["-Dchoice=x", "-Dnumber=5", "--prefix=/usr", "--libdir=lib64"]);
    assert!(initial.contains("probe x"));
    f.write("meson.options", "option('probe', type: 'string', value: 'y')\noption('choice', type: 'combo', choices: ['x', 'y'], value: 'y')\noption('number', type: 'integer', min: 1, max: 9, value: 7)\noption('flag', type: 'boolean', value: false)\noption('features', type: 'feature', value: 'disabled')\noption('items', type: 'array', value: ['new'])\n");
    let retained = f.reconfigure(&[]);
    for expected in ["probe x", "choice x", "number 5", "flag true", "features enabled", "items ['a,b', 'q\"uote', 'true', '']"] {
        assert!(retained.contains(expected), "expected {expected:?}: {retained}");
    }
    f.write("meson.options", "option('probe', type: 'string', value: 'z')\noption('choice', type: 'combo', choices: ['y', 'z'], value: 'y')\noption('number', type: 'integer', min: 6, max: 9, value: 7)\noption('flag', type: 'boolean', value: false)\noption('features', type: 'feature', value: 'disabled')\noption('items', type: 'array', value: ['new'], choices: ['new'])\n");
    let before = f.command_line();
    // A new option value valid under the edited choices but not the prior
    // configuration is rejected by Meson until the latter is updated.
    let failed = f.cli(&["setup", "--reconfigure", "build", ".", "-Dchoice=z"]);
    assert!(!failed.status.success(), "{failed:?}");
    assert_eq!(f.command_line(), before);
    let reset = f.reconfigure(&["-Dprobe=manual"]);
    for expected in ["probe manual", "choice y", "number 7", "items ['new']"] {
        assert!(reset.contains(expected), "{expected}: {reset}");
    }
    assert_eq!(reset.matches("resetting to default").count(), 3, "{reset}");
    let again = f.reconfigure(&["-Dchoice=z"]);
    assert!(again.contains("choice z") && again.contains("probe manual") && again.contains("number 7"));
    assert!(!again.contains("resetting to default"));
    let saved = f.command_line();
    assert!(saved.contains("prefix=/usr") && saved.contains("libdir=lib64"));
}

#[test]
fn project_and_child_defaults_are_scoped_and_removed_values_do_not_return() {
    let f = Fixture::new();
    f.write("meson.build", "project('root', meson_version: '>=1.1', default_options: ['probe=caller'])\nmessage('ROOT', get_option('probe'))\nsubproject('child')\nsubproject('yielded')\n");
    f.write("meson.options", "option('probe', type: 'string', value: 'x')\n");
    f.write("subprojects/child/meson.build", "project('child', meson_version: '>=1.1')\nmessage('CHILD', get_option('probe'))\n");
    f.write("subprojects/child/meson.options", "option('probe', type: 'string', value: 'child-x')\n");
    f.write("subprojects/yielded/meson.build", "project('yielded', meson_version: '>=1.1')\nmessage('YIELDED', get_option('probe'))\n");
    f.write("subprojects/yielded/meson.options", "option('probe', type: 'string', value: 'yield-x', yield: true)\n");
    let first = f.setup(&[]);
    assert!(first.contains("ROOT caller") && first.contains("CHILD child-x") && first.contains("YIELDED caller"));
    f.write("meson.build", "project('root', meson_version: '>=1.1', default_options: ['probe=newer'])\nmessage('ROOT', get_option('probe'))\nsubproject('child')\nsubproject('yielded')\n");
    f.write("subprojects/child/meson.options", "option('probe', type: 'string', value: 'child-y')\n");
    let retained = f.reconfigure(&[]);
    assert!(retained.contains("ROOT caller") && retained.contains("CHILD child-x") && retained.contains("YIELDED caller"));
    let changed = f.reconfigure(&["-Dprobe=parent-new", "-Dchild:probe=child-manual"]);
    assert!(changed.contains("ROOT parent-new") && changed.contains("CHILD child-manual") && changed.contains("YIELDED parent-new"));
    // The now-removed child option must no longer be replayed on readdition.
    f.write("subprojects/child/meson.options", "");
    f.write("subprojects/child/meson.build", "project('child', meson_version: '>=1.1')\n");
    f.reconfigure(&[]);
    f.write("subprojects/child/meson.options", "option('probe', type: 'string', value: 'child-readded')\n");
    f.write("subprojects/child/meson.build", "project('child', meson_version: '>=1.1')\nmessage('CHILD', get_option('probe'))\n");
    let readded = f.reconfigure(&[]);
    assert!(readded.contains("CHILD child-readded"), "{readded}");
}

#[test]
fn failed_postconf_and_optional_subprojects_do_not_publish_new_snapshots() {
    let f = Fixture::new();
    f.write("meson.build", "project('root', meson_version: '>=1.1')\nmessage('ROOT', get_option('probe'))\nsubproject('child', required: false)\n");
    f.write("meson.options", "option('probe', type: 'string', value: 'root-x')\n");
    f.write("subprojects/child/meson.build", "project('child', meson_version: '>=1.1')\nmessage('CHILD', get_option('probe'))\n");
    f.write("subprojects/child/meson.options", "option('probe', type: 'string', value: 'child-x')\n");
    f.setup(&[]);
    f.write("meson.build", "project('root', meson_version: '>=1.1')\nmessage('ROOT', get_option('probe'))\nmeson.add_postconf_script('false')\nsubproject('child', required: false)\n");
    let failure = f.cli(&["setup", "--reconfigure", "build", ".", "-Dprobe=failed-value"]);
    assert!(!failure.status.success(), "{failure:?}");
    f.write("meson.build", "project('root', meson_version: '>=1.1')\nmessage('ROOT', get_option('probe'))\nsubproject('child', required: false)\n");
    f.write("subprojects/child/meson.options", "option('probe', type: 'string', value: 'child-y')\n");
    f.write("subprojects/child/meson.build", "project('child', meson_version: '>=1.1')\nerror('intentional optional failure')\n");
    let recovered = f.reconfigure(&[]);
    assert!(recovered.contains("ROOT root-x"), "{recovered}");
    f.write("subprojects/child/meson.build", "project('child', meson_version: '>=1.1')\nmessage('CHILD', get_option('probe'))\n");
    let child = f.reconfigure(&[]);
    assert!(child.contains("CHILD child-y"), "{child}");
}

#[test]
fn legacy_command_line_and_initial_invalid_admission_still_replay() {
    let f = Fixture::new();
    f.write("meson.build", "project('legacy', meson_version: '>=1.1')\nmessage('OBSERVED', get_option('probe'))\n");
    f.write("meson.options", "option('probe', type: 'combo', choices: ['x', 'y'], value: 'x')\n");
    f.write("build/meson-private/cmd_line.txt", &format!("{{\"source_dir\":{:?},\"build_dir\":{:?},\"options\":[\"probe=y\"]}}", f.0.to_str().unwrap(), f.0.join("build").to_str().unwrap()));
    assert!(f.reconfigure(&[]).contains("OBSERVED y"));
    assert!(f.command_line().contains("project_options"));
    let invalid = Fixture::new();
    invalid.write("meson.build", "project('initial', meson_version: '>=1.1')\nmessage('OBSERVED', get_option('probe'))\n");
    invalid.write("meson.options", "option('probe', type: 'combo', choices: ['x', 'y'], value: 'x')\n");
    // This ticket does not change the existing permissive initial admission.
    // The invalid effective value remains a CLI replay, not a typed snapshot.
    assert!(invalid.setup(&["-Dprobe=invalid"]).contains("OBSERVED invalid"));
    assert!(invalid.reconfigure(&[]).contains("OBSERVED invalid"));
    let saved = invalid.command_line();
    assert!(saved.contains("probe=invalid") && !saved.contains("\"probe\":"), "{saved}");
}

#[test]
fn malformed_additive_snapshot_fails_without_replacing_prior_state() {
    let f = Fixture::new();
    f.write("meson.build", "project('snapshot', meson_version: '>=1.1')\nmessage('OBSERVED', get_option('probe'))\n");
    f.write("meson.options", "option('probe', type: 'string', value: 'x')\n");
    f.setup(&[]);
    let old_ninja = fs::read(f.0.join("build/build.ninja")).unwrap();
    for malformed in [
        r#"[]"#,
        r#"{"":[]}"#,
        r#"{"":{"probe":[]}}"#,
        r#"{"":{"probe":{"type":"string","choices":[]}}}"#,
        r#"{"":{"probe":{"type":"string","value":1,"choices":[]}}}"#,
        r#"{"":{"probe":{"type":"combo","value":"invalid","choices":["x"]}}}"#,
        r#"{"":{"probe":{"type":"integer","value":5,"choices":[],"min":"1"}}}"#,
    ] {
        let command_line = format!("{{\"source_dir\":{:?},\"build_dir\":{:?},\"options\":[\"prefix=/usr\"],\"project_options\":{malformed}}}", f.0.to_str().unwrap(), f.0.join("build").to_str().unwrap());
        f.write("build/meson-private/cmd_line.txt", &command_line);
        let failed = f.cli(&["setup", "--reconfigure", "build", "."]);
        assert!(!failed.status.success(), "{malformed}: {failed:?}");
        let stderr = String::from_utf8_lossy(&failed.stderr);
        assert!(stderr.contains("invalid configured project option snapshot"), "{malformed}: {stderr}");
        assert!(!stderr.contains("panicked"), "{malformed}: {stderr}");
        assert_eq!(f.command_line(), command_line);
        assert_eq!(fs::read(f.0.join("build/build.ninja")).unwrap(), old_ninja);
    }
}
