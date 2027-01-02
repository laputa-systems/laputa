use crate::install_options::InstallOptions;
use crate::objects::Object;
use crate::options;
use crate::vm::{BuildData, BuildTarget, InstallData, TargetType};
use deser_json::{Indent, SerializerConfig};
use deser_value::{Map, Value};
use std::collections::HashMap;
use std::fs;
use std::io::Write as _;
use std::os::unix::fs::PermissionsExt;
use std::os::unix::process::ExitStatusExt;
use std::path::{Path, PathBuf};
use std::process::Command;

const PLAN_FILE: &str = "meson-private/install_plan.json";
/// Raised when a plan of an earlier version would install the wrong files.
const PLAN_VERSION: i64 = 2;
const JSON_PRETTY: SerializerConfig =
    SerializerConfig::builder().pretty(Indent::Spaces(2)).build();

#[derive(Debug, Clone, Default, PartialEq)]
pub struct InstallPlan {
    pub source_root: String,
    pub prefix: String,
    pub umask: String,
    pub files: Vec<InstallFile>,
    pub symlinks: Vec<InstallSymlink>,
    pub directories: Vec<InstallDirectory>,
    pub subdirs: Vec<InstallSubdir>,
    pub scripts: Vec<InstallScript>,
}

/// What `--tags` and `--skip-subprojects` go by.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Origin {
    /// Empty for the main project.
    pub subproject: String,
    pub tag: Option<String>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct InstallScript {
    pub command: Vec<String>,
    pub skip_if_destdir: bool,
    pub dry_run: bool,
    pub origin: Origin,
}

