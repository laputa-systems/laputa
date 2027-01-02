use crate::ast;
use crate::objects::{FeatureState, Object};
/// Options system: parsing meson_options.txt/meson.options, built-in options,
/// cross/native files, and version comparison.
use std::collections::HashMap;
use std::path::Path;

pub(crate) const BUILTIN_OPTION_KEYS: &[&str] = &[
    "prefix",
    "bindir",
    "datadir",
    "includedir",
    "infodir",
    "libdir",
    "licensedir",
    "libexecdir",
    "localedir",
    "localstatedir",
    "mandir",
    "sbindir",
    "sharedstatedir",
    "sysconfdir",
    "auto_features",
    "backend",
    "genvslite",
    "buildtype",
    "debug",
    "default_library",
    "default_both_libraries",
    "errorlogs",
    "install_umask",
    "layout",
    "namingscheme",
    "optimization",
    "prefer_static",
    "stdsplit",
    "strip",
    "unity",
    "unity_size",
    "warning_level",
    "werror",
    "wrap_mode",
    "force_fallback_for",
    "vsenv",
    "os2_emxomf",
    "pkgconfig.relocatable",
    "python.bytecompile",
    "python.install_env",
    "python.platlibdir",
    "python.purelibdir",
    "python.allow_limited_api",
    "python.build_config",
    "pkg_config_path",
    "build.pkg_config_path",
    "cmake_prefix_path",
    "build.cmake_prefix_path",
];

pub(crate) const WARNING_LEVEL_ALIAS: &str = "warnlevel";

pub fn builtin_option_key(flag: &str) -> Option<String> {
    let key = if flag == WARNING_LEVEL_ALIAS {
        "warning_level".to_string()
    } else {
        flag.replace('-', "_")
    };
    if BUILTIN_OPTION_KEYS.contains(&key.as_str()) {
        Some(key)
    } else {
        None
    }
}

pub(crate) fn builtin_option_kind(key: &str) -> &'static str {
    match key {
        "debug" | "errorlogs" | "prefer_static" | "stdsplit" | "strip" | "werror" | "vsenv"
        | "os2_emxomf" | "pkgconfig.relocatable" | "python.allow_limited_api" => "bool",
        "unity_size" | "python.bytecompile" => "integer",
        "force_fallback_for" | "pkg_config_path" | "build.pkg_config_path"
        | "cmake_prefix_path" | "build.cmake_prefix_path" => "array",
        _ => "string",
    }
}

pub fn builtin_option_is_boolean(key: &str) -> bool {
    builtin_option_kind(key) == "bool"
}

fn builtin_string_default(key: &str) -> Option<&'static str> {
    match key {
        "prefix" => Some("/usr/local"),
        "bindir" => Some("bin"),
        "libdir" => Some("lib"),
        "libexecdir" => Some("libexec"),
        "includedir" => Some("include"),
        "datadir" => Some("share"),
        "mandir" => Some("share/man"),
        "infodir" => Some("share/info"),
        "localedir" => Some("share/locale"),
        "sysconfdir" => Some("etc"),
        "localstatedir" => Some("var"),
        "sharedstatedir" => Some("com"),
        "sbindir" => Some("sbin"),
        "licensedir" => Some("share/licenses"),
        "install_umask" => Some("0022"),
        _ => None,
    }
}

fn prefix_dependent_default(prefix: &str, key: &str) -> Option<&'static str> {
    match (prefix.trim_end_matches('/'), key) {
        ("/usr", "sysconfdir") => Some("/etc"),
        ("/usr", "localstatedir") => Some("/var"),
        ("/usr", "sharedstatedir") => Some("/var/lib"),
        ("/usr/local", "localstatedir") => Some("/var/local"),
        ("/usr/local", "sharedstatedir") => Some("/var/local/lib"),
        _ => None,
    }
}

pub fn builtin_string(options: &HashMap<String, Object>, key: &str) -> String {
    match options.get(key) {
        Some(Object::String(value)) => value.clone(),
        Some(Object::Int(value)) => value.to_string(),
        _ => {
            let prefix = match options.get("prefix") {
                Some(Object::String(prefix)) => prefix.as_str(),
                _ => "/usr/local",
            };
            prefix_dependent_default(prefix, key)
                .or_else(|| builtin_string_default(key))
                .unwrap_or("")
                .to_string()
        }
    }
}

pub fn join_install_path(base: &str, child: &str) -> String {
    if child.is_empty() {
        return base.to_string();
    }
    if std::path::Path::new(child).is_absolute() || base.is_empty() || base == "." {
        return child.to_string();
    }
    format!("{}/{}", base.trim_end_matches('/'), child)
}

pub fn parse_builtin_option_value(key: &str, value: &str) -> Object {
    match builtin_option_kind(key) {
        "bool" => Object::Bool(value == "true" || value == "1"),
        "integer" => value
            .parse::<i64>()
            .map(Object::Int)
            .unwrap_or(Object::Int(0)),
        "array" => Object::Array(
            value
                .split(',')
                .map(|s| s.trim())
                .filter(|s| !s.is_empty())
                .map(|s| Object::String(s.to_string()))
                .collect(),
        ),
        _ => Object::String(value.to_string()),
    }
}

/// The value of an option on the command line or in `default_options:`
pub fn parse_named_option_value(key: &str, value: &str) -> Object {
    if is_language_args_option(key) {
        parse_language_args(value)
    } else if builtin_option_key(key).is_some() {
        parse_builtin_option_value(key, value)
    } else {
        parse_option_value(value)
    }
}

/// The value of an option in a machine file
pub fn parse_machine_option_value(key: &str, value: &str) -> Object {
    if is_language_args_option(key) { parse_language_args(value) } else { parse_option_value(value) }
}

