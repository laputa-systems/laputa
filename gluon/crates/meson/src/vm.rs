use crate::compiler::{Chunk, Constant, OpCode};
use crate::objects::Object;
use crate::mtest::plan::{EnvChanges, Protocol, TestSetup};
use crate::objects::{ConfigData, EnvData};
use std::cell::RefCell;
/// Stack-based virtual machine for executing Meson bytecode.
use std::collections::{HashMap, HashSet};
use std::path::Path;
use std::rc::Rc;

/// Represents a callable argument (positional or keyword)
#[derive(Debug, Clone)]
pub struct CallArg {
    pub name: Option<String>,
    pub value: Object,
}

pub fn call_args(names: Vec<Option<String>>, values: Vec<Object>) -> Result<Vec<CallArg>, String> {
    let mut args = Vec::with_capacity(values.len());
    let mut expanded = Vec::new();
    for (name, value) in names.into_iter().zip(values) {
        match (name.as_deref(), value) {
            (Some("kwargs"), Object::Dict(entries)) => expanded.extend(entries),
            (Some("kwargs"), other) => {
                return Err(format!("kwargs must be a dict, not {}", other.type_name()));
            }
            (_, value) => args.push(CallArg { name, value }),
        }
    }
    for (key, value) in expanded {
        if args.iter().any(|arg| arg.name.as_deref() == Some(key.as_str())) {
            return Err(format!("Entry \"{key}\" defined both as a keyword argument and in a \"kwargs\" argument."));
        }
        args.push(CallArg { name: Some(key), value });
    }
    Ok(args)
}

/// Iterator state for foreach loops
#[derive(Debug, Clone)]
pub enum IterState {
    Array(Vec<Object>, usize),
    Dict(Vec<(String, Object)>, usize),
    Range(i64, i64, i64), // current, end, step
}

impl IterState {
    pub fn advance(&mut self) -> Option<Vec<Object>> {
        match self {
            IterState::Array(arr, idx) => {
                if *idx < arr.len() {
                    let val = arr[*idx].clone();
                    *idx += 1;
                    Some(vec![val])
                } else {
                    None
                }
            }
            IterState::Dict(entries, idx) => {
                if *idx < entries.len() {
                    let (k, v) = entries[*idx].clone();
                    *idx += 1;
                    Some(vec![Object::String(k), v])
                } else {
                    None
                }
            }
            IterState::Range(current, end, step) => {
                if (*step > 0 && *current < *end) || (*step < 0 && *current > *end) {
                    let val = *current;
                    *current += *step;
                    Some(vec![Object::Int(val)])
                } else {
                    None
                }
            }
        }
    }
}

pub type BuiltinFn = fn(&mut VM, &[CallArg]) -> Result<Object, String>;
pub type MethodFn = fn(&mut VM, &Object, &[CallArg]) -> Result<Object, String>;

/// Context for a testcase block that catches expected errors
#[derive(Clone)]
pub struct TestcaseContext {
    pub expected_error: String,
    pub end_ip: usize,
    pub saved_stack_len: usize,
}

/// Result of executing a single VM step
enum StepResult {
    /// Advance ip by 1
    Next,
    /// Jump to the given ip
    Jump(usize),
    /// Halt execution
    Halt,
}
pub struct VM {
    pub stack: Vec<Object>,
    pub variables: HashMap<String, Object>,
    pub globals: HashMap<String, Object>,
    pub builtins: HashMap<String, BuiltinFn>,
    pub method_registry: HashMap<(String, String), MethodFn>,
    pub iter_stack: Vec<IterState>,
    pub arg_names: Vec<Option<String>>,
    pub testcase_stack: Vec<TestcaseContext>,
    /// Top-level source directory
    pub source_root: String,
    /// Top-level build directory
    pub build_root: String,
    /// The directory of the meson.build being run, relative to `source_root`
    pub current_subdir: String,
    /// The directory of the current project, relative to `source_root`; empty in the main project
    pub project_subdir: String,
    /// Callback for subdir() processing
    pub subdir_handler: Option<Box<dyn FnMut(&mut VM, &str) -> Result<(), String>>>,
    /// Collected build targets, tests, install data, etc.
    pub build_data: BuildData,
    /// Current project info
    pub project: Option<ProjectInfo>,
    /// Options
    pub options: HashMap<String, Object>,
    /// Summary data
    pub summary: Vec<(String, Vec<(String, String)>)>,
    /// Whether we are currently inside a subproject
    pub is_subproject: bool,
    /// The name given to subproject(), empty in the main project
    pub subproject_name: String,
    /// Top-level subproject directory name
    pub top_subproject_dir: String,
    /// Option keys explicitly set by the caller of subproject() (to prevent subproject own defaults from overriding them)
    pub caller_option_keys: HashSet<String>,
    /// Native file properties (from the `--native-file` `[properties]` section).
    pub native_properties: HashMap<String, Object>,
    /// Options set explicitly on the command line, which outrank project defaults.
    pub cmdline_option_keys: HashSet<String>,
    /// Options whose values come from variables like CFLAGS
    pub env_option_keys: HashSet<String>,
    /// Successful prior project option values and the new configuration's values.
    pub(crate) previous_project_options: crate::options::ProjectOptionSnapshot,
    pub(crate) configured_project_options: crate::options::ProjectOptionSnapshot,
    /// Actual fresh command-line overrides, not the saved command-line replay.
    pub(crate) fresh_project_options: HashMap<String, String>,
    /// Yielded values in the current child belong to its parent, not its snapshot.
    pub(crate) yielded_project_options: HashSet<String>,
}

#[derive(Debug, Clone, Default)]
pub struct ProjectInfo {
    pub name: String,
    pub version: String,
    pub license: Vec<String>,
    pub license_files: Vec<String>,
    pub meson_version: String,
    pub languages: Vec<String>,
    pub subproject_dir: String,
    pub default_options: Vec<String>,
}