#[derive(Debug, Clone, Default, PartialEq)]
pub struct InstallFile {
    pub source: String,
    pub destination: String,
    pub mode: Option<String>,
    pub kind: String,
    pub origin: Origin,
    /// Skip the file if it was not built.
    pub optional: bool,
    pub can_strip: bool,
    pub follow_symlinks: Option<bool>,
    pub install_rpath: Option<String>,
    pub build_rpaths: Vec<String>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct InstallSymlink {
    pub target: String,
    pub destination: String,
    pub origin: Origin,
}

#[derive(Debug, Clone, PartialEq)]
pub struct InstallDirectory {
    pub destination: String,
    pub mode: Option<String>,
    pub origin: Origin,
}

#[derive(Debug, Clone, PartialEq)]
pub struct InstallSubdir {
    pub source: String,
    pub destination: String,
    /// Of the files in it.
    pub mode: Option<String>,
    pub exclude_files: Vec<String>,
    pub exclude_directories: Vec<String>,
    pub follow_symlinks: Option<bool>,
    pub origin: Origin,
}

pub fn generate(
    build_data: &BuildData,
    options: &HashMap<String, Object>,
    source_root: &str,
    build_root: &str,
) -> Result<InstallPlan, String> {
    let mut plan = InstallPlan {
        source_root: source_root.to_string(),
        prefix: options::builtin_string(options, "prefix"),
        umask: options::builtin_string(options, "install_umask"),
        ..InstallPlan::default()
    };
    let guessed = |tag: &Option<String>, subproject: &str, destination: &str| Origin {
        subproject: subproject.to_string(),
        tag: tag.clone().or_else(|| guess_install_tag(options, destination).map(str::to_string)),
    };

    for target in &build_data.targets {
        if !target.install {
            continue;
        }
        let dir = match &target.install_dir {
            Some(dir) => dir.clone(),
            None => default_target_dir(&target.target_type, options),
        };
        let is_static = target.target_type == TargetType::StaticLibrary;
        let tagged = |default: &str| Origin {
            subproject: target.subproject.clone(),
            tag: Some(target.install_tag.clone().unwrap_or_else(|| default.to_string())),
        };
        plan.files.push(InstallFile {
            source: build_output_path(build_root, &target.subdir, &target.output_name),
            destination: options::join_install_path(&dir, &target.output_name),
            mode: first_permission(target.install_mode.as_deref()),
            kind: "target".to_string(),
            origin: tagged(if is_static { "devel" } else { "runtime" }),
            can_strip: !is_static,
            install_rpath: if target.install_rpath.is_empty() {
                None
            } else {
                Some(target.install_rpath.clone())
            },
            build_rpaths: rpath_dirs_to_remove(target),
            ..InstallFile::default()
        });
        let unversioned = target.unversioned_output_name();
        for (alias, alias_target) in target.version_aliases() {
            plan.symlinks.push(InstallSymlink {
                target: alias_target,
                destination: options::join_install_path(&dir, &alias),
                // Only linking needs the name without a version.
                origin: tagged(if alias == unversioned { "devel" } else { "runtime" }),
            });
        }
    }

    for target in &build_data.custom_targets {
        if !target.install {
            continue;
        }
        if target.install_dir.is_empty() {
            return Err(format!(
                "custom_target '{}' has install: true but no install_dir",
                target.name
            ));
        }
        if !matches!(target.install_tag.len(), 0 | 1) && target.install_tag.len() != target.output.len() {
            return Err(format!(
                "custom_target '{}' has {} outputs but {} install_tag values",
                target.name,
                target.output.len(),
                target.install_tag.len()
            ));
        }
        for (index, output) in target.output.iter().enumerate() {
            let dir = if target.install_dir.len() == 1 {
                &target.install_dir[0]
            } else if target.install_dir.len() == target.output.len() {
                &target.install_dir[index]
            } else {
                return Err(format!(
                    "custom_target '{}' has {} outputs but {} install_dir values",
                    target.name,
                    target.output.len(),
                    target.install_dir.len()
                ));
            };
            if dir.is_empty() {
                continue;
            }
            let tag = target.install_tag.get(index).or(target.install_tag.first()).cloned().flatten();
            let destination = options::join_install_path(dir, output);
            plan.files.push(InstallFile {
                source: build_output_path(build_root, &target.subdir, output),
                mode: first_permission(target.install_mode.as_deref()),
                kind: "target".to_string(),
                origin: guessed(&tag, &target.subproject, &destination),
                destination,
                optional: !target.build_by_default,
                ..InstallFile::default()
            });
        }
    }

    for configure in &build_data.configure_files {
        if !configure.install {
            continue;
        }
        let dir = configure.install_dir.clone().ok_or_else(|| {
            format!(
                "configure_file '{}' has install: true but no install_dir",
                configure.output
            )
        })?;
        let output = substitute_placeholders(&configure.output, configure.input.as_deref());
        let destination = options::join_install_path(&dir, &output);
        plan.files.push(InstallFile {
            source: configure.path.clone(),
            mode: first_permission(configure.install_mode.as_deref()),
            kind: "configure".to_string(),
            origin: guessed(&configure.install_tag, &configure.subproject, &destination),
            destination,
            ..InstallFile::default()
        });
    }

    let mut install = |kind: &str, data: &InstallData, source: &str, destination: String, tag: Option<&str>| {
        let tag = data.install_tag.clone().or_else(|| tag.map(str::to_string));
        plan.files.push(InstallFile {
            source: source.to_string(),
            mode: first_permission(data.install_mode.as_deref()),
            kind: kind.to_string(),
            origin: guessed(&tag, &data.subproject, &destination),
            destination,
            follow_symlinks: data.follow_symlinks,
            ..InstallFile::default()
        });
    };
    for headers in &build_data.install_headers {
        for source in &headers.sources {
            let dir = options::join_install_path(&headers.install_dir, kept_directory(headers, &source.name));
            let destination = options::join_install_path(&dir, file_name(&source.name));
            install("headers", headers, &source.path, destination, Some("devel"));
        }
    }
    for data in &build_data.install_data {
        for (index, source) in data.sources.iter().enumerate() {
            let dir = options::join_install_path(&data.install_dir, kept_directory(data, &source.name));
            let name = data.rename.get(index).map_or_else(|| file_name(&source.name), String::as_str);
            install("data", data, &source.path, options::join_install_path(&dir, name), None);
        }
    }
    for man in &build_data.install_man {
        for source in &man.sources {
            let section = man_section(&source.name)?;
            let mut name = file_name(&source.name).to_string();
            let mut dir = options::builtin_string(options, "mandir");
            if let Some(locale) = &man.locale {
                name = name.replace(&format!(".{locale}"), "");
                dir = options::join_install_path(&dir, locale);
            }
            let dir = if man.install_dir.is_empty() {
                options::join_install_path(&dir, &format!("man{section}"))
            } else {
                man.install_dir.clone()
            };
            install("man", man, &source.path, options::join_install_path(&dir, &name), Some("man"));
        }
    }

    for subdir in &build_data.install_subdirs {
        let source = match subdir.sources.first() {
            Some(source) => source,
            None => continue,
        };
        let base = subdir.install_dir.clone();
        let leaf = file_name(source.path.trim_end_matches('/'));
        let destination = if subdir.strip_directory || source.name == "." || source.name.ends_with("/.") {
            base
        } else {
            options::join_install_path(&base, leaf)
        };
        plan.subdirs.push(InstallSubdir {
            source: source.path.clone(),
            destination,
            mode: first_permission(subdir.install_mode.as_deref()),
            exclude_files: subdir.exclude_files.clone(),
            exclude_directories: subdir.exclude_directories.clone(),
            follow_symlinks: subdir.follow_symlinks,
            origin: guessed(
                &subdir.install_tag,
                &subdir.subproject,
                &options::join_install_path(&subdir.install_dir, "dummy"),
            ),
        });
    }

    for directory in &build_data.install_empty_dirs {
        plan.directories.push(InstallDirectory {
            destination: directory.path.clone(),
            mode: first_permission(directory.install_mode.as_deref()),
            origin: guessed(&directory.install_tag, &directory.subproject, &directory.path),
        });
    }

    for link in &build_data.install_symlinks {
        let destination = options::join_install_path(&link.install_dir, &link.name);
        plan.symlinks.push(InstallSymlink {
            target: link.target.clone(),
            origin: guessed(&link.install_tag, &link.subproject, &destination),
            destination,
        });
    }

    for script in &build_data.install_scripts {
        plan.scripts.push(InstallScript {
            command: script.command.clone(),
            skip_if_destdir: script.skip_if_destdir,
            dry_run: script.dry_run,
            origin: Origin { subproject: script.subproject.clone(), tag: script.install_tag.clone() },
        });
    }

    Ok(plan)
}

/// The tag of an installed file whose project names none.
fn guess_install_tag(options: &HashMap<String, Object>, destination: &str) -> Option<&'static str> {
    let prefix = options::builtin_string(options, "prefix");
    let path = Path::new(&prefix).join(destination);
    let inside = |option: &str| {
        let directory = Path::new(&prefix).join(options::builtin_string(options, option));
        path.parent().is_some_and(|parent| parent.starts_with(directory))
    };
    let names = |name: &str| path.iter().any(|part| part == name);
    if inside("bindir") || inside("sbindir") {
        Some("runtime")
    } else if inside("libdir") {
        match path.extension()?.to_str()? {
            "a" | "pc" => Some("devel"),
            "so" | "dll" => Some("runtime"),
            _ => None,
        }
    } else if inside("includedir") {
        Some("devel")
    } else if inside("localedir") {
        Some("i18n")
    } else if names("installed-tests") {
        Some("tests")
    } else if names("systemtap") {
        Some("systemtap")
    } else {
        None
    }
}

fn default_target_dir(target_type: &TargetType, options: &HashMap<String, Object>) -> String {
    match target_type {
        TargetType::Executable => options::builtin_string(options, "bindir"),
        TargetType::SharedLibrary | TargetType::StaticLibrary | TargetType::SharedModule => {
            options::builtin_string(options, "libdir")
        }
        TargetType::BothLibraries => options::builtin_string(options, "libdir"),
        TargetType::Jar => options::join_install_path(
            &options::builtin_string(options, "datadir"),
            "java",
        ),
    }
}

fn first_permission(mode: Option<&[String]>) -> Option<String> {
    mode.and_then(|parts| parts.first()).filter(|permissions| !permissions.is_empty()).cloned()
}

/// The directories that `preserve_path` keeps of a source.
fn kept_directory<'a>(data: &InstallData, source: &'a str) -> &'a str {
    if !data.preserve_path {
        return "";
    }
    Path::new(source)
        .parent()
        .and_then(|parent| parent.to_str())
        .unwrap_or("")
}