/// Whether the option holds compiler or linker arguments, like `c_args` and `cpp_link_args`
fn is_language_args_option(key: &str) -> bool {
    let language = key.strip_suffix("_args").map(|name| name.strip_suffix("_link").unwrap_or(name));
    matches!(language, Some("c" | "cpp" | "objc" | "objcpp" | "rust"))
}

/// Compiler or linker arguments: an array as in `meson.build`, or words as on a command line.
fn parse_language_args(value: &str) -> Object {
    let args = parse_string_array(value).unwrap_or_else(|| split_shell_args(value));
    Object::Array(args.into_iter().map(Object::String).collect())
}

/// The strings of an array like `['-DA="x"', "-DB"]`, or None if the text is something else.
fn parse_string_array(text: &str) -> Option<Vec<String>> {
    let mut rest = text.trim().strip_prefix('[')?.trim_start();
    let mut items = Vec::new();
    while !rest.starts_with(']') {
        let quote = rest.chars().next().filter(|quote| matches!(quote, '\'' | '"'))?;
        let mut item = String::new();
        let mut chars = rest[1..].char_indices();
        let end = loop {
            match chars.next()? {
                (index, c) if c == quote => break index,
                (_, '\\') => match chars.next()?.1 {
                    c @ ('\\' | '\'' | '"') => item.push(c),
                    c => item.extend(['\\', c]),
                },
                (_, c) => item.push(c),
            }
        };
        items.push(item);
        rest = rest[1 + end + 1..].trim_start();
        match rest.strip_prefix(',') {
            Some(after) => rest = after.trim_start(),
            None if rest.starts_with(']') => {}
            None => return None,
        }
    }
    (rest == "]").then_some(items)
}

pub fn buildtype_dependents(buildtype: &str) -> Option<(&'static str, bool)> {
    match buildtype {
        "plain" => Some(("plain", false)),
        "debug" => Some(("0", true)),
        "debugoptimized" => Some(("2", true)),
        "release" => Some(("3", false)),
        "minsize" => Some(("s", true)),
        _ => None,
    }
}

pub fn effective_optimization(options: &HashMap<String, Object>) -> String {
    if let Some(Object::String(s)) = options.get("optimization") {
        return s.clone();
    }
    if let Some(Object::String(buildtype)) = options.get("buildtype") {
        if let Some((optimization, _)) = buildtype_dependents(buildtype) {
            return optimization.to_string();
        }
    }
    "0".to_string()
}

pub fn effective_debug(options: &HashMap<String, Object>) -> bool {
    if let Some(Object::Bool(debug)) = options.get("debug") {
        return *debug;
    }
    if let Some(Object::String(buildtype)) = options.get("buildtype") {
        if let Some((_, debug)) = buildtype_dependents(buildtype) {
            return debug;
        }
    }
    true
}

pub fn split_shell_args(value: &str) -> Vec<String> {
    let mut args = Vec::new();
    let mut current = String::new();
    let mut in_arg = false;
    let mut chars = value.chars();
    while let Some(c) = chars.next() {
        match c {
            '\'' => {
                in_arg = true;
                for q in chars.by_ref() {
                    if q == '\'' {
                        break;
                    }
                    current.push(q);
                }
            }
            '"' => {
                in_arg = true;
                while let Some(q) = chars.next() {
                    match q {
                        '"' => break,
                        '\\' => match chars.next() {
                            Some(e @ ('"' | '\\' | '$' | '`')) => current.push(e),
                            Some('\n') => {}
                            Some(e) => {
                                current.push('\\');
                                current.push(e);
                            }
                            None => current.push('\\'),
                        },
                        other => current.push(other),
                    }
                }
            }
            '\\' => {
                in_arg = true;
                match chars.next() {
                    Some('\n') => {}
                    Some(e) => current.push(e),
                    None => {}
                }
            }
            c if c.is_whitespace() => {
                if in_arg {
                    args.push(std::mem::take(&mut current));
                    in_arg = false;
                }
            }
            other => {
                in_arg = true;
                current.push(other);
            }
        }
    }
    if in_arg {
        args.push(current);
    }
    args
}

/// Compiler and linker options Meson seeds from CPPFLAGS, CFLAGS, CXXFLAGS,
/// OBJCFLAGS, OBJCXXFLAGS, and LDFLAGS for a native build.
pub fn env_flag_options(env: impl Fn(&str) -> Option<String>) -> Vec<(String, Vec<String>)> {
    const LANGUAGES: &[(&str, &str)] = &[
        ("c", "CFLAGS"),
        ("cpp", "CXXFLAGS"),
        ("objc", "OBJCFLAGS"),
        ("objcpp", "OBJCXXFLAGS"),
    ];
    let split = |name: &str| env(name).map(|value| split_shell_args(&value));
    let cppflags = split("CPPFLAGS");
    let ldflags = split("LDFLAGS");
    let mut options = Vec::new();
    for (lang, var) in LANGUAGES {
        let langflags = split(var);
        if cppflags.is_some() || langflags.is_some() {
            let mut args = cppflags.clone().unwrap_or_default();
            args.extend(langflags.unwrap_or_default());
            options.push((format!("{}_args", lang), args));
        }
        if let Some(ldflags) = &ldflags {
            options.push((format!("{}_link_args", lang), ldflags.clone()));
        }
    }
    options
}

/// Parse a value string into an Object
pub fn parse_option_value(value: &str) -> Object {
    match value {
        "true" => Object::Bool(true),
        "false" => Object::Bool(false),
        "enabled" => Object::Feature(FeatureState::Enabled),
        "disabled" => Object::Feature(FeatureState::Disabled),
        "auto" => Object::Feature(FeatureState::Auto),
        _ => {
            if let Ok(n) = value.parse::<i64>() {
                Object::Int(n)
            } else if value.starts_with('[') && value.ends_with(']') {
                let inner = &value[1..value.len() - 1];
                let items: Vec<Object> = inner
                    .split(',')
                    .map(|s| {
                        Object::String(s.trim().trim_matches('\'').trim_matches('"').to_string())
                    })
                    .collect();
                Object::Array(items)
            } else {
                Object::String(value.to_string())
            }
        }
    }
}