#[derive(Debug, Clone, Default)]
pub struct BuildData {
    pub targets: Vec<BuildTarget>,
    pub custom_targets: Vec<CustomTarget>,
    /// The indexes in `custom_targets` of explicit custom_target declarations.
    pub custom_target_definitions: HashSet<usize>,
    /// The objects that the input `<objects:INDEX>` of a custom target stands for.
    pub input_objects: Vec<crate::objects::ExtractedObjects>,
    pub preprocess_targets: Vec<PreprocessTarget>,
    pub tests: Vec<TestDef>,
    pub benchmarks: Vec<TestDef>,
    pub test_setups: Vec<TestSetup>,
    /// The `project:name` of the setup marked `is_default`.
    pub default_test_setup: Option<String>,
    pub install_headers: Vec<InstallData>,
    pub install_data: Vec<InstallData>,
    pub install_man: Vec<InstallData>,
    pub install_subdirs: Vec<InstallData>,
    pub install_symlinks: Vec<SymlinkData>,
    pub install_empty_dirs: Vec<EmptyDirData>,
    pub install_scripts: Vec<InstallScriptData>,
    pub postconf_scripts: Vec<Vec<String>>,
    pub dist_scripts: Vec<Vec<String>>,
    pub configure_files: Vec<ConfigureFile>,
    /// Files whose edit must regenerate the build, in the order setup read them.
    pub definition_files: Vec<String>,
    pub dependencies: HashMap<String, Object>,
    pub subprojects: HashMap<String, Object>,
    pub generators: Vec<GeneratorDef>,
    pub run_targets: Vec<RunTarget>,
    pub find_program_overrides: HashMap<String, Object>,
    /// meson.override_dependency() registry: name -> list of (static_flag, dep).
    /// A `None` static_flag matches both static and shared lookups.
    pub dependency_overrides: HashMap<String, Vec<(Option<bool>, Object)>>,
    pub c_std: String,
    pub cpp_std: String,
    pub compiler_ids: HashMap<String, String>,
    pub compilers: HashMap<String, crate::objects::CompilerData>,
    pub project_args: HashMap<String, HashMap<String, Vec<String>>>,
    pub project_link_args: HashMap<String, HashMap<String, Vec<String>>>,
    pub global_args: HashMap<String, Vec<String>>,
    pub global_link_args: HashMap<String, Vec<String>>,
    pub options: HashMap<String, Object>,
    pub pkgconfig_metadata: HashMap<String, (String, String)>,
}

impl BuildData {
    pub(crate) fn record_custom_target(&mut self, target: CustomTarget) {
        self.custom_target_definitions.insert(self.custom_targets.len());
        self.custom_targets.push(target);
    }
}

#[derive(Debug, Clone, Default, PartialEq)]
pub struct InstallScriptData {
    pub command: Vec<String>,
    pub skip_if_destdir: bool,
    /// Run it for `meson install --dry-run` too.
    pub dry_run: bool,
    pub install_tag: Option<String>,
    pub subproject: String,
}

#[derive(Debug, Clone)]
pub struct BuildTarget {
    pub name: String,
    pub id: String,
    pub target_type: TargetType,
    pub sources: Vec<String>,
    pub objects: Vec<crate::objects::ExtractedObjects>,
    pub dependencies: Vec<Object>,
    pub include_dirs: Vec<String>,
    /// System annotations by include_dirs position; absent means ordinary.
    pub include_dir_system: Option<Vec<bool>>,
    /// Uninstalled pkg-config paths when they differ from compiler paths.
    pub pkgconfig_include_dirs: Option<Vec<String>>,
    pub link_with: Vec<Object>,
    pub link_whole: Vec<Object>,
    pub link_args: Vec<String>,
    pub link_depends: Vec<String>,
    pub c_args: Vec<String>,
    pub cpp_args: Vec<String>,
    pub objc_args: Vec<String>,
    pub objcpp_args: Vec<String>,
    pub rust_args: Vec<String>,
    pub install: bool,
    pub install_dir: Option<String>,
    pub install_mode: Option<Vec<String>>,
    pub install_tag: Option<String>,
    pub install_rpath: String,
    pub build_rpath: String,
    pub pic: Option<bool>,
    pub pie: Option<bool>,
    pub override_options: Vec<String>,
    pub gnu_symbol_visibility: String,
    pub native: bool,
    pub extra_files: Vec<String>,
    pub implicit_include_directories: bool,
    pub win_subsystem: String,
    pub name_prefix: Option<String>,
    pub name_suffix: Option<String>,
    pub rust_crate_type: Option<String>,
    pub build_by_default: bool,
    pub subdir: String,
    pub output_name: String,
    pub project_name: String,
    pub ltversion: Option<String>,
    pub soversion: Option<String>,
    pub darwin_versions: Option<(String, String)>,
    pub shared_library_only: bool,
    pub subproject: String,
}

impl BuildTarget {
    pub fn file_prefix(&self) -> String {
        self.name_prefix.clone().unwrap_or_else(|| match self.target_type {
            TargetType::Executable => String::new(),
            TargetType::SharedLibrary
            | TargetType::SharedModule
            | TargetType::StaticLibrary => "lib".to_string(),
            _ => String::new(),
        })
    }

    pub fn file_suffix(&self) -> String {
        self.name_suffix.clone().unwrap_or_else(|| match self.target_type {
            TargetType::Executable => String::new(),
            TargetType::SharedLibrary | TargetType::SharedModule => {
                if cfg!(target_os = "macos") {
                    "dylib".to_string()
                } else {
                    "so".to_string()
                }
            }
            TargetType::StaticLibrary => "a".to_string(),
            _ => String::new(),
        })
    }

    pub fn unversioned_output_name(&self) -> String {
        let suffix = self.file_suffix();
        if suffix.is_empty() {
            format!("{}{}", self.file_prefix(), self.name)
        } else {
            format!("{}{}.{}", self.file_prefix(), self.name, suffix)
        }
    }

    /// Versioned-library symlinks Meson creates, as (alias name, relative
    /// target name) pairs: libfoo.so.0 -> libfoo.so.0.9.2 and
    /// libfoo.so -> libfoo.so.0 on ELF, libfoo.dylib -> libfoo.0.dylib on
    /// macOS. Used for both the build directory and `meson install`.
    pub fn version_aliases(&self) -> Vec<(String, String)> {
        let mut aliases = Vec::new();
        let Some(soversion) = &self.soversion else {
            return aliases;
        };
        if !matches!(
            self.target_type,
            TargetType::SharedLibrary | TargetType::SharedModule
        ) {
            return aliases;
        }
        let suffix = self.file_suffix();
        if suffix != "so" && suffix != "dylib" {
            return aliases;
        }
        let basic = self.unversioned_output_name();
        if suffix == "so" {
            if let Some(ltversion) = &self.ltversion {
                if ltversion != soversion {
                    let soversion_name = format!(
                        "{}{}.{}.{}",
                        self.file_prefix(),
                        self.name,
                        suffix,
                        soversion
                    );
                    aliases.push((soversion_name.clone(), self.output_name.clone()));
                    aliases.push((basic, soversion_name));
                    return aliases;
                }
            }
        }
        aliases.push((basic, self.output_name.clone()));
        aliases
    }
}