fn file_name(path: &str) -> &str {
    Path::new(path)
        .file_name()
        .and_then(|name| name.to_str())
        .unwrap_or(path)
}

fn man_section(source: &str) -> Result<u32, String> {
    let section = source.rsplit('.').next().unwrap_or("");
    match section.parse::<u32>() {
        Ok(section) if (1..=9).contains(&section) => Ok(section),
        _ => Err(format!(
            "Man file '{}' must have a file extension of a number between 1 and 9",
            source
        )),
    }
}

fn substitute_placeholders(output: &str, input: Option<&str>) -> String {
    let Some(input) = input else {
        return output.to_string();
    };
    let plain = file_name(input);
    let base = Path::new(plain)
        .file_stem()
        .and_then(|stem| stem.to_str())
        .unwrap_or(plain);
    output
        .replace("@PLAINNAME@", plain)
        .replace("@BASENAME@", base)
}

fn build_output_path(build_root: &str, subdir: &str, output: &str) -> String {
    if subdir.is_empty() {
        format!("{}/{}", build_root, output)
    } else {
        format!("{}/{}/{}", build_root, subdir, output)
    }
}

pub fn installed_path(prefix: &str, destination: &str) -> String {
    if Path::new(destination).is_absolute() {
        destination.to_string()
    } else if prefix.is_empty() {
        destination.to_string()
    } else {
        format!("{}/{}", prefix.trim_end_matches('/'), destination)
    }
}

pub fn installed_entries(plan: &InstallPlan) -> Vec<(String, String)> {
    let mut entries = Vec::new();
    for kind in ["target", "configure", "data", "headers", "man"] {
        for file in plan.files.iter().filter(|file| file.kind == kind) {
            entries.push((
                file.source.clone(),
                installed_path(&plan.prefix, &file.destination),
            ));
        }
    }
    for subdir in &plan.subdirs {
        entries.push((
            subdir.source.clone(),
            installed_path(&plan.prefix, &subdir.destination),
        ));
    }
    for link in &plan.symlinks {
        entries.push((
            file_name(&link.destination).to_string(),
            installed_path(&plan.prefix, &link.destination),
        ));
    }
    entries
}

pub fn has_plan(build_root: &str) -> bool {
    Path::new(build_root).join(PLAN_FILE).exists()
}

pub fn write_plan(build_root: &str, plan: &InstallPlan) -> Result<(), String> {
    let path = format!("{}/{}", build_root, PLAN_FILE);
    let parent = Path::new(&path).parent().unwrap_or(Path::new("."));
    fs::create_dir_all(parent).map_err(|e| format!("Cannot create {}: {}", parent.display(), e))?;
    fs::write(&path, JSON_PRETTY.to_string(&plan.to_value()).unwrap())
        .map_err(|e| format!("Cannot write {}: {}", path, e))
}

pub fn read_plan(build_root: &str) -> Result<InstallPlan, String> {
    let path = format!("{}/{}", build_root, PLAN_FILE);
    let text = fs::read_to_string(&path)
        .map_err(|e| format!("Cannot read install plan {}: {}", path, e))?;
    let value: Value =
        deser_json::from_str(&text).map_err(|e| format!("Cannot parse {}: {}", path, e))?;
    InstallPlan::from_value(&value).map_err(|e| format!("Invalid install plan {}: {}", path, e))
}

impl InstallPlan {
    fn to_value(&self) -> Value {
        let mut map = Map::new();
        map.insert("version", PLAN_VERSION);
        map.insert("source_root", self.source_root.clone());
        map.insert("prefix", self.prefix.clone());
        map.insert("umask", self.umask.clone());
        map.insert(
            "files",
            Value::from(self.files.iter().map(InstallFile::to_value).collect::<Vec<_>>()),
        );
        map.insert(
            "symlinks",
            Value::from(
                self.symlinks
                    .iter()
                    .map(InstallSymlink::to_value)
                    .collect::<Vec<_>>(),
            ),
        );
        map.insert(
            "directories",
            Value::from(
                self.directories
                    .iter()
                    .map(InstallDirectory::to_value)
                    .collect::<Vec<_>>(),
            ),
        );
        map.insert(
            "subdirs",
            Value::from(
                self.subdirs
                    .iter()
                    .map(InstallSubdir::to_value)
                    .collect::<Vec<_>>(),
            ),
        );
        map.insert(
            "scripts",
            Value::from(
                self.scripts
                    .iter()
                    .map(InstallScript::to_value)
                    .collect::<Vec<_>>(),
            ),
        );
        Value::from(map)
    }

    fn from_value(value: &Value) -> Result<Self, String> {
        if value.get("version").and_then(|version| version.as_i64()) != Some(PLAN_VERSION) {
            return Err("it was written by another version of meson. Set up the build directory again with \"meson setup --reconfigure\"".to_string());
        }
        Ok(InstallPlan {
            source_root: string_field(value, "source_root")?,
            prefix: string_field(value, "prefix")?,
            umask: string_field(value, "umask")?,
            files: sequence(value, "files")?
                .iter()
                .map(InstallFile::from_value)
                .collect::<Result<_, _>>()?,
            symlinks: sequence(value, "symlinks")?
                .iter()
                .map(InstallSymlink::from_value)
                .collect::<Result<_, _>>()?,
            directories: sequence(value, "directories")?
                .iter()
                .map(InstallDirectory::from_value)
                .collect::<Result<_, _>>()?,
            subdirs: sequence(value, "subdirs")?
                .iter()
                .map(InstallSubdir::from_value)
                .collect::<Result<_, _>>()?,
            scripts: sequence(value, "scripts")?
                .iter()
                .map(InstallScript::from_value)
                .collect::<Result<_, _>>()?,
        })
    }
}

impl Origin {
    fn selected_by(&self, options: &InstallOptions) -> bool {
        options.selects(&self.subproject, self.tag.as_deref())
    }

    fn insert_into(&self, map: &mut Map) {
        map.insert("subproject", self.subproject.clone());
        map.insert("tag", option_value(self.tag.as_deref()));
    }

    fn from_value(value: &Value) -> Result<Self, String> {
        Ok(Origin {
            subproject: string_field(value, "subproject")?,
            tag: optional_string(value, "tag"),
        })
    }
}