/// Evaluate an expression that Meson allows in an option file.
fn reduce(expr: &ast::Expression) -> Result<Object, String> {
    Ok(match expr {
        ast::Expression::StringLiteral(s, _)
        | ast::Expression::MultilineStringLiteral(s, _)
        | ast::Expression::FStringLiteral(s, _) => Object::String(s.clone()),
        ast::Expression::IntLiteral(n, _) => Object::Int(*n),
        ast::Expression::BoolLiteral(b, _) => Object::Bool(*b),
        ast::Expression::Array(items, _) => {
            Object::Array(items.iter().map(reduce).collect::<Result<_, _>>()?)
        }
        ast::Expression::Dict(entries, _) => Object::Dict(
            entries
                .iter()
                .map(|(key, value)| match key {
                    ast::Expression::StringLiteral(key, _) => Ok((key.clone(), reduce(value)?)),
                    _ => Err("Dictionary keys must be a string literal".to_string()),
                })
                .collect::<Result<_, _>>()?,
        ),
        ast::Expression::UnaryOp(ast::UnaryOp::Not, inner, _) => match reduce(inner)? {
            Object::Bool(b) => Object::Bool(!b),
            _ => return Err("Token after \"not\" is not a boolean".to_string()),
        },
        ast::Expression::UnaryOp(ast::UnaryOp::Negate, inner, _) => match reduce(inner)? {
            Object::Int(n) => Object::Int(-n),
            _ => return Err("Token after \"-\" is not a number".to_string()),
        },
        ast::Expression::BinaryOp(op, left, right, _) => match (op, reduce(left)?, reduce(right)?) {
            (ast::BinaryOp::Add, Object::String(a), Object::String(b)) => Object::String(a + &b),
            _ => return Err("Only string concatenation with the \"+\" operator is allowed".to_string()),
        },
        _ => return Err("Arguments may only be string, int, bool, or array of those.".to_string()),
    })
}

/// Option definition with metadata (including yield)
pub struct OptionDef {
    pub name: String,
    pub opt_type: String,
    pub constraints: OptionConstraints,
    pub default_value: Object,
    pub yield_to_parent: bool,
    pub deprecated: Option<DeprecatedInfo>,
}

/// Definition constraints needed when a configured project option is reused.
#[derive(Debug, Clone, Default)]
pub struct OptionConstraints {
    choices: Vec<String>,
    min: Option<i64>,
    max: Option<i64>,
}

impl OptionConstraints {
    fn accepts(&self, kind: &str, value: &Object) -> bool {
        match (kind, value) {
            ("string", Object::String(_)) | ("boolean", Object::Bool(_)) | ("feature", Object::Feature(_)) => true,
            ("combo", Object::String(s)) => self.choices.contains(s),
            ("integer", Object::Int(n)) => self.min.is_none_or(|min| *n >= min) && self.max.is_none_or(|max| *n <= max),
            ("array", Object::Array(items)) => items.iter().all(|item| matches!(item, Object::String(s) if self.choices.is_empty() || self.choices.contains(s))),
            _ => false,
        }
    }
}

/// A typed, successful configured value, with the constraints that admitted it.
#[derive(Debug, Clone)]
pub(crate) struct ConfiguredProjectOption {
    kind: String,
    constraints: OptionConstraints,
    value: Object,
}

/// Project namespaces are Meson's logical subproject names; the root is "".
/// This is private configuration state, not command-line text or introspection.
pub(crate) type ProjectOptionSnapshot = HashMap<String, HashMap<String, ConfiguredProjectOption>>;

impl ConfiguredProjectOption {
    pub(crate) fn capture(def: &OptionDef, value: &Object) -> Option<Self> {
        // Existing initial-setup admission is unchanged. An invalid effective
        // value is not certified as a reusable configured value.
        def.constraints.accepts(&def.opt_type, value).then(|| Self {
            kind: def.opt_type.clone(), constraints: def.constraints.clone(), value: value.clone(),
        })
    }

    /// Reconfiguration first evaluates a fresh override against the existing
    /// definition, then retains it only while the new definition admits it.
    pub(crate) fn retained(&self, def: &OptionDef, qualified: &str, fresh: Option<&str>) -> Result<Option<Object>, String> {
        if self.kind != def.opt_type {
            // Type transitions have distinct reference behavior. Do not
            // reinterpret a stored value as a different declared type.
            return Ok(None);
        }
        let value = if let Some(raw) = fresh {
            let parsed = match self.kind.as_str() {
                "string" | "combo" => Object::String(raw.to_string()),
                // The shared named parser handles scalar values. Strings and
                // combo choices remain literal, and project-array literals use
                // the existing option-file string-array parser below.
                "boolean" | "integer" | "feature" => parse_named_option_value(&def.name, raw),
                "array" => {
                    let items = if raw.starts_with('[') { string_array(raw)? }
                    else if raw.is_empty() { Vec::new() }
                    else { raw.split(',').map(|s| s.trim().to_string()).collect() };
                    Object::Array(items.into_iter().map(Object::String).collect())
                }
                _ => Object::None,
            };
            if !self.constraints.accepts(&self.kind, &parsed) {
                return Err(format!("Value {raw:?} is not valid for the configured option {:?}", def.name));
            }
            parsed
        } else {
            self.value.clone()
        };
        if def.constraints.accepts(&def.opt_type, &value) {
            Ok(Some(value))
        } else {
            eprintln!("WARNING: Old value(s) of {qualified} are no longer valid, resetting to default ({}).", def.default_value.to_display_string());
            Ok(Some(def.default_value.clone()))
        }
    }
}