#[derive(Debug, Clone, PartialEq)]
pub enum TargetType {
    Executable,
    SharedLibrary,
    StaticLibrary,
    SharedModule,
    BothLibraries,
    Jar,
}

#[derive(Debug, Clone)]
pub struct CustomTarget {
    pub name: String,
    pub id: String,
    pub command: Vec<String>,
    pub input: Vec<String>,
    pub output: Vec<String>,
    pub depends: Vec<Object>,
    pub depend_files: Vec<String>,
    pub depfile: Option<String>,
    pub capture: bool,
    pub feed: bool,
    pub install: bool,
    /// One for all outputs, or one for each. `false`, for an output that is
    /// not installed, is an empty string.
    pub install_dir: Vec<String>,
    pub install_mode: Option<Vec<String>>,
    /// None, one for all outputs, or one for each.
    pub install_tag: Vec<Option<String>>,
    pub build_by_default: bool,
    pub build_always_stale: bool,
    pub env: EnvChanges,
    pub subdir: String,
    pub subproject: String,
}

#[derive(Debug, Clone)]
pub struct PreprocessTarget {
    pub name: String,
    pub subdir: String,
    pub language: String,
    pub command: Vec<String>,
    pub inputs: Vec<String>,
    pub outputs: Vec<String>,
    pub include_dirs: Vec<String>,
    pub dependencies: Vec<Object>,
    pub compile_args: Vec<String>,
    pub depends: Vec<Object>,
}

#[derive(Debug, Clone)]
pub struct TestDef {
    pub name: String,
    /// The project's name, or the subproject's directory name.
    pub project: String,
    pub exe: Object,
    /// The test runs a program of the host machine, or gets one as argument.
    pub for_host: bool,
    pub command: Vec<String>,
    pub args: Vec<String>,
    pub env: EnvChanges,
    pub expected_fail: bool,
    pub expected_exitcode: Option<i64>,
    pub timeout: i64,
    pub workdir: Option<String>,
    pub protocol: Protocol,
    pub priority: i64,
    /// `project` or `project:suite`, never empty.
    pub suite: Vec<String>,
    /// The targets that the test runs, passes as arguments or lists.
    pub depends: Vec<Object>,
    pub is_parallel: bool,
    pub verbose: bool,
}

#[derive(Debug, Clone, PartialEq)]
pub struct InstallSource {
    /// Absolute.
    pub path: String,
    /// As the project wrote it, which `preserve_path` keeps.
    pub name: String,
}

impl InstallSource {
    /// A file that setup wrote.
    pub fn generated(path: &std::path::Path) -> Self {
        let path = path.to_string_lossy().into_owned();
        Self { name: path.clone(), path }
    }
}

#[derive(Debug, Clone, Default)]
pub struct InstallData {
    pub sources: Vec<InstallSource>,
    pub install_dir: String,
    pub install_mode: Option<Vec<String>>,
    pub install_tag: Option<String>,
    pub rename: Vec<String>,
    /// Of man pages.
    pub locale: Option<String>,
    pub preserve_path: bool,
    pub strip_directory: bool,
    pub exclude_files: Vec<String>,
    pub exclude_directories: Vec<String>,
    pub follow_symlinks: Option<bool>,
    pub subproject: String,
}

#[derive(Debug, Clone)]
pub struct EmptyDirData {
    pub path: String,
    pub install_mode: Option<Vec<String>>,
    pub install_tag: Option<String>,
    pub subproject: String,
}

#[derive(Debug, Clone)]
pub struct SymlinkData {
    pub name: String,
    pub target: String,
    pub install_dir: String,
    pub install_tag: Option<String>,
    pub subproject: String,
}

#[derive(Debug, Clone)]
pub struct ConfigureFile {
    pub input: Option<String>,
    pub output: String,
    pub configuration: Option<Object>,
    pub command: Vec<String>,
    pub format: String,
    pub output_format: String,
    pub encoding: String,
    pub install: bool,
    pub install_dir: Option<String>,
    pub install_mode: Option<Vec<String>>,
    pub install_tag: Option<String>,
    pub capture: bool,
    pub depfile: Option<String>,
    pub subdir: String,
    /// The written file, which is absolute.
    pub path: String,
    pub subproject: String,
}

#[derive(Debug, Clone)]
pub struct GeneratorDef {
    pub exe: Object,
    pub arguments: Vec<String>,
    pub output: Vec<String>,
    pub depfile: Option<String>,
    pub capture: bool,
}

#[derive(Debug, Clone)]
pub struct RunTarget {
    pub name: String,
    /// Empty for an alias of `depends`.
    pub command: Vec<String>,
    pub depends: Vec<Object>,
    pub env: EnvChanges,
    pub subdir: String,
    pub subproject: String,
}

impl RunTarget {
    /// The name to give to Ninja.
    pub fn ninja_name(&self) -> String {
        if self.subproject.is_empty() { self.name.clone() } else { format!("{}@@{}", self.subproject, self.name) }
    }
}

/// Simple glob matching for testcase error patterns.
/// Supports '*' as a wildcard that matches any sequence of characters.
fn glob_match(pattern: &str, text: &str) -> bool {
    let pattern = pattern.trim();
    let text = text.trim();
    let parts: Vec<&str> = pattern.split('*').collect();
    if parts.len() == 1 {
        // No wildcards - substring match (Meson behavior)
        return text.contains(pattern);
    }
    let mut pos = 0;
    for (i, part) in parts.iter().enumerate() {
        if part.is_empty() {
            continue;
        }
        if let Some(found) = text[pos..].find(part) {
            if i == 0 && found != 0 {
                // Pattern doesn't start with *, but text has a prefix
                return false;
            }
            pos += found + part.len();
        } else {
            return false;
        }
    }
    // If pattern doesn't end with *, text must end exactly
    !(!pattern.ends_with('*') && pos != text.len())
}

fn directory(root: &str, subdir: &str) -> String {
    if subdir.is_empty() { root.to_string() } else { format!("{root}/{subdir}") }
}