impl InstallScript {
    fn to_value(&self) -> Value {
        let mut map = Map::new();
        map.insert(
            "command",
            Value::from(
                self.command
                    .iter()
                    .map(|argument| Value::from(argument.clone()))
                    .collect::<Vec<_>>(),
            ),
        );
        map.insert("skip_if_destdir", self.skip_if_destdir);
        map.insert("dry_run", self.dry_run);
        self.origin.insert_into(&mut map);
        Value::from(map)
    }

    fn from_value(value: &Value) -> Result<Self, String> {
        Ok(InstallScript {
            command: string_sequence(value, "command"),
            skip_if_destdir: optional_bool(value, "skip_if_destdir").unwrap_or(false),
            dry_run: optional_bool(value, "dry_run").unwrap_or(false),
            origin: Origin::from_value(value)?,
        })
    }
}

impl InstallFile {
    fn to_value(&self) -> Value {
        let mut map = Map::new();
        map.insert("source", self.source.clone());
        map.insert("destination", self.destination.clone());
        map.insert("mode", option_value(self.mode.as_deref()));
        map.insert("kind", self.kind.clone());
        self.origin.insert_into(&mut map);
        map.insert("optional", self.optional);
        map.insert("can_strip", self.can_strip);
        map.insert("follow_symlinks", option_bool_value(self.follow_symlinks));
        map.insert("install_rpath", option_value(self.install_rpath.as_deref()));
        map.insert(
            "build_rpaths",
            Value::from(
                self.build_rpaths
                    .iter()
                    .map(|path| Value::from(path.clone()))
                    .collect::<Vec<_>>(),
            ),
        );
        Value::from(map)
    }

    fn from_value(value: &Value) -> Result<Self, String> {
        Ok(InstallFile {
            source: string_field(value, "source")?,
            destination: string_field(value, "destination")?,
            mode: optional_string(value, "mode"),
            kind: string_field(value, "kind")?,
            origin: Origin::from_value(value)?,
            optional: optional_bool(value, "optional").unwrap_or(false),
            can_strip: optional_bool(value, "can_strip").unwrap_or(false),
            follow_symlinks: optional_bool(value, "follow_symlinks"),
            install_rpath: optional_string(value, "install_rpath"),
            build_rpaths: string_sequence(value, "build_rpaths"),
        })
    }
}

impl InstallSymlink {
    fn to_value(&self) -> Value {
        let mut map = Map::new();
        map.insert("target", self.target.clone());
        map.insert("destination", self.destination.clone());
        self.origin.insert_into(&mut map);
        Value::from(map)
    }

    fn from_value(value: &Value) -> Result<Self, String> {
        Ok(InstallSymlink {
            target: string_field(value, "target")?,
            destination: string_field(value, "destination")?,
            origin: Origin::from_value(value)?,
        })
    }
}

impl InstallDirectory {
    fn to_value(&self) -> Value {
        let mut map = Map::new();
        map.insert("destination", self.destination.clone());
        map.insert("mode", option_value(self.mode.as_deref()));
        self.origin.insert_into(&mut map);
        Value::from(map)
    }

    fn from_value(value: &Value) -> Result<Self, String> {
        Ok(InstallDirectory {
            destination: string_field(value, "destination")?,
            mode: optional_string(value, "mode"),
            origin: Origin::from_value(value)?,
        })
    }
}

impl InstallSubdir {
    fn to_value(&self) -> Value {
        let mut map = Map::new();
        map.insert("source", self.source.clone());
        map.insert("destination", self.destination.clone());
        map.insert("mode", option_value(self.mode.as_deref()));
        map.insert(
            "exclude_files",
            Value::from(self.exclude_files.iter().map(|s| Value::from(s.clone())).collect::<Vec<_>>()),
        );
        map.insert(
            "exclude_directories",
            Value::from(
                self.exclude_directories
                    .iter()
                    .map(|s| Value::from(s.clone()))
                    .collect::<Vec<_>>(),
            ),
        );
        map.insert("follow_symlinks", option_bool_value(self.follow_symlinks));
        self.origin.insert_into(&mut map);
        Value::from(map)
    }

    fn from_value(value: &Value) -> Result<Self, String> {
        Ok(InstallSubdir {
            source: string_field(value, "source")?,
            destination: string_field(value, "destination")?,
            mode: optional_string(value, "mode"),
            exclude_files: string_sequence(value, "exclude_files"),
            exclude_directories: string_sequence(value, "exclude_directories"),
            follow_symlinks: optional_bool(value, "follow_symlinks"),
            origin: Origin::from_value(value)?,
        })
    }
}

fn string_field(value: &Value, field: &str) -> Result<String, String> {
    value
        .get(field)
        .and_then(|v| v.as_str())
        .map(str::to_string)
        .ok_or_else(|| format!("missing string field '{}'", field))
}

fn optional_string(value: &Value, field: &str) -> Option<String> {
    value.get(field).and_then(|v| v.as_str()).map(str::to_string)
}

fn optional_bool(value: &Value, field: &str) -> Option<bool> {
    value.get(field).and_then(|v| v.as_bool())
}

fn sequence<'a>(value: &'a Value, field: &str) -> Result<&'a deser_value::Seq, String> {
    value
        .get(field)
        .and_then(|v| v.as_seq())
        .ok_or_else(|| format!("missing sequence field '{}'", field))
}

fn string_sequence(value: &Value, field: &str) -> Vec<String> {
    value
        .get(field)
        .and_then(|v| v.as_seq())
        .map(|items| {
            items
                .iter()
                .filter_map(|v| v.as_str())
                .map(str::to_string)
                .collect()
        })
        .unwrap_or_default()
}

fn option_value(value: Option<&str>) -> Value {
    match value {
        Some(value) => Value::from(value),
        None => Value::from(()),
    }
}

fn option_bool_value(value: Option<bool>) -> Value {
    match value {
        Some(value) => Value::from(value),
        None => Value::from(()),
    }
}

/// The exit status of a failed installation, and why.
pub struct Failure(pub i32, pub String);

impl From<String> for Failure {
    fn from(message: String) -> Self {
        Failure(1, message)
    }
}

