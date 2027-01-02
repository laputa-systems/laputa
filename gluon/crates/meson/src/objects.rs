use std::cell::RefCell;
/// Object types for the Meson interpreter.
/// These represent values that can appear on the VM stack.
use std::collections::HashMap;
use std::rc::Rc;

#[derive(Debug, Clone)]
pub enum Object {
    None,
    Bool(bool),
    Int(i64),
    String(String),
    Array(Vec<Object>),
    Dict(Vec<(String, Object)>),
    /// A built-in function reference
    BuiltinFunction(String),
    /// Disabler object — propagates through all operations
    Disabler,
    /// Feature option (auto, enabled, disabled)
    Feature(FeatureState),
    /// Build target reference
    BuildTarget(BuildTargetRef),
    ExtractedObjects(ExtractedObjects),
    /// Custom target reference
    CustomTarget(CustomTargetRef),
    /// Dependency object
    Dependency(DependencyData),
    /// External program found via find_program()
    ExternalProgram(ExternalProgramData),
    /// Compiler object
    Compiler(CompilerData),
    /// Configuration data object
    ConfigurationData(ConfigData),
    /// Environment object
    Environment(EnvData),
    /// Include directories
    IncludeDirs(IncludeDirsData),
    /// Generator object
    Generator(GeneratorData),
    /// Run result from run_command()
    RunResult(RunResultData),
    /// Machine info (build_machine, host_machine, target_machine)
    MachineInfo(MachineInfoData),
    /// Subproject object
    Subproject(SubprojectData),
    /// Meson object (meson.version(), etc.)
    MesonObject,
    /// Range object for range()
    Range(i64, i64, i64), // start, end, step
    /// Structured sources
    StructuredSources(Vec<(String, Vec<String>)>),
    /// File object from files()
    File(FileData),
    /// Module object (returned by import())
    Module(String),
    /// The result of both_libraries(): the library that is used unless one is asked for, then the
    /// other.
    BothLibraries(Box<Object>, Box<Object>),
    /// Generated list from generator.process()
    GeneratedList(GeneratedListData),
    /// Custom target index (one output of a multi-output custom target)
    CustomTargetIndex(CustomTargetRef, usize),
    /// Source set object from sourceset module
    SourceSet(SourceSetData),
    /// Result of source_set.apply()
    SourceSetResult(SourceSetResultData),
}

/// Objects compiled for a target and optionally its supplied extracted objects.
///
/// The producer reference identifies the target whose compilation settings and
/// object paths are reused. Recursive extraction includes its `objects` inputs
/// and, for static libraries, objects absorbed through `link_whole`.
#[derive(Debug, Clone)]
pub struct ExtractedObjects {
    /// The target that compiled these objects.
    pub target: BuildTargetRef,
    /// Whether to include objects supplied to or absorbed by the target.
    pub recursive: bool,
    /// The sources whose objects these are, as the target lists them, or None for all.
    pub sources: Option<Vec<String>>,
}

impl PartialEq for Object {
    fn eq(&self, other: &Self) -> bool {
        match (self, other) {
            (Object::None, Object::None) => true,
            (Object::Bool(a), Object::Bool(b)) => a == b,
            (Object::Int(a), Object::Int(b)) => a == b,
            (Object::String(a), Object::String(b)) => a == b,
            (Object::Array(a), Object::Array(b)) => a == b,
            (Object::Dict(a), Object::Dict(b)) => a == b,
            (Object::Disabler, Object::Disabler) => true,
            (Object::Feature(a), Object::Feature(b)) => a == b,
            (Object::BuildTarget(a), Object::BuildTarget(b)) => a.id == b.id,
            (Object::CustomTarget(a), Object::CustomTarget(b)) => a.id == b.id,
            (Object::ExternalProgram(a), Object::ExternalProgram(b)) => {
                a.name == b.name && a.path == b.path
            }
            (Object::Dependency(a), Object::Dependency(b)) => {
                a.name == b.name && a.found == b.found
            }
            (Object::File(a), Object::File(b)) => a.path == b.path,
            _ => false,
        }
    }
}