impl VM {
    /// The source directory of the project being run, which may be a subproject.
    pub fn project_source_dir(&self) -> String {
        directory(&self.source_root, &self.project_subdir)
    }

    pub fn project_build_dir(&self) -> String {
        directory(&self.build_root, &self.project_subdir)
    }

    pub fn new() -> Self {
        Self {
            stack: Vec::new(),
            variables: HashMap::new(),
            globals: HashMap::new(),
            builtins: HashMap::new(),
            method_registry: HashMap::new(),
            iter_stack: Vec::new(),
            arg_names: Vec::new(),
            testcase_stack: Vec::new(),
            source_root: String::new(),
            build_root: String::new(),
            current_subdir: String::new(),
            project_subdir: String::new(),
            subdir_handler: None,
            build_data: BuildData::default(),
            project: None,
            options: HashMap::new(),
            summary: Vec::new(),
            is_subproject: false,
            subproject_name: String::new(),
            top_subproject_dir: "subprojects".to_string(),
            caller_option_keys: HashSet::new(),
            native_properties: HashMap::new(),
            cmdline_option_keys: HashSet::new(),
            env_option_keys: HashSet::new(),
            previous_project_options: Default::default(),
            configured_project_options: Default::default(),
            fresh_project_options: HashMap::new(),
            yielded_project_options: HashSet::new(),
        }
    }

    /// Regenerate the build when `path` changes, as Meson's `add_build_def_file`
    /// does. Paths that name no source file, such as setup's own outputs, are
    /// left out.
    pub fn add_definition_file(&mut self, path: impl AsRef<Path>) {
        let path = path.as_ref();
        let Ok(resolved) = std::fs::canonicalize(path) else {
            return;
        };
        let in_build_dir = std::fs::canonicalize(&self.build_root)
            .is_ok_and(|build_root| resolved.starts_with(build_root));
        if in_build_dir || !resolved.is_file() || resolved.starts_with("/dev") {
            return;
        }
        let path = path.to_string_lossy().into_owned();
        if !self.build_data.definition_files.contains(&path) {
            self.build_data.definition_files.push(path);
        }
    }

    /// Regenerate when the program or a file argument of a command that setup
    /// ran in `dir` changes.
    pub fn add_command_definition_files(&mut self, command: &[String], dir: &Path) {
        if let Some((program, args)) = command.split_first() {
            if let Some(program) = crate::builtins::functions::resolve_program_path(self, program) {
                self.add_definition_file(program);
            }
            for arg in args {
                self.add_definition_file(dir.join(arg));
            }
        }
    }

    pub fn execute(&mut self, chunk: &Chunk) -> Result<Object, String> {
        let mut ip = 0;
        while ip < chunk.code.len() {
            match self.execute_step(chunk, ip) {
                Ok(StepResult::Next) => ip += 1,
                Ok(StepResult::Jump(target)) => ip = target,
                Ok(StepResult::Halt) => break,
                Err(e) => {
                    let mut current_error = e;
                    loop {
                        if let Some(ctx) = self.testcase_stack.last().cloned() {
                            if glob_match(&ctx.expected_error, &current_error) {
                                // Error matched expected pattern - testcase passes
                                self.testcase_stack.pop();
                                self.stack.truncate(ctx.saved_stack_len);
                                ip = ctx.end_ip;
                                break;
                            } else {
                                // Error caught but did not match - pop and create mismatch error
                                self.testcase_stack.pop();
                                self.stack.truncate(ctx.saved_stack_len);
                                ip = ctx.end_ip;
                                current_error = format!(
                                    "Expecting error '{}' but got '{}'",
                                    ctx.expected_error.trim(),
                                    current_error.trim()
                                );
                                // Continue loop to check outer testcase
                            }
                        } else {
                            return Err(current_error);
                        }
                    }
                    continue;
                }
            }
        }
        Ok(self.stack.pop().unwrap_or(Object::None))
    }