pub fn execute(
    plan: &InstallPlan,
    options: &InstallOptions,
    build_dir: &str,
    strip_program: Option<&str>,
) -> Result<(), Failure> {
    let destdir = match options.destdir.clone().or_else(|| std::env::var("DESTDIR").ok()) {
        Some(destdir) if !destdir.is_empty() && !Path::new(&destdir).is_absolute() => {
            format!("{}/{}", build_dir.trim_end_matches('/'), destdir)
        }
        destdir => destdir.unwrap_or_default(),
    };
    let umask = parse_umask(&plan.umask);
    if let Some(umask) = umask {
        // For new directories, and for install scripts.
        rustix::process::umask(rustix::fs::Mode::from_raw_mode(umask as _));
    }
    let log_dir = Path::new(build_dir).join("meson-logs");
    let log_path = log_dir.join("install-log.txt");
    let log = fs::create_dir_all(&log_dir)
        .and_then(|()| fs::File::create(&log_path))
        .map_err(|e| format!("Cannot write {}: {}", log_path.display(), e))?;
    let mut installer = Installer {
        plan,
        options,
        build_dir,
        destdir,
        umask,
        strip_program,
        log,
        created: Vec::new(),
        preserved: 0,
        installed: false,
    };
    installer.record("# List of files installed by Meson");
    installer.record("# Does not contain files installed by custom scripts.");
    let result = installer.run();
    for directory in std::mem::take(&mut installer.created).iter().rev() {
        installer.record(&directory.to_string_lossy());
    }
    result?;
    if installer.preserved > 0 {
        installer.say(&format!(
            "Preserved {} unchanged files, see {} for the full list",
            installer.preserved,
            log_path.display()
        ));
    }
    Ok(())
}

struct Installer<'a> {
    plan: &'a InstallPlan,
    options: &'a InstallOptions,
    build_dir: &'a str,
    destdir: String,
    umask: Option<u32>,
    /// Strip what can be stripped with this.
    strip_program: Option<&'a str>,
    log: fs::File,
    /// Directories that did not exist before, parents first.
    created: Vec<PathBuf>,
    preserved: usize,
    installed: bool,
}

