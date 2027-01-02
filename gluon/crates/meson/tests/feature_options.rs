use std::path::PathBuf;
use std::process::Command;
use std::sync::atomic::{AtomicUsize, Ordering};

static NEXT: AtomicUsize = AtomicUsize::new(0);

const SOURCE: &str = "project('features', 'c')
docs = get_option('docs')
message('docs auto', docs.auto(), 'disabled', docs.disabled())
message('program', find_program('gluon-missing-tool', required: docs).found())
message('language', add_languages('vala', required: docs, native: false))
";

fn setup(arguments: &[&str]) -> (bool, String) {
    let dir = std::env::temp_dir().join(format!(
        "gluon-feature-options-{}-{}",
        std::process::id(),
        NEXT.fetch_add(1, Ordering::Relaxed)
    ));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    std::fs::write(dir.join("meson.build"), SOURCE).unwrap();
    std::fs::write(dir.join("meson_options.txt"), "option('docs', type: 'feature')\n").unwrap();
    let output = Command::new(std::env::current_exe().unwrap())
        .args(["--exact", "setup_child", "--nocapture"])
        .env("GLUON_TEST_SOURCE", &dir)
        .env("GLUON_TEST_ARGUMENTS", arguments.join(" "))
        .output()
        .unwrap();
    std::fs::remove_dir_all(&dir).unwrap();
    let mut text = String::from_utf8(output.stdout).unwrap();
    text.push_str(&String::from_utf8(output.stderr).unwrap());
    (output.status.success(), text)
}

#[test]
fn setup_child() {
    if let Some(dir) = std::env::var_os("GLUON_TEST_SOURCE") {
        let dir = PathBuf::from(dir);
        let mut arguments = vec!["meson".to_string(), "setup".to_string()];
        let extra = std::env::var("GLUON_TEST_ARGUMENTS").unwrap();
        arguments.extend(extra.split_whitespace().map(str::to_string));
        arguments.push(dir.join("build").to_string_lossy().into_owned());
        arguments.push(dir.to_string_lossy().into_owned());
        std::process::exit(meson::Cli::parse_args_from(arguments).run());
    }
}

#[test]
fn an_auto_feature_does_not_require_what_it_names() {
    let (ok, text) = setup(&[]);
    assert!(ok, "{text}");
    assert!(text.contains("docs auto true disabled false"), "{text}");
    assert!(text.contains("program false"), "{text}");
    assert!(text.contains("language false"), "{text}");
}

#[test]
fn auto_features_decides_auto_options() {
    for arguments in ["--auto-features=disabled", "-Dauto_features=disabled"] {
        let (ok, text) = setup(&[arguments]);
        assert!(ok, "{text}");
        assert!(text.contains("docs auto false disabled true"), "{text}");
    }
    let (ok, text) = setup(&["--auto-features=enabled"]);
    assert!(!ok, "{text}");
    assert!(text.contains("docs auto false disabled false"), "{text}");
    assert!(text.contains("Program 'gluon-missing-tool' not found"), "{text}");
}

#[test]
fn an_explicit_option_wins_over_auto_features() {
    let (ok, text) = setup(&["--auto-features=disabled", "-Ddocs=enabled"]);
    assert!(!ok, "{text}");
    assert!(text.contains("docs auto false disabled false"), "{text}");
}