    fn execute_step(&mut self, chunk: &Chunk, ip: usize) -> Result<StepResult, String> {
        let op = &chunk.code[ip];
        match op {
            OpCode::Constant(idx) => {
                let val = match &chunk.constants[*idx] {
                    Constant::String(s) => Object::String(s.clone()),
                    Constant::Int(n) => Object::Int(*n),
                    Constant::Bool(b) => Object::Bool(*b),
                    Constant::None => Object::None,
                };
                self.stack.push(val);
            }
            OpCode::True => self.stack.push(Object::Bool(true)),
            OpCode::False => self.stack.push(Object::Bool(false)),
            OpCode::Pop => {
                self.stack.pop();
            }
            OpCode::LoadVar(name) => {
                if let Some(val) = self.variables.get(name) {
                    self.stack.push(val.clone());
                } else if let Some(val) = self.globals.get(name) {
                    self.stack.push(val.clone());
                } else {
                    return Err(format!("Undefined variable: '{}'", name));
                }
            }
            OpCode::StoreVar(name) => {
                let val = self.stack.pop().ok_or("Stack underflow on store")?;
                // Deep-copy mutable objects on assignment (Meson semantics)
                let val = match val {
                    Object::ConfigurationData(ref cd) => {
                        let new_values = cd.values.borrow().clone();
                        Object::ConfigurationData(ConfigData {
                            values: Rc::new(RefCell::new(new_values)),
                        })
                    }
                    Object::Environment(ref env) => {
                        let new_values = env.values.borrow().clone();
                        Object::Environment(EnvData {
                            values: Rc::new(RefCell::new(new_values)),
                        })
                    }
                    other => other,
                };
                self.variables.insert(name.clone(), val);
            }
            OpCode::PlusAssignVar(name) => {
                let rhs = self.stack.pop().ok_or("Stack underflow on +=")?;
                let lhs = self
                    .variables
                    .get(name)
                    .cloned()
                    .ok_or(format!("Undefined variable '{}' in +=", name))?;
                let result = self.add_values(&lhs, &rhs)?;
                self.variables.insert(name.clone(), result);
            }
            OpCode::MakeArray(n) => {
                let n = *n;
                let start = self.stack.len() - n;
                let elements: Vec<Object> = self.stack.drain(start..).collect();
                self.stack.push(Object::Array(elements));
            }
            OpCode::MakeDict(n) => {
                let n = *n;
                let start = self.stack.len() - n * 2;
                let pairs: Vec<Object> = self.stack.drain(start..).collect();
                let mut map = Vec::new();
                for chunk_pair in pairs.chunks(2) {
                    let key = match &chunk_pair[0] {
                        Object::String(s) => s.clone(),
                        other => {
                            return Err(format!("Dict key must be string, got {:?}", other));
                        }
                    };
                    map.push((key, chunk_pair[1].clone()));
                }
                self.stack.push(Object::Dict(map));
            }
            OpCode::Add => {
                let b = self.stack.pop().ok_or("Stack underflow")?;
                let a = self.stack.pop().ok_or("Stack underflow")?;
                let result = self.add_values(&a, &b)?;
                self.stack.push(result);
            }
            OpCode::Sub => {
                let b = self.stack.pop().ok_or("Stack underflow")?;
                let a = self.stack.pop().ok_or("Stack underflow")?;
                if matches!(a, Object::Disabler) || matches!(b, Object::Disabler) {
                    self.stack.push(Object::Disabler);
                } else {
                    match (&a, &b) {
                        (Object::Int(a), Object::Int(b)) => self.stack.push(Object::Int(a - b)),
                        _ => return Err(format!("Cannot subtract {:?} and {:?}", a, b)),
                    }
                }
            }
            OpCode::Mul => {
                let b = self.stack.pop().ok_or("Stack underflow")?;
                let a = self.stack.pop().ok_or("Stack underflow")?;
                if matches!(a, Object::Disabler) || matches!(b, Object::Disabler) {
                    self.stack.push(Object::Disabler);
                } else {
                    match (&a, &b) {
                        (Object::Int(a), Object::Int(b)) => self.stack.push(Object::Int(a * b)),
                        _ => return Err(format!("Cannot multiply {:?} and {:?}", a, b)),
                    }
                }
            }
            OpCode::Div => {
                let b = self.stack.pop().ok_or("Stack underflow")?;
                let a = self.stack.pop().ok_or("Stack underflow")?;
                if matches!(a, Object::Disabler) || matches!(b, Object::Disabler) {
                    self.stack.push(Object::Disabler);
                } else {
                    match (&a, &b) {
                        (Object::Int(a), Object::Int(b)) => {
                            if *b == 0 {
                                return Err("Division by zero".to_string());
                            }
                            self.stack.push(Object::Int(a / b));
                        }
                        (Object::String(a), Object::String(b)) => {
                            let result = if b.starts_with('/') {
                                b.clone()
                            } else if b.is_empty() {
                                format!("{}/", a)
                            } else {
                                format!("{}/{}", a, b)
                            };
                            self.stack.push(Object::String(result));
                        }
                        _ => return Err(format!("Cannot divide {:?} and {:?}", a, b)),
                    }
                }
            }
            OpCode::Mod => {
                let b = self.stack.pop().ok_or("Stack underflow")?;
                let a = self.stack.pop().ok_or("Stack underflow")?;
                if matches!(a, Object::Disabler) || matches!(b, Object::Disabler) {
                    self.stack.push(Object::Disabler);
                } else {
                    match (&a, &b) {
                        (Object::Int(a), Object::Int(b)) => {
                            if *b == 0 {
                                return Err("Modulo by zero".to_string());
                            }
                            self.stack.push(Object::Int(a % b));
                        }
                        _ => return Err(format!("Cannot modulo {:?} and {:?}", a, b)),
                    }
                }
            }
            OpCode::Eq => {
                let b = self.stack.pop().ok_or("Stack underflow")?;
                let a = self.stack.pop().ok_or("Stack underflow")?;
                if matches!(a, Object::Disabler) || matches!(b, Object::Disabler) {
                    self.stack.push(Object::Disabler);
                } else {
                    self.stack.push(Object::Bool(a == b));
                }
            }
            OpCode::Neq => {
                let b = self.stack.pop().ok_or("Stack underflow")?;
                let a = self.stack.pop().ok_or("Stack underflow")?;
                if matches!(a, Object::Disabler) || matches!(b, Object::Disabler) {
                    self.stack.push(Object::Disabler);
                } else {
                    self.stack.push(Object::Bool(a != b));
                }
            }
            OpCode::Lt => {
                let b = self.stack.pop().ok_or("Stack underflow")?;
                let a = self.stack.pop().ok_or("Stack underflow")?;
                if matches!(a, Object::Disabler) || matches!(b, Object::Disabler) {
                    self.stack.push(Object::Disabler);
                } else {
                    self.stack.push(Object::Bool(self.compare_lt(&a, &b)?));
                }
            }
            OpCode::Gt => {
                let b = self.stack.pop().ok_or("Stack underflow")?;
                let a = self.stack.pop().ok_or("Stack underflow")?;
                if matches!(a, Object::Disabler) || matches!(b, Object::Disabler) {
                    self.stack.push(Object::Disabler);
                } else {
                    self.stack.push(Object::Bool(self.compare_lt(&b, &a)?));
                }
            }
            OpCode::Le => {
                let b = self.stack.pop().ok_or("Stack underflow")?;
                let a = self.stack.pop().ok_or("Stack underflow")?;
                if matches!(a, Object::Disabler) || matches!(b, Object::Disabler) {
                    self.stack.push(Object::Disabler);
                } else {
                    let lt = self.compare_lt(&a, &b)?;
                    self.stack.push(Object::Bool(lt || a == b));
                }
            }
            OpCode::Ge => {
                let b = self.stack.pop().ok_or("Stack underflow")?;
                let a = self.stack.pop().ok_or("Stack underflow")?;
                if matches!(a, Object::Disabler) || matches!(b, Object::Disabler) {
                    self.stack.push(Object::Disabler);
                } else {
                    let lt = self.compare_lt(&b, &a)?;
                    self.stack.push(Object::Bool(lt || a == b));
                }
            }
            OpCode::And | OpCode::Or => {
                unreachable!("And/Or should be compiled as jumps");
            }
            OpCode::In => {
                let container = self.stack.pop().ok_or("Stack underflow")?;
                let item = self.stack.pop().ok_or("Stack underflow")?;
                if matches!(container, Object::Disabler) || matches!(item, Object::Disabler) {
                    self.stack.push(Object::Disabler);
                } else {
                    let result = self.contains(&container, &item)?;
                    self.stack.push(Object::Bool(result));
                }
            }
            OpCode::NotIn => {
                let container = self.stack.pop().ok_or("Stack underflow")?;
                let item = self.stack.pop().ok_or("Stack underflow")?;
                if matches!(container, Object::Disabler) || matches!(item, Object::Disabler) {
                    self.stack.push(Object::Disabler);
                } else {
                    let result = self.contains(&container, &item)?;
                    self.stack.push(Object::Bool(!result));
                }
            }
            OpCode::Not => {
                let val = self.stack.pop().ok_or("Stack underflow")?;
                if matches!(val, Object::Disabler) {
                    self.stack.push(Object::Disabler);
                } else {
                    match val {
                        Object::Bool(b) => self.stack.push(Object::Bool(!b)),
                        _ => return Err(format!("Cannot negate non-boolean: {:?}", val)),
                    }
                }
            }
            OpCode::Negate => {
                let val = self.stack.pop().ok_or("Stack underflow")?;
                match val {
                    Object::Int(n) => self.stack.push(Object::Int(-n)),
                    _ => return Err(format!("Cannot negate non-integer: {:?}", val)),
                }
            }
            OpCode::ArgName(name) => {
                self.arg_names.push(name.clone());
            }
            OpCode::Call(nargs) => {
                let nargs = *nargs;
                let names_start = self.arg_names.len() - nargs;
                let names: Vec<Option<String>> = self.arg_names.drain(names_start..).collect();
                let values_start = self.stack.len() - nargs;
                let values: Vec<Object> = self.stack.drain(values_start..).collect();
                let args = call_args(names, values)?;
                let func = self.stack.pop().ok_or("Stack underflow on call")?;
                // Check for disabler in arguments - propagate through most functions
                let has_disabler_arg = args.iter().any(|a| {
                    if matches!(a.value, Object::Disabler) {
                        return true;
                    }
                    if let Object::Array(ref items) = a.value {
                        return items.iter().any(|item| {
                            if matches!(item, Object::Disabler) {
                                return true;
                            }
                            if let Object::Array(inner) = item {
                                return inner.iter().any(|i| matches!(i, Object::Disabler));
                            }
                            false
                        });
                    }
                    false
                });
                if has_disabler_arg {
                    let should_propagate = match &func {
                        Object::BuiltinFunction(name) => !matches!(
                            name.as_str(),
                            "is_disabler"
                                | "set_variable"
                                | "get_variable"
                                | "is_variable"
                                | "message"
                                | "warning"
                                | "error"
                                | "summary"
                                | "subdir"
                                | "subdir_done"
                                | "unset_variable"
                        ),
                        _ => true,
                    };
                    if should_propagate {
                        self.stack.push(Object::Disabler);
                        return Ok(StepResult::Next);
                    }
                }
                let result = match func {
                    Object::BuiltinFunction(name) => {
                        if let Some(f) = self.builtins.get(&name) {
                            let f = *f;
                            f(self, &args)?
                        } else {
                            return Err(format!("Unknown function: '{}'", name));
                        }
                    }
                    _ => return Err(format!("Cannot call {:?}", func)),
                };
                if matches!(result, Object::Disabler) {
                    self.stack.push(Object::Disabler);
                } else {
                    self.stack.push(result);
                }
            }
            OpCode::MethodCall(method, nargs) => {
                let nargs = *nargs;
                let method = method.clone();
                let names_start = self.arg_names.len() - nargs;
                let names: Vec<Option<String>> = self.arg_names.drain(names_start..).collect();
                let values_start = self.stack.len() - nargs;
                let values: Vec<Object> = self.stack.drain(values_start..).collect();
                let args = call_args(names, values)?;
                let obj = self.stack.pop().ok_or("Stack underflow on method call")?;
                if matches!(obj, Object::Disabler) {
                    if method == "found" {
                        self.stack.push(Object::Bool(false));
                    } else {
                        self.stack.push(Object::Disabler);
                    }
                    return Ok(StepResult::Next);
                }
                // Both libraries together answer as the preferred one, but for the two methods that
                // choose one.
                let obj = match obj {
                    Object::BothLibraries(preferred, _) if method != "get_shared_lib" && method != "get_static_lib" => *preferred,
                    other => other,
                };
                let type_name = obj.type_name();
                // For modules, try the qualified method name first (e.g., "python.find_python")
                let key = if let Object::Module(ref module_name) = obj {
                    let qualified = format!("{}.{}", module_name, method);
                    (type_name.to_string(), qualified)
                } else {
                    (type_name.to_string(), method.clone())
                };
                if let Some(f) = self.method_registry.get(&key) {
                    let f = *f;
                    let result = f(self, &obj, &args)?;
                    self.stack.push(result);
                } else {
                    // For modules, also try unqualified method name as fallback
                    let fallback_key = (type_name.to_string(), method.clone());
                    if let Some(f) = self.method_registry.get(&fallback_key) {
                        let f = *f;
                        let result = f(self, &obj, &args)?;
                        self.stack.push(result);
                    } else {
                        let generic_key = ("*".to_string(), method.clone());
                        if let Some(f) = self.method_registry.get(&generic_key) {
                            let f = *f;
                            let result = f(self, &obj, &args)?;
                            self.stack.push(result);
                        } else {
                            return Err(format!("No method '{}' on type '{}'", method, type_name));
                        }
                    }
                }
            }
            OpCode::Index => {
                let index = self.stack.pop().ok_or("Stack underflow")?;
                let obj = self.stack.pop().ok_or("Stack underflow")?;
                if matches!(obj, Object::Disabler) || matches!(index, Object::Disabler) {
                    self.stack.push(Object::Disabler);
                } else {
                    let result = self.index_into(&obj, &index)?;
                    self.stack.push(result);
                }
            }
            OpCode::JumpIfDisablerPop(target) => {
                let target = *target;
                if matches!(self.stack.last(), Some(Object::Disabler)) {
                    self.stack.pop();
                    return Ok(StepResult::Jump(target));
                }
                // Not a disabler — fall through, let JumpIfFalse handle it
            }
            OpCode::Jump(target) => {
                return Ok(StepResult::Jump(*target));
            }
            OpCode::JumpIfFalse(target) => {
                let target = *target;
                let val = self.stack.last().ok_or("Stack underflow")?;
                if matches!(val, Object::Disabler) {
                    // Disabler always propagates — jump to skip right operand
                    return Ok(StepResult::Jump(target));
                }
                if !val.is_truthy() {
                    return Ok(StepResult::Jump(target));
                }
                // Peek-only: explicit Pop instructions handle cleanup
            }
            OpCode::JumpIfTrue(target) => {
                let target = *target;
                let val = self.stack.last().ok_or("Stack underflow")?;
                if matches!(val, Object::Disabler) {
                    // Disabler always propagates — jump to skip right operand
                    return Ok(StepResult::Jump(target));
                }
                if val.is_truthy() {
                    return Ok(StepResult::Jump(target));
                }
                // Peek-only: explicit Pop instructions handle cleanup
            }
            OpCode::IterSetup => {
                let obj = self.stack.pop().ok_or("Stack underflow")?;
                let iter = match obj {
                    Object::Array(arr) => IterState::Array(arr, 0),
                    Object::Dict(entries) => IterState::Dict(entries, 0),
                    Object::Range(start, end, step) => IterState::Range(start, end, step),
                    _ => return Err(format!("Cannot iterate over {:?}", obj)),
                };
                self.iter_stack.push(iter);
            }
            OpCode::IterNext(varnames, end_target) => {
                let end_target = *end_target;
                let varnames = varnames.clone();
                let iter = self.iter_stack.last_mut().ok_or("No iterator")?;
                match iter.advance() {
                    Some(values) => {
                        for (i, name) in varnames.iter().enumerate() {
                            if i < values.len() {
                                self.variables.insert(name.clone(), values[i].clone());
                            }
                        }
                    }
                    None => {
                        self.iter_stack.pop();
                        return Ok(StepResult::Jump(end_target));
                    }
                }
            }
            OpCode::Break => {
                unreachable!("Break should be compiled as Jump");
            }
            OpCode::Continue => {
                unreachable!("Continue should be compiled as Jump");
            }
            OpCode::FString(template) => {
                let result = self.interpolate_fstring(template)?;
                self.stack.push(Object::String(result));
            }
            OpCode::Nop => {}
            OpCode::TestcaseStart(end_ip) => {
                let end_ip = *end_ip;
                let expected = self.stack.pop().ok_or("Stack underflow on testcase")?;
                let expected_error = match expected {
                    Object::String(s) => s,
                    other => {
                        return Err(format!(
                            "testcase expect_error() requires a string argument, got {:?}",
                            other
                        ));
                    }
                };
                self.testcase_stack.push(TestcaseContext {
                    expected_error,
                    end_ip,
                    saved_stack_len: self.stack.len(),
                });
            }
            OpCode::TestcaseNoError => {
                let ctx = self
                    .testcase_stack
                    .pop()
                    .ok_or("TestcaseNoError without testcase context")?;
                return Err("Expecting an error but code block succeeded".to_string());
            }
            OpCode::Halt => return Ok(StepResult::Halt),
        }
        Ok(StepResult::Next)
    }