impl Installer<'_> {
    fn run(&mut self) -> Result<(), Failure> {
        let (plan, options) = (self.plan, self.options);
        // The order of the reference, where the last of two equal destinations prevails.
        for subdir in plan.subdirs.iter().filter(|subdir| subdir.origin.selected_by(options)) {
            let destination = self.staged(&subdir.destination);
            self.say(&format!("Installing subdir {} to {}", subdir.source, destination));
            self.create_directories(&destination)?;
            self.copy_directory(Path::new(&subdir.source), Path::new(&destination), subdir)?;
            self.installed = true;
        }
        self.install_files(&["target"])?;
        self.install_files(&["headers"])?;
        self.install_files(&["man"])?;
        for directory in plan.directories.iter().filter(|directory| directory.origin.selected_by(options)) {
            let destination = self.staged(&directory.destination);
            self.say(&format!("Installing new directory {destination}"));
            if Path::new(&destination).is_file() {
                return Err(format!(
                    "Tried to create directory {destination} but a file of that name already exists."
                )
                .into());
            }
            self.create_directories(&destination)?;
            self.set_mode(&destination, directory.mode.as_deref())?;
            self.installed = true;
        }
        self.install_files(&["configure", "data"])?;
        for link in plan.symlinks.iter().filter(|link| link.origin.selected_by(options)) {
            let destination = self.staged(&link.destination);
            self.create_directories(parent(&destination)?)?;
            self.say(&format!("Installing symlink pointing to {} to {}", link.target, destination));
            self.install_symlink(&link.target, &destination)?;
            self.record(&destination);
            self.installed = true;
        }
        self.run_scripts()?;
        if !self.installed {
            self.say("Nothing to install.");
        }
        Ok(())
    }

    fn staged(&self, destination: &str) -> String {
        destdir_path(&self.destdir, &self.plan.prefix, destination)
    }

    /// A target is named from the build directory.
    fn shown<'b>(&self, source: &'b str) -> &'b str {
        source.strip_prefix(self.build_dir).map_or(source, |path| path.trim_start_matches('/'))
    }

    fn say(&self, message: &str) {
        if !self.options.quiet {
            let _ = writeln!(std::io::stdout(), "{message}");
        }
    }

    fn record(&mut self, line: &str) {
        let _ = writeln!(self.log, "{line}");
    }

    fn install_files(&mut self, kinds: &[&str]) -> Result<(), Failure> {
        let (plan, options) = (self.plan, self.options);
        for file in plan.files.iter().filter(|file| kinds.contains(&file.kind.as_str())) {
            if !file.origin.selected_by(options) {
                continue;
            }
            let destination = self.staged(&file.destination);
            if file.kind == "target" && !Path::new(&file.source).exists() {
                if file.optional {
                    self.say(&format!("File '{}' not found, skipping", self.shown(&file.source)));
                    continue;
                }
                return Err(format!("File '{}' could not be found", file.source).into());
            }
            if file.kind == "target" && Path::new(&file.source).is_dir() {
                self.create_directories(&destination)?;
                let contents = InstallSubdir {
                    source: file.source.clone(),
                    destination: file.destination.clone(),
                    mode: file.mode.clone(),
                    exclude_files: Vec::new(),
                    exclude_directories: Vec::new(),
                    follow_symlinks: file.follow_symlinks,
                    origin: file.origin.clone(),
                };
                self.copy_directory(Path::new(&file.source), Path::new(&destination), &contents)?;
                self.installed = true;
                continue;
            }
            let shown = if file.kind == "target" { self.shown(&file.source) } else { &file.source };
            if self.copy_file(&file.source, shown, &destination, file.follow_symlinks)? {
                self.installed = true;
                if file.kind == "target" && !self.options.dry_run {
                    self.finish_target(file, &destination)?;
                }
            }
            // Last, because the steps above rewrite the file.
            self.set_mode(&destination, file.mode.as_deref())?;
        }
        Ok(())
    }

    fn finish_target(&self, file: &InstallFile, destination: &str) -> Result<(), String> {
        if cfg!(target_os = "macos") {
            let final_path = installed_path(&self.plan.prefix, &file.destination);
            fix_install_name(&file.source, destination, &final_path)?;
        }
        if let Some(strip_program) = self.strip_program.filter(|_| file.can_strip) {
            self.say(&format!("Stripping target '{}'.", self.shown(&file.source)));
            strip_file(Path::new(destination), strip_program)?;
        }
        adjust_rpath(
            Path::new(destination),
            file.install_rpath.as_deref().unwrap_or(""),
            &file.build_rpaths,
        )
    }

    fn create_directories(&mut self, path: impl AsRef<Path>) -> Result<(), String> {
        let path = path.as_ref();
        // A dry run has to remember what it would have created.
        let missing: Vec<PathBuf> = path
            .ancestors()
            .take_while(|directory| {
                !directory.as_os_str().is_empty()
                    && !directory.exists()
                    && !self.created.iter().any(|seen| seen == directory)
            })
            .map(Path::to_path_buf)
            .collect();
        if !self.options.dry_run {
            fs::create_dir_all(path).map_err(|e| format!("Cannot create directory {}: {}", path.display(), e))?;
        }
        self.created.extend(missing.into_iter().rev());
        Ok(())
    }

    /// Returns whether it replaced or created the destination.
    fn copy_file(
        &mut self,
        source: &str,
        shown: &str,
        destination: &str,
        follow_symlinks: Option<bool>,
    ) -> Result<bool, String> {
        let metadata = fs::symlink_metadata(source)
            .map_err(|e| format!("Cannot read install source {}: {}", source, e))?;
        let is_symlink = metadata.file_type().is_symlink();
        if !metadata.is_file() && !is_symlink {
            return Err(format!("Tried to install something that isn't a file: '{source}'"));
        }
        let parent = parent(destination)?;
        if let Ok(existing) = fs::metadata(destination) {
            if !existing.is_file() {
                return Err(format!("Destination '{destination}' already exists and is not a file"));
            }
            if self.options.only_changed && is_current(source, &existing) {
                self.record(&format!("# Preserving old file {destination}"));
                self.preserved += 1;
                return Ok(false);
            }
        }
        self.say(&format!("Installing {shown} to {}", parent.display()));
        self.create_directories(parent)?;
        self.record(destination);
        let dangling = is_symlink && !Path::new(source).exists();
        if is_symlink && !dangling && follow_symlinks.is_none() {
            let _ = writeln!(std::io::stdout(), "{SYMLINK_WARNING}");
        }
        if self.options.dry_run {
            return Ok(true);
        }
        let temporary = temporary_path(destination);
        let _ = fs::remove_file(&temporary);
        let copied = if dangling || is_symlink && follow_symlinks == Some(false) {
            fs::read_link(source).and_then(|target| std::os::unix::fs::symlink(target, &temporary))
        } else {
            copy_with_time(source, &temporary)
        };
        copied.and_then(|()| fs::rename(&temporary, destination)).map_err(|e| {
            let _ = fs::remove_file(&temporary);
            format!("Cannot install {source} to {destination}: {e}")
        })?;
        Ok(true)
    }

    /// Copies the contents, so that the destination has to exist.
    fn copy_directory(&mut self, source: &Path, destination: &Path, subdir: &InstallSubdir) -> Result<(), String> {
        if !source.exists() {
            // Projects used this for an empty directory.
            return Ok(());
        }
        let unreadable = |e: std::io::Error| format!("Cannot read directory {}: {}", source.display(), e);
        let mut entries = fs::read_dir(source)
            .and_then(|entries| entries.collect::<Result<Vec<_>, _>>())
            .map_err(unreadable)?;
        entries.sort_by_key(fs::DirEntry::file_name);
        for entry in entries {
            let path = entry.path();
            let relative = path.strip_prefix(&subdir.source).unwrap_or(&path);
            let excludes = |names: &[String]| {
                names.iter().any(|name| Path::new(name).components().eq(relative.components()))
            };
            let target = destination.join(entry.file_name());
            if entry.file_type().map_err(unreadable)?.is_dir() {
                if excludes(&subdir.exclude_directories) {
                    continue;
                }
                if !target.is_dir() {
                    if target.exists() {
                        return Err(format!(
                            "Tried to copy directory {} but a file of that name already exists.",
                            target.display()
                        ));
                    }
                    self.create_directories(&target)?;
                    if self.umask.is_none() && !self.options.dry_run {
                        fs::metadata(&path)
                            .and_then(|metadata| fs::set_permissions(&target, metadata.permissions()))
                            .map_err(|e| format!("Cannot set mode on {}: {}", target.display(), e))?;
                    }
                }
                self.copy_directory(&path, &target, subdir)?;
            } else if !excludes(&subdir.exclude_files) {
                if target.is_dir() {
                    return Err(format!(
                        "Tried to copy file {} but a directory of that name already exists.",
                        target.display()
                    ));
                }
                let (path, target) = (path.to_string_lossy(), target.to_string_lossy());
                self.copy_file(&path, &path, &target, subdir.follow_symlinks)?;
                self.set_mode(&target, subdir.mode.as_deref())?;
            }
        }
        Ok(())
    }

    fn install_symlink(&self, target: &str, destination: &str) -> Result<(), String> {
        if let Ok(existing) = fs::symlink_metadata(destination) {
            if !existing.file_type().is_symlink() {
                return Err(format!("Destination '{destination}' already exists and is not a symlink"));
            }
        }
        if self.options.dry_run {
            return Ok(());
        }
        let temporary = temporary_path(destination);
        let _ = fs::remove_file(&temporary);
        std::os::unix::fs::symlink(target, &temporary)
            .and_then(|()| fs::rename(&temporary, destination))
            .map_err(|e| format!("Cannot create symlink {destination}: {e}"))
    }

    /// Without a mode of its own, a path gets what the umask leaves.
    fn set_mode(&self, path: &str, mode: Option<&str>) -> Result<(), String> {
        if self.options.dry_run {
            return Ok(());
        }
        let metadata = fs::symlink_metadata(path).map_err(|e| format!("Cannot read {path}: {e}"))?;
        if metadata.file_type().is_symlink() {
            return Ok(());
        }
        let permissions = match (mode.and_then(symbolic_permissions), self.umask) {
            (Some(permissions), _) => permissions,
            (None, Some(umask)) if metadata.permissions().mode() & 0o111 != 0 => 0o777 & !umask,
            (None, Some(umask)) => 0o666 & !umask,
            (None, None) => return Ok(()),
        };
        fs::set_permissions(path, fs::Permissions::from_mode(permissions))
            .map_err(|e| format!("Cannot set mode on {}: {}", path, e))
    }

    fn run_scripts(&mut self) -> Result<(), Failure> {
        let (plan, options) = (self.plan, self.options);
        let prefix = installed_path(&plan.prefix, &plan.prefix);
        let destdir_prefix = self.staged(&plan.prefix);
        for script in plan.scripts.iter().filter(|script| script.origin.selected_by(options)) {
            let name = script_name(&script.command);
            if !self.destdir.is_empty() && script.skip_if_destdir {
                self.say(&format!("Skipping custom install script because DESTDIR is set '{name}'"));
                continue;
            }
            // A script has to report itself if it does nothing.
            self.installed = true;
            self.say(&format!("Running custom install script '{name}'"));
            if self.options.dry_run && !script.dry_run {
                continue;
            }
            let program = script
                .command
                .first()
                .ok_or_else(|| "Install script has an empty command".to_string())?;
            let mut command = Command::new(program);
            command.args(&script.command[1..]).current_dir(self.build_dir);
            for (key, value) in script_environment(&plan.source_root, self.build_dir) {
                command.env(key, value);
            }
            command.env("MESON_INSTALL_PREFIX", &prefix);
            command.env("MESON_INSTALL_DESTDIR_PREFIX", &destdir_prefix);
            if self.options.quiet {
                command.env("MESON_INSTALL_QUIET", "1");
            }
            if self.options.dry_run {
                command.env("MESON_INSTALL_DRY_RUN", "1");
            }
            if !self.destdir.is_empty() {
                command.env("DESTDIR", &self.destdir);
            }
            // The status that a shell has for a command it cannot find.
            let status = command
                .status()
                .map_err(|e| Failure(127, format!("install script '{name}' could not be run: {e}")))?;
            if !status.success() {
                let code = status.code().or(status.signal().map(|signal| 256 - signal)).unwrap_or(1);
                return Err(Failure(code, script_failure("Install", &name, &status)));
            }
        }
        Ok(())
    }
}