pub(crate) fn project_option_key(key: &str) -> (&str, &str) {
    key.split_once(':').unwrap_or(("", key))
}

pub(crate) fn snapshot_contains(snapshot: &ProjectOptionSnapshot, key: &str) -> bool {
    let (project, name) = project_option_key(key);
    snapshot.get(project).is_some_and(|options| options.contains_key(name))
}

pub(crate) fn write_project_options(snapshot: &ProjectOptionSnapshot) -> deser_value::Value {
    let mut projects = deser_value::Map::new();
    // Stable ordering keeps comparable private receipts deterministic.
    let mut names: Vec<_> = snapshot.keys().collect();
    names.sort();
    for project in names {
        let mut values = deser_value::Map::new();
        let mut keys: Vec<_> = snapshot[project].keys().collect();
        keys.sort();
        for key in keys {
            let option = &snapshot[project][key];
            let value = match &option.value {
                Object::Bool(v) => deser_value::Value::from(*v),
                Object::Int(v) => deser_value::Value::from(*v),
                Object::String(s) => deser_value::Value::from(s.clone()),
                Object::Feature(v) => deser_value::Value::from(match v {
                    FeatureState::Auto => "auto", FeatureState::Enabled => "enabled", FeatureState::Disabled => "disabled",
                }),
                Object::Array(items) => deser_value::Value::from(items.iter().map(|item| match item {
                    Object::String(s) => s.clone(), _ => unreachable!("configured array options contain only strings"),
                }).collect::<Vec<_>>()),
                _ => unreachable!("configured project options have a validated type"),
            };
            let mut record = deser_value::Map::new();
            record.insert("type", option.kind.clone());
            record.insert("value", value);
            record.insert("choices", option.constraints.choices.clone());
            if let Some(min) = option.constraints.min { record.insert("min", min); }
            if let Some(max) = option.constraints.max { record.insert("max", max); }
            values.insert(key.clone(), deser_value::Value::from(record));
        }
        projects.insert(project.clone(), deser_value::Value::from(values));
    }
    deser_value::Value::from(projects)
}

pub(crate) fn read_project_options(value: &deser_value::Value) -> Result<ProjectOptionSnapshot, String> {
    let invalid = || "invalid configured project option snapshot".to_string();
    let mut projects = ProjectOptionSnapshot::new();
    for (project, values) in value.as_map().ok_or_else(invalid)?.iter() {
        let mut options = HashMap::new();
        for (name, record) in values.as_map().ok_or_else(invalid)?.iter() {
            let fields = record.as_map().ok_or_else(invalid)?;
            let kind = fields.get("type").and_then(|value| value.as_str()).ok_or_else(invalid)?.to_string();
            let raw = fields.get("value").ok_or_else(invalid)?;
            let value = match kind.as_str() {
                "string" | "combo" => Object::String(raw.as_str().ok_or_else(invalid)?.to_string()),
                "boolean" => Object::Bool(raw.as_bool().ok_or_else(invalid)?),
                "integer" => Object::Int(raw.as_i64().ok_or_else(invalid)?),
                "feature" => match raw.as_str() {
                    Some("auto") => Object::Feature(FeatureState::Auto), Some("enabled") => Object::Feature(FeatureState::Enabled),
                    Some("disabled") => Object::Feature(FeatureState::Disabled), _ => return Err(invalid()),
                },
                "array" => Object::Array(raw.as_seq().ok_or_else(invalid)?.iter().map(|item| item.as_str().map(|s| Object::String(s.to_string())).ok_or_else(invalid)).collect::<Result<_, _>>()?),
                _ => return Err(invalid()),
            };
            let constraints = OptionConstraints {
                choices: fields.get("choices").and_then(|value| value.as_seq()).ok_or_else(invalid)?.iter().map(|item| item.as_str().map(str::to_owned).ok_or_else(invalid)).collect::<Result<_, _>>()?,
                min: fields.get("min").map(|v| v.as_i64().ok_or_else(invalid)).transpose()?,
                max: fields.get("max").map(|v| v.as_i64().ok_or_else(invalid)).transpose()?,
            };
            if !constraints.accepts(&kind, &value) { return Err(invalid()); }
            options.insert(name.as_str().ok_or_else(invalid)?.to_string(), ConfiguredProjectOption { kind, constraints, value });
        }
        projects.insert(project.as_str().ok_or_else(invalid)?.to_string(), options);
    }
    Ok(projects)
}

/// Information about deprecated option
pub enum DeprecatedInfo {
    /// Option is fully deprecated (deprecated: true)
    Bool(bool),
    /// Renamed to another option
    Renamed(String),
    /// Value remapping
    ValueMap(std::collections::HashMap<String, String>),
    /// List of deprecated values (warning only, no remapping)
    DeprecatedValues(Vec<String>),
}

/// The option file of the project at `source_root`, if it has one.
pub fn option_file_path(source_root: &str) -> Result<Option<String>, String> {
    let current = format!("{source_root}/meson.options");
    let legacy = format!("{source_root}/meson_options.txt");
    match (Path::new(&current).exists(), Path::new(&legacy).exists()) {
        (true, true) => {
            let same = std::fs::canonicalize(&current).ok() == std::fs::canonicalize(&legacy).ok();
            if same {
                Ok(Some(current))
            } else {
                Err(format!("{current} and meson_options.txt both exist, but are not the same file."))
            }
        }
        (true, false) => Ok(Some(current)),
        (false, true) => Ok(Some(legacy)),
        (false, false) => Ok(None),
    }
}