impl Object {
    pub fn type_name(&self) -> &str {
        match self {
            Object::None => "void",
            Object::Bool(_) => "bool",
            Object::Int(_) => "int",
            Object::String(_) => "str",
            Object::Array(_) => "list",
            Object::Dict(_) => "dict",
            Object::BuiltinFunction(_) => "function",
            Object::Disabler => "disabler",
            Object::Feature(_) => "feature",
            Object::BuildTarget(_) => "build_tgt",
            Object::ExtractedObjects(_) => "extracted_objects",
            Object::CustomTarget(_) => "custom_tgt",
            Object::Dependency(_) => "dep",
            Object::ExternalProgram(_) => "external_program",
            Object::Compiler(_) => "compiler",
            Object::ConfigurationData(_) => "cfg_data",
            Object::Environment(_) => "env",
            Object::IncludeDirs(_) => "inc",
            Object::Generator(_) => "generator",
            Object::RunResult(_) => "runresult",
            Object::MachineInfo(_) => "build_machine",
            Object::Subproject(_) => "subproject",
            Object::MesonObject => "meson",
            Object::Range(_, _, _) => "range",
            Object::StructuredSources(_) => "structured_src",
            Object::File(_) => "file",
            Object::Module(_) => "module",
            Object::BothLibraries(_, _) => "both_libs",
            Object::GeneratedList(_) => "generated_list",
            Object::CustomTargetIndex(_, _) => "custom_idx",
            Object::SourceSet(_) => "source_set",
            Object::SourceSetResult(_) => "source_set_result",
        }
    }

    /// The library of `kind`, such as "static_library", if this is a library of that kind or both.
    pub fn library(&self, kind: &str) -> Option<&BuildTargetRef> {
        match self {
            Object::BuildTarget(target) => (target.target_type == kind).then_some(target),
            Object::BothLibraries(preferred, other) => preferred.library(kind).or_else(|| other.library(kind)),
            _ => None,
        }
    }

    pub fn is_truthy(&self) -> bool {
        match self {
            Object::None => false,
            Object::Bool(b) => *b,
            Object::Int(n) => *n != 0,
            Object::String(s) => !s.is_empty(),
            Object::Array(a) => !a.is_empty(),
            Object::Dict(d) => !d.is_empty(),
            Object::Disabler => false,
            Object::Feature(f) => *f == FeatureState::Enabled,
            _ => true,
        }
    }

    pub const NON_PRINTABLE_ERROR: &'static str =
        "Value other than strings, integers, bools, options, dictionaries and lists thereof.";

    /// Check if this value is a "printable" type for message()/f-strings.
    /// Allowed: strings, integers, bools, options (Feature), dicts of printable, lists of printable.
    pub fn is_printable_type(&self) -> bool {
        match self {
            Object::String(_)
            | Object::Int(_)
            | Object::Bool(_)
            | Object::Feature(_)
            | Object::None => true,
            Object::Array(arr) => arr.iter().all(|v| v.is_printable_type()),
            Object::Dict(d) => d.iter().all(|(_, v)| v.is_printable_type()),
            _ => false,
        }
    }

    pub fn to_display_string(&self) -> String {
        match self {
            Object::None => String::new(),
            Object::Bool(b) => b.to_string(),
            Object::Int(n) => n.to_string(),
            Object::String(s) => s.clone(),
            Object::Array(a) => {
                let items: Vec<String> = a
                    .iter()
                    .map(|v| match v {
                        Object::String(s) => format!("'{}'", s),
                        other => other.to_display_string(),
                    })
                    .collect();
                format!("[{}]", items.join(", "))
            }
            Object::Dict(d) => {
                let items: Vec<String> = d
                    .iter()
                    .map(|(k, v)| format!("'{}': {}", k, v.to_display_string()))
                    .collect();
                format!("{{{}}}", items.join(", "))
            }
            Object::Disabler => "<disabler>".to_string(),
            Object::Feature(f) => format!("{:?}", f).to_lowercase(),
            Object::BuildTarget(t) => format!("<build target '{}'>", t.name),
            Object::CustomTarget(t) => format!("<custom target '{}'>", t.name),
            Object::Dependency(d) => format!("<dependency '{}'>", d.name),
            Object::ExternalProgram(p) => format!("<program '{}'>", p.name),
            Object::Compiler(c) => format!("<compiler '{}'>", c.id),
            Object::File(f) => f.path.clone(),
            Object::Module(name) => format!("<module '{}'>", name),
            Object::SourceSet(_) => "<source set>".to_string(),
            Object::SourceSetResult(_) => "<source set result>".to_string(),
            _ => format!("<{}>", self.type_name()),
        }
    }

    pub fn to_string_value(&self) -> String {
        match self {
            Object::String(s) => s.clone(),
            other => other.to_display_string(),
        }
    }
}

#[derive(Debug, Clone, PartialEq)]
pub enum FeatureState {
    Auto,
    Enabled,
    Disabled,
}

#[derive(Debug, Clone)]
pub struct BuildTargetRef {
    pub name: String,
    pub id: String,
    pub target_type: String,
    pub subdir: String,
    pub outputs: Vec<String>,
}