const SYMLINK_WARNING: &str = "\
Warning: trying to copy a symlink that points to a file. This currently copies
the file by default, but will be changed in a future version of Meson to copy
the link instead.  Set follow_symlinks to true to preserve current behavior, or
false to copy the link.";

fn parent(path: &str) -> Result<&Path, String> {
    Path::new(path).parent().ok_or_else(|| format!("Invalid install destination {path}"))
}

fn is_current(source: &str, installed: &fs::Metadata) -> bool {
    // A link that leads nowhere is always replaced.
    let source = fs::metadata(source).and_then(|metadata| metadata.modified());
    matches!((source, installed.modified()), (Ok(source), Ok(installed)) if source <= installed)
}

fn copy_with_time(source: &str, destination: &str) -> std::io::Result<()> {
    fs::copy(source, destination)?;
    let modified = fs::metadata(source)?.modified()?;
    fs::File::open(destination)?.set_times(fs::FileTimes::new().set_modified(modified))
}

pub(crate) fn shell_quote(value: &str) -> String {
    let safe = !value.is_empty()
        && value.bytes().all(|byte| {
            byte.is_ascii_alphanumeric() || b"_@%+=:,./-".contains(&byte)
        });
    if safe {
        value.to_string()
    } else {
        format!("'{}'", value.replace('\'', "'\\''"))
    }
}

fn introspect_command() -> String {
    let invocation = crate::cli::meson_invocation();
    format!("{} introspect", invocation.iter().map(|arg| shell_quote(arg)).collect::<Vec<_>>().join(" "))
}

pub(crate) fn script_environment(source_root: &str, build_root: &str) -> Vec<(&'static str, String)> {
    vec![
        ("MESON_SOURCE_ROOT", source_root.to_string()),
        ("MESON_BUILD_ROOT", build_root.to_string()),
        ("MESONINTROSPECT", introspect_command()),
    ]
}

fn script_name(command: &[String]) -> String {
    command.join(" ")
}

fn script_failure(kind: &str, name: &str, status: &std::process::ExitStatus) -> String {
    match status.code() {
        Some(code) => format!("{} script '{}' failed with exit code {}.", kind, name, code),
        None => format!("{} script '{}' was terminated by a signal.", kind, name),
    }
}

pub fn run_postconf_scripts(
    scripts: &[Vec<String>],
    source_root: &str,
    build_root: &str,
) -> Result<(), String> {
    for script in scripts {
        let name = script_name(script);
        let program = script
            .first()
            .ok_or("Postconf script has an empty command")?;
        let mut command = Command::new(program);
        command.args(&script[1..]);
        for (key, value) in script_environment(source_root, build_root) {
            command.env(key, value);
        }
        let status = command
            .status()
            .map_err(|e| format!("Postconf script '{}' could not be run: {}", name, e))?;
        if !status.success() {
            return Err(script_failure("Postconf", &name, &status));
        }
    }
    Ok(())
}

fn fix_install_name(source: &str, destination: &str, final_path: &str) -> Result<(), String> {
    if !source.ends_with(".dylib") || !is_mach_o(Path::new(destination)) {
        return Ok(());
    }
    match Command::new("install_name_tool")
        .args(["-id", final_path, destination])
        .output()
    {
        Ok(output) if output.status.success() => Ok(()),
        Ok(output) => Err(format!(
            "install_name_tool failed for {}: {}",
            destination,
            String::from_utf8_lossy(&output.stderr).trim()
        )),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(error) => Err(format!(
            "Cannot run install_name_tool for {}: {}",
            destination, error
        )),
    }
}

fn is_mach_o(path: &Path) -> bool {
    use std::io::Read;
    let mut magic = [0u8; 4];
    fs::File::open(path)
        .and_then(|mut file| file.read_exact(&mut magic))
        .is_ok()
        && matches!(
            u32::from_be_bytes(magic),
            0xfeed_face | 0xfeed_facf | 0xcefa_edfe | 0xcffa_edfe | 0xcafe_babe | 0xbeba_feca
        )
}