/// Read an option file. An error starts with the file, line and column.
pub fn parse_option_file(path: &str) -> Result<Vec<OptionDef>, String> {
    let bytes = std::fs::read(path).map_err(|e| format!("{path}: {e}"))?;
    let source = String::from_utf8(bytes).map_err(|e| {
        let valid = &e.as_bytes()[..e.utf8_error().valid_up_to()];
        let line = valid.iter().filter(|&&byte| byte == b'\n').count() + 1;
        let start = valid.iter().rposition(|&byte| byte == b'\n').map_or(0, |newline| newline + 1);
        let column = String::from_utf8_lossy(&valid[start..]).chars().count() + 1;
        format!("{path}:{line}:{column}: Option file is not valid UTF-8")
    })?;
    parse_option_definitions(&source).map_err(|e| format!("{path}:{e}"))
}

fn parse_option_definitions(source: &str) -> Result<Vec<OptionDef>, String> {
    let tokens = crate::lexer::Lexer::new(source).tokenize()?;
    let program = crate::parser::Parser::new(tokens).parse()?;
    let mut definitions: Vec<OptionDef> = Vec::new();
    for statement in &program.statements {
        let loc = match statement {
            ast::Statement::Expression(expression) => expression.loc(),
            ast::Statement::Assignment(a) | ast::Statement::PlusAssignment(a) => &a.loc,
            ast::Statement::If(s) => &s.loc,
            ast::Statement::Foreach(s) => &s.loc,
            ast::Statement::Testcase(s) => &s.loc,
            ast::Statement::Break(loc) | ast::Statement::Continue(loc) => loc,
        };
        let definition = option_definition(statement).map_err(|e| format!("{}:{}: {e}", loc.line, loc.col))?;
        // Meson warns about a repeated option and keeps the last one.
        match definitions.iter_mut().find(|known| known.name == definition.name) {
            Some(known) => *known = definition,
            None => definitions.push(definition),
        }
    }
    Ok(definitions)
}

/// Check one statement as Meson's `OptionInterpreter` does.
fn option_definition(statement: &ast::Statement) -> Result<OptionDef, String> {
    let ast::Statement::Expression(ast::Expression::FunctionCall(function, args, _)) = statement else {
        return Err("Option file may only contain option definitions".to_string());
    };
    if !matches!(function.as_ref(), ast::Expression::Identifier(name, _) if name == "option") {
        return Err("Only calls to option() are allowed in option files.".to_string());
    }
    let mut positional = Vec::new();
    let mut keywords = Keywords(Vec::new());
    for arg in args {
        let value = reduce(&arg.value)?;
        match &arg.name {
            Some(name) => {
                keywords.0.retain(|(known, _)| known != name);
                keywords.0.push((name.clone(), value));
            }
            None if keywords.0.is_empty() => positional.push(value),
            None => return Err("All keyword arguments must be after positional arguments.".to_string()),
        }
    }
    let name = match positional.as_slice() {
        [Object::String(name)] => name.clone(),
        [_] => return Err("option() needs a string as its name".to_string()),
        _ => return Err(format!("option() takes exactly 1 argument, but got {}", positional.len())),
    };

    let opt_type = keywords.string("type")?.ok_or("option() is missing the keyword argument 'type'")?;
    if !matches!(opt_type.as_str(), "array" | "boolean" | "combo" | "feature" | "integer" | "string") {
        return Err(format!(
            "option() keyword argument 'type' must be one of array, boolean, combo, feature, integer, string, not {opt_type}"
        ));
    }
    keywords.string("description")?;
    let deprecated = match keywords.take("deprecated") {
        None => None,
        Some(Object::Bool(b)) => Some(DeprecatedInfo::Bool(b)),
        Some(Object::String(s)) => Some(DeprecatedInfo::Renamed(s)),
        Some(Object::Array(items)) => Some(DeprecatedInfo::DeprecatedValues(
            items.into_iter().map(|item| string_value("deprecated", item)).collect::<Result<_, _>>()?,
        )),
        Some(Object::Dict(entries)) => Some(DeprecatedInfo::ValueMap(
            entries
                .into_iter()
                .map(|(key, value)| Ok((key, string_value("deprecated", value)?)))
                .collect::<Result<_, String>>()?,
        )),
        Some(_) => return Err("option() keyword argument 'deprecated' has the wrong type".to_string()),
    };
    let yield_to_parent = match keywords.take("yield") {
        None => false,
        Some(Object::Bool(b)) => b,
        Some(_) => return Err("option() keyword argument 'yield' must be a boolean".to_string()),
    };
    if name.contains(|c: char| !c.is_ascii_alphanumeric() && c != '_' && c != '-') {
        return Err("Option names can only contain letters, numbers or dashes.".to_string());
    }
    if is_reserved_option_name(&name) {
        return Err(format!("Option name {name} is reserved."));
    }
    let mut constraints = OptionConstraints::default();
    let default_value = option_default(&name, &opt_type, &mut keywords, &mut constraints)?;
    if let Some((unknown, _)) = keywords.0.first() {
        return Err(format!("{opt_type} option got unknown keyword argument '{unknown}'"));
    }
    Ok(OptionDef { name, opt_type, constraints, default_value, yield_to_parent, deprecated })
}

/// The keyword arguments of one `option()` call that are still unchecked.
struct Keywords(Vec<(String, Object)>);

impl Keywords {
    fn take(&mut self, name: &str) -> Option<Object> {
        let index = self.0.iter().position(|(known, _)| known == name)?;
        Some(self.0.remove(index).1)
    }

    fn string(&mut self, name: &str) -> Result<Option<String>, String> {
        self.take(name).map(|value| string_value(name, value)).transpose()
    }

    fn strings(&mut self, name: &str) -> Result<Option<Vec<String>>, String> {
        match self.take(name) {
            None => Ok(None),
            Some(Object::Array(items)) => {
                items.into_iter().map(|item| string_value(name, item)).collect::<Result<_, _>>().map(Some)
            }
            Some(_) => Err(format!("keyword argument '{name}' must be an array of strings")),
        }
    }