#[derive(Debug, Clone)]
pub struct CustomTargetRef {
    pub name: String,
    pub id: String,
    pub outputs: Vec<String>,
    pub subdir: String,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub enum DependencyIncludeType {
    #[default]
    Preserve,
    System,
    NonSystem,
}

impl DependencyIncludeType {
    pub fn parse(value: &str) -> Option<Self> {
        match value {
            "preserve" => Some(Self::Preserve),
            "system" => Some(Self::System),
            "non-system" => Some(Self::NonSystem),
            _ => None,
        }
    }

    pub fn name(self) -> &'static str {
        match self {
            Self::Preserve => "preserve",
            Self::System => "system",
            Self::NonSystem => "non-system",
        }
    }
}

#[derive(Debug, Clone)]
pub struct DependencyData {
    pub name: String,
    pub found: bool,
    pub version: String,
    pub compile_args: Vec<String>,
    pub link_args: Vec<String>,
    pub link_with: Vec<Object>,
    pub link_whole: Vec<Object>,
    pub sources: Vec<String>,
    pub include_dirs: Vec<String>,
    /// System annotations by include_dirs position; absent means ordinary.
    pub include_dir_system: Option<Vec<bool>>,
    /// A dependency view's requested include classification (not the provider's flags).
    pub include_type: DependencyIncludeType,
    /// Original ordered pkg-config compiler arguments. The older split fields
    /// remain the metadata and ordinary-lookup representation.
    pub pkgconfig_compile_args: Option<Vec<String>>,
    /// Uninstalled pkg-config paths when they differ from compiler paths.
    pub pkgconfig_include_dirs: Option<Vec<String>>,
    pub dependencies: Vec<Object>,
    pub variables: HashMap<String, String>,
    pub version_reqs: Vec<String>,
    pub is_internal: bool,
    /// Origin kind: "" (pkgconfig), "library" (compiler.find_library),
    /// "internal", "system", etc. Used by type_name().
    pub kind: String,
    pub config_tool: Option<String>,
}

impl DependencyData {
    /// Only the declared dependency itself receives this override. Nested
    /// dependencies retain their own views; preserve restores original flags.
    pub fn declared_include_is_system(&self, index: usize) -> bool {
        match (self.is_internal, self.include_type) {
            (true, DependencyIncludeType::System) => true,
            (true, DependencyIncludeType::NonSystem) => false,
            _ => self.include_dir_system.as_ref().is_some_and(|flags| flags.get(index) == Some(&true)),
        }
    }

    /// A C-family consumer which explicitly requests a conversion needs the
    /// original provider order, not the legacy split of includes and other
    /// compiler arguments. Use joined flags so a directory cannot be separated
    /// from its option by the compiler-check argument grouping.
    pub fn converted_pkgconfig_args(&self) -> Option<Vec<String>> {
        let prefix = match self.include_type {
            DependencyIncludeType::Preserve => return None,
            DependencyIncludeType::System => "-isystem",
            DependencyIncludeType::NonSystem => "-I",
        };
        let raw = self.pkgconfig_compile_args.as_ref()?;
        let mut args = Vec::new();
        let mut words = raw.iter();
        while let Some(word) = words.next() {
            if matches!(word.as_str(), "-I" | "-isystem") {
                if let Some(path) = words.next() {
                    args.push(format!("{prefix}{path}"));
                } else {
                    args.push(word.clone());
                }
            } else if let Some(path) = word.strip_prefix("-isystem").or_else(|| word.strip_prefix("-I")) {
                if word == "-I-" {
                    args.push(word.clone());
                } else {
                    args.push(format!("{prefix}{path}"));
                }
            } else {
                args.push(word.clone());
            }
        }
        Some(args)
    }

    pub fn not_found(name: &str) -> Self {
        Self {
            name: name.to_string(),
            found: false,
            version: String::new(),
            compile_args: Vec::new(),
            link_args: Vec::new(),
            link_with: Vec::new(),
            link_whole: Vec::new(),
            sources: Vec::new(),
            include_dirs: Vec::new(),
            include_dir_system: None,
            include_type: DependencyIncludeType::Preserve,
            pkgconfig_compile_args: None,
            pkgconfig_include_dirs: None,
            dependencies: Vec::new(),
            variables: HashMap::new(),
            version_reqs: Vec::new(),
            is_internal: false,
            kind: String::new(),
            config_tool: None,
        }
    }
}