    fn add_values(&self, a: &Object, b: &Object) -> Result<Object, String> {
        // Disabler propagation
        if matches!(a, Object::Disabler) || matches!(b, Object::Disabler) {
            return Ok(Object::Disabler);
        }
        match (a, b) {
            (Object::Int(a), Object::Int(b)) => Ok(Object::Int(a + b)),
            (Object::String(a), Object::String(b)) => Ok(Object::String(format!("{}{}", a, b))),
            (Object::Array(a), Object::Array(b)) => {
                let mut result = a.clone();
                result.extend(b.iter().cloned());
                Ok(Object::Array(result))
            }
            (Object::Dict(a), Object::Dict(b)) => {
                let mut result = a.clone();
                for (k, v) in b {
                    if let Some(existing) = result.iter_mut().find(|(ek, _)| ek == k) {
                        existing.1 = v.clone();
                    } else {
                        result.push((k.clone(), v.clone()));
                    }
                }
                Ok(Object::Dict(result))
            }
            (Object::Array(a), other) => {
                let mut result = a.clone();
                result.push(other.clone());
                Ok(Object::Array(result))
            }
            _ => Err(format!("Cannot add {:?} and {:?}", a, b)),
        }
    }

    fn compare_lt(&self, a: &Object, b: &Object) -> Result<bool, String> {
        match (a, b) {
            (Object::Int(a), Object::Int(b)) => Ok(a < b),
            (Object::String(a), Object::String(b)) => Ok(a < b),
            _ => Err(format!("Cannot compare {:?} and {:?}", a, b)),
        }
    }