    fn integer(&mut self, name: &str) -> Result<Option<i64>, String> {
        match self.take(name) {
            None => Ok(None),
            Some(Object::Int(n)) => Ok(Some(n)),
            Some(Object::Bool(b)) => Ok(Some(i64::from(b))),
            Some(_) => Err(format!("keyword argument '{name}' must be an integer")),
        }
    }
}

fn string_value(name: &str, value: Object) -> Result<String, String> {
    match value {
        Object::String(s) => Ok(s),
        _ => Err(format!("keyword argument '{name}' must be a string")),
    }
}

/// Take the arguments that belong to `opt_type` and return the default value.
fn option_default(name: &str, opt_type: &str, keywords: &mut Keywords, constraints: &mut OptionConstraints) -> Result<Object, String> {
    let one_of = |value: String, choices: &[String]| {
        if choices.contains(&value) {
            Ok(value)
        } else {
            Err(format!("Value '{value}' for option '{name}' is not one of the choices: {}", choices.join(", ")))
        }
    };
    match opt_type {
        "string" => Ok(Object::String(keywords.string("value")?.unwrap_or_default())),
        "boolean" => match keywords.take("value") {
            None => Ok(Object::Bool(true)),
            Some(Object::Bool(b)) => Ok(Object::Bool(b)),
            Some(Object::String(s)) if s == "true" || s == "false" => Ok(Object::Bool(s == "true")),
            Some(_) => Err("boolean options must have boolean values".to_string()),
        },
        "integer" => {
            // Meson's default is True, which it stores as 1.
            let value = match keywords.take("value") {
                None => 1,
                Some(Object::Int(n)) => n,
                Some(Object::Bool(b)) => i64::from(b),
                Some(Object::String(s)) => {
                    s.trim().parse().map_err(|_| format!("Value '{s}' for option '{name}' is not an integer"))?
                }
                Some(_) => return Err("integer options must have integer values".to_string()),
            };
            constraints.min = keywords.integer("min")?;
            if let Some(min) = constraints.min
                && value < min
            {
                return Err(format!("Value {value} for option '{name}' is less than minimum value {min}."));
            }
            constraints.max = keywords.integer("max")?;
            if let Some(max) = constraints.max
                && value > max
            {
                return Err(format!("Value {value} for option '{name}' is more than maximum value {max}."));
            }
            Ok(Object::Int(value))
        }
        "combo" => {
            let choices = keywords.strings("choices")?.filter(|choices| !choices.is_empty())
                .ok_or("combo option needs the keyword argument 'choices' with at least one string")?;
            let value = keywords.string("value")?.unwrap_or_else(|| choices[0].clone());
            constraints.choices = choices;
            one_of(value, &constraints.choices).map(Object::String)
        }
        "array" => {
            let choices = keywords.strings("choices")?.unwrap_or_default();
            constraints.choices = choices.clone();
            let value = match keywords.take("value") {
                None => choices.clone(),
                Some(Object::String(s)) => string_array(&s)?,
                Some(value) => {
                    keywords.0.push(("value".to_string(), value));
                    keywords.strings("value")?.unwrap_or_default()
                }
            };
            let value = if choices.is_empty() {
                value
            } else {
                value.into_iter().map(|item| one_of(item, &choices)).collect::<Result<_, _>>()?
            };
            Ok(Object::Array(value.into_iter().map(Object::String).collect()))
        }
        _ => match keywords.string("value")?.as_deref() {
            None | Some("auto") => Ok(Object::Feature(FeatureState::Auto)),
            Some("enabled") => Ok(Object::Feature(FeatureState::Enabled)),
            Some("disabled") => Ok(Object::Feature(FeatureState::Disabled)),
            Some(value) => Err(format!("feature option value must be one of auto, disabled, enabled, not {value}")),
        },
    }
}

/// The deprecated spelling of an array default as one string, "['a', 'b']".
fn string_array(value: &str) -> Result<Vec<String>, String> {
    if !value.starts_with('[') {
        return Err(format!("Value does not define an array: {value}"));
    }
    let invalid = || format!("Value is not an array of strings: {value}");
    let tokens = crate::lexer::Lexer::new(value).tokenize().map_err(|_| invalid())?;
    let program = crate::parser::Parser::new(tokens).parse().map_err(|_| invalid())?;
    let [ast::Statement::Expression(array @ ast::Expression::Array(..))] = program.statements.as_slice() else {
        return Err(invalid());
    };
    match reduce(array)? {
        Object::Array(items) => items.into_iter().map(|item| string_value("value", item)).collect(),
        _ => Err(invalid()),
    }
}

/// Names Meson keeps for itself: builtin options and the prefixes of
/// compiler, base and backend options.
fn is_reserved_option_name(name: &str) -> bool {
    let is_builtin = BUILTIN_OPTION_KEYS.contains(&name) && name != "namingscheme";
    is_builtin
        || name.split_once('_').is_some_and(|(prefix, _)| {
            matches!(
                prefix,
                "b" | "backend" | "c" | "cpp" | "cs" | "cuda" | "cython" | "d" | "fortran" | "java"
                    | "linearasm" | "masm" | "nasm" | "objc" | "objcpp" | "rust" | "swift" | "vala"
            )
        })
}

/// The C++ debug-STL compiler option accepts only boolean spellings.
pub(crate) fn cpp_debugstl_value(value: Option<&Object>) -> Result<bool, String> {
    match value {
        None => Ok(false),
        Some(Object::Bool(value)) => Ok(*value),
        Some(Object::String(value)) if value.eq_ignore_ascii_case("true") => Ok(true),
        Some(Object::String(value)) if value.eq_ignore_ascii_case("false") => Ok(false),
        Some(value) => Err(format!("cpp_debugstl value {} is not boolean (true or false)", value.to_display_string())),
    }
}