#[derive(Debug, Clone)]
pub struct ExternalProgramData {
    pub name: String,
    pub path: String,
    pub found: bool,
    pub version: Option<String>,
}

#[derive(Debug, Clone)]
pub struct CompilerData {
    pub id: String,
    pub language: String,
    pub version: String,
    pub cmd: Vec<String>,
    pub linker_id: String,
    pub full_version: String,
    pub defines: HashMap<String, String>,
    pub cpp_stdlib: Option<String>,
    /// CFLAGS and `c_args`, or those of another language
    pub external_args: Vec<String>,
    /// LDFLAGS and `c_link_args`, or those of another language
    pub external_link_args: Vec<String>,
}

#[derive(Debug, Clone)]
pub struct ConfigData {
    pub values: Rc<RefCell<HashMap<String, (Object, Option<String>)>>>,
}

impl ConfigData {
    pub fn new() -> Self {
        Self {
            values: Rc::new(RefCell::new(HashMap::new())),
        }
    }
}

impl Default for ConfigData {
    fn default() -> Self {
        Self::new()
    }
}

#[derive(Debug, Clone)]
pub struct EnvData {
    pub values: Rc<RefCell<Vec<(String, EnvOp)>>>,
}

#[derive(Debug, Clone, PartialEq)]
pub enum EnvOp {
    Set(String),
    Prepend(String, String), // value, separator
    Append(String, String),  // value, separator
    Unset,
}

impl EnvData {
    pub fn new() -> Self {
        Self {
            values: Rc::new(RefCell::new(Vec::new())),
        }
    }
}

impl Default for EnvData {
    fn default() -> Self {
        Self::new()
    }
}

#[derive(Debug, Clone)]
pub struct IncludeDirsData {
    pub dirs: Vec<String>,
    /// Producer-relative paths for private build directories only.
    pub pkgconfig_dirs: Option<Vec<String>>,
    pub is_system: bool,
}

#[derive(Debug, Clone)]
pub struct GeneratorData {
    pub exe: Box<Object>,
    pub arguments: Vec<String>,
    pub output: Vec<String>,
    pub depfile: Option<String>,
    pub capture: bool,
}

#[derive(Debug, Clone)]
pub struct GeneratedListData {
    pub generator: GeneratorData,
    pub sources: Vec<String>,
    pub extra_args: Vec<String>,
    pub preserve_path_from: Option<String>,
    pub depends: Vec<Object>,
    /// Output names, relative to `subdir` in the build directory.
    pub outputs: Vec<String>,
    /// Build subdirectory that holds the outputs: where `process()` was called.
    pub subdir: String,
}

#[derive(Debug, Clone)]
pub struct RunResultData {
    pub compiled: bool,
    pub returncode: i64,
    pub stdout: String,
    pub stderr: String,
}

#[derive(Debug, Clone)]
pub struct MachineInfoData {
    pub system: String,
    pub cpu_family: String,
    pub cpu: String,
    pub endian: String,
    pub kernel: String,
    pub subsystem: String,
}

impl MachineInfoData {
    pub fn detect() -> Self {
        let system = if cfg!(target_os = "macos") {
            "darwin"
        } else {
            "linux"
        };

        let cpu_family = if cfg!(target_arch = "aarch64") {
            "aarch64"
        } else {
            "x86_64"
        };

        let endian = "little";

        Self {
            system: system.to_string(),
            cpu_family: cpu_family.to_string(),
            cpu: cpu_family.to_string(),
            endian: endian.to_string(),
            kernel: system.to_string(),
            subsystem: String::new(),
        }
    }
}

#[derive(Debug, Clone)]
pub struct SubprojectData {
    pub name: String,
    pub version: String,
    pub found: bool,
    pub variables: HashMap<String, Object>,
}

#[derive(Debug, Clone)]
pub struct FileData {
    pub path: String,
    pub subdir: String,
    pub is_built: bool,
}

#[derive(Debug, Clone)]
pub struct SourceSetData {
    pub rules: Rc<RefCell<Vec<SourceSetRule>>>,
}

#[derive(Debug, Clone)]
pub struct SourceSetRule {
    pub when: Vec<Object>,
    pub if_true: Vec<Object>,
    pub if_false: Vec<Object>,
}

impl SourceSetData {
    pub fn new() -> Self {
        Self {
            rules: Rc::new(RefCell::new(Vec::new())),
        }
    }
}

impl Default for SourceSetData {
    fn default() -> Self {
        Self::new()
    }
}

#[derive(Debug, Clone)]
pub struct SourceSetResultData {
    pub sources: Vec<Object>,
    pub dependencies: Vec<Object>,
}