    fn contains(&self, container: &Object, item: &Object) -> Result<bool, String> {
        match container {
            Object::Array(arr) => Ok(arr.contains(item)),
            Object::Dict(entries) => {
                if let Object::String(key) = item {
                    Ok(entries.iter().any(|(k, _)| k == key))
                } else {
                    Err(format!("Dict key must be string, got {:?}", item))
                }
            }
            Object::String(s) => {
                if let Object::String(sub) = item {
                    Ok(s.contains(sub.as_str()))
                } else {
                    Err(format!("'in' on string requires string, got {:?}", item))
                }
            }
            _ => Err(format!("Cannot check 'in' on {:?}", container)),
        }
    }

    fn index_into(&self, obj: &Object, index: &Object) -> Result<Object, String> {
        match obj {
            Object::Array(arr) => {
                if let Object::Int(i) = index {
                    let idx = if *i < 0 {
                        (arr.len() as i64 + i) as usize
                    } else {
                        *i as usize
                    };
                    arr.get(idx).cloned().ok_or(format!(
                        "Array index {} out of bounds (len {})",
                        i,
                        arr.len()
                    ))
                } else {
                    Err(format!("Array index must be int, got {:?}", index))
                }
            }
            Object::Dict(entries) => {
                if let Object::String(key) = index {
                    entries
                        .iter()
                        .find(|(k, _)| k == key)
                        .map(|(_, v)| v.clone())
                        .ok_or(format!("Key '{}' not found in dict", key))
                } else {
                    Err(format!("Dict key must be string, got {:?}", index))
                }
            }
            Object::String(s) => {
                if let Object::Int(i) = index {
                    let idx = if *i < 0 {
                        (s.len() as i64 + i) as usize
                    } else {
                        *i as usize
                    };
                    s.chars()
                        .nth(idx)
                        .map(|c| Object::String(c.to_string()))
                        .ok_or(format!("String index {} out of bounds", i))
                } else {
                    Err(format!("String index must be int, got {:?}", index))
                }
            }
            Object::CustomTarget(ct_ref) => {
                if let Object::Int(i) = index {
                    let idx = if *i < 0 {
                        (ct_ref.outputs.len() as i64 + i) as usize
                    } else {
                        *i as usize
                    };
                    if idx < ct_ref.outputs.len() {
                        Ok(Object::CustomTargetIndex(ct_ref.clone(), idx))
                    } else {
                        Err(format!(
                            "Custom target '{}' index {} out of bounds (has {} outputs)",
                            ct_ref.name,
                            i,
                            ct_ref.outputs.len()
                        ))
                    }
                } else {
                    Err(format!("Custom target index must be int, got {:?}", index))
                }
            }
            Object::Range(start, end, step) => {
                if let Object::Int(i) = index {
                    let elements: Vec<i64> = {
                        let mut v = Vec::new();
                        let mut cur = *start;
                        while (*step > 0 && cur < *end) || (*step < 0 && cur > *end) {
                            v.push(cur);
                            cur += step;
                        }
                        v
                    };
                    let idx = if *i < 0 {
                        (elements.len() as i64 + i) as usize
                    } else {
                        *i as usize
                    };
                    elements.get(idx).map(|n| Object::Int(*n)).ok_or(format!(
                        "Range index {} out of bounds (len {})",
                        i,
                        elements.len()
                    ))
                } else {
                    Err(format!("Range index must be int, got {:?}", index))
                }
            }
            Object::Disabler => Ok(Object::Disabler),
            _ => Err(format!("Cannot index into {:?}", obj)),
        }
    }