/// The supported GNU/Clang C++ option flags, in compiler-specific order.
/// Clang 18 and newer also select libc++'s debug hardening mode. Do not
/// enable the incompatible legacy libc++ debug ABI.
pub(crate) fn cpp_rtti_debugstl_args(compiler_id: &str, version: &str, rtti: bool, debugstl: bool) -> Vec<String> {
    let mut args = Vec::new();
    let stl: &[&str] = match (debugstl, compiler_id) {
        (true, "clang") if version_compare(version, ">=18") => &[
            "-D_GLIBCXX_DEBUG=1",
            "-U_LIBCPP_HARDENING_MODE",
            "-D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_DEBUG",
        ],
        (true, "gcc" | "clang") => &["-D_GLIBCXX_DEBUG=1"],
        _ => &[],
    };
    if compiler_id == "clang" {
        args.extend(stl.iter().map(|value| value.to_string()));
    }
    if !rtti {
        args.push("-fno-rtti".to_string());
    }
    if compiler_id != "clang" {
        args.extend(stl.iter().map(|value| value.to_string()));
    }
    args
}

/// Compare a version string against a constraint like ">=1.0", "<2.0", "==1.5"
pub fn version_compare(version: &str, constraint: &str) -> bool {
    let constraint = constraint.trim();
    if constraint.is_empty() {
        return true;
    }

    let (op, required) = if constraint.starts_with(">=") {
        (">=", &constraint[2..])
    } else if constraint.starts_with("<=") {
        ("<=", &constraint[2..])
    } else if constraint.starts_with("!=") {
        ("!=", &constraint[2..])
    } else if constraint.starts_with("==") {
        ("==", &constraint[2..])
    } else if constraint.starts_with('>') {
        (">", &constraint[1..])
    } else if constraint.starts_with('<') {
        ("<", &constraint[1..])
    } else {
        // No operator means >=
        (">=", constraint)
    };

    let required = required.trim();
    let cmp = compare_versions(version, required);

    match op {
        ">=" => cmp >= 0,
        "<=" => cmp <= 0,
        ">" => cmp > 0,
        "<" => cmp < 0,
        "==" => cmp == 0,
        "!=" => cmp != 0,
        _ => false,
    }
}

/// Compare two version strings. Returns -1, 0, or 1.
fn compare_versions(a: &str, b: &str) -> i32 {
    let a_parts: Vec<&str> = a.split('.').collect();
    let b_parts: Vec<&str> = b.split('.').collect();
    let max_len = a_parts.len().max(b_parts.len());

    for i in 0..max_len {
        let a_part = a_parts.get(i).unwrap_or(&"0");
        let b_part = b_parts.get(i).unwrap_or(&"0");

        let a_num = a_part.parse::<i64>().unwrap_or(0);
        let b_num = b_part.parse::<i64>().unwrap_or(0);

        if a_num < b_num {
            return -1;
        } else if a_num > b_num {
            return 1;
        }
    }
    0
}

/// Parse a cross/native file (INI-like format)
pub fn parse_machine_file(path: &str) -> HashMap<String, HashMap<String, String>> {
    let mut sections: HashMap<String, HashMap<String, String>> = HashMap::new();
    let content = match std::fs::read_to_string(path) {
        Ok(c) => c,
        Err(_) => return sections,
    };

    let mut current_section = String::new();

    for line in content.lines() {
        let line = line.trim();
        if line.is_empty() || line.starts_with('#') || line.starts_with(';') {
            continue;
        }
        if line.starts_with('[') && line.ends_with(']') {
            current_section = line[1..line.len() - 1].to_string();
            sections.entry(current_section.clone()).or_default();
        } else if let Some(eq_pos) = line.find('=') {
            let key = line[..eq_pos].trim().to_string();
            let value = line[eq_pos + 1..]
                .trim()
                .trim_matches('\'')
                .trim_matches('"')
                .to_string();
            sections
                .entry(current_section.clone())
                .or_default()
                .insert(key, value);
        }
    }

    sections
}


