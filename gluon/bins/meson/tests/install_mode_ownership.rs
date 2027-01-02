use std::fs;
use std::path::PathBuf;
use std::process::{Command, Output};

struct Project(PathBuf);

impl Project {
    fn new(name: &str, definition: &str) -> Self {
        let p = Self(std::env::temp_dir().join(format!("gluon-install-ownership-{}-{name}", std::process::id())));
        p.write("meson.build", &format!("project('mode-check','c',meson_version:'>=1.12')\n{definition}\n"));
        p.write("main.c", "int main(void){return 0;}\n");
        p.write("data.txt", "data\n");
        p.write("public.h", "#define TEST 1\n");
        p.write("manual.1", ".TH sample 1\n");
        p.write("sub/nested.txt", "nested\n");
        p
    }

    fn write(&self, path: &str, contents: &str) {
        let path = self.0.join("src").join(path);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(path, contents).unwrap();
    }

    fn setup(&self) -> Output {
        Command::new(env!("CARGO_BIN_EXE_meson"))
            .arg("setup").arg(self.0.join("build")).arg(self.0.join("src")).output().unwrap()
    }

    fn plan(&self) -> PathBuf {
        self.0.join("build/meson-private/install_plan.json")
    }

    fn refuses(&self, diagnostic: &str) {
        let output = self.setup();
        let detail = format!("{}\n{}", String::from_utf8_lossy(&output.stdout), String::from_utf8_lossy(&output.stderr));
        assert!(!output.status.success() && detail.contains(diagnostic), "{detail}");
        assert!(!self.plan().exists(), "unsupported ownership must not publish an install plan");
    }
}

impl Drop for Project {
    fn drop(&mut self) { let _ = fs::remove_dir_all(&self.0); }
}

#[test]
fn actual_installed_entry_families_refuse_unsupported_ownership() {
    for (name, definition) in [
        ("target", "executable('app','main.c', install:true, install_mode:MODE)"),
        ("custom", "custom_target('copy',input:'data.txt',output:'copy.txt',command:['cat','@INPUT@'],capture:true,install:true,install_dir:'share',install_mode:MODE)"),
        ("custom-selective", "custom_target('copy',input:'data.txt',output:['a.txt','b.txt'],command:['cat','@INPUT@'],install:true,install_dir:[false,'share'],install_mode:MODE)"),
        ("configure", "configure_file(input:'data.txt',output:'configured.txt',copy:true,install:true,install_dir:'share',install_mode:MODE)"),
        ("fs-copy", "import('fs').copyfile('data.txt','copied.txt',install:true,install_dir:'share',install_mode:MODE)"),
        ("data", "install_data('data.txt',install_dir:'share',install_mode:MODE)"),
        ("data-keyword-source", "install_data(sources:'data.txt',install_dir:'share',install_mode:MODE)"),
        ("headers", "install_headers('public.h',install_mode:MODE)"),
        ("man", "install_man('manual.1',install_mode:MODE)"),
        ("subdir", "install_subdir('sub',install_dir:'share',install_mode:MODE)"),
        ("emptydir", "install_emptydir('share/empty',install_mode:MODE)"),
    ] {
        let p = Project::new(name, &definition.replace("MODE", "[false,'glu56-example-owner',false]"));
        p.refuses("install_mode owner is not supported");
    }
}

#[test]
fn ownership_slots_distinguish_false_blank_numeric_and_malformed_values() {
    for (case, mode, diagnostic) in [
        ("numeric-owner", "[false,12345,false]", "install_mode owner is not supported"),
        ("zero-owner", "[false,0,false]", "install_mode owner is not supported"),
        ("named-group", "[false,false,'glu56-example-group']", "install_mode group is not supported"),
        ("numeric-group", "[false,false,12345]", "install_mode group is not supported"),
        ("blank-owner", "[false,'',false]", "install_mode owner is not supported"),
        ("blank-group", "[false,false,'']", "install_mode group is not supported"),
        ("invalid-owner", "[false,true,false]", "install_mode owner must be a string, number, or false"),
        ("invalid-group", "[false,false,{}]", "install_mode group must be a string, number, or false"),
        ("extra-slot", "[false,false,false,false]", "install_mode may have at most 3 elements"),
    ] {
        let p = Project::new(case, &format!("install_data('data.txt',install_dir:'share',install_mode:{mode})"));
        p.refuses(diagnostic);
    }
}

#[test]
fn permission_defaults_and_noninstalled_outputs_remain_unchanged() {
    let p = Project::new("allowed", r#"
install_data('data.txt',install_dir:'share/explicit',install_mode:['rw-------',false,false])
install_data('data.txt',install_dir:'share/default',install_mode:[false,false,false])
install_data('data.txt',install_dir:'share/scalar-perms',install_mode:'rw-r-----')
install_data('data.txt',install_dir:'share/scalar-false',install_mode:false)
install_data('data.txt',install_dir:'share/empty-array',install_mode:[])
executable('app','main.c',install:false,install_mode:[false,'ignored-owner',false])
custom_target('copy',input:'data.txt',output:'copy.txt',command:['cat','@INPUT@'],capture:true,install:false,install_mode:[false,false,12345])
configure_file(input:'data.txt',output:'configured.txt',copy:true,install:false,install_dir:'share',install_mode:[false,'',false])
import('fs').copyfile('data.txt','copied.txt',install:false,install_dir:'share',install_mode:[false,false,'ignored-group'])
custom_target('copy-all-false',input:'data.txt',output:'all-false.txt',command:['cat','@INPUT@'],capture:true,install:true,install_dir:false,install_mode:[false,'ignored-owner',false])
"#);
    let output = p.setup();
    assert!(output.status.success(), "{output:?}");
    let plan = fs::read_to_string(p.plan()).unwrap();
    assert_eq!(plan.matches("\"mode\": \"rw-------\"").count(), 1, "{plan}");
    assert_eq!(plan.matches("\"mode\": \"rw-r-----\"").count(), 1, "{plan}");
    assert_eq!(plan.matches("\"mode\": null").count(), 3, "{plan}");
    for absent in ["share/copy.txt","share/configured.txt","share/copied.txt","all-false.txt","bin/app"] {
        assert!(!plan.contains(absent), "{absent}: {plan}");
    }
}