    fn interpolate_fstring(&self, template: &str) -> Result<String, String> {
        let mut result = String::new();
        let chars: Vec<char> = template.chars().collect();
        let mut i = 0;
        // Phase 1: Single-pass replacement of @varname@ patterns.
        // @identifier@ takes priority over @@ at each position.
        while i < chars.len() {
            if chars[i] == '@' {
                // Try to match @identifier@ where identifier starts with letter/underscore
                let start = i + 1;
                if start < chars.len() && (chars[start].is_alphabetic() || chars[start] == '_') {
                    let mut j = start + 1;
                    while j < chars.len() && (chars[j].is_alphanumeric() || chars[j] == '_') {
                        j += 1;
                    }
                    if j < chars.len() && chars[j] == '@' {
                        let varname: String = chars[start..j].iter().collect();
                        let val = self
                            .variables
                            .get(&varname)
                            .or_else(|| self.globals.get(&varname))
                            .ok_or(format!("Undefined variable '{}' in f-string", varname))?;
                        if !val.is_printable_type() {
                            return Err(format!("f-string: {}", Object::NON_PRINTABLE_ERROR));
                        }
                        result.push_str(&val.to_display_string());
                        i = j + 1;
                        continue;
                    }
                }
                // Not a variable substitution, just output @
                result.push('@');
                i += 1;
            } else {
                result.push(chars[i]);
                i += 1;
            }
        }
        // Phase 2: Replace @@ with literal @
        let result = result.replace("@@", "@");
        Ok(result)
    }

    pub fn get_arg_str<'a>(args: &'a [CallArg], name: &str, pos: usize) -> Option<&'a str> {
        // Try keyword first
        for arg in args {
            if arg.name.as_deref() == Some(name) {
                if let Object::String(ref s) = arg.value {
                    return Some(s);
                }
            }
        }
        // Try positional
        let mut positional_idx = 0;
        for arg in args {
            if arg.name.is_none() {
                if positional_idx == pos {
                    if let Object::String(ref s) = arg.value {
                        return Some(s);
                    }
                }
                positional_idx += 1;
            }
        }
        None
    }

    pub fn get_arg_bool(args: &[CallArg], name: &str, default: bool) -> bool {
        for arg in args {
            if arg.name.as_deref() == Some(name) {
                if let Object::Bool(b) = arg.value {
                    return b;
                }
            }
        }
        default
    }

    pub fn get_arg_int(args: &[CallArg], name: &str, default: i64) -> i64 {
        for arg in args {
            if arg.name.as_deref() == Some(name) {
                if let Object::Int(n) = arg.value {
                    return n;
                }
            }
        }
        default
    }

    pub fn get_arg_value<'a>(args: &'a [CallArg], name: &str) -> Option<&'a Object> {
        for arg in args {
            if arg.name.as_deref() == Some(name) {
                return Some(&arg.value);
            }
        }
        None
    }

    pub fn get_positional_args(args: &[CallArg]) -> Vec<&Object> {
        args.iter()
            .filter(|a| a.name.is_none())
            .map(|a| &a.value)
            .collect()
    }

    pub fn get_arg_string_array(args: &[CallArg], name: &str) -> Vec<String> {
        for arg in args {
            if arg.name.as_deref() == Some(name) {
                match &arg.value {
                    Object::Array(_) => {
                        let mut strings = Vec::new();
                        flatten_strings(&arg.value, &mut strings);
                        return strings;
                    }
                    Object::String(s) => return vec![s.clone()],
                    _ => {}
                }
            }
        }
        Vec::new()
    }
}

impl Default for VM {
    fn default() -> Self {
        Self::new()
    }
}

fn flatten_strings(value: &Object, strings: &mut Vec<String>) {
    match value {
        Object::String(s) => strings.push(s.clone()),
        Object::Array(items) => {
            for item in items {
                flatten_strings(item, strings);
            }
        }
        _ => {}
    }
}

#[cfg(test)]
mod call_args_tests {
    use super::*;

    #[test]
    fn a_kwargs_dict_becomes_keyword_arguments() {
        let names = vec![None, Some("install".to_string()), Some("kwargs".to_string())];
        let values = vec![
            Object::String("drm".into()),
            Object::Bool(true),
            Object::Dict(vec![("version".into(), Object::String("2.4.134".into()))]),
        ];
        let args = call_args(names, values).unwrap();
        let named: Vec<(Option<&str>, String)> =
            args.iter().map(|a| (a.name.as_deref(), a.value.to_string_value())).collect();
        assert_eq!(
            named,
            vec![(None, "drm".to_string()), (Some("install"), "true".to_string()), (Some("version"), "2.4.134".to_string())]
        );
    }

    #[test]
    fn a_key_given_twice_is_refused() {
        let names = vec![Some("version".to_string()), Some("kwargs".to_string())];
        let values = vec![
            Object::String("1".into()),
            Object::Dict(vec![("version".into(), Object::String("2".into()))]),
        ];
        assert!(call_args(names, values).unwrap_err().contains("\"version\""));
    }
}