pub(crate) fn builtin_default(name: &str, values: &HashMap<String, Object>) -> Result<Object, String> {
    match name {
        "prefix" | "bindir" | "libdir" | "libexecdir" | "includedir" | "datadir" | "mandir"
        | "infodir" | "localedir" | "sysconfdir" | "localstatedir" | "sharedstatedir"
        | "sbindir" | "licensedir" => Ok(Object::String(builtin_string(
            values,
            name,
        ))),
        "buildtype" => Ok(Object::String("debug".to_string())),
        "debug" => Ok(Object::Bool(effective_debug(values))),
        "optimization" => Ok(Object::String(effective_optimization(
            values,
        ))),
        "warning_level" => Ok(Object::String("1".to_string())),
        "werror" => Ok(Object::Bool(false)),
        "default_library" => Ok(Object::String("shared".to_string())),
        "b_staticpic" => Ok(Object::Bool(true)),
        "b_pie" => Ok(Object::Bool(false)),
        "b_lto" => Ok(Object::Bool(false)),
        "b_pch" => Ok(Object::Bool(true)),
        "b_sanitize" => Ok(Object::String("none".to_string())),
        "b_coverage" => Ok(Object::Bool(false)),
        "b_pgo" => Ok(Object::String("off".to_string())),
        "b_ndebug" => Ok(Object::String("false".to_string())),
        "strip" => Ok(Object::Bool(false)),
        "unity" => Ok(Object::String("off".to_string())),
        "unity_size" => Ok(Object::Int(4)),
        "layout" => Ok(Object::String("mirror".to_string())),
        "wrap_mode" => Ok(Object::String("default".to_string())),
        "pkg_config_path" => Ok(Object::Array(Vec::new())),
        "cmake_prefix_path" => Ok(Object::Array(Vec::new())),
        "auto_features" => Ok(Object::Feature(FeatureState::Auto)),
        "backend" => Ok(Object::String("ninja".to_string())),
        "install_umask" => Ok(Object::String("0022".to_string())),
        "stdsplit" => Ok(Object::Bool(true)),
        "errorlogs" => Ok(Object::Bool(true)),
        "c_args" | "cpp_args" | "c_link_args" | "cpp_link_args" | "rust_args" | "objc_args"
        | "objcpp_args" => Ok(Object::Array(Vec::new())),
        "c_std" | "cpp_std" => Ok(Object::String("none".to_string())),
        "cpp_eh" => Ok(Object::String("default".to_string())),
        "cpp_rtti" => Ok(Object::Bool(true)),
        "prefer_static" => Ok(Object::Bool(false)),
        "b_lundef" => Ok(Object::Bool(true)),
        "b_asneeded" => Ok(Object::Bool(true)),
        "b_colorout" => Ok(Object::String("always".to_string())),
        _ => Err(format!("Tried to access unknown option '{}'", name)),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cpp_debugstl_is_a_strict_boolean_and_has_compiler_specific_order() {
        assert_eq!(cpp_debugstl_value(None), Ok(false));
        for value in ["true", "TRUE", "TrUe"] {
            assert_eq!(cpp_debugstl_value(Some(&Object::String(value.into()))), Ok(true));
        }
        for value in ["false", "FALSE", "FaLsE"] {
            assert_eq!(cpp_debugstl_value(Some(&Object::String(value.into()))), Ok(false));
        }
        for value in [Object::Int(1), Object::Int(0), Object::String("bogus".into())] {
            assert!(cpp_debugstl_value(Some(&value)).is_err());
        }
        assert_eq!(cpp_rtti_debugstl_args("gcc", "14.2.0", false, true), ["-fno-rtti", "-D_GLIBCXX_DEBUG=1"]);
        // Compiler-class policy checks; these are not Clang execution proof.
        assert_eq!(cpp_rtti_debugstl_args("clang", "17.0.0", false, true), ["-D_GLIBCXX_DEBUG=1", "-fno-rtti"]);
        assert_eq!(cpp_rtti_debugstl_args("clang", "18.1.0", false, true), [
            "-D_GLIBCXX_DEBUG=1", "-U_LIBCPP_HARDENING_MODE",
            "-D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_DEBUG", "-fno-rtti",
        ]);
        assert_eq!(cpp_rtti_debugstl_args("clang", "18.1.0", false, false), ["-fno-rtti"]);
        assert!(cpp_rtti_debugstl_args("msvc", "19.0", true, true).is_empty());
    }

    #[test]
    fn split_shell_args_follows_posix_quoting() {
        assert_eq!(
            split_shell_args(r#"-O2  -DA="b c" '-DD=$e' -DF=g\ h"#),
            vec!["-O2", "-DA=b c", "-DD=$e", "-DF=g h"]
        );
        assert_eq!(split_shell_args("  "), Vec::<String>::new());
        assert_eq!(split_shell_args("''"), vec![""]);
    }

    #[test]
    fn language_args_are_words_or_an_array() {
        let args = |value: &str| match parse_named_option_value("c_link_args", value) {
            Object::Array(items) => items.iter().map(Object::to_string_value).collect::<Vec<_>>(),
            other => panic!("not an array: {other:?}"),
        };
        assert_eq!(args("-DX=1 -DY='a b'"), ["-DX=1", "-DY=a b"]);
        assert_eq!(args(r#"['-DF=f(1,2)', "-DG='x'", '-DH=\'y\'',]"#), ["-DF=f(1,2)", "-DG='x'", "-DH='y'"]);
        assert_eq!(args("-DX=1,-DY"), ["-DX=1,-DY"]);
        assert!(args("").is_empty());
        assert!(args("[]").is_empty());
        assert!(matches!(parse_named_option_value("other_args", "a b"), Object::String(_)));
    }

    #[test]
    fn builtin_directory_defaults_follow_the_prefix() {
        let options = |prefix: &str| {
            let mut options = HashMap::new();
            options.insert("prefix".to_string(), Object::String(prefix.to_string()));
            options
        };
        assert_eq!(builtin_string(&options("/usr"), "sysconfdir"), "/etc");
        assert_eq!(builtin_string(&options("/usr"), "localstatedir"), "/var");
        assert_eq!(builtin_string(&options("/usr"), "sharedstatedir"), "/var/lib");
        assert_eq!(
            builtin_string(&options("/usr/local"), "localstatedir"),
            "/var/local"
        );
        assert_eq!(
            builtin_string(&options("/usr/local"), "sharedstatedir"),
            "/var/local/lib"
        );
        assert_eq!(builtin_string(&options("/usr/local"), "sysconfdir"), "etc");
        assert_eq!(builtin_string(&options("/opt/x"), "sysconfdir"), "etc");
    }

    #[test]
    fn env_flag_options_prepends_cppflags_and_shares_ldflags() {
        let env = |name: &str| match name {
            "CPPFLAGS" => Some("-DX".to_string()),
            "CFLAGS" => Some("-O2 -ffile-prefix-map=/w=.".to_string()),
            "LDFLAGS" => Some("-Wl,-z,now".to_string()),
            _ => None,
        };
        let options: HashMap<_, _> = env_flag_options(env).into_iter().collect();
        assert_eq!(options["c_args"], vec!["-DX", "-O2", "-ffile-prefix-map=/w=."]);
        assert_eq!(options["cpp_args"], vec!["-DX"]);
        assert_eq!(options["c_link_args"], vec!["-Wl,-z,now"]);
        assert_eq!(options["objcpp_link_args"], vec!["-Wl,-z,now"]);
        assert!(env_flag_options(|_| None).is_empty());
    }
}