fn destdir_path(destdir: &str, prefix: &str, destination: &str) -> String {
    let path = installed_path(prefix, destination);
    if destdir.is_empty() {
        path
    } else {
        format!(
            "{}/{}",
            destdir.trim_end_matches('/'),
            path.trim_start_matches('/')
        )
    }
}

fn is_elf(path: &Path) -> bool {
    use std::io::Read;
    let mut magic = [0u8; 4];
    match fs::File::open(path) {
        Ok(mut file) => file.read_exact(&mut magic).is_ok() && magic == [0x7f, b'E', b'L', b'F'],
        Err(_) => false,
    }
}

fn adjust_rpath(target: &Path, install_rpath: &str, build_rpaths: &[String]) -> Result<(), String> {
    if !is_elf(target) {
        return Ok(());
    }
    crate::elf::fix_rpath(target, build_rpaths, install_rpath)
        .map_err(|e| format!("Cannot adjust rpath on {}: {}", target.display(), e))
}

fn strip_file(target: &Path, strip_program: &str) -> Result<(), String> {
    if !is_elf(target) && !is_mach_o(target) {
        return Ok(());
    }
    let mut command = Command::new(strip_program);
    if cfg!(target_os = "macos") {
        command.arg("-S").arg("-x");
    }
    let output = command.arg(target).output().map_err(|e| {
        format!(
            "Cannot run strip program '{}' on {}: {}",
            strip_program,
            target.display(),
            e
        )
    })?;
    if !output.status.success() {
        return Err(format!(
            "strip program '{}' failed on {} ({}): {}",
            strip_program,
            target.display(),
            output.status,
            String::from_utf8_lossy(&output.stderr).trim()
        ));
    }
    Ok(())
}

fn split_paths(value: &str) -> Vec<String> {
    value
        .split(':')
        .filter(|s| !s.is_empty())
        .map(|s| s.to_string())
        .collect()
}

fn rpath_dirs_to_remove(target: &BuildTarget) -> Vec<String> {
    let mut paths = split_paths(&target.build_rpath);
    let mut directories = Vec::new();
    let mut linked: Vec<&Object> = Vec::new();
    linked.extend(target.link_with.iter());
    linked.extend(target.link_whole.iter());
    linked.extend(target.dependencies.iter());
    collect_link_directories(&linked, &mut directories);
    for directory in directories {
        let origin = origin_relative(&target.subdir, &directory);
        if !paths.contains(&origin) {
            paths.push(origin);
        }
    }
    paths
}

fn collect_link_directories(objects: &[&Object], directories: &mut Vec<String>) {
    for object in objects {
        match object {
            Object::BuildTarget(target) => {
                if target.target_type != "static_library"
                    && !directories.contains(&target.subdir)
                {
                    directories.push(target.subdir.clone());
                }
            }
            Object::Dependency(dependency) => {
                let nested: Vec<&Object> = dependency.dependencies.iter().collect();
                collect_link_directories(&nested, directories);
            }
            Object::Array(items) => {
                let nested: Vec<&Object> = items.iter().collect();
                collect_link_directories(&nested, directories);
            }
            Object::BothLibraries(preferred, _) => {
                collect_link_directories(&[preferred.as_ref()], directories);
            }
            _ => {}
        }
    }
}

fn origin_relative(from: &str, to: &str) -> String {
    let from_parts: Vec<&str> = from.split('/').filter(|s| !s.is_empty()).collect();
    let to_parts: Vec<&str> = to.split('/').filter(|s| !s.is_empty()).collect();
    let mut common = 0;
    while common < from_parts.len() && common < to_parts.len() && from_parts[common] == to_parts[common]
    {
        common += 1;
    }
    let mut relative: Vec<&str> = vec![".."; from_parts.len() - common];
    relative.extend_from_slice(&to_parts[common..]);
    if relative.is_empty() {
        "$ORIGIN/".to_string()
    } else {
        format!("$ORIGIN/{}", relative.join("/"))
    }
}

fn parse_umask(value: &str) -> Option<u32> {
    if value == "preserve" {
        return None;
    }
    u32::from_str_radix(value.trim_start_matches("0o"), 8).ok()
}

fn temporary_path(destination: &str) -> String {
    format!("{}.meson-tmp-{}", destination, std::process::id())
}

fn symbolic_permissions(perms: &str) -> Option<u32> {
    if perms.len() != 9 {
        return None;
    }
    let mut bits = 0u32;
    let shifts = [6u32, 3, 0];
    for (index, shift) in shifts.iter().enumerate() {
        let chars: Vec<char> = perms.chars().skip(index * 3).take(3).collect();
        if chars.len() != 3 {
            return None;
        }
        if chars[0] == 'r' {
            bits |= 0o4 << shift;
        }
        if chars[1] == 'w' {
            bits |= 0o2 << shift;
        }
        match chars[2] {
            'x' => bits |= 0o1 << shift,
            's' => {
                bits |= 0o1 << shift;
                if index == 0 {
                    bits |= 0o4000;
                } else if index == 1 {
                    bits |= 0o2000;
                }
            }
            'S' => {
                if index == 0 {
                    bits |= 0o4000;
                } else if index == 1 {
                    bits |= 0o2000;
                }
            }
            't' => {
                bits |= 0o1 << shift;
                bits |= 0o1000;
            }
            'T' => bits |= 0o1000,
            _ => {}
        }
    }
    Some(bits)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn symbolic_permissions_match_meson_modes() {
        assert_eq!(symbolic_permissions("rw-r--r--"), Some(0o644));
        assert_eq!(symbolic_permissions("rwxr-xr-x"), Some(0o755));
        assert_eq!(symbolic_permissions("rwsr-sr-t"), Some(0o7755));
    }

    #[test]
    fn installed_path_prefixes_relative_destinations() {
        assert_eq!(installed_path("/usr/local", "lib/libfoo.a"), "/usr/local/lib/libfoo.a");
        assert_eq!(installed_path("/usr/local", "/opt/libfoo.a"), "/opt/libfoo.a");
        assert_eq!(installed_path("/usr/local", "bin/tool"), "/usr/local/bin/tool");
    }
}
