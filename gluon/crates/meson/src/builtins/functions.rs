/// All built-in global functions available in meson.build.
use std::collections::{HashMap, HashSet};
use std::os::unix::ffi::OsStrExt;
use std::path::Path;
use std::process::Command;

use crate::command_templates::{file_name, file_stem, substitute};
use crate::mtest::plan::{EnvChanges, Protocol, TestSetup};
use crate::objects::*;
use crate::vm::*;

pub fn register(vm: &mut VM) {
    // Register function name -> Object::BuiltinFunction mapping in globals
    let funcs = [
        "project",
        "message",
        "warning",
        "error",
        "summary",
        "executable",
        "static_library",
        "shared_library",
        "library",
        "both_libraries",
        "shared_module",
        "dependency",
        "declare_dependency",
        "find_program",
        "custom_target",
        "run_target",
        "alias_target",
        "configure_file",
        "vcs_tag",
        "install_headers",
        "install_data",
        "install_subdir",
        "install_man",
        "install_emptydir",
        "install_symlink",
        "test",
        "benchmark",
        "subdir",
        "subproject",
        "environment",
        "generator",
        "run_command",
        "include_directories",
        "import",
        "files",
        "join_paths",
        "get_option",
        "configuration_data",
        "is_variable",
        "get_variable",
        "set_variable",
        "unset_variable",
        "assert",
        "range",
        "structured_sources",
        "add_project_arguments",
        "add_project_link_arguments",
        "add_global_arguments",
        "add_global_link_arguments",
        "add_languages",
        "add_test_setup",
        "disabler",
        "install_tag",
        "is_disabler",
        "build_target",
        "subdir_done",
        "add_project_dependencies",
    ];
    for name in funcs {
        vm.globals
            .insert(name.to_string(), Object::BuiltinFunction(name.to_string()));
    }
    // Register meson, build_machine, host_machine, target_machine globals
    vm.globals.insert("meson".to_string(), Object::MesonObject);
    let machine = MachineInfoData::detect();
    vm.globals.insert(
        "build_machine".to_string(),
        Object::MachineInfo(machine.clone()),
    );
    vm.globals.insert(
        "host_machine".to_string(),
        Object::MachineInfo(machine.clone()),
    );
    vm.globals
        .insert("target_machine".to_string(), Object::MachineInfo(machine));

    // Register the actual function implementations
    vm.builtins.insert("project".to_string(), builtin_project);
    vm.builtins.insert("message".to_string(), builtin_message);
    vm.builtins.insert("warning".to_string(), builtin_warning);
    vm.builtins.insert("error".to_string(), builtin_error);
    vm.builtins.insert("summary".to_string(), builtin_summary);
    vm.builtins
        .insert("executable".to_string(), builtin_executable);
    vm.builtins
        .insert("static_library".to_string(), builtin_static_library);
    vm.builtins
        .insert("shared_library".to_string(), builtin_shared_library);
    vm.builtins.insert("library".to_string(), builtin_library);
    vm.builtins
        .insert("both_libraries".to_string(), builtin_both_libraries);
    vm.builtins
        .insert("shared_module".to_string(), builtin_shared_module);
    vm.builtins
        .insert("dependency".to_string(), builtin_dependency);
    vm.builtins
        .insert("declare_dependency".to_string(), builtin_declare_dependency);
    vm.builtins
        .insert("find_program".to_string(), builtin_find_program);
    vm.builtins
        .insert("custom_target".to_string(), builtin_custom_target);
    vm.builtins
        .insert("run_target".to_string(), builtin_run_target);
    vm.builtins
        .insert("alias_target".to_string(), builtin_alias_target);
    vm.builtins
        .insert("configure_file".to_string(), builtin_configure_file);
    vm.builtins.insert("vcs_tag".to_string(), builtin_vcs_tag);
    vm.builtins
        .insert("install_headers".to_string(), builtin_install_headers);
    vm.builtins
        .insert("install_data".to_string(), builtin_install_data);
    vm.builtins
        .insert("install_subdir".to_string(), builtin_install_subdir);
    vm.builtins
        .insert("install_man".to_string(), builtin_install_man);
    vm.builtins
        .insert("install_emptydir".to_string(), builtin_install_emptydir);
    vm.builtins
        .insert("install_symlink".to_string(), builtin_install_symlink);
    vm.builtins.insert("test".to_string(), builtin_test);
    vm.builtins
        .insert("benchmark".to_string(), builtin_benchmark);
    vm.builtins.insert("subdir".to_string(), builtin_subdir);
    vm.builtins
        .insert("subproject".to_string(), builtin_subproject);
    vm.builtins
        .insert("environment".to_string(), builtin_environment);
    vm.builtins
        .insert("generator".to_string(), builtin_generator);
    vm.builtins
        .insert("run_command".to_string(), builtin_run_command);
    vm.builtins.insert(
        "include_directories".to_string(),
        builtin_include_directories,
    );
    vm.builtins.insert("import".to_string(), builtin_import);
    vm.builtins.insert("files".to_string(), builtin_files);
    vm.builtins
        .insert("join_paths".to_string(), builtin_join_paths);
    vm.builtins
        .insert("get_option".to_string(), builtin_get_option);
    vm.builtins
        .insert("configuration_data".to_string(), builtin_configuration_data);
    vm.builtins
        .insert("is_variable".to_string(), builtin_is_variable);
    vm.builtins
        .insert("get_variable".to_string(), builtin_get_variable);
    vm.builtins
        .insert("set_variable".to_string(), builtin_set_variable);
    vm.builtins
        .insert("unset_variable".to_string(), builtin_unset_variable);
    vm.builtins.insert("assert".to_string(), builtin_assert);
    vm.builtins.insert("range".to_string(), builtin_range);
    vm.builtins
        .insert("structured_sources".to_string(), builtin_structured_sources);
    vm.builtins.insert(
        "add_project_arguments".to_string(),
        builtin_add_project_arguments,
    );
    vm.builtins.insert(
        "add_project_link_arguments".to_string(),
        builtin_add_project_link_arguments,
    );
    vm.builtins.insert(
        "add_global_arguments".to_string(),
        builtin_add_global_arguments,
    );
    vm.builtins.insert(
        "add_global_link_arguments".to_string(),
        builtin_add_global_link_arguments,
    );
    vm.builtins
        .insert("add_languages".to_string(), builtin_add_languages);
    vm.builtins
        .insert("add_test_setup".to_string(), builtin_add_test_setup);
    vm.builtins.insert("disabler".to_string(), builtin_disabler);
    vm.builtins
        .insert("install_tag".to_string(), builtin_install_tag);
    vm.builtins
        .insert("is_disabler".to_string(), builtin_is_disabler);
    vm.builtins
        .insert("build_target".to_string(), builtin_build_target);
    vm.builtins
        .insert("subdir_done".to_string(), builtin_subdir_done);
    vm.builtins.insert(
        "add_project_dependencies".to_string(),
        builtin_add_project_dependencies,
    );
}

/// If `cmd` is a script with a shebang (e.g. `#!/usr/bin/env python3`),
/// resolve the interpreter explicitly so the script runs even in sandboxed
/// environments where /usr/bin/env may be missing or where the script lacks
/// the executable bit.
pub fn resolve_script_interp(cmd: String, mut args: Vec<String>) -> (String, Vec<String>) {
    use std::os::unix::fs::PermissionsExt;
    // Only consider regular files we can read
    let meta = match std::fs::metadata(&cmd) {
        Ok(m) => m,
        Err(_) => return (cmd, args),
    };
    let executable = meta.permissions().mode() & 0o111 != 0;
    let content = match std::fs::read_to_string(&cmd) {
        Ok(c) => c,
        Err(_) => return (cmd, args),
    };
    let first = match content.lines().next() {
        Some(l) => l,
        None => return (cmd, args),
    };
    let rest = match first.strip_prefix("#!") {
        Some(r) => r.trim(),
        None => return (cmd, args),
    };
    let mut parts: Vec<String> = rest.split_whitespace().map(|s| s.to_string()).collect();
    if parts.is_empty() {
        return (cmd, args);
    }
    let interp = parts.remove(0);
    let uses_env = interp.ends_with("/env");
    // If the script is executable AND the interpreter exists, kernel can handle it.
    let interp_exists = std::path::Path::new(&interp).exists();
    if executable && interp_exists && !uses_env {
        return (cmd, args);
    }
    if executable && !uses_env && interp_exists {
        return (cmd, args);
    }
    // Resolve interpreter
    let real_interp = if uses_env {
        if parts.is_empty() {
            return (cmd, args);
        }
        let prog = parts.remove(0);
        // Search PATH
        std::env::var("PATH")
            .ok()
            .and_then(|p| {
                p.split(':').find_map(|d| {
                    let cand = format!("{}/{}", d, prog);
                    if std::path::Path::new(&cand).exists() {
                        Some(cand)
                    } else {
                        None
                    }
                })
            })
            .unwrap_or(prog)
    } else if interp_exists {
        interp
    } else {
        // Fallback: try basename on PATH
        let base = interp.rsplit('/').next().unwrap_or(&interp).to_string();
        std::env::var("PATH")
            .ok()
            .and_then(|p| {
                p.split(':').find_map(|d| {
                    let cand = format!("{}/{}", d, base);
                    if std::path::Path::new(&cand).exists() {
                        Some(cand)
                    } else {
                        None
                    }
                })
            })
            .unwrap_or(interp)
    };
    let mut new_args: Vec<String> = parts;
    new_args.push(cmd);
    new_args.append(&mut args);
    (real_interp, new_args)
}

fn supports_cpp_debugstl(vm: &VM) -> bool {
    vm.build_data.compilers.get("cpp").is_some_and(|compiler| matches!(compiler.id.as_str(), "gcc" | "clang"))
}

fn normalize_cpp_debugstl(vm: &mut VM) -> Result<(), String> {
    if supports_cpp_debugstl(vm) && vm.options.contains_key("cpp_debugstl") {
        let enabled = crate::options::cpp_debugstl_value(vm.options.get("cpp_debugstl"))?;
        vm.options.insert("cpp_debugstl".to_string(), Object::Bool(enabled));
    }
    Ok(())
}

fn builtin_project(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    let positional = VM::get_positional_args(args);
    let name = positional
        .first()
        .and_then(|v| {
            if let Object::String(s) = v {
                Some(s.clone())
            } else {
                None
            }
        })
        .unwrap_or_default();

    let mut languages = Vec::new();
    for arg in positional.iter().skip(1) {
        if let Object::String(s) = arg {
            languages.push(s.clone());
        } else if let Object::Array(arr) = arg {
            for item in arr {
                if let Object::String(s) = item {
                    languages.push(s.clone());
                }
            }
        }
    }

    let version = {
        // First check for string value
        if let Some(s) = VM::get_arg_str(args, "version", usize::MAX) {
            s.to_string()
        } else if let Some(val) = VM::get_arg_value(args, "version") {
            // Handle files('VERSION') — version passed as a File array
            match val {
                Object::Array(arr) => {
                    if let Some(Object::File(f)) = arr.first() {
                        let file_path = if f.subdir.is_empty() {
                            format!("{}/{}", vm.source_root, f.path)
                        } else {
                            format!("{}/{}/{}", vm.source_root, f.subdir, f.path)
                        };
                        vm.add_definition_file(&file_path);
                        match std::fs::read_to_string(&file_path) {
                            Ok(s) => s.trim().to_string(),
                            Err(e) => {
                                return Err(format!(
                                    "Cannot read version file '{}': {}",
                                    file_path, e
                                ));
                            }
                        }
                    } else {
                        "undefined".to_string()
                    }
                }
                Object::File(f) => {
                    let file_path = if f.subdir.is_empty() {
                        format!("{}/{}", vm.source_root, f.path)
                    } else {
                        format!("{}/{}/{}", vm.source_root, f.subdir, f.path)
                    };
                    vm.add_definition_file(&file_path);
                    match std::fs::read_to_string(&file_path) {
                        Ok(s) => s.trim().to_string(),
                        Err(e) => {
                            return Err(format!("Cannot read version file '{}': {}", file_path, e));
                        }
                    }
                }
                _ => "undefined".to_string(),
            }
        } else {
            "undefined".to_string()
        }
    };
    let meson_version = VM::get_arg_str(args, "meson_version", usize::MAX)
        .unwrap_or("")
        .to_string();
    if !meson_version.is_empty()
        && !crate::options::version_compare(crate::VERSION, &meson_version)
    {
        return Err(format!(
            "Meson version is {} but project requires {}",
            crate::VERSION, meson_version
        ));
    }
    // Handle license as either a single string or an array of strings
    let license = {
        let mut result = VM::get_arg_string_array(args, "license");
        if result.is_empty() {
            // Check if license was passed as a single string instead of an array
            if let Some(s) = VM::get_arg_str(args, "license", usize::MAX) {
                result = vec![s.to_string()];
            }
        }
        result
    };
    let license_files = VM::get_arg_string_array(args, "license_files");
    let subproject_dir = VM::get_arg_str(args, "subproject_dir", usize::MAX)
        .unwrap_or("subprojects")
        .to_string();
    let default_options = {
        let mut result = VM::get_arg_string_array(args, "default_options");
        // Also support dict form: default_options: {'key': value, ...}
        if result.is_empty() {
            if let Some(Object::Dict(entries)) = VM::get_arg_value(args, "default_options") {
                for (k, v) in entries {
                    let val_str = match v {
                        Object::Bool(b) => b.to_string(),
                        Object::Int(n) => n.to_string(),
                        Object::String(s) => s.clone(),
                        Object::Feature(FeatureState::Enabled) => "enabled".to_string(),
                        Object::Feature(FeatureState::Disabled) => "disabled".to_string(),
                        Object::Feature(FeatureState::Auto) => "auto".to_string(),
                        other => other.to_display_string(),
                    };
                    result.push(format!("{}={}", k, val_str));
                }
            }
        }
        result
    };

    // Set top-level subproject dir if this is the main project
    if !vm.is_subproject {
        vm.top_subproject_dir = subproject_dir.clone();
    }

    vm.project = Some(ProjectInfo {
        name,
        version,
        license,
        license_files,
        meson_version,
        languages: languages.clone(),
        subproject_dir,
        default_options: default_options.clone(),
    });

    // Detect compilers for requested languages
    for lang in &languages {
        crate::compilers::detect_compiler(vm, lang);
    }

    // Load project options FIRST. They set defaults without overriding CLI values.
    let defs = load_project_options(vm)?;
    for def in &defs {
        vm.options.entry(def.name.clone()).or_insert_with(|| def.default_value.clone());
    }

    // Apply default_options AFTER loading option files.
    // Priority: CLI > caller subproject() default_options > project() default_options > option file defaults.
    // - For keys set on the command line or by the caller subproject(): use or_insert to preserve.
    // - For all other keys: use insert to override option file defaults and inherited parent values.
    let mut explicit_option_keys: std::collections::HashSet<String> = vm.cmdline_option_keys.clone();
    explicit_option_keys.extend(vm.caller_option_keys.iter().cloned());
    for opt_str in &default_options {
        if let Some(eq_pos) = opt_str.find('=') {
            let key = opt_str[..eq_pos].trim().to_string();
            let val = opt_str[eq_pos + 1..].trim();
            // Handle ':option' syntax (this project's own option)
            let key = if key.starts_with(':') {
                key[1..].to_string()
            } else if key.contains(':') {
                // Skip subproject options (key contains ':' but not at start)
                continue;
            } else {
                key
            };
            let obj = crate::options::parse_named_option_value(&key, val);
            explicit_option_keys.insert(key.clone());
            if vm.caller_option_keys.contains(&key) || vm.cmdline_option_keys.contains(&key) {
                // Command line and caller subproject() default_options take priority
                vm.options.entry(key).or_insert(obj);
            } else {
                // Override option file defaults and inherited parent values
                vm.env_option_keys.remove(&key);
                vm.options.insert(key, obj);
            }
        }
    }

    if !vm.is_subproject {
        crate::compilers::link_with_env_compile_args(vm);
        crate::compilers::update_external_args(vm);
    }

    // Validate the effective compiler option, after caller/CLI precedence.
    normalize_cpp_debugstl(vm)?;

    // Apply type coercion and deprecated option value remapping
    {
        // Pass 0: Coerce option values based on declared types from the options file
        for def in &defs {
            if let Some(val) = vm.options.get(&def.name).cloned() {
                let coerced = match def.opt_type.as_str() {
                    "array" => match &val {
                        Object::Array(_) => val,
                        Object::String(s) => {
                            if s.is_empty() {
                                Object::Array(Vec::new())
                            } else {
                                Object::Array(
                                    s.split(',')
                                        .map(|v| Object::String(v.trim().to_string()))
                                        .collect(),
                                )
                            }
                        }
                        _ => val,
                    },
                    "feature" => match &val {
                        Object::Feature(_) => val,
                        Object::String(s) => match s.as_str() {
                            "enabled" => Object::Feature(FeatureState::Enabled),
                            "disabled" => Object::Feature(FeatureState::Disabled),
                            "auto" => Object::Feature(FeatureState::Auto),
                            _ => val,
                        },
                        Object::Bool(b) => {
                            if *b {
                                Object::Feature(FeatureState::Enabled)
                            } else {
                                Object::Feature(FeatureState::Disabled)
                            }
                        }
                        _ => val,
                    },
                    "boolean" => match &val {
                        Object::Bool(_) => val,
                        Object::String(s) => match s.as_str() {
                            "true" => Object::Bool(true),
                            "false" => Object::Bool(false),
                            _ => val,
                        },
                        _ => val,
                    },
                    "combo" | "string" => match &val {
                        Object::String(_) => val,
                        Object::Feature(FeatureState::Enabled) => {
                            Object::String("enabled".to_string())
                        }
                        Object::Feature(FeatureState::Disabled) => {
                            Object::String("disabled".to_string())
                        }
                        Object::Feature(FeatureState::Auto) => Object::String("auto".to_string()),
                        Object::Bool(b) => Object::String(b.to_string()),
                        Object::Int(n) => Object::String(n.to_string()),
                        _ => val,
                    },
                    "integer" => match &val {
                        Object::Int(_) => val,
                        Object::String(s) => s.parse::<i64>().map(Object::Int).unwrap_or(val),
                        _ => val,
                    },
                    _ => val,
                };
                vm.options.insert(def.name.clone(), coerced);
            }
        }

        // Pass 1: Handle Renamed options (forward explicit values to new option names)
        for def in &defs {
            if let Some(crate::options::DeprecatedInfo::Renamed(new_name)) = &def.deprecated {
                if let Some(val) = vm.options.get(&def.name).cloned() {
                    if explicit_option_keys.contains(&def.name) || !vm.options.contains_key(new_name) {
                        vm.options.insert(new_name.clone(), val);
                    }
                }
            }
        }

        // Pass 2: Handle ValueMap options (remap values)
        for def in &defs {
            if let Some(crate::options::DeprecatedInfo::ValueMap(map)) = &def.deprecated {
                if let Some(val) = vm.options.get(&def.name).cloned() {
                    match &val {
                        Object::Array(arr) => {
                            // For arrays, remap individual elements
                            let new_arr: Vec<Object> = arr
                                .iter()
                                .map(|item| {
                                    if let Object::String(s) = item {
                                        if let Some(replacement) = map.get(s) {
                                            Object::String(replacement.clone())
                                        } else {
                                            item.clone()
                                        }
                                    } else {
                                        item.clone()
                                    }
                                })
                                .collect();
                            vm.options.insert(def.name.clone(), Object::Array(new_arr));
                        }
                        _ => {
                            let val_str = match &val {
                                Object::String(s) => s.clone(),
                                Object::Bool(b) => b.to_string(),
                                Object::Int(n) => n.to_string(),
                                Object::Feature(FeatureState::Enabled) => "enabled".to_string(),
                                Object::Feature(FeatureState::Disabled) => "disabled".to_string(),
                                Object::Feature(FeatureState::Auto) => "auto".to_string(),
                                other => other.to_display_string(),
                            };
                            if let Some(replacement) = map.get(&val_str) {
                                let new_val = crate::options::parse_option_value(replacement);
                                vm.options.insert(def.name.clone(), new_val);
                            }
                        }
                    }
                }
            }
        }
    }

    // Reuse only validated same-type project options from the prior successful
    // configuration. A value yielded from a parent follows that parent instead.
    let project = &vm.subproject_name;
    let mut configured = HashMap::new();
    for def in &defs {
        if vm.yielded_project_options.contains(&def.name) { continue; }
        let key = format!("{project}:{}", def.name);
        let fresh = vm.fresh_project_options.get(&key).map(String::as_str);
        if let Some(previous) = vm.previous_project_options.get(project).and_then(|options| options.get(&def.name))
            && let Some(retained) = previous.retained(def, &key, fresh)?
        {
            vm.options.insert(def.name.clone(), retained);
        }
        if let Some(value) = vm.options.get(&def.name)
            && let Some(option) = crate::options::ConfiguredProjectOption::capture(def, value)
        {
            configured.insert(def.name.clone(), option);
        }
    }
    vm.configured_project_options.insert(project.clone(), configured);

    // Record language standards for the backend -std flags.
    if let Some(Object::String(s)) = vm.options.get("c_std").cloned() {
        vm.build_data.c_std = s;
    }
    if let Some(Object::String(s)) = vm.options.get("cpp_std").cloned() {
        vm.build_data.cpp_std = s;
    }

    Ok(Object::None)
}

fn builtin_message(_vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    let positional = VM::get_positional_args(args);
    for arg in &positional {
        if !arg.is_printable_type() {
            return Err(format!("message(): {}", Object::NON_PRINTABLE_ERROR));
        }
    }
    let parts: Vec<String> = positional.iter().map(|v| v.to_display_string()).collect();
    eprintln!("Message: {}", parts.join(" "));
    Ok(Object::None)
}

fn builtin_warning(_vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    let parts: Vec<String> = VM::get_positional_args(args)
        .iter()
        .map(|v| v.to_display_string())
        .collect();
    eprintln!("WARNING: {}", parts.join(" "));
    Ok(Object::None)
}

fn builtin_error(_vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    let parts: Vec<String> = VM::get_positional_args(args)
        .iter()
        .map(|v| v.to_display_string())
        .collect();
    Err(format!("ERROR: {}", parts.join(" ")))
}

fn builtin_summary(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    let positional = VM::get_positional_args(args);
    let section = VM::get_arg_str(args, "section", usize::MAX)
        .unwrap_or("")
        .to_string();

    match positional.first() {
        Some(Object::Dict(entries)) => {
            let items: Vec<(String, String)> = entries
                .iter()
                .map(|(k, v)| (k.clone(), v.to_display_string()))
                .collect();
            vm.summary.push((section, items));
        }
        Some(Object::String(key)) => {
            let value = positional
                .get(1)
                .map(|v| v.to_display_string())
                .unwrap_or_default();
            vm.summary.push((section, vec![(key.clone(), value)]));
        }
        _ => {}
    }
    Ok(Object::None)
}

fn build_target_common(
    vm: &mut VM,
    args: &[CallArg],
    target_type: TargetType,
    shared_library_only: bool,
) -> Result<Object, String> {
    // Disabler propagation: if any argument is a Disabler, return Disabler
    for arg in args {
        if matches!(arg.value, Object::Disabler) {
            return Ok(Object::Disabler);
        }
        if let Object::Array(ref items) = arg.value {
            for item in items {
                if matches!(item, Object::Disabler) {
                    return Ok(Object::Disabler);
                }
            }
        }
    }

    let positional = VM::get_positional_args(args);
    let name = positional
        .first()
        .and_then(|v| {
            if let Object::String(s) = v {
                Some(s.clone())
            } else {
                None
            }
        })
        .ok_or("Target name must be a string")?;

    let mut sources = Vec::new();
    for arg in positional.iter().skip(1) {
        collect_sources(vm, arg, &mut sources)?;
    }
    // Also collect from 'sources' kwarg
    if let Some(value) = VM::get_arg_value(args, "sources") {
        collect_sources(vm, value, &mut sources)?;
    }

    let mut dependencies = Vec::new();
    if let Some(value) = VM::get_arg_value(args, "dependencies") {
        let mut flattened = Vec::new();
        flatten_objects(&value, &mut flattened);
        for dep in &flattened {
            append_dependency_tree(dep, &mut dependencies);
        }
    }

    let mut link_with = Vec::new();
    if let Some(value) = VM::get_arg_value(args, "link_with") {
        flatten_objects(&value, &mut link_with);
    }

    let mut link_whole = Vec::new();
    if let Some(value) = VM::get_arg_value(args, "link_whole") {
        flatten_objects(&value, &mut link_whole);
    }

    // The target and its dependencies can name the same file in two ways.
    let resolved = |source: &str| match source.starts_with('<') {
        true => source.to_string(),
        false => target_output_path(&vm.source_root, &vm.current_subdir, source),
    };
    let mut known: HashSet<String> = sources.iter().map(|source| resolved(source)).collect();
    for dep in &dependencies {
        if let Object::Dependency(d) = dep {
            for source in &d.sources {
                if known.insert(resolved(source)) {
                    sources.push(source.clone());
                }
            }
            for target in &d.link_with {
                link_with.push(target.clone());
            }
            for target in &d.link_whole {
                link_whole.push(target.clone());
            }
        }
    }

    let install = VM::get_arg_bool(args, "install", false);
    let install_dir = VM::get_arg_str(args, "install_dir", usize::MAX).map(String::from);
    let install_mode = get_install_mode(args, install)?;
    let install_tag = install_tag(args);
    let install_rpath = VM::get_arg_str(args, "install_rpath", usize::MAX)
        .unwrap_or("")
        .to_string();
    let build_rpath = VM::get_arg_str(args, "build_rpath", usize::MAX)
        .unwrap_or("")
        .to_string();
    let TargetIncludeDirs { include_dirs, pkgconfig_include_dirs, include_dir_system } =
        target_include_dirs(vm, VM::get_arg_value(args, "include_directories"))?;
    let include_dirs: Vec<String> = include_dirs
        .into_iter()
        .map(|dir| normalize_subdir_path(&dir))
        .collect();

    let mut c_args = VM::get_arg_string_array(args, "c_args");
    let mut cpp_args = VM::get_arg_string_array(args, "cpp_args");
    let mut objc_args = VM::get_arg_string_array(args, "objc_args");
    let mut objcpp_args = VM::get_arg_string_array(args, "objcpp_args");
    let rust_args = VM::get_arg_string_array(args, "rust_args");
    let link_args = VM::get_arg_string_array(args, "link_args");
    let link_depends = {
        let mut depends = Vec::new();
        if let Some(value) = VM::get_arg_value(args, "link_depends") {
            let mut items = Vec::new();
            flatten_objects(&value, &mut items);
            for item in items {
                match item {
                    Object::File(f) => {
                        let base = if f.is_built {
                            &vm.build_root
                        } else {
                            &vm.source_root
                        };
                        let path = if f.subdir.is_empty() {
                            format!("{}/{}", base, f.path)
                        } else {
                            format!("{}/{}/{}", base, f.subdir, f.path)
                        };
                        depends.push(path);
                    }
                    Object::String(s) => {
                        if s.starts_with('/') {
                            depends.push(s);
                        } else {
                            depends.push(format!(
                                "{}/{}/{}",
                                vm.source_root, vm.current_subdir, s
                            ));
                        }
                    }
                    _ => {}
                }
            }
        }
        depends
    };
    let mut override_options = VM::get_arg_string_array(args, "override_options");
    let has_cpp_sources = sources.iter().any(|source| crate::backend::source_compiles_as_cpp(source));
    if has_cpp_sources && supports_cpp_debugstl(vm) {
        let override_value = override_options.iter().rev()
            .find_map(|option| option.strip_prefix("cpp_debugstl="))
            .map(|value| Object::String(value.to_string()));
        let dictionary_value = match VM::get_arg_value(args, "override_options") {
            Some(Object::Dict(values)) => values.iter().rev().find_map(|(key, value)| (key == "cpp_debugstl").then_some(value)),
            _ => None,
        };
        let debugstl = crate::options::cpp_debugstl_value(
            dictionary_value.or(override_value.as_ref()).or_else(|| vm.options.get("cpp_debugstl")),
        )?;
        // Retain only the effective value of this one option, so a subproject's
        // own setting is not later replaced by the root project's global map.
        // All other target options keep their original ordering.
        override_options.retain(|option| !option.starts_with("cpp_debugstl="));
        override_options.push(format!("cpp_debugstl={debugstl}"));
    }
    let per_kind = match target_type {
        TargetType::StaticLibrary => "static",
        TargetType::SharedLibrary | TargetType::SharedModule => "shared",
        _ => "",
    };
    if !per_kind.is_empty() {
        c_args.extend(VM::get_arg_string_array(args, &format!("c_{}_args", per_kind)));
        cpp_args.extend(VM::get_arg_string_array(
            args,
            &format!("cpp_{}_args", per_kind),
        ));
        objc_args.extend(VM::get_arg_string_array(
            args,
            &format!("objc_{}_args", per_kind),
        ));
        objcpp_args.extend(VM::get_arg_string_array(
            args,
            &format!("objcpp_{}_args", per_kind),
        ));
    }
    let gnu_symbol_visibility = VM::get_arg_str(args, "gnu_symbol_visibility", usize::MAX)
        .unwrap_or("")
        .to_string();
    let native = VM::get_arg_bool(args, "native", false);
    let build_by_default = VM::get_arg_bool(args, "build_by_default", true);
    let win_subsystem = VM::get_arg_str(args, "win_subsystem", usize::MAX)
        .unwrap_or("console")
        .to_string();
    let name_prefix = VM::get_arg_str(args, "name_prefix", usize::MAX).map(String::from);
    let name_suffix = VM::get_arg_str(args, "name_suffix", usize::MAX).map(String::from);
    let rust_crate_type = VM::get_arg_str(args, "rust_crate_type", usize::MAX).map(String::from);
    let implicit_include_directories = VM::get_arg_bool(args, "implicit_include_directories", true);

    let (ltversion, soversion, darwin_versions) = if matches!(
        target_type,
        TargetType::SharedLibrary | TargetType::SharedModule
    ) {
        let ltversion = VM::get_arg_str(args, "version", usize::MAX).map(String::from);
        let soversion = match VM::get_arg_value(args, "soversion") {
            Some(Object::String(value)) => Some(value.clone()),
            Some(Object::Int(value)) => Some(value.to_string()),
            _ => None,
        }
        .or_else(|| {
            ltversion
                .as_ref()
                .map(|version| version.split('.').next().unwrap_or(version).to_string())
        });
        let darwin_versions = parse_darwin_versions(VM::get_arg_value(args, "darwin_versions"))
            .or_else(|| soversion.as_ref().map(|value| (value.clone(), value.clone())));
        (ltversion, soversion, darwin_versions)
    } else {
        (None, None, None)
    };

    let pic = VM::get_arg_value(args, "pic").and_then(|v| {
        if let Object::Bool(b) = v {
            Some(*b)
        } else {
            None
        }
    });
    let pie = VM::get_arg_value(args, "pie").and_then(|v| {
        if let Object::Bool(b) = v {
            Some(*b)
        } else {
            None
        }
    });

    let type_str = match target_type {
        TargetType::Executable => "executable",
        TargetType::SharedLibrary => "shared_library",
        TargetType::StaticLibrary => "static_library",
        TargetType::SharedModule => "shared_module",
        TargetType::BothLibraries => "both_libraries",
        TargetType::Jar => "jar",
    };

    // One directory can have a program and both kinds of library with one name.
    // A module counts as a shared library, as in Meson.
    let kind = if type_str == "shared_module" { "shared_library" } else { type_str };
    // Its own suffix is part of a target's identity, as in Meson.
    let suffix = name_suffix.as_ref().map(|suffix| format!(".{suffix}")).unwrap_or_default();
    let id = format!("{name}{suffix}@{}@{kind}", vm.current_subdir);
    if vm.build_data.targets.iter().any(|target| target.id == id) {
        return Err(already_exists(&name));
    }
    let subdir = vm.current_subdir.clone();

    // Compute output name
    let output_name = compute_output_name(
        &name,
        &target_type,
        name_prefix.as_deref(),
        name_suffix.as_deref(),
        ltversion.as_deref(),
        soversion.as_deref(),
    );

    let mut seen_sources = std::collections::HashSet::new();
    let sources: Vec<String> = sources
        .into_iter()
        .filter(|source| seen_sources.insert(source.clone()))
        .collect();
    let mut objects = Vec::new();
    if let Some(value) = VM::get_arg_value(args, "objects") {
        let mut items = Vec::new();
        flatten_objects(&value, &mut items);
        for item in items {
            match item {
                Object::ExtractedObjects(extracted) => objects.push(extracted),
                _ => return Err("objects must contain extracted objects".to_string()),
            }
        }
    }
    let target = BuildTarget {
        name: name.clone(),
        id: id.clone(),
        target_type,
        sources,
        objects,
        dependencies,
        include_dirs,
        include_dir_system,
        pkgconfig_include_dirs: pkgconfig_include_dirs.map(|dirs| {
            dirs.into_iter().map(|dir| normalize_subdir_path(&dir)).collect()
        }),
        link_with,
        link_whole,
        link_args,
        link_depends,
        c_args,
        cpp_args,
        objc_args,
        objcpp_args,
        rust_args,
        install,
        install_dir,
        install_mode,
        install_tag,
        install_rpath,
        build_rpath,
        pic,
        pie,
        override_options,
        gnu_symbol_visibility,
        native,
        extra_files: Vec::new(),
        implicit_include_directories,
        win_subsystem,
        name_prefix,
        name_suffix,
        rust_crate_type,
        build_by_default,
        subdir: subdir.clone(),
        output_name: output_name.clone(),
        project_name: vm
            .project
            .as_ref()
            .map(|p| p.name.clone())
            .unwrap_or_default(),
        ltversion,
        soversion,
        darwin_versions,
        shared_library_only,
        subproject: vm.subproject_name.clone(),
    };

    vm.build_data.targets.push(target);

    Ok(Object::BuildTarget(BuildTargetRef {
        name,
        id,
        target_type: type_str.to_string(),
        subdir,
        outputs: vec![output_name],
    }))
}

fn already_exists(name: &str) -> String {
    format!("Tried to create target \"{name}\", but a target of that name already exists.")
}

fn parse_darwin_versions(value: Option<&Object>) -> Option<(String, String)> {
    let values: Vec<String> = match value? {
        Object::Array(items) => items
            .iter()
            .filter_map(|item| match item {
                Object::String(value) => Some(value.clone()),
                Object::Int(value) => Some(value.to_string()),
                _ => None,
            })
            .collect(),
        Object::String(value) => vec![value.clone()],
        Object::Int(value) => vec![value.to_string()],
        _ => return None,
    };
    match values.len() {
        0 => None,
        1 => Some((values[0].clone(), values[0].clone())),
        _ => Some((values[0].clone(), values[1].clone())),
    }
}

fn compute_output_name(
    name: &str,
    target_type: &TargetType,
    name_prefix: Option<&str>,
    name_suffix: Option<&str>,
    ltversion: Option<&str>,
    soversion: Option<&str>,
) -> String {
    let prefix = name_prefix.unwrap_or_else(|| match target_type {
        TargetType::Executable => "",
        TargetType::SharedLibrary | TargetType::SharedModule | TargetType::StaticLibrary => "lib",
        _ => "",
    });
    let suffix = name_suffix.unwrap_or_else(|| match target_type {
        TargetType::Executable => "",
        TargetType::SharedLibrary | TargetType::SharedModule => {
            if cfg!(target_os = "macos") {
                "dylib"
            } else {
                "so"
            }
        }
        TargetType::StaticLibrary => "a",
        _ => "",
    });
    if suffix.is_empty() {
        return format!("{}{}", prefix, name);
    }
    match target_type {
        TargetType::SharedLibrary | TargetType::SharedModule => {
            if cfg!(target_os = "macos") {
                match soversion {
                    Some(version) => format!("{}{}.{}.{}", prefix, name, version, suffix),
                    None => format!("{}{}.{}", prefix, name, suffix),
                }
            } else {
                match ltversion.or(soversion) {
                    Some(version) => format!("{}{}.{}.{}", prefix, name, suffix, version),
                    None => format!("{}{}.{}", prefix, name, suffix),
                }
            }
        }
        _ => format!("{}{}.{}", prefix, name, suffix),
    }
}

fn join_subdir(subdir: &str, path: &str) -> String {
    if path.starts_with('/') || subdir.is_empty() {
        path.to_string()
    } else {
        format!("{}/{}", subdir, path)
    }
}

fn normalize_subdir_path(path: &str) -> String {
    if path.starts_with('/') {
        return path.to_string();
    }
    let mut parts: Vec<&str> = Vec::new();
    for component in path.split('/') {
        match component {
            "" | "." => {}
            ".." => {
                if parts.last().is_some_and(|last| *last != "..") {
                    parts.pop();
                } else {
                    parts.push("..");
                }
            }
            other => parts.push(other),
        }
    }
    parts.join("/")
}

struct TargetIncludeDirs {
    include_dirs: Vec<String>,
    pkgconfig_include_dirs: Option<Vec<String>>,
    include_dir_system: Option<Vec<bool>>,
}

fn target_include_dirs(
    vm: &VM,
    value: Option<&Object>,
) -> Result<TargetIncludeDirs, String> {
    let mut items = Vec::new();
    if let Some(value) = value {
        flatten_objects(value, &mut items);
    }
    let mut dirs = Vec::new();
    let mut pkgconfig_dirs: Option<Vec<String>> = None;
    let mut system_dirs: Option<Vec<bool>> = None;
    for item in items {
        match item {
            Object::IncludeDirs(d) => {
                if let Some(paths) = &d.pkgconfig_dirs {
                    pkgconfig_dirs
                        .get_or_insert_with(|| dirs.clone())
                        .extend(paths.iter().cloned());
                } else if let Some(paths) = &mut pkgconfig_dirs {
                    paths.extend(d.dirs.iter().cloned());
                }
                if d.is_system {
                    system_dirs.get_or_insert_with(|| vec![false; dirs.len()]);
                }
                if let Some(flags) = &mut system_dirs {
                    flags.resize(dirs.len() + d.dirs.len(), d.is_system);
                }
                dirs.extend(d.dirs.clone());
            }
            Object::String(s) => {
                let dir = join_subdir(&vm.current_subdir, &s);
                if let Some(paths) = &mut pkgconfig_dirs {
                    paths.push(dir.clone());
                }
                if let Some(flags) = &mut system_dirs { flags.push(false); }
                dirs.push(dir);
            }
            other => {
                return Err(format!(
                    "include_directories takes strings or include_directories objects, not {}",
                    other.type_name()
                ))
            }
        }
    }
    Ok(TargetIncludeDirs {
        include_dirs: dirs,
        pkgconfig_include_dirs: pkgconfig_dirs,
        include_dir_system: system_dirs,
    })
}

fn is_compilable_source(path: &str) -> bool {
    let lower = path.to_lowercase();
    lower.ends_with(".c")
        || lower.ends_with(".cc")
        || lower.ends_with(".cpp")
        || lower.ends_with(".cxx")
        || lower.ends_with(".m")
        || lower.ends_with(".mm")
}

/// Meson links a built source with an object suffix into its target.
fn is_object_file(path: &str) -> bool {
    let lower = path.to_lowercase();
    lower.ends_with(".o") || lower.ends_with(".obj")
}

/// Marks a source that the build produces, by path relative to the build root:
/// compiled into the target, linked into it as an object, or only ordered before it.
fn built_source(path: String) -> String {
    if is_compilable_source(&path) {
        format!("<genout:{}>", path)
    } else if is_object_file(&path) {
        format!("<object:{}>", path)
    } else {
        format!("<orderonly:{}>", path)
    }
}

fn build_relative(subdir: &str, output: &str) -> String {
    if subdir.is_empty() {
        output.to_string()
    } else {
        format!("{}/{}", subdir, output)
    }
}

/// The absolute path of a source file that the current meson.build names.
fn named_source(vm: &VM, name: &str) -> Result<String, String> {
    let path = target_output_path(&vm.source_root, &vm.current_subdir, name);
    if Path::new(&path).starts_with(&vm.build_root) || Path::new(&path).is_file() {
        return Ok(path);
    }
    Err(format!("File {} does not exist.", target_output_path("", &vm.current_subdir, name).trim_start_matches('/')))
}

pub(crate) fn collect_sources(vm: &VM, obj: &Object, sources: &mut Vec<String>) -> Result<(), String> {
    match obj {
        Object::String(s) => {
            named_source(vm, s)?;
            sources.push(s.clone());
        }
        Object::Array(arr) => {
            for item in arr {
                collect_sources(vm, item, sources)?;
            }
        }
        Object::File(f) => {
            if f.is_built {
                // built file (e.g. configure_file output): compile from build dir
                sources.push(built_source(build_relative(&f.subdir, &f.path)));
            } else if Path::new(&f.path).is_absolute() {
                sources.push(f.path.clone());
            } else if f.subdir.is_empty() {
                sources.push(format!("{}/{}", vm.source_root, f.path));
            } else {
                sources.push(format!("{}/{}/{}", vm.source_root, f.subdir, f.path));
            }
        }
        Object::GeneratedList(data) => {
            for out in &data.outputs {
                sources.push(built_source(build_relative(&data.subdir, out)));
            }
            if data.outputs.is_empty() {
                sources.push(format!("<generated:{}>", obj.to_display_string()));
            }
        }
        Object::CustomTarget(r) => {
            for o in &r.outputs {
                sources.push(built_source(build_relative(&r.subdir, o)));
            }
            if r.outputs.is_empty() {
                sources.push(format!("<generated:{}>", obj.to_display_string()));
            }
        }
        Object::CustomTargetIndex(r, idx) => {
            if let Some(o) = r.outputs.get(*idx) {
                sources.push(built_source(build_relative(&r.subdir, o)));
            } else {
                sources.push(format!("<generated:{}>", obj.to_display_string()));
            }
        }
        _ => {}
    }
    Ok(())
}

fn builtin_executable(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    build_target_common(vm, args, TargetType::Executable, false)
}

fn builtin_static_library(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    build_target_common(vm, args, TargetType::StaticLibrary, false)
}

fn builtin_shared_library(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    build_target_common(vm, args, TargetType::SharedLibrary, true)
}

fn builtin_library(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    // Default library type depends on default_library option
    let default_lib = vm
        .options
        .get("default_library")
        .and_then(|v| {
            if let Object::String(s) = v {
                Some(s.clone())
            } else {
                None
            }
        })
        .unwrap_or_else(|| "shared".to_string());
    match default_lib.as_str() {
        "static" => build_target_common(vm, args, TargetType::StaticLibrary, false),
        "both" => builtin_both_libraries(vm, args),
        _ => build_target_common(vm, args, TargetType::SharedLibrary, false),
    }
}

fn builtin_both_libraries(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    let shared = build_target_common(vm, args, TargetType::SharedLibrary, false)?;
    let static_lib = build_target_common(vm, args, TargetType::StaticLibrary, false)?;
    let option = |name: &str| match vm.options.get(name) {
        Some(Object::String(value)) => value.as_str(),
        _ => "shared",
    };
    let preferred = match option("default_both_libraries") {
        "auto" => option("default_library"),
        kind => kind,
    };
    let (preferred, other) = if preferred == "static" { (static_lib, shared) } else { (shared, static_lib) };
    Ok(Object::BothLibraries(Box::new(preferred), Box::new(other)))
}

fn builtin_shared_module(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    build_target_common(vm, args, TargetType::SharedModule, false)
}

fn dependency_identity(args: &[CallArg]) -> String {
    const LOOKUP_ONLY: &[&str] = &[
        "method",
        "version",
        "native",
        "required",
        "fallback",
        "allow_fallback",
        "default_options",
        "not_found_message",
        "include_type",
    ];
    let mut identity: Vec<String> = args
        .iter()
        .filter_map(|arg| {
            let name = arg.name.as_deref()?;
            (!LOOKUP_ONLY.contains(&name)).then(|| format!("{name}={:?}", arg.value))
        })
        .collect();
    identity.sort();
    identity.iter().map(|entry| format!("|{entry}")).collect()
}

fn dependency_lookup_view(mut object: Object, include_type: DependencyIncludeType) -> Object {
    // A preserve (or omitted) lookup uses the cached object's first view.
    // Explicit conversion is a copy, not a mutation of the cache.
    if include_type != DependencyIncludeType::Preserve
        && let Object::Dependency(dependency) = &mut object
    {
        dependency.include_type = include_type;
    }
    object
}

fn builtin_dependency(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    let include_type = match VM::get_arg_value(args, "include_type") {
        None => DependencyIncludeType::Preserve,
        Some(Object::String(value)) => DependencyIncludeType::parse(value)
            .ok_or_else(|| format!("dependency include_type must be preserve, system, or non-system, not {value}"))?,
        Some(_) => return Err("dependency include_type must be a string".to_string()),
    };
    resolve_dependency(vm, args, include_type).map(|object| dependency_lookup_view(object, include_type))
}

fn resolve_dependency(vm: &mut VM, args: &[CallArg], include_type: DependencyIncludeType) -> Result<Object, String> {
    let positional = VM::get_positional_args(args);

    // Check for disabler in positional args
    if positional.iter().any(|a| matches!(a, Object::Disabler)) {
        return Ok(Object::Disabler);
    }

    // Parse all positional string args as dependency names to try
    let mut names: Vec<String> = Vec::new();
    for arg in &positional {
        if let Object::String(s) = arg {
            if !s.is_empty() {
                names.push(s.clone());
            }
        }
    }
    let name = names.first().cloned().unwrap_or_default();

    let required_obj = VM::get_arg_value(args, "required");
    let required = match required_obj {
        Some(Object::Bool(b)) => *b,
        Some(Object::Feature(FeatureState::Disabled)) => false,
        Some(Object::Feature(FeatureState::Enabled)) => true,
        Some(Object::Feature(FeatureState::Auto)) => false, // auto = don't hard-error
        Some(Object::Disabler) => return Ok(Object::Disabler),
        _ => true,
    };

    let is_feature_disabled = matches!(required_obj, Some(Object::Feature(FeatureState::Disabled)));

    // Parse allow_fallback kwarg
    let allow_fallback = match VM::get_arg_value(args, "allow_fallback") {
        Some(Object::Bool(b)) => Some(*b),
        _ => None,
    };

    // Build cache key from name + method to avoid cross-method cache hits
    let method = VM::get_arg_str(args, "method", usize::MAX).unwrap_or("auto");
    let identity = dependency_identity(args);
    let cache_key = if method != "auto" {
        format!("{}:{}{}", name, method, identity)
    } else {
        format!("{}{}", name, identity)
    };

    // Parse fallback kwarg
    let fallback_info = VM::get_arg_value(args, "fallback").and_then(|fallback| match fallback {
        Object::Array(arr) => {
            let sp = arr.first().map(|o| o.to_string_value()).unwrap_or_default();
            let var = arr.get(1).map(|o| o.to_string_value());
            if sp.is_empty() { None } else { Some((sp, var)) }
        }
        Object::String(s) if !s.is_empty() => Some((s.clone(), None)),
        _ => None,
    });

    let has_fallback = fallback_info.is_some() || allow_fallback == Some(true);

    // Parse version requirement for cache check
    let version_req = VM::get_arg_str(args, "version", usize::MAX).unwrap_or("");

    // Determine the requested static-ness for this lookup, honoring both the
    // explicit `static:` kwarg and the global `default_library` option.
    let static_kw: Option<bool> = match VM::get_arg_value(args, "static") {
        Some(Object::Bool(b)) => Some(*b),
        _ => None,
    };
    let want_static: Option<bool> = static_kw.or_else(|| match vm.options.get("default_library") {
        Some(Object::String(s)) if s == "static" => Some(true),
        Some(Object::String(s)) if s == "shared" => Some(false),
        _ => None,
    });

    // Check meson.override_dependency() registry first - this is consulted
    // before the system search and respects the `static:` kwarg.
    for n in &names {
        if let Some(entries) = vm.build_data.dependency_overrides.get(n).cloned() {
            // Pick the entry whose static_flag matches the requested static-ness.
            // Priority: exact match > unqualified (None) > nothing.
            let mut chosen: Option<&Object> = None;
            if let Some(want) = static_kw {
                for (sf, dep) in &entries {
                    if *sf == Some(want) {
                        chosen = Some(dep);
                        break;
                    }
                }
                if chosen.is_none() {
                    // Only fall back to an unqualified override; do NOT fall back
                    // to an opposite-static override.
                    for (sf, dep) in &entries {
                        if sf.is_none() {
                            chosen = Some(dep);
                            break;
                        }
                    }
                }
                if chosen.is_none() {
                    // Override exists but only for the opposite static-ness:
                    // treat the dependency as not found for this lookup.
                    if !required {
                        return Ok(Object::Dependency(DependencyData::not_found(&name)));
                    } else {
                        return Err(format!("Dependency '{}' not found", name));
                    }
                }
            } else {
                // No static kwarg: prefer the unqualified override; otherwise
                // pick any qualified one (matches old behaviour).
                for (sf, dep) in &entries {
                    if sf.is_none() {
                        chosen = Some(dep);
                        break;
                    }
                }
                if chosen.is_none() {
                    chosen = entries.first().map(|(_, d)| d);
                }
            }
            if let Some(dep) = chosen {
                if let Object::Dependency(d) = dep {
                    if !d.found {
                        // Override registers as not-found.
                        if !required {
                            return Ok(dep.clone());
                        } else {
                            return Err(format!("Dependency '{}' not found", name));
                        }
                    }
                    if !version_req.is_empty()
                        && !d.version.is_empty()
                        && !crate::options::version_compare(&d.version, version_req)
                    {
                        if !required {
                            return Ok(Object::Dependency(DependencyData::not_found(&name)));
                        }
                        continue;
                    }
                }
                return Ok(dep.clone());
            }
        }
    }
    let _ = want_static; // currently informational; reserved for future use

    // Check if already found in cache - check all names
    // Skip not-found cached deps when we have a fallback or allow_fallback available
    for n in &names {
        let ck = if method != "auto" {
            format!("{}:{}{}", n, method, identity)
        } else {
            format!("{}{}", n, identity)
        };
        if let Some(dep) = vm.build_data.dependencies.get(&ck) {
            match dep {
                Object::Dependency(d) if d.found => {
                    // If a version requirement is specified, check it
                    if !d.version.is_empty() {
                        let requirements = VM::get_arg_string_array(args, "version");
                        let matches = if d.kind == "pkgconfig" && !requirements.is_empty() {
                            // A provider's advertised virtual version may differ
                            // from its reported package version. Resolve the
                            // constraint against the former, not d.version.
                            crate::dependencies::find_pkgconfig(vm, n, args)?.is_some()
                        } else {
                            requirements.iter().all(|req| crate::options::version_compare(&d.version, req))
                        };
                        if !matches {
                            // Version doesn't match - return not-found
                            if !required {
                                return Ok(Object::Dependency(DependencyData::not_found(&name)));
                            }
                            // With required=true, continue to try other methods
                            continue;
                        }
                    }
                    return Ok(dep.clone());
                }
                Object::Dependency(_) if !has_fallback && allow_fallback != Some(true) => {
                    return Ok(dep.clone());
                }
                _ => {} // Skip not-found when fallback is available
            }
        }
    }

    // If disabled via feature, return not-found without trying
    if is_feature_disabled {
        let obj = dependency_lookup_view(Object::Dependency(DependencyData::not_found(&name)), include_type);
        vm.build_data.dependencies.insert(cache_key, obj.clone());
        return Ok(obj);
    }

    // Check if fallback subproject is already loaded
    let fallback_sp_already_loaded = fallback_info.as_ref().map_or(false, |(sp_name, _)| {
        vm.build_data.subprojects.contains_key(sp_name)
    });

    let mut dep: Option<Object> = None;

    // If fallback subproject is already loaded, use it directly (skip system search)
    // If not, try system search first
    if fallback_sp_already_loaded {
        // Subproject already loaded - check if dep was overridden first
        for n in &names {
            if let Some(cached) = vm.build_data.dependencies.get(n) {
                if matches!(cached, Object::Dependency(d) if d.found) {
                    dep = Some(cached.clone());
                    break;
                }
            }
        }
        // If not overridden, try its variable directly
        if dep.is_none() {
            let (sp_name, var_name) = fallback_info.as_ref().unwrap();
            if let Some(Object::Subproject(sp_data)) = vm.build_data.subprojects.get(sp_name) {
                if sp_data.found {
                    let dep_var_name = var_name.clone().unwrap_or_else(|| format!("{}_dep", name));
                    if let Some(dep_obj) = sp_data.variables.get(&dep_var_name) {
                        match dep_obj {
                            Object::Dependency(d) if d.found => {
                                dep = Some(dep_obj.clone());
                            }
                            _ => {}
                        }
                    }
                }
            }
        }
    } else {
        // Try system search - try each name in order
        for n in &names {
            dep = crate::dependencies::find_dependency(vm, n, args)?;
            let found = matches!(&dep, Some(Object::Dependency(d)) if d.found);
            if found {
                break;
            }
        }
    }

    // Check if the dep was found
    let dep_found = match &dep {
        Some(Object::Dependency(d)) => d.found,
        Some(_) => true,
        None => false,
    };

    // If not found and we have an explicit fallback that hasn't been loaded yet, try it
    if !dep_found && !fallback_sp_already_loaded {
        if let Some((sp_name, var_name)) = &fallback_info {
            // Build args for subproject call, forwarding default_options
            let mut sp_args = vec![CallArg {
                name: None,
                value: Object::String(sp_name.clone()),
            }];
            if let Some(default_opts) = VM::get_arg_value(args, "default_options") {
                sp_args.push(CallArg {
                    name: Some("default_options".to_string()),
                    value: default_opts.clone(),
                });
            }
            // required: false for subproject so we don't error on missing subprojects
            sp_args.push(CallArg {
                name: Some("required".to_string()),
                value: Object::Bool(false),
            });
            match builtin_subproject(vm, &sp_args) {
                Ok(Object::Subproject(ref sp_data)) if sp_data.found => {
                    // Check if any of our dep names got overridden
                    for n in &names {
                        if let Some(cached) = vm.build_data.dependencies.get(n) {
                            if matches!(cached, Object::Dependency(d) if d.found) {
                                dep = Some(cached.clone());
                                break;
                            }
                        }
                    }
                    // If still not found, try the variable
                    if !matches!(&dep, Some(Object::Dependency(d)) if d.found) {
                        let dep_var_name =
                            var_name.clone().unwrap_or_else(|| format!("{}_dep", name));
                        if let Some(dep_obj) = sp_data.variables.get(&dep_var_name) {
                            match dep_obj {
                                Object::Dependency(d) if d.found => {
                                    dep = Some(dep_obj.clone());
                                }
                                _ => {}
                            }
                        }
                    }
                }
                _ => {}
            }
        }
    }

    // Auto-fallback: try implicit subproject fallback if no dep found yet
    let dep_found_after_explicit = match &dep {
        Some(Object::Dependency(d)) => d.found,
        Some(_) => true,
        None => false,
    };

    if !dep_found_after_explicit && !is_feature_disabled && allow_fallback != Some(false) {
        // Helper: build subproject args with default_options and static forwarding
        let build_sp_args = |sp_name: &str| -> Vec<CallArg> {
            let mut sp_args = vec![
                CallArg {
                    name: None,
                    value: Object::String(sp_name.to_string()),
                },
                CallArg {
                    name: Some("required".to_string()),
                    value: Object::Bool(false),
                },
            ];
            // Forward default_options
            let mut default_opts_strs = VM::get_arg_string_array(args, "default_options");
            // Handle single string form
            if default_opts_strs.is_empty() {
                if let Some(Object::String(s)) = VM::get_arg_value(args, "default_options") {
                    default_opts_strs.push(s.clone());
                }
            }
            // If static: true, add default_library=static
            if VM::get_arg_bool(args, "static", false) {
                let has_default_library = default_opts_strs
                    .iter()
                    .any(|s| s.starts_with("default_library"));
                if !has_default_library {
                    default_opts_strs.push("default_library=static".to_string());
                }
            }
            if !default_opts_strs.is_empty() {
                sp_args.push(CallArg {
                    name: Some("default_options".to_string()),
                    value: Object::Array(
                        default_opts_strs.into_iter().map(Object::String).collect(),
                    ),
                });
            } else if let Some(Object::Dict(d)) = VM::get_arg_value(args, "default_options") {
                sp_args.push(CallArg {
                    name: Some("default_options".to_string()),
                    value: Object::Dict(d.clone()),
                });
            }
            sp_args
        };

        // Step 1: Try implicit fallback by subproject directory name matching a dep name
        'implicit_dir: for n in &names {
            let sp_dir = format!("{}/{}/{}", vm.source_root, vm.top_subproject_dir, n);
            let sp_wrap = format!(
                "{}/{}/{}.wrap",
                vm.source_root, vm.top_subproject_dir, n
            );
            if Path::new(&format!("{}/meson.build", sp_dir)).exists()
                || Path::new(&sp_wrap).exists()
            {
                // Check if already loaded
                if let Some(Object::Subproject(sp_data)) = vm.build_data.subprojects.get(n) {
                    if sp_data.found {
                        // Check if any dep name was overridden
                        for check_name in &names {
                            if let Some(cached) = vm.build_data.dependencies.get(check_name) {
                                if matches!(cached, Object::Dependency(d) if d.found) {
                                    dep = Some(cached.clone());
                                    break 'implicit_dir;
                                }
                            }
                        }
                        // Try default variable name
                        let var_name = format!("{}_dep", n);
                        if let Some(dep_obj) = sp_data.variables.get(&var_name) {
                            if matches!(dep_obj, Object::Dependency(d) if d.found) {
                                dep = Some(dep_obj.clone());
                                break 'implicit_dir;
                            }
                        }
                    }
                } else {
                    let sp_args = build_sp_args(n);
                    if let Ok(Object::Subproject(sp_data)) = builtin_subproject(vm, &sp_args) {
                        if sp_data.found {
                            // Check if any dep name was overridden
                            for check_name in &names {
                                if let Some(cached) = vm.build_data.dependencies.get(check_name) {
                                    if matches!(cached, Object::Dependency(d) if d.found) {
                                        dep = Some(cached.clone());
                                        break 'implicit_dir;
                                    }
                                }
                            }
                            // Try default variable name
                            let var_name = format!("{}_dep", n);
                            if let Some(dep_obj) = sp_data.variables.get(&var_name) {
                                if matches!(dep_obj, Object::Dependency(d) if d.found) {
                                    dep = Some(dep_obj.clone());
                                    break 'implicit_dir;
                                }
                            }
                        }
                    }
                }
            }
        }

        // Step 2: Scan wrap files for [provide] sections
        if !matches!(&dep, Some(Object::Dependency(d)) if d.found) {
            let sp_dir_path = format!("{}/{}", vm.source_root, vm.top_subproject_dir);

            // Collect wrap files to scan (top-level and nested from loaded subprojects)
            let mut wrap_files: Vec<std::path::PathBuf> = Vec::new();
            if let Ok(entries) = std::fs::read_dir(&sp_dir_path) {
                for entry in entries.flatten() {
                    let path = entry.path();
                    if path.extension().and_then(|e| e.to_str()) == Some("wrap") {
                        wrap_files.push(path);
                    } else if path.is_dir() {
                        // Also scan nested subprojects for wraps (e.g. sub/subprojects/*.wrap)
                        let nested_sp_dir = format!("{}/subprojects", path.display());
                        if let Ok(nested_entries) = std::fs::read_dir(&nested_sp_dir) {
                            for ne in nested_entries.flatten() {
                                let np = ne.path();
                                if np.extension().and_then(|e| e.to_str()) == Some("wrap") {
                                    wrap_files.push(np);
                                }
                            }
                        }
                    }
                }
            }

            'wrap_scan: for wrap_path in &wrap_files {
                if let Ok(content) = std::fs::read_to_string(wrap_path) {
                    let mut in_provide = false;
                    let mut provides_dep = false;
                    let mut dep_var_name: Option<String> = None;
                    for line in content.lines() {
                        let trimmed = line.trim();
                        if trimmed == "[provide]" {
                            in_provide = true;
                        } else if trimmed.starts_with('[') {
                            in_provide = false;
                        } else if in_provide {
                            if let Some(eq) = trimmed.find('=') {
                                let key = trimmed[..eq].trim();
                                let val = trimmed[eq + 1..].trim();
                                if key == "dependency_names" {
                                    let deps: Vec<&str> =
                                        val.split(',').map(|s| s.trim()).collect();
                                    for n in &names {
                                        if deps.contains(&n.as_str()) {
                                            provides_dep = true;
                                            break;
                                        }
                                    }
                                } else {
                                    for n in &names {
                                        if key == n.as_str() {
                                            provides_dep = true;
                                            dep_var_name = Some(val.to_string());
                                            break;
                                        }
                                    }
                                }
                            }
                        }
                    }
                    if provides_dep {
                        let sp_name = wrap_path.file_stem().unwrap().to_string_lossy().to_string();

                        // Check if subproject is already loaded
                        if let Some(Object::Subproject(sp_data)) =
                            vm.build_data.subprojects.get(&sp_name)
                        {
                            if sp_data.found {
                                // Check if any dep name was overridden
                                for n in &names {
                                    if let Some(cached) = vm.build_data.dependencies.get(n) {
                                        if matches!(cached, Object::Dependency(d) if d.found) {
                                            dep = Some(cached.clone());
                                            break 'wrap_scan;
                                        }
                                    }
                                }
                                // Try variable from wrap or default
                                let var_name = dep_var_name
                                    .clone()
                                    .unwrap_or_else(|| format!("{}_dep", name));
                                if let Some(dep_obj) = sp_data.variables.get(&var_name) {
                                    if matches!(dep_obj, Object::Dependency(d) if d.found) {
                                        dep = Some(dep_obj.clone());
                                        break 'wrap_scan;
                                    }
                                }
                            }
                        } else {
                            // Load subproject
                            let sp_args = build_sp_args(&sp_name);
                            if let Ok(Object::Subproject(sp_data)) =
                                builtin_subproject(vm, &sp_args)
                            {
                                if sp_data.found {
                                    // Check if any dep name was overridden
                                    for n in &names {
                                        if let Some(cached) = vm.build_data.dependencies.get(n) {
                                            if matches!(cached, Object::Dependency(d) if d.found) {
                                                dep = Some(cached.clone());
                                                break 'wrap_scan;
                                            }
                                        }
                                    }
                                    // Try variable
                                    let var_name = dep_var_name
                                        .clone()
                                        .unwrap_or_else(|| format!("{}_dep", name));
                                    if let Some(dep_obj) = sp_data.variables.get(&var_name) {
                                        if matches!(dep_obj, Object::Dependency(d) if d.found) {
                                            dep = Some(dep_obj.clone());
                                            break 'wrap_scan;
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // Step 3: Try nested subproject directories (sub-subprojects)
        // Also handles deep nesting via builtin_subproject's recursive search
        if !matches!(&dep, Some(Object::Dependency(d)) if d.found) {
            'nested_scan: for n in &names {
                // Just try loading the subproject - builtin_subproject will search
                // nested locations recursively if needed
                let already_loaded = vm.build_data.subprojects.contains_key(n);
                if !already_loaded {
                    let sp_args = build_sp_args(n);
                    if let Ok(Object::Subproject(sp_data)) = builtin_subproject(vm, &sp_args) {
                        if sp_data.found {
                            // Check if any dep name was overridden
                            for check_name in &names {
                                if let Some(cached) = vm.build_data.dependencies.get(check_name) {
                                    if matches!(cached, Object::Dependency(d) if d.found) {
                                        dep = Some(cached.clone());
                                        break 'nested_scan;
                                    }
                                }
                            }
                            // Try default variable name
                            let var_name = format!("{}_dep", n);
                            if let Some(dep_obj) = sp_data.variables.get(&var_name) {
                                if matches!(dep_obj, Object::Dependency(d) if d.found) {
                                    dep = Some(dep_obj.clone());
                                    break 'nested_scan;
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // Final check
    let dep_found_after = match &dep {
        Some(Object::Dependency(d)) => d.found,
        Some(_) => true,
        None => false,
    };

    if !dep_found_after && required {
        return Err(format!("Dependency '{}' not found", name));
    }

    let obj = dependency_lookup_view(dep.unwrap_or_else(|| Object::Dependency(DependencyData::not_found(&name))), include_type);

    // Only cache found deps; not-found from system search should not be cached
    // so that future calls with fallback can still try.
    // Override deps are cached directly by meson.override_dependency().
    let is_found = matches!(&obj, Object::Dependency(d) if d.found);
    if is_found {
        vm.build_data.dependencies.insert(cache_key, obj.clone());
        // For multi-name deps, cache under all names so later lookups work
        for n in &names {
            if *n != name {
                let ck = if method != "auto" {
                    format!("{}:{}{}", n, method, identity)
                } else {
                    format!("{}{}", n, identity)
                };
                vm.build_data
                    .dependencies
                    .entry(ck)
                    .or_insert_with(|| obj.clone());
            }
        }
    }

    let use_disabler = VM::get_arg_bool(args, "disabler", false);
    if use_disabler && !matches!(&obj, Object::Dependency(d) if d.found) {
        return Ok(Object::Disabler);
    }

    Ok(obj)
}

fn builtin_declare_dependency(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    let compile_args = VM::get_arg_string_array(args, "compile_args");
    let link_args = VM::get_arg_string_array(args, "link_args");
    let mut link_with = Vec::new();
    if let Some(value) = VM::get_arg_value(args, "link_with") {
        flatten_objects(&value, &mut link_with);
    }
    let mut link_whole = Vec::new();
    if let Some(value) = VM::get_arg_value(args, "link_whole") {
        flatten_objects(&value, &mut link_whole);
    }
    let TargetIncludeDirs { include_dirs, pkgconfig_include_dirs, include_dir_system } =
        target_include_dirs(vm, VM::get_arg_value(args, "include_directories"))?;

    let version = VM::get_arg_str(args, "version", usize::MAX)
        .map(|s| s.to_string())
        .unwrap_or_else(|| {
            // Default to project version when no version kwarg is given
            vm.project
                .as_ref()
                .map(|p| p.version.clone())
                .unwrap_or_default()
        });

    let mut dependencies = Vec::new();
    if let Some(value) = VM::get_arg_value(args, "dependencies") {
        flatten_objects(&value, &mut dependencies);
    }

    let mut sources = Vec::new();
    if let Some(value) = VM::get_arg_value(args, "sources") {
        collect_sources(vm, value, &mut sources)?;
    }
    // The target that uses the dependency can be in another directory.
    for source in &mut sources {
        if !source.starts_with('<') {
            *source = target_output_path(&vm.source_root, &vm.current_subdir, source);
        }
    }

    let mut variables = HashMap::new();
    match VM::get_arg_value(args, "variables") {
        Some(Object::Dict(entries)) => {
            for (k, v) in entries {
                variables.insert(k.clone(), v.to_string_value());
            }
        }
        Some(Object::Array(arr)) => {
            for item in arr {
                if let Object::String(s) = item {
                    if let Some(eq_pos) = s.find('=') {
                        let key = s[..eq_pos].to_string();
                        let val = s[eq_pos + 1..].to_string();
                        variables.insert(key, val);
                    }
                }
            }
        }
        _ => {}
    }

    Ok(Object::Dependency(DependencyData {
        name: String::new(),
        found: true,
        version,
        compile_args,
        link_args,
        link_with,
        link_whole,
        sources,
        include_dirs,
        include_dir_system,
        include_type: DependencyIncludeType::Preserve,
        pkgconfig_compile_args: None,
        pkgconfig_include_dirs,
        dependencies,
        variables,
        version_reqs: Vec::new(),
        is_internal: true,
        kind: String::new(),
        config_tool: None,
    }))
}

/// Helper to check program version by running it with --version
fn run_program_version(path: &str, version_arg: &str) -> Option<std::process::Output> {
    // Try running directly first
    let output = Command::new(path).arg(version_arg).output();
    match output {
        Ok(o) if o.status.success() => Some(o),
        _ if path.ends_with(".py") => {
            // If direct execution fails and it's a .py script, try with python3
            Command::new("python3")
                .arg(path)
                .arg(version_arg)
                .output()
                .ok()
                .filter(|o| o.status.success())
        }
        _ => None,
    }
}

fn extract_version_from_output(output: &std::process::Output) -> Option<String> {
    let stdout = String::from_utf8_lossy(&output.stdout);
    for line in stdout.lines() {
        for word in line.split_whitespace() {
            let clean = word.trim_matches(|c: char| !c.is_ascii_digit() && c != '.');
            if !clean.is_empty() && clean.contains('.') {
                return Some(clean.to_string());
            }
        }
    }
    None
}

fn check_program_version(path: &str, version_req: &str, version_arg: &str) -> Option<String> {
    if version_req.is_empty() {
        return Some(String::new());
    }

    let output = run_program_version(path, version_arg)?;
    let detected = extract_version_from_output(&output);

    match detected {
        Some(ver) if crate::options::version_compare(&ver, version_req) => Some(ver),
        _ => None,
    }
}

fn builtin_find_program(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    let positional = VM::get_positional_args(args);
    let required_obj = VM::get_arg_value(args, "required");
    let is_feature_disabled = matches!(required_obj, Some(Object::Feature(FeatureState::Disabled)));
    let required = match required_obj {
        Some(Object::Bool(b)) => *b,
        Some(Object::Feature(state)) => *state == FeatureState::Enabled,
        _ => true,
    };

    // If disabled via feature, return not-found without searching
    if is_feature_disabled {
        let name = positional
            .first()
            .map(|v| v.to_string_value())
            .unwrap_or_else(|| "unknown".to_string());
        return Ok(Object::ExternalProgram(ExternalProgramData {
            name,
            path: String::new(),
            found: false,
            version: None,
        }));
    }

    let _native = VM::get_arg_bool(args, "native", false);
    let version_req = VM::get_arg_str(args, "version", usize::MAX).unwrap_or("");
    let version_arg = VM::get_arg_str(args, "version_argument", usize::MAX).unwrap_or("--version");
    let dirs = VM::get_arg_string_array(args, "dirs");

    // Flatten positional args into a list of names to try
    let mut names_to_try: Vec<String> = Vec::new();
    for arg in &positional {
        match *arg {
            Object::String(s) => names_to_try.push(s.clone()),
            Object::Array(arr) => {
                for item in arr {
                    match item {
                        Object::String(s) => names_to_try.push(s.clone()),
                        Object::File(f) => {
                            if f.is_built {
                                let full = if f.subdir.is_empty() {
                                    format!("{}/{}", vm.build_root, f.path)
                                } else {
                                    format!("{}/{}/{}", vm.build_root, f.subdir, f.path)
                                };
                                return Ok(Object::ExternalProgram(ExternalProgramData {
                                    name: f.path.clone(),
                                    path: full,
                                    found: true,
                                    version: None,
                                }));
                            }
                            names_to_try.push(f.path.clone());
                        }
                        _ => {}
                    }
                }
            }
            Object::File(f) => {
                if f.is_built {
                    let full = if f.subdir.is_empty() {
                        format!("{}/{}", vm.build_root, f.path)
                    } else {
                        format!("{}/{}/{}", vm.build_root, f.subdir, f.path)
                    };
                    return Ok(Object::ExternalProgram(ExternalProgramData {
                        name: f.path.clone(),
                        path: full,
                        found: true,
                        version: None,
                    }));
                }
                names_to_try.push(f.path.clone());
            }
            Object::ExternalProgram(p) => {
                if p.found {
                    return Ok(Object::ExternalProgram(p.clone()));
                }
                names_to_try.push(p.name.clone());
            }
            _ => names_to_try.push(arg.to_display_string()),
        }
    }

    for name in &names_to_try {
        // Check overrides first
        if let Some(prog) = vm.build_data.find_program_overrides.get(name) {
            return Ok(prog.clone());
        }

        // Collect candidate paths
        let mut candidates: Vec<String> = Vec::new();

        // Handle absolute paths directly
        if name.starts_with('/') {
            if std::path::Path::new(name).exists() {
                candidates.push(name.clone());
            }
        }

        // Search in specified dirs first
        for dir in &dirs {
            let path = format!("{}/{}", dir, name);
            if Path::new(&path).exists() {
                candidates.push(path);
            }
        }
        // Search in source tree
        let src_path = if vm.current_subdir.is_empty() {
            format!("{}/{}", vm.source_root, name)
        } else {
            format!("{}/{}/{}", vm.source_root, vm.current_subdir, name)
        };
        if Path::new(&src_path).exists() {
            candidates.push(src_path);
        }
        // Search on PATH manually
        if let Ok(path_env) = std::env::var("PATH") {
            for dir in path_env.split(':') {
                let full_path = format!("{}/{}", dir, name);
                if Path::new(&full_path).exists() {
                    candidates.push(full_path);
                }
            }
        }

        // Try each candidate, checking version if required
        for candidate_path in candidates {
            if !version_req.is_empty() {
                if let Some(detected_ver) =
                    check_program_version(&candidate_path, version_req, version_arg)
                {
                    return Ok(Object::ExternalProgram(ExternalProgramData {
                        name: name.clone(),
                        path: candidate_path,
                        found: true,
                        version: Some(detected_ver),
                    }));
                }
                // Version didn't match, try next candidate
                continue;
            }
            // No version requirement - still try to detect version
            let detected_version = run_program_version(&candidate_path, version_arg)
                .and_then(|o| extract_version_from_output(&o));
            return Ok(Object::ExternalProgram(ExternalProgramData {
                name: name.clone(),
                path: candidate_path,
                found: true,
                version: detected_version,
            }));
        }
    }

    // Auto-load subproject from wrap files with [provide] program_names
    {
        let subproject_dir_path = format!("{}/{}", vm.source_root, vm.top_subproject_dir);
        if let Ok(entries) = std::fs::read_dir(&subproject_dir_path) {
            for entry in entries.flatten() {
                let path = entry.path();
                if path.extension().and_then(|e| e.to_str()) == Some("wrap") {
                    if let Ok(content) = std::fs::read_to_string(&path) {
                        let mut in_provide = false;
                        for line in content.lines() {
                            let trimmed = line.trim();
                            if trimmed == "[provide]" {
                                in_provide = true;
                            } else if trimmed.starts_with('[') {
                                in_provide = false;
                            } else if in_provide {
                                if let Some(eq) = trimmed.find('=') {
                                    let key = trimmed[..eq].trim();
                                    let val = trimmed[eq + 1..].trim();
                                    if key == "program_names" {
                                        let programs: Vec<&str> =
                                            val.split(',').map(|s| s.trim()).collect();
                                        for try_name in &names_to_try {
                                            if programs.contains(&try_name.as_str()) {
                                                let sp_name = path
                                                    .file_stem()
                                                    .unwrap()
                                                    .to_string_lossy()
                                                    .to_string();
                                                let mut sp_args = vec![
                                                    CallArg {
                                                        name: None,
                                                        value: Object::String(sp_name),
                                                    },
                                                    CallArg {
                                                        name: Some("required".to_string()),
                                                        value: Object::Bool(false),
                                                    },
                                                ];
                                                // Forward default_options to subproject
                                                if let Some(default_opts) =
                                                    VM::get_arg_value(args, "default_options")
                                                {
                                                    sp_args.push(CallArg {
                                                        name: Some("default_options".to_string()),
                                                        value: default_opts.clone(),
                                                    });
                                                }
                                                let _ = builtin_subproject(vm, &sp_args);
                                                if let Some(prog) = vm
                                                    .build_data
                                                    .find_program_overrides
                                                    .get(try_name)
                                                {
                                                    return Ok(prog.clone());
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    let name = names_to_try
        .first()
        .cloned()
        .unwrap_or_else(|| "unknown".to_string());

    if required {
        return Err(format!("Program '{}' not found", name));
    }

    // Handle disabler: true kwarg
    if VM::get_arg_bool(args, "disabler", false) {
        return Ok(Object::Disabler);
    }

    Ok(Object::ExternalProgram(ExternalProgramData {
        name,
        path: String::new(),
        found: false,
        version: None,
    }))
}

fn builtin_custom_target(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    // Disabler propagation: if any argument is a Disabler, return Disabler
    for arg in args {
        if matches!(arg.value, Object::Disabler) {
            return Ok(Object::Disabler);
        }
        if let Object::Array(ref items) = arg.value {
            for item in items {
                if matches!(item, Object::Disabler) {
                    return Ok(Object::Disabler);
                }
            }
        }
    }

    let positional = VM::get_positional_args(args);
    let name = positional
        .first()
        .and_then(|v| {
            if let Object::String(s) = v {
                Some(s.clone())
            } else {
                None
            }
        })
        .unwrap_or_default();

    let mut command = Vec::new();
    let mut command_deps = Vec::new();
    if let Some(cmd_obj) = VM::get_arg_value(args, "command") {
        let cmd_obj = resolve_command_first(vm, cmd_obj)?;
        collect_command_parts(vm, &cmd_obj, &mut command, &mut command_deps);
    }
    wrap_script_command(&mut command);

    let mut input = Vec::new();
    if let Some(input_obj) = VM::get_arg_value(args, "input") {
        let mut items = Vec::new();
        flatten_objects(input_obj, &mut items);
        for item in items {
            if let Object::ExtractedObjects(objects) = item {
                input.push(format!("<objects:{}>", vm.build_data.input_objects.len()));
                vm.build_data.input_objects.push(objects);
            } else {
                collect_input_parts(vm, &item, &mut input)?;
            }
        }
    }

    let mut depend_files = Vec::new();
    if let Some(files) = VM::get_arg_value(args, "depend_files") {
        collect_input_parts(vm, files, &mut depend_files)?;
    }

    let mut output = Vec::new();
    match VM::get_arg_value(args, "output") {
        Some(Object::Array(arr)) => {
            for item in arr {
                if let Object::String(s) = item {
                    output.push(s.clone());
                }
            }
        }
        Some(Object::String(s)) => {
            output.push(s.clone());
        }
        _ => {}
    }
    // The names and the number of extracted objects aren't known yet, so no output can be named
    // after them or after an input that follows them.
    let is_objects = |input: &String| input.starts_with("<objects:");
    let known_inputs = &input[..input.iter().position(is_objects).map_or(input.len(), |index| index + 1)];
    let output = substitute(&output, known_inputs, &[]).map_err(|error| format!("custom_target '{name}': {error}"))?;
    if output.iter().any(|output| output.contains("<objects:")) {
        return Err(format!("custom_target '{name}': an output can't be named after extracted objects"));
    }
    // A target without a name has that of its first output.
    let name = if name.is_empty() { output.first().cloned().unwrap_or_default() } else { name };

    let capture = VM::get_arg_bool(args, "capture", false);
    let feed = VM::get_arg_bool(args, "feed", false);
    let install = VM::get_arg_bool(args, "install", false);
    let install_dir: Vec<String> = strings_or_false(args, "install_dir").into_iter().map(Option::unwrap_or_default).collect();
    let install_mode = get_install_mode(args, install && install_dir.iter().any(|dir| !dir.is_empty()))?;
    let install_tag = strings_or_false(args, "install_tag");
    let build_by_default = VM::get_arg_bool(args, "build_by_default", install);
    let build_always_stale = VM::get_arg_bool(args, "build_always_stale", false);
    let depfile = VM::get_arg_str(args, "depfile", usize::MAX)
        .map(|depfile| match input.first() {
            Some(first) => depfile.replace("@BASENAME@", &file_stem(first)).replace("@PLAINNAME@", &file_name(first)),
            None => depfile.to_string(),
        });
    let mut ct_depends: Vec<Object> = Vec::new();
    if let Some(depends) = VM::get_arg_value(args, "depends") {
        push_custom_target_depends(depends, &mut ct_depends);
    }
    for dep in command_deps {
        if !ct_depends
            .iter()
            .any(|existing| same_dependency(existing, &dep))
        {
            ct_depends.push(dep);
        }
    }
    let ct_env = env_argument(args)?;

    let id = format!("custom_target:{}@{}", name, vm.current_subdir);
    if vm.build_data.custom_targets.iter().any(|target| target.id == id) {
        return Err(already_exists(&name));
    }
    let subdir = vm.current_subdir.clone();

    let ct = CustomTarget {
        name: name.clone(),
        id: id.clone(),
        command,
        input,
        output: output.clone(),
        depends: ct_depends,
        depend_files,
        depfile,
        capture,
        feed,
        install,
        install_dir,
        install_mode,
        install_tag,
        subproject: vm.subproject_name.clone(),
        build_by_default,
        build_always_stale,
        env: ct_env,
        subdir: subdir.clone(),
    };

    vm.build_data.record_custom_target(ct);

    Ok(Object::CustomTarget(CustomTargetRef {
        name,
        id,
        outputs: output,
        subdir,
    }))
}

/// What the `env` keyword argument changes in the environment of a command.
fn env_argument(args: &[CallArg]) -> Result<EnvChanges, String> {
    VM::get_arg_value(args, "env").map_or(Ok(Vec::new()), |env| env_changes(env, "set", ":"))
}

fn builtin_run_target(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    let positional = VM::get_positional_args(args);
    let name = positional
        .first()
        .and_then(|v| {
            if let Object::String(s) = v {
                Some(s.clone())
            } else {
                None
            }
        })
        .ok_or("run_target requires a name")?;

    let mut command = Vec::new();
    let mut depends = Vec::new();
    let command_value = VM::get_arg_value(args, "command").ok_or("run_target requires 'command'")?;
    collect_command_parts(vm, &resolve_command_first(vm, command_value)?, &mut command, &mut depends);
    if command.is_empty() {
        return Err("run_target: 'command' cannot be empty".to_string());
    }
    wrap_script_command(&mut command);
    if let Some(value) = VM::get_arg_value(args, "depends") {
        push_custom_target_depends(value, &mut depends);
    }
    let env = env_argument(args)?;
    refuse_second_run_target(vm, &name)?;
    Ok(record_run_target(vm, name, command, depends, env))
}

fn builtin_alias_target(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    let positional = VM::get_positional_args(args);
    let Some((Object::String(name), targets)) = positional.split_first() else {
        return Err("alias_target requires a name".to_string());
    };
    if targets.is_empty() {
        return Err("alias_target requires a target".to_string());
    }
    let mut depends = Vec::new();
    for target in targets {
        push_custom_target_depends(target, &mut depends);
    }
    refuse_second_run_target(vm, name)?;
    Ok(record_run_target(vm, name.clone(), Vec::new(), depends, Vec::new()))
}

fn refuse_second_run_target(vm: &VM, name: &str) -> Result<(), String> {
    match vm.build_data.run_targets.iter().any(|target| target.name == name && target.subproject == vm.subproject_name) {
        true => Err(already_exists(name)),
        false => Ok(()),
    }
}

/// Record a target that only runs by name, and return what other targets depend on.
pub(crate) fn record_run_target(
    vm: &mut VM,
    name: String,
    command: Vec<String>,
    depends: Vec<Object>,
    env: EnvChanges,
) -> Object {
    let target = RunTarget {
        name: name.clone(),
        command,
        depends,
        env,
        subdir: vm.current_subdir.clone(),
        subproject: vm.subproject_name.clone(),
    };
    let ninja_name = target.ninja_name();
    vm.build_data.run_targets.push(target);
    Object::CustomTarget(CustomTargetRef {
        name,
        id: format!("run_target:{ninja_name}"),
        outputs: vec![ninja_name],
        subdir: String::new(),
    })
}

fn render_meson_defines(content: &str, values: &[(String, Object)]) -> Result<String, String> {
    let mut rendered = String::new();
    for line in content.split_inclusive('\n') {
        if !line.trim_start().starts_with("#mesondefine") {
            rendered.push_str(line);
            continue;
        }
        let tokens: Vec<&str> = line.split_whitespace().collect();
        if tokens.len() != 2 {
            return Err(format!("#mesondefine does not contain exactly two tokens: {}", line.trim()));
        }
        let name = tokens[1];
        match values.iter().find(|(key, _)| key == name).map(|(_, value)| value) {
            None => rendered.push_str(&format!("/* #undef {name} */\n")),
            Some(Object::Bool(true)) => rendered.push_str(&format!("#define {name}\n")),
            Some(Object::Bool(false)) => rendered.push_str(&format!("#undef {name}\n")),
            Some(Object::Int(value)) => rendered.push_str(&format!("#define {name} {value}\n")),
            Some(Object::String(value)) => {
                rendered.push_str(format!("#define {name} {value}").trim_end());
                rendered.push('\n');
            }
            Some(_) => return Err(format!("#mesondefine argument \"{name}\" is of unknown type")),
        }
    }
    Ok(rendered)
}

// A setup-time output whose bytes have not changed must not dirty its readers.
fn write_configured_file(path: &str, contents: &[u8]) -> std::io::Result<()> {
    if std::fs::read(path).is_ok_and(|existing| existing == contents) {
        return Ok(());
    }
    std::fs::write(path, contents)
}

fn builtin_configure_file(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    // Resolve `input` to an absolute path. Accepts string, files() result, or
    // array thereof (using the first element).
    let input_resolved: Option<(String, bool)> = {
        let val = VM::get_arg_value(args, "input");
        let raw = match val {
            Some(Object::Array(arr)) => arr.first(),
            other => other,
        };
        match raw {
            Some(Object::String(s)) => Some((s.clone(), false)),
            Some(Object::File(f)) => {
                let p = if f.is_built {
                    if f.subdir.is_empty() {
                        format!("{}/{}", vm.build_root, f.path)
                    } else {
                        format!("{}/{}/{}", vm.build_root, f.subdir, f.path)
                    }
                } else if f.subdir.is_empty() {
                    format!("{}/{}", vm.source_root, f.path)
                } else {
                    format!("{}/{}/{}", vm.source_root, f.subdir, f.path)
                };
                Some((p, true))
            }
            _ => None,
        }
    };
    let input = input_resolved
        .as_ref()
        .map(|(p, abs)| if *abs { p.clone() } else { p.clone() });
    let input_is_absolute = input_resolved
        .as_ref()
        .map(|(_, abs)| *abs)
        .unwrap_or(false);
    let output = VM::get_arg_str(args, "output", 0)
        .ok_or("configure_file() requires 'output'")?
        .to_string();
    let configuration = VM::get_arg_value(args, "configuration").cloned();
    let format = VM::get_arg_str(args, "format", usize::MAX)
        .unwrap_or("meson")
        .to_string();
    let output_format = VM::get_arg_str(args, "output_format", usize::MAX)
        .unwrap_or("c")
        .to_string();
    let encoding = VM::get_arg_str(args, "encoding", usize::MAX)
        .unwrap_or("utf-8")
        .to_string();
    let install_flag = match VM::get_arg_value(args, "install") {
        Some(Object::Bool(value)) => Some(*value),
        _ => None,
    };
    let install_dir = VM::get_arg_str(args, "install_dir", usize::MAX).map(String::from);
    let install = install_flag.unwrap_or_else(|| {
        install_dir
            .as_deref()
            .map(|dir| !dir.is_empty())
            .unwrap_or(false)
    });
    let install_tag = install_tag(args);
    let install_mode = get_install_mode(args, install)?;
    let capture = VM::get_arg_bool(args, "capture", false);
    let depfile = VM::get_arg_str(args, "depfile", usize::MAX).map(String::from);
    let copy = VM::get_arg_bool(args, "copy", false);

    let input_paths: Vec<String> = {
        let value = VM::get_arg_value(args, "input");
        let items: Vec<&Object> = match value {
            Some(Object::Array(arr)) => arr.iter().collect(),
            Some(item) => vec![item],
            None => Vec::new(),
        };
        items
            .into_iter()
            .filter_map(|item| match item {
                Object::String(s) => Some(if vm.current_subdir.is_empty() {
                    format!("{}/{}", vm.source_root, s)
                } else {
                    format!("{}/{}/{}", vm.source_root, vm.current_subdir, s)
                }),
                Object::File(f) => Some(if f.is_built {
                    if f.subdir.is_empty() {
                        format!("{}/{}", vm.build_root, f.path)
                    } else {
                        format!("{}/{}/{}", vm.build_root, f.subdir, f.path)
                    }
                } else if f.subdir.is_empty() {
                    format!("{}/{}", vm.source_root, f.path)
                } else {
                    format!("{}/{}/{}", vm.source_root, f.subdir, f.path)
                }),
                _ => None,
            })
            .collect()
    };
    for path in &input_paths {
        vm.add_definition_file(path);
    }
    let output = if input_paths.is_empty() {
        output
    } else {
        substitute_filename_templates(&output, &input_paths)?
    };
    let depfile = match depfile {
        Some(depfile) if !input_paths.is_empty() => {
            Some(substitute_filename_templates(&depfile, &input_paths)?)
        }
        depfile => depfile,
    };

    let mut command = Vec::new();
    if let Some(Object::Array(arr)) = VM::get_arg_value(args, "command") {
        for item in arr {
            match item {
                Object::ExternalProgram(p) => command.push(p.path.clone()),
                Object::File(f) => {
                    if f.is_built {
                        if f.subdir.is_empty() {
                            command.push(format!("{}/{}", vm.build_root, f.path));
                        } else {
                            command.push(format!("{}/{}/{}", vm.build_root, f.subdir, f.path));
                        }
                    } else {
                        if f.subdir.is_empty() {
                            command.push(format!("{}/{}", vm.source_root, f.path));
                        } else {
                            command.push(format!("{}/{}/{}", vm.source_root, f.subdir, f.path));
                        }
                    }
                }
                Object::BuildTarget(t) => {
                    command.push(format!(
                        "{}/{}",
                        vm.build_root,
                        t.outputs.first().map(|s| s.as_str()).unwrap_or(&t.name)
                    ));
                }
                Object::Array(inner) => {
                    for inner_item in inner {
                        match inner_item {
                            Object::File(f) => {
                                if f.is_built {
                                    if f.subdir.is_empty() {
                                        command.push(format!("{}/{}", vm.build_root, f.path));
                                    } else {
                                        command.push(format!(
                                            "{}/{}/{}",
                                            vm.build_root, f.subdir, f.path
                                        ));
                                    }
                                } else {
                                    if f.subdir.is_empty() {
                                        command.push(format!("{}/{}", vm.source_root, f.path));
                                    } else {
                                        command.push(format!(
                                            "{}/{}/{}",
                                            vm.source_root, f.subdir, f.path
                                        ));
                                    }
                                }
                            }
                            _ => command.push(inner_item.to_string_value()),
                        }
                    }
                }
                _ => command.push(item.to_string_value()),
            }
        }
    }

    // Actually generate the output file during setup for configuration/copy modes
    let build_subdir = if vm.current_subdir.is_empty() {
        vm.build_root.clone()
    } else {
        format!("{}/{}", vm.build_root, vm.current_subdir)
    };
    std::fs::create_dir_all(&build_subdir)
        .map_err(|e| format!("configure_file: cannot create directory {build_subdir}: {e}"))?;
    let output_path = format!("{}/{}", build_subdir, output);

    if copy {
        // Copy mode: just copy the input file (preserving mtime)
        if let Some(ref inp) = input {
            let input_path = if input_is_absolute || std::path::Path::new(inp).is_absolute() {
                inp.clone()
            } else if vm.current_subdir.is_empty() {
                format!("{}/{}", vm.source_root, inp)
            } else {
                format!("{}/{}/{}", vm.source_root, vm.current_subdir, inp)
            };
            std::fs::copy(&input_path, &output_path).map_err(|e| {
                format!("configure_file: cannot copy {input_path} to {output_path}: {e}")
            })?;
            if let Ok(meta) = std::fs::metadata(&input_path) {
                if let Ok(mtime) = meta.modified() {
                    if let Ok(f) = std::fs::OpenOptions::new().write(true).open(&output_path) {
                        let _ = f.set_modified(mtime);
                    }
                }
            }
        }
    } else if configuration.is_some() && command.is_empty() {
        // Configuration mode: read input, substitute @VAR@ patterns, write output
        if let Some(ref inp) = input {
            let input_path = if input_is_absolute || std::path::Path::new(inp).is_absolute() {
                inp.clone()
            } else if vm.current_subdir.is_empty() {
                format!("{}/{}", vm.source_root, inp)
            } else {
                format!("{}/{}/{}", vm.source_root, vm.current_subdir, inp)
            };
            let mut content = std::fs::read_to_string(&input_path)
                .map_err(|e| format!("configure_file: cannot read {input_path}: {e}"))?;
            let values: Vec<(String, Object)> = match &configuration {
                Some(Object::ConfigurationData(cfg)) => cfg.values.borrow().iter()
                    .map(|(key, (value, _))| (key.clone(), value.clone())).collect(),
                Some(Object::Dict(dict)) => dict.clone(),
                _ => Vec::new(),
            };
            if format == "meson" {
                content = render_meson_defines(&content, &values)?;
            }
            for (key, value) in &values {
                let pattern = format!("@{}@", key);
                content = content.replace(&pattern, &value.to_string_value());
            }
            write_configured_file(&output_path, content.as_bytes())
                .map_err(|e| format!("configure_file: cannot write {output_path}: {e}"))?;
        } else {
            // No input: emit #define/#undef per configuration value in the
            // C preprocessor (output_format: 'c') or NASM ('nasm') syntax.
            let (mut lines, prefix): (Vec<String>, char) = match output_format.as_str() {
                "nasm" => (
                    vec![
                        "; Autogenerated by the Meson build system.".to_string(),
                        "; Do not edit, your changes will be lost.".to_string(),
                        String::new(),
                    ],
                    '%',
                ),
                _ => (
                    vec![
                        "/*".to_string(),
                        " * Autogenerated by the Meson build system.".to_string(),
                        " * Do not edit, your changes will be lost.".to_string(),
                        " */".to_string(),
                        String::new(),
                        "#pragma once".to_string(),
                        String::new(),
                    ],
                    '#',
                ),
            };
            let mut entries: Vec<(String, Object, Option<String>)> = Vec::new();
            match configuration {
                Some(Object::ConfigurationData(ref cfg)) => {
                    for (k, (v, description)) in cfg.values.borrow().iter() {
                        entries.push((k.clone(), v.clone(), description.clone()));
                    }
                }
                Some(Object::Dict(ref dict)) => {
                    for (k, v) in dict {
                        entries.push((k.clone(), v.clone(), None));
                    }
                }
                _ => {}
            }
            entries.sort_by(|a, b| a.0.cmp(&b.0));
            for (k, v, description) in entries {
                if let Some(description) = description.filter(|text| !text.is_empty()) {
                    if prefix == '%' {
                        lines.push(format!("; {}", description.lines().collect::<Vec<_>>().join("\n; ")));
                    } else {
                        lines.push(format!("/* {description} */"));
                    }
                }
                match v {
                    Object::Bool(true) => lines.push(format!("{prefix}define {k}")),
                    Object::Bool(false) => lines.push(format!("{prefix}undef {k}")),
                    Object::Int(n) => lines.push(format!("{prefix}define {k} {n}")),
                    Object::String(s) => lines.push(format!("{prefix}define {k} {s}")),
                    _ => lines.push(format!("{prefix}define {k} {}", v.to_string_value())),
                }
                lines.push(String::new());
            }
            // Joining the final empty line preserves the trailing blank line.
            lines.push(String::new());
            write_configured_file(&output_path, lines.join("\n").as_bytes())
                .map_err(|e| format!("configure_file: cannot write {output_path}: {e}"))?;
        }
    } else if !command.is_empty() {
        // Command mode: execute command with substitutions
        let mut resolved_command: Vec<String> = Vec::new();
        let input_path = input.as_ref().map(|inp| {
            if input_is_absolute || std::path::Path::new(inp).is_absolute() {
                inp.clone()
            } else if vm.current_subdir.is_empty() {
                format!("{}/{}", vm.source_root, inp)
            } else {
                format!("{}/{}/{}", vm.source_root, vm.current_subdir, inp)
            }
        });
        for arg in &command {
            let mut s = arg.clone();
            if let Some(ref ip) = input_path {
                s = s.replace("@INPUT@", ip);
            }
            s = s.replace("@OUTPUT@", &output_path);
            if let Some(ref inp) = input {
                let name = inp.rsplit('/').next().unwrap_or(inp);
                let basename = Path::new(name)
                    .file_stem()
                    .and_then(|stem| stem.to_str())
                    .unwrap_or(name);
                s = s.replace("@BASENAME@", basename);
                s = s.replace("@PLAINNAME@", name);
            }
            if let Some(ref dep) = depfile {
                s = s.replace("@DEPFILE@", &format!("{}/{}", build_subdir, dep));
            }
            s = s.replace("@SOURCE_ROOT@", &vm.source_root);
            s = s.replace("@BUILD_ROOT@", &vm.build_root);
            s = s.replace(
                "@CURRENT_SOURCE_DIR@",
                &if vm.current_subdir.is_empty() {
                    vm.source_root.clone()
                } else {
                    format!("{}/{}", vm.source_root, vm.current_subdir)
                },
            );
            resolved_command.push(s);
        }
        if !resolved_command.is_empty() {
            vm.add_command_definition_files(&resolved_command, Path::new(&build_subdir));
            let (cmd, cmd_args) = crate::builtins::functions::resolve_script_interp(
                resolved_command[0].clone(),
                resolved_command[1..].to_vec(),
            );
            let command_line = std::iter::once(&cmd).chain(cmd_args.iter())
                .map(|arg| format!("{arg:?}"))
                .collect::<Vec<_>>().join(" ");
            let result = std::process::Command::new(&cmd)
                .args(&cmd_args)
                .current_dir(&build_subdir)
                .env("MESON_BUILD_ROOT", &vm.build_root)
                .env("MESON_SOURCE_ROOT", &vm.source_root)
                .env("MESON_SUBDIR", &vm.current_subdir)
                .output()
                .map_err(|e| format!("configure_file: cannot run {command_line}: {e}"))?;
            if !result.status.success() {
                let stderr = String::from_utf8_lossy(&result.stderr);
                return Err(format!("configure_file: command {command_line} failed with {}: {}", result.status, stderr.trim()));
            }
            if capture {
                write_configured_file(&output_path, &result.stdout)
                    .map_err(|e| format!("configure_file: cannot write {output_path}: {e}"))?;
            }
            if let Some(dep) = &depfile {
                let path = format!("{build_subdir}/{dep}");
                let content = std::fs::read(&path)
                    .map_err(|e| format!("configure_file: cannot read depfile {path}: {e}"))?;
                let reported = ninja::build::depfile::parse(&content)
                    .map_err(|e| format!("configure_file: {path}: {e}"))?;
                for input in reported.ins {
                    let input = std::ffi::OsStr::from_bytes(&input);
                    vm.add_definition_file(Path::new(&build_subdir).join(input));
                }
            }
        }
    }

    vm.build_data.configure_files.push(ConfigureFile {
        input,
        output: output.clone(),
        configuration,
        command,
        format,
        output_format,
        encoding,
        install,
        install_dir,
        install_mode,
        install_tag,
        capture,
        depfile,
        subdir: vm.current_subdir.clone(),
        path: output_path,
        subproject: vm.subproject_name.clone(),
    });

    Ok(Object::File(FileData {
        path: output,
        subdir: vm.current_subdir.clone(),
        is_built: true,
    }))
}

fn substitute_filename_templates(template: &str, inputs: &[String]) -> Result<String, String> {
    match substitute(&[template.to_string()], inputs, &[])?.as_slice() {
        [name] => Ok(name.clone()),
        _ => Err(format!("'{template}' stands for more than one file")),
    }
}

fn builtin_vcs_tag(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    let mut input = Vec::new();
    if let Some(value) = VM::get_arg_value(args, "input") {
        collect_input_parts(vm, value, &mut input)?;
    }
    let output = VM::get_arg_str(args, "output", usize::MAX)
        .ok_or("vcs_tag requires 'output'")?
        .to_string();
    let fallback = VM::get_arg_str(args, "fallback", usize::MAX)
        .map(String::from)
        .unwrap_or_else(|| vm.project.as_ref().map(|p| p.version.clone()).unwrap_or_default());
    let replace_string = VM::get_arg_str(args, "replace_string", usize::MAX)
        .unwrap_or("@VCS_TAG@")
        .to_string();
    let source_dir = if vm.current_subdir.is_empty() {
        vm.source_root.clone()
    } else {
        format!("{}/{}", vm.source_root, vm.current_subdir)
    };

    let install = VM::get_arg_bool(args, "install", false);
    let install_dir = VM::get_arg_str(args, "install_dir", usize::MAX).map(String::from);
    if install && install_dir.is_none() {
        return Err("vcs_tag: \"install_dir\" keyword argument must be set when \"install\" is true.".to_string());
    }

    // As Meson: an explicit command runs as given (its program resolved like
    // find_program); otherwise a git checkout at or above the source directory
    // supplies `git describe`, and without one the fallback is the tag.
    let mut vcs_command = Vec::new();
    let mut depends = Vec::new();
    if let Some(value) = VM::get_arg_value(args, "command") {
        // Without its program the command fails, and the fallback is the tag.
        let value = resolve_command_first(vm, value).unwrap_or_else(|_| value.clone());
        collect_command_parts(vm, &value, &mut vcs_command, &mut depends);
        wrap_script_command(&mut vcs_command);
    } else if Path::new(&source_dir).ancestors().any(|dir| dir.join(".git").exists()) {
        if let Ok(git) = resolve_command_program(vm, "git") {
            collect_command_parts(vm, &git, &mut vcs_command, &mut depends);
            vcs_command.extend(["describe".into(), "--dirty=+".into(), "--always".into()]);
        }
    }

    let mut command = crate::cli::meson_invocation();
    command.extend([
        "--internal".to_string(),
        cli_command_vcstagger!().to_string(),
        "@INPUT0@".to_string(),
        "@OUTPUT0@".to_string(),
        fallback,
        source_dir,
        replace_string,
        "(.*)".to_string(),
    ]);
    command.extend(vcs_command);

    let id = format!("vcs_tag:{}@{}", output, vm.current_subdir);
    let subdir = vm.current_subdir.clone();

    vm.build_data.custom_targets.push(CustomTarget {
        name: format!("vcs_tag_{}", output),
        id: id.clone(),
        command,
        input,
        output: vec![output.clone()],
        depends,
        depend_files: Vec::new(),
        depfile: None,
        capture: false,
        feed: false,
        install,
        install_dir: install_dir.into_iter().collect(),
        install_mode: get_install_mode(args, install)?,
        install_tag: strings_or_false(args, "install_tag"),
        subproject: vm.subproject_name.clone(),
        build_by_default: true,
        build_always_stale: true,
        env: Vec::new(),
        subdir: subdir.clone(),
    });

    Ok(Object::CustomTarget(CustomTargetRef {
        name: format!("vcs_tag_{}", output),
        id,
        outputs: vec![output],
        subdir,
    }))
}

fn builtin_install_headers(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    let install_dir = VM::get_arg_str(args, "install_dir", usize::MAX).map(String::from);
    let subdir = VM::get_arg_str(args, "subdir", usize::MAX).map(String::from);
    if install_dir.is_some() && subdir.is_some() {
        return Err(
            "install_headers: cannot specify both \"install_dir\" and \"subdir\". Use only \"install_dir\"."
                .to_string(),
        );
    }
    let mut headers = install_declaration(vm, args)?;
    // With `install_dir`, Meson does not keep the path.
    headers.preserve_path &= install_dir.is_none();
    headers.install_dir = install_dir
        .unwrap_or_else(|| crate::options::builtin_string(&vm.options, "includedir"));
    if let Some(subdir) = subdir {
        headers.install_dir = crate::options::join_install_path(&headers.install_dir, &subdir);
    }
    headers.install_mode = get_install_mode(args, !headers.sources.is_empty())?;
    vm.build_data.install_headers.push(headers);
    Ok(Object::None)
}

fn builtin_install_data(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    let mut data = install_declaration(vm, args)?;
    if let Some(sources) = VM::get_arg_value(args, "sources") {
        collect_install_sources(vm, sources, &mut data.sources)?;
    }
    data.install_dir = VM::get_arg_str(args, "install_dir", usize::MAX)
        .map(String::from)
        .unwrap_or_else(|| {
            let project_name = vm
                .project
                .as_ref()
                .map(|project| project.name.clone())
                .unwrap_or_default();
            crate::options::join_install_path(
                &crate::options::builtin_string(&vm.options, "datadir"),
                &project_name,
            )
        });
    data.rename = VM::get_arg_string_array(args, "rename");
    if !data.rename.is_empty() && data.rename.len() != data.sources.len() {
        return Err(
            "\"rename\" and \"sources\" argument lists must be the same length if \"rename\" is given."
                .to_string(),
        );
    }
    data.install_mode = get_install_mode(args, !data.sources.is_empty())?;
    vm.build_data.install_data.push(data);
    Ok(Object::None)
}

fn builtin_install_subdir(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    let Some(Object::String(directory)) = VM::get_positional_args(args).first().copied() else {
        return Err("install_subdir requires directory name".to_string());
    };
    let mut data = install_options(vm, args);
    data.sources.push(InstallSource {
        path: target_output_path(&vm.source_root, &vm.current_subdir, directory),
        name: directory.clone(),
    });
    data.install_dir = VM::get_arg_str(args, "install_dir", usize::MAX)
        .ok_or("install_subdir requires install_dir")?
        .to_string();
    data.strip_directory = VM::get_arg_bool(args, "strip_directory", false);
    data.exclude_files = VM::get_arg_string_array(args, "exclude_files");
    data.exclude_directories = VM::get_arg_string_array(args, "exclude_directories");
    data.install_mode = get_install_mode(args, !data.sources.is_empty())?;
    vm.build_data.install_subdirs.push(data);
    Ok(Object::None)
}

fn builtin_install_man(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    let mut data = install_declaration(vm, args)?;
    data.install_dir =
        VM::get_arg_str(args, "install_dir", usize::MAX).map(String::from).unwrap_or_default();
    data.locale = VM::get_arg_str(args, "locale", usize::MAX).map(String::from);
    data.install_mode = get_install_mode(args, !data.sources.is_empty())?;
    vm.build_data.install_man.push(data);
    Ok(Object::None)
}

/// What every function that installs files takes.
fn install_declaration(vm: &VM, args: &[CallArg]) -> Result<InstallData, String> {
    let mut data = install_options(vm, args);
    for arg in VM::get_positional_args(args) {
        collect_install_sources(vm, arg, &mut data.sources)?;
    }
    Ok(data)
}

fn install_options(vm: &VM, args: &[CallArg]) -> InstallData {
    InstallData {
        install_tag: install_tag(args),
        preserve_path: VM::get_arg_bool(args, "preserve_path", false),
        follow_symlinks: match VM::get_arg_value(args, "follow_symlinks") {
            Some(Object::Bool(follow)) => Some(*follow),
            _ => None,
        },
        subproject: vm.subproject_name.clone(),
        ..InstallData::default()
    }
}

fn install_tag(args: &[CallArg]) -> Option<String> {
    VM::get_arg_str(args, "install_tag", usize::MAX).map(String::from)
}

/// A string, `false`, or a list of these, with `None` for `false`.
fn strings_or_false(args: &[CallArg], name: &str) -> Vec<Option<String>> {
    let items = match VM::get_arg_value(args, name) {
        Some(Object::Array(items)) => items.as_slice(),
        Some(item) => std::slice::from_ref(item),
        None => &[],
    };
    items
        .iter()
        .filter_map(|item| match item {
            Object::String(value) => Some(Some(value.clone())),
            Object::Bool(false) => Some(None),
            _ => None,
        })
        .collect()
}

pub(crate) fn get_install_mode(args: &[CallArg], installed: bool) -> Result<Option<Vec<String>>, String> {
    // The install plan currently stores permissions only. Check the raw
    // positions before conversion: an empty string is an explicit owner or
    // group, whereas False leaves that setting unchanged.
    if installed && let Some(Object::Array(items)) = VM::get_arg_value(args, "install_mode") {
        if items.len() > 3 {
            return Err("install_mode may have at most 3 elements".to_string());
        }
        for (slot, item) in items.iter().skip(1).enumerate() {
            let component = if slot == 0 { "owner" } else { "group" };
            match item {
                Object::Bool(false) => {},
                Object::String(_) | Object::Int(_) => return Err(format!(
                    "install_mode {component} is not supported; use false to leave it unchanged"
                )),
                _ => return Err(format!(
                    "install_mode {component} must be a string, number, or false"
                )),
            }
        }
    }
    let mode = match VM::get_arg_value(args, "install_mode") {
        Some(Object::Array(items)) => items
            .iter()
            .filter_map(|item| match item {
                Object::String(value) => Some(value.clone()),
                Object::Int(value) => Some(value.to_string()),
                // Keeps its place, for a mode that sets only the owner.
                Object::Bool(false) => Some(String::new()),
                _ => None,
            })
            .collect(),
        Some(Object::String(value)) => vec![value.clone()],
        _ => Vec::new(),
    };
    Ok(if mode.is_empty() { None } else { Some(mode) })
}

fn collect_install_sources(vm: &VM, obj: &Object, sources: &mut Vec<InstallSource>) -> Result<(), String> {
    match obj {
        Object::String(name) => sources.push(InstallSource { path: named_source(vm, name)?, name: name.clone() }),
        Object::File(file) => sources.push(InstallSource {
            path: resolved_file_path(vm, file),
            name: file.path.clone(),
        }),
        Object::Array(items) => {
            for item in items {
                collect_install_sources(vm, item, sources)?;
            }
        }
        _ => {}
    }
    Ok(())
}

fn builtin_install_emptydir(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    for arg in VM::get_positional_args(args) {
        if let Object::String(path) = arg {
            vm.build_data.install_empty_dirs.push(EmptyDirData {
                path: path.clone(),
                install_mode: get_install_mode(args, true)?,
                install_tag: install_tag(args),
                subproject: vm.subproject_name.clone(),
            });
        }
    }
    Ok(Object::None)
}

fn builtin_install_symlink(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    let positional = VM::get_positional_args(args);
    let name = positional
        .first()
        .and_then(|v| {
            if let Object::String(s) = v {
                Some(s.clone())
            } else {
                None
            }
        })
        .ok_or("install_symlink requires a name")?;
    let pointing_to = VM::get_arg_str(args, "pointing_to", usize::MAX)
        .ok_or("install_symlink requires 'pointing_to'")?
        .to_string();
    let install_dir = VM::get_arg_str(args, "install_dir", usize::MAX)
        .ok_or("install_symlink requires 'install_dir'")?
        .to_string();

    vm.build_data.install_symlinks.push(SymlinkData {
        name,
        target: pointing_to,
        install_dir,
        install_tag: install_tag(args),
        subproject: vm.subproject_name.clone(),
    });
    Ok(Object::None)
}

fn builtin_test_or_bench(
    vm: &mut VM,
    args: &[CallArg],
    is_benchmark: bool,
) -> Result<Object, String> {
    if args.iter().any(|arg| is_disabled(&arg.value)) {
        return Ok(Object::Disabler);
    }
    let protocol = VM::get_arg_str(args, "protocol", usize::MAX).unwrap_or("exitcode");
    let test = test_definition(vm, args, protocol, !is_benchmark)?;
    if is_benchmark {
        vm.build_data.benchmarks.push(test);
    } else {
        vm.build_data.tests.push(test);
    }
    Ok(Object::None)
}

fn is_disabled(value: &Object) -> bool {
    match value {
        Object::Disabler => true,
        Object::Array(items) => items.iter().any(is_disabled),
        _ => false,
    }
}

/// Reads the arguments that `test()`, `benchmark()` and `rust.test()` share.
pub(crate) fn test_definition(
    vm: &VM,
    args: &[CallArg],
    protocol: &str,
    parallel: bool,
) -> Result<TestDef, String> {
    // files() returns an array, which Meson flattens into the arguments.
    let mut positional = Vec::new();
    for arg in VM::get_positional_args(args) {
        flatten_objects(arg, &mut positional);
    }
    let (name, exe) = match &positional[..] {
        [Object::String(name), exe] => (name.replace(':', "_"), exe),
        _ => return Err("test/benchmark requires a name and an executable".to_string()),
    };
    let workdir = VM::get_arg_str(args, "workdir", usize::MAX).map(String::from);
    if workdir.as_ref().is_some_and(|dir| !dir.starts_with('/')) {
        return Err("test keyword argument 'workdir' must be an absolute path".to_string());
    }

    let mut depends = Vec::new();
    let command = match exe {
        Object::ExternalProgram(program) if !program.found => {
            return Err("Tried to use not-found external program as test exe".to_string());
        }
        Object::ExternalProgram(program) => program_command(&program.path),
        Object::File(file) => program_command(&resolved_file_path(vm, file)),
        Object::BuildTarget(_) | Object::CustomTarget(_) | Object::CustomTargetIndex(..) => {
            depends.push(exe.clone());
            target_outputs(exe).into_iter().take(1).map(|output| format!("{}/{output}", vm.build_root)).collect()
        }
        other => return Err(format!("test/benchmark can't run a value of type {}", other.type_name())),
    };
    if command.is_empty() {
        return Err(format!("the program of test '{name}' has no output"));
    }
    let mut for_host = matches!(exe, Object::File(_)) || is_host_program(vm, exe);
    let mut test_args = Vec::new();
    if let Some(value) = VM::get_arg_value(args, "args") {
        for_host |= is_host_program(vm, value);
        push_test_arg(vm, value, workdir.as_deref(), &mut test_args, &mut depends)?;
    }
    if let Some(value) = VM::get_arg_value(args, "depends") {
        push_test_depends(value, &mut depends)?;
    }

    let expected_fail = match (VM::get_arg_value(args, "should_fail"), VM::get_arg_value(args, "expected_fail")) {
        (Some(_), Some(_)) => return Err("Tried to use both 'should_fail' and 'expected_fail'".to_string()),
        (Some(Object::Bool(fail)), None) | (None, Some(Object::Bool(fail))) => *fail,
        _ => false,
    };
    let project = test_project(vm);
    let project_suite = project.replace([' ', ':'], "_");
    let mut suite: Vec<String> = VM::get_arg_string_array(args, "suite")
        .iter()
        .map(|suite| if suite.is_empty() { project_suite.clone() } else { format!("{project_suite}:{suite}") })
        .collect();
    if suite.is_empty() {
        suite.push(project_suite);
    }
    Ok(TestDef {
        name,
        project,
        exe: exe.clone(),
        for_host,
        command,
        args: test_args,
        env: VM::get_arg_value(args, "env").map_or(Ok(Vec::new()), |env| env_changes(env, "set", ":"))?,
        expected_fail,
        expected_exitcode: match VM::get_arg_value(args, "expected_exitcode") {
            Some(Object::Int(code)) => Some(*code),
            _ => None,
        },
        timeout: VM::get_arg_int(args, "timeout", 30),
        workdir,
        protocol: Protocol::from_name(protocol).ok_or_else(|| format!("unknown test protocol '{protocol}'"))?,
        priority: VM::get_arg_int(args, "priority", 0),
        suite,
        depends,
        is_parallel: parallel && VM::get_arg_bool(args, "is_parallel", true),
        verbose: VM::get_arg_bool(args, "verbose", false),
    })
}

/// Whether a value is or holds a program that isn't for the build machine.
fn is_host_program(vm: &VM, value: &Object) -> bool {
    match value {
        Object::Array(items) => items.iter().any(|item| is_host_program(vm, item)),
        Object::BuildTarget(target) => {
            vm.build_data.targets.iter().any(|full| full.id == target.id && !full.native)
        }
        Object::ExternalProgram(_) => true,
        _ => false,
    }
}

/// What tests and test setups call the current project.
fn test_project(vm: &VM) -> String {
    if vm.is_subproject {
        vm.subproject_name.clone()
    } else {
        vm.project.as_ref().map(|project| project.name.clone()).unwrap_or_default()
    }
}

/// The outputs of a target, relative to the build directory.
pub(crate) fn target_outputs(target: &Object) -> Vec<String> {
    let (subdir, outputs) = match target {
        Object::BuildTarget(target) => (&target.subdir, &target.outputs[..]),
        Object::CustomTarget(target) => (&target.subdir, &target.outputs[..]),
        Object::CustomTargetIndex(target, index) => {
            (&target.subdir, target.outputs.get(*index).map(std::slice::from_ref).unwrap_or_default())
        }
        _ => return Vec::new(),
    };
    outputs
        .iter()
        .map(|output| if subdir.is_empty() { output.clone() } else { format!("{subdir}/{output}") })
        .collect()
}

/// A script that isn't executable runs through the interpreter it names.
fn program_command(path: &str) -> Vec<String> {
    if crate::tool_path::find(path.as_ref(), None).is_some() {
        return vec![path.to_string()];
    }
    let (interpreter, args) = resolve_script_interp(path.to_string(), Vec::new());
    std::iter::once(interpreter).chain(args).collect()
}

fn push_test_arg(
    vm: &VM,
    value: &Object,
    workdir: Option<&str>,
    test_args: &mut Vec<String>,
    depends: &mut Vec<Object>,
) -> Result<(), String> {
    match value {
        Object::Array(items) => {
            for item in items {
                push_test_arg(vm, item, workdir, test_args, depends)?;
            }
        }
        Object::String(arg) => test_args.push(arg.clone()),
        Object::File(file) => {
            let path = resolved_file_path(vm, file);
            let in_source = path.strip_prefix(&format!("{}/", vm.source_root)).filter(|_| !file.is_built);
            test_args.push(match in_source {
                Some(relative) => {
                    let to_source = crate::backend::relative_directory(&vm.build_root, &vm.source_root);
                    format!("{}/{to_source}/{relative}", vm.build_root)
                }
                None => path,
            });
        }
        Object::ExternalProgram(program) => test_args.extend(program_command(&program.path)),
        Object::BuildTarget(_) | Object::CustomTarget(_) | Object::CustomTargetIndex(..) => {
            depends.push(value.clone());
            let is_program = matches!(value, Object::BuildTarget(target) if target.target_type == "executable");
            test_args.extend(target_outputs(value).into_iter().map(|output| match workdir {
                Some(dir) => match crate::backend::relative_directory(dir, &vm.build_root).as_str() {
                    "." => output,
                    to_build => format!("{to_build}/{output}"),
                },
                // Without a directory the test would look for the program on PATH.
                None if is_program && !output.contains('/') => format!("./{output}"),
                None => output,
            }));
        }
        other => return Err(format!("Bad object in test command: {}", other.type_name())),
    }
    Ok(())
}

fn push_test_depends(value: &Object, depends: &mut Vec<Object>) -> Result<(), String> {
    match value {
        Object::Array(items) => items.iter().try_for_each(|item| push_test_depends(item, depends))?,
        Object::BuildTarget(_) | Object::CustomTarget(_) | Object::CustomTargetIndex(..) => depends.push(value.clone()),
        Object::BothLibraries(preferred, _) => push_test_depends(preferred, depends)?,
        Object::ExternalProgram(_) => {}
        other => return Err(format!("{} not allowed as a dependency for test", other.type_name())),
    }
    Ok(())
}

/// Environment changes from an environment() object, `'NAME=value'`, a list
/// of those, or a dictionary whose values may be lists.
fn env_changes(value: &Object, method: &str, separator: &str) -> Result<EnvChanges, String> {
    let change = |value: String| match method {
        "set" => Ok(EnvOp::Set(value)),
        "prepend" => Ok(EnvOp::Prepend(value, separator.to_string())),
        "append" => Ok(EnvOp::Append(value, separator.to_string())),
        other => Err(format!("unknown environment method '{other}'")),
    };
    match value {
        Object::Environment(env) => Ok(env.values.borrow().clone()),
        Object::String(assignment) => {
            let (name, value) = assignment
                .split_once('=')
                .ok_or_else(|| format!("environment entry '{assignment}' is not NAME=value"))?;
            Ok(vec![(name.to_string(), change(value.to_string())?)])
        }
        Object::Array(items) => {
            let changes: Vec<EnvChanges> =
                items.iter().map(|item| env_changes(item, method, separator)).collect::<Result<_, _>>()?;
            Ok(changes.concat())
        }
        Object::Dict(entries) => entries
            .iter()
            .map(|(name, value)| {
                let value = match value {
                    Object::Array(items) => {
                        items.iter().map(Object::to_string_value).collect::<Vec<_>>().join(separator)
                    }
                    value => value.to_string_value(),
                };
                Ok((name.clone(), change(value)?))
            })
            .collect(),
        other => Err(format!("environment can't be made from a value of type {}", other.type_name())),
    }
}

fn builtin_test(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    builtin_test_or_bench(vm, args, false)
}

fn builtin_benchmark(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    builtin_test_or_bench(vm, args, true)
}

fn builtin_subdir(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    let positional = VM::get_positional_args(args);
    let dir = positional
        .first()
        .and_then(|v| {
            if let Object::String(s) = v {
                Some(s.clone())
            } else {
                None
            }
        })
        .ok_or("subdir() requires directory name")?;

    // Check if_found kwarg
    if let Some(if_found) = VM::get_arg_value(args, "if_found") {
        match &if_found {
            Object::Dependency(dep) if !dep.found => return Ok(Object::None),
            Object::Array(arr) => {
                for item in arr {
                    if let Object::Dependency(dep) = item {
                        if !dep.found {
                            return Ok(Object::None);
                        }
                    }
                }
            }
            _ => {}
        }
    }

    // Save current state
    let old_subdir = vm.current_subdir.clone();
    let new_subdir = if old_subdir.is_empty() {
        dir.clone()
    } else {
        format!("{}/{}", old_subdir, dir)
    };

    // Read and execute the meson.build in the subdirectory
    let subdir_build = format!("{}/{}/meson.build", vm.source_root, new_subdir);
    let source = std::fs::read_to_string(&subdir_build)
        .map_err(|e| format!("Cannot read {}: {}", subdir_build, e))?;
    vm.add_definition_file(&subdir_build);

    vm.current_subdir = new_subdir;
    create_build_subdir(vm)?;

    // Parse and execute
    let mut lexer = crate::lexer::Lexer::new(&source);
    let tokens = lexer
        .tokenize()
        .map_err(|e| format!("In {}: {}", subdir_build, e))?;
    let mut parser = crate::parser::Parser::new(tokens);
    let program = parser
        .parse()
        .map_err(|e| format!("In {}: {}", subdir_build, e))?;
    let mut compiler = crate::compiler::Compiler::new();
    compiler
        .compile(&program)
        .map_err(|e| format!("In {}: {}", subdir_build, e))?;
    match vm.execute(&compiler.chunk) {
        Ok(_) => {}
        Err(e) if e == "SUBDIR_DONE" => {
            // subdir_done() was called, stop processing this subdir
        }
        Err(e) => return Err(format!("In {}: {}", subdir_build, e)),
    }

    // Restore
    vm.current_subdir = old_subdir;
    Ok(Object::None)
}

/// Creates the current directory in the build tree, as Meson does when it enters one. An
/// `include_directories()` entry adds its build directory to the compile commands only where that
/// exists, so without this a first setup leaves out the directories of generated headers.
fn create_build_subdir(vm: &VM) -> Result<(), String> {
    let dir = Path::new(&vm.build_root).join(&vm.current_subdir);
    std::fs::create_dir_all(&dir).map_err(|e| format!("Cannot create {}: {e}", dir.display()))
}

/// The `wrap_mode` builtin option (`default` unless the user set it).
fn wrap_mode_option(vm: &VM) -> String {
    match vm.options.get("wrap_mode") {
        Some(Object::String(mode)) => mode.clone(),
        _ => "default".to_string(),
    }
}

fn run_subproject_file(vm: &mut VM, build_file: &str) -> Result<(), String> {
    let source = std::fs::read_to_string(build_file)
        .map_err(|e| format!("Cannot read {}: {}", build_file, e))?;
    vm.add_definition_file(build_file);
    let mut lexer = crate::lexer::Lexer::new(&source);
    let tokens = lexer.tokenize()?;
    let mut parser = crate::parser::Parser::new(tokens);
    let program = parser.parse()?;
    let mut compiler_obj = crate::compiler::Compiler::new();
    compiler_obj.compile(&program)?;
    vm.execute(&compiler_obj.chunk).map(|_| ())
}

fn load_project_options(vm: &mut VM) -> Result<Vec<crate::options::OptionDef>, String> {
    let Some(path) = crate::options::option_file_path(&vm.project_source_dir())? else {
        return Ok(Vec::new());
    };
    vm.add_definition_file(&path);
    crate::options::parse_option_file(&path)
}

fn builtin_subproject(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    let positional = VM::get_positional_args(args);
    let name = positional
        .first()
        .and_then(|v| {
            if let Object::String(s) = v {
                Some(s.clone())
            } else {
                None
            }
        })
        .ok_or("subproject() requires project name")?;

    let required = match VM::get_arg_value(args, "required") {
        Some(Object::Bool(b)) => *b,
        Some(Object::Feature(FeatureState::Enabled)) => true,
        Some(Object::Feature(FeatureState::Auto)) => false,
        Some(Object::Feature(FeatureState::Disabled)) => {
            let sp = Object::Subproject(SubprojectData {
                name: name.clone(),
                version: String::new(),
                found: false,
                variables: HashMap::new(),
            });
            vm.build_data.subprojects.insert(name, sp.clone());
            return Ok(sp);
        }
        _ => true,
    };

    // Check if already loaded
    if let Some(sp) = vm.build_data.subprojects.get(&name) {
        return Ok(sp.clone());
    }

    // Always resolve subprojects relative to the top-level source root
    let subproject_dir = vm.top_subproject_dir.clone();
    let subproject_path = format!("{}/{}/{}", vm.source_root, subproject_dir, name);
    let build_file = format!("{}/meson.build", subproject_path);

    // Track the actual subproject path (may differ from default if found in nested location)
    let mut subproject_path = subproject_path;
    let mut build_file = build_file;

    if !Path::new(&build_file).exists() {
        // Try to download via wrap
        let wrap_file = format!("{}/{}/{}.wrap", vm.source_root, subproject_dir, name);
        if Path::new(&wrap_file).exists() {
            // First, see if the wrap declares a different directory that already
            // exists on disk (e.g. pre-extracted source) - avoids re-downloading.
            let wrap_dir_name = std::fs::read_to_string(&wrap_file).ok().and_then(|c| {
                c.lines()
                    .find(|l| l.trim().starts_with("directory"))
                    .and_then(|l| l.find('=').map(|i| l[i + 1..].trim().to_string()))
            });
            let mut already_present = false;
            if let Some(ref dir_name) = wrap_dir_name {
                let alt_path = format!("{}/{}/{}", vm.source_root, subproject_dir, dir_name);
                let alt_build = format!("{}/meson.build", alt_path);
                if Path::new(&alt_build).exists() {
                    subproject_path = alt_path;
                    build_file = alt_build;
                    already_present = true;
                }
            }
            if !already_present {
                let wrap_mode = wrap_mode_option(vm);
                crate::wrap::download_wrap(&wrap_file, &subproject_path, &wrap_mode)?;
                // Check if wrap file specifies a different directory name
                if !Path::new(&build_file).exists() {
                    if let Some(dir_name) = wrap_dir_name {
                        let alt_path =
                            format!("{}/{}/{}", vm.source_root, subproject_dir, dir_name);
                        let alt_build = format!("{}/meson.build", alt_path);
                        if Path::new(&alt_build).exists() {
                            subproject_path = alt_path;
                            build_file = alt_build;
                        }
                    }
                }
            }
        } else {
            // Try to find in nested subproject directories (sub-subprojects)
            // Recursively search subprojects/*/subprojects/... for the subproject
            let mut found_nested = false;
            fn find_nested_subproject(
                base: &str,
                name: &str,
                depth: u32,
                wrap_mode: &str,
            ) -> Option<(String, String)> {
                if depth > 5 {
                    return None;
                }
                if let Ok(entries) = std::fs::read_dir(base) {
                    for entry in entries.flatten() {
                        let p = entry.path();
                        if p.is_dir() {
                            // Check for direct meson.build
                            let nested = format!("{}/subprojects/{}", p.display(), name);
                            let nested_build = format!("{}/meson.build", nested);
                            if Path::new(&nested_build).exists() {
                                return Some((nested, nested_build));
                            }
                            // Check for wrap file
                            let nested_wrap = format!("{}/subprojects/{}.wrap", p.display(), name);
                            if Path::new(&nested_wrap).exists() {
                                // Read wrap to check for directory key
                                let wrap_dir_name =
                                    std::fs::read_to_string(&nested_wrap).ok().and_then(|c| {
                                        c.lines()
                                            .find(|l| l.trim().starts_with("directory"))
                                            .and_then(|l| {
                                                l.find('=').map(|i| l[i + 1..].trim().to_string())
                                            })
                                    });
                                let sp_dir_name = wrap_dir_name.as_deref().unwrap_or(name);
                                let nested_sp =
                                    format!("{}/subprojects/{}", p.display(), sp_dir_name);
                                // Also pass the non-directory path for download
                                let download_dest = format!("{}/subprojects/{}", p.display(), name);
                                let _ = crate::wrap::download_wrap(&nested_wrap, &download_dest, wrap_mode);
                                let nb = format!("{}/meson.build", nested_sp);
                                if Path::new(&nb).exists() {
                                    return Some((nested_sp, nb));
                                }
                            }
                            // Recurse into this directory's subprojects
                            let sub_sp = format!("{}/subprojects", p.display());
                            if Path::new(&sub_sp).is_dir() {
                                if let Some(found) =
                                    find_nested_subproject(&sub_sp, name, depth + 1, wrap_mode)
                                {
                                    return Some(found);
                                }
                            }
                        }
                    }
                }
                None
            }
            let wrap_mode = wrap_mode_option(vm);
            let sp_base = format!("{}/{}", vm.source_root, subproject_dir);
            if let Some((nested_path, nested_build_file)) =
                find_nested_subproject(&sp_base, &name, 0, &wrap_mode)
            {
                subproject_path = nested_path;
                build_file = nested_build_file;
                found_nested = true;
            }
            if !found_nested {
                if required {
                    return Err(format!("Subproject '{}' not found", name));
                } else {
                    let sp = Object::Subproject(SubprojectData {
                        name: name.clone(),
                        version: String::new(),
                        found: false,
                        variables: HashMap::new(),
                    });
                    vm.build_data.subprojects.insert(name, sp.clone());
                    return Ok(sp);
                }
            }
        }
    }

    // Save and set up subproject state
    let old_build_data = vm.build_data.clone();
    let old_configured_project_options = vm.configured_project_options.clone();
    let old_yielded_project_options = std::mem::take(&mut vm.yielded_project_options);
    let old_subdir = vm.current_subdir.clone();
    let old_project_subdir = vm.project_subdir.clone();
    let old_project = vm.project.clone();
    let old_vars = vm.variables.clone();
    let old_is_subproject = vm.is_subproject;
    let old_subproject_name = std::mem::replace(&mut vm.subproject_name, name.clone());
    let old_options = vm.options.clone();
    let old_caller_option_keys = vm.caller_option_keys.clone();

    // Every path of a subproject is relative to the top directories, like those of
    // subdir(), so that nothing it names is looked up in its parent.
    vm.project_subdir = subproject_path
        .strip_prefix(&format!("{}/", vm.source_root))
        .unwrap_or(&subproject_path)
        .to_string();
    vm.current_subdir = vm.project_subdir.clone();
    create_build_subdir(vm)?;
    vm.variables = HashMap::new();
    vm.is_subproject = true;

    // Initialize subproject options: start fresh but inherit known built-in/base options.
    // This prevents parent project-specific options from leaking into the subproject.
    {
        let mut new_options = HashMap::new();
        let builtin_options = [
            "prefix",
            "bindir",
            "libdir",
            "libexecdir",
            "includedir",
            "datadir",
            "mandir",
            "infodir",
            "localedir",
            "sysconfdir",
            "localstatedir",
            "sharedstatedir",
            "sbindir",
            "buildtype",
            "debug",
            "optimization",
            "warning_level",
            "werror",
            "default_library",
            "strip",
            "unity",
            "unity_size",
            "layout",
            "wrap_mode",
            "pkg_config_path",
            "cmake_prefix_path",
            "auto_features",
            "backend",
            "install_umask",
            "stdsplit",
            "errorlogs",
            "c_std",
            "cpp_std",
            "cpp_eh",
            "cpp_rtti",
            "cpp_debugstl",
        ];
        // Keep built-in options
        for key in &builtin_options {
            if let Some(val) = vm.options.get(*key) {
                new_options.insert(key.to_string(), val.clone());
            }
        }
        // Keep base options (b_*)
        for (k, v) in &vm.options {
            if k.starts_with("b_") {
                new_options.insert(k.clone(), v.clone());
            }
        }
        // CFLAGS and c_args, and those of the other languages, hold for the whole build.
        for language in ["c", "cpp", "objc", "objcpp", "rust"] {
            for key in [format!("{language}_args"), format!("{language}_link_args")] {
                if let Some(value) = vm.options.get(&key) {
                    new_options.insert(key, value.clone());
                }
            }
        }
        // Keep prefixed options destined for deeper subprojects
        let prefix_check = format!("{}:", name);
        for (k, v) in &vm.options {
            if k.starts_with(&prefix_check) {
                new_options.insert(k.clone(), v.clone());
            }
        }
        vm.options = new_options;
    }

    // Load subproject options
    let defs = load_project_options(vm);
    if let Ok(defs) = &defs {
        for def in defs {
            if def.yield_to_parent {
                // Check if parent has the same option with compatible type
                if let Some(parent_val) = old_options.get(&def.name) {
                    let types_compatible = match (&def.opt_type[..], parent_val) {
                        ("boolean", Object::Bool(_)) => true,
                        ("integer", Object::Int(_)) => true,
                        ("string", Object::String(_)) => true,
                        ("combo", Object::String(_)) => true,
                        ("array", Object::Array(_)) => true,
                        ("feature", Object::Feature(_)) => true,
                        // string and combo are interchangeable
                        ("string", Object::Feature(_)) => false,
                        ("combo", Object::Feature(_)) => false,
                        _ => false,
                    };
                    if types_compatible {
                        if let std::collections::hash_map::Entry::Vacant(entry) = vm.options.entry(def.name.clone()) {
                            entry.insert(parent_val.clone());
                            vm.yielded_project_options.insert(def.name.clone());
                        }
                        continue;
                    }
                    // Types don't match — fall through to use subproject's own default
                }
            }
            // Handle deprecated option renaming
            if let Some(crate::options::DeprecatedInfo::Renamed(ref new_name)) = def.deprecated {
                // This option was renamed — if the old option was set, apply to new name
                if let Some(val) = vm.options.get(&def.name).cloned() {
                    vm.options.entry(new_name.clone()).or_insert(val);
                }
            }
            // Use subproject's own default for non-yielding options
            vm.options.entry(def.name.clone()).or_insert_with(|| def.default_value.clone());
        }
    }

    // Apply parent options for this subproject (e.g., "subproject_name:opt=val")
    let prefix = format!("{}:", name);
    let parent_opts: Vec<(String, Object)> = old_project
        .as_ref()
        .map(|p| {
            p.default_options
                .iter()
                .filter_map(|opt_str| {
                    if let Some(eq_pos) = opt_str.find('=') {
                        let key = opt_str[..eq_pos].trim();
                        if key.starts_with(&prefix) {
                            let sub_key = key[prefix.len()..].to_string();
                            let val = opt_str[eq_pos + 1..].trim();
                            Some((sub_key, crate::options::parse_option_value(val)))
                        } else {
                            None
                        }
                    } else {
                        None
                    }
                })
                .collect::<Vec<_>>()
        })
        .unwrap_or_default();

    for (key, val) in parent_opts {
        vm.yielded_project_options.remove(&key);
        vm.options.insert(key, val);
    }

    // Also extract prefixed options from the parent's vm.options
    // (for options passed via subproject() kwargs to nested subprojects)
    let prefixed_from_parent: Vec<(String, Object)> = old_options
        .iter()
        .filter_map(|(k, v)| {
            if k.starts_with(&prefix) {
                Some((k[prefix.len()..].to_string(), v.clone()))
            } else {
                None
            }
        })
        .collect();
    for (key, val) in prefixed_from_parent {
        vm.yielded_project_options.remove(&key);
        vm.options.insert(key, val);
    }

    // Apply default_options from subproject() call kwargs
    let mut sub_default_options = VM::get_arg_string_array(args, "default_options");
    // Also handle single string form (e.g., subproject('x', default_options: 'opt=val'))
    if sub_default_options.is_empty() {
        if let Some(Object::String(s)) = VM::get_arg_value(args, "default_options") {
            sub_default_options.push(s.clone());
        }
    }
    for opt_str in &sub_default_options {
        if let Some(eq_pos) = opt_str.find('=') {
            let key = opt_str[..eq_pos].trim().to_string();
            let val = opt_str[eq_pos + 1..].trim();
            let obj = crate::options::parse_option_value(val);
            vm.yielded_project_options.remove(&key);
            vm.options.insert(key, obj);
        }
    }
    // Also handle dict form for subproject() kwargs
    if sub_default_options.is_empty() {
        if let Some(Object::Dict(entries)) = VM::get_arg_value(args, "default_options") {
            for (k, v) in entries {
                let val_str = match v {
                    Object::Bool(b) => b.to_string(),
                    Object::Int(n) => n.to_string(),
                    Object::String(s) => s.clone(),
                    other => other.to_display_string(),
                };
                vm.yielded_project_options.remove(k);
                vm.options
                    .insert(k.clone(), crate::options::parse_option_value(&val_str));
            }
        }
    }

    // Build the set of option keys explicitly set by the caller (parent prefixed + subproject() kwargs).
    // These should NOT be overridden by the subproject's own project() default_options.
    {
        let mut caller_keys = std::collections::HashSet::new();
        // Keys from parent prefixed options (e.g., "sub:opt=val" in parent's default_options)
        if let Some(ref proj) = old_project {
            for opt_str in &proj.default_options {
                if let Some(eq_pos) = opt_str.find('=') {
                    let key = opt_str[..eq_pos].trim();
                    if key.starts_with(&prefix) {
                        caller_keys.insert(key[prefix.len()..].to_string());
                    }
                }
            }
        }
        // Keys from parent's vm.options that were prefixed for this subproject
        for k in old_options.keys() {
            if k.starts_with(&prefix) {
                caller_keys.insert(k[prefix.len()..].to_string());
            }
        }
        // Keys from subproject() call kwargs default_options
        for opt_str in &sub_default_options {
            if let Some(eq_pos) = opt_str.find('=') {
                let key = opt_str[..eq_pos].trim().to_string();
                caller_keys.insert(key);
            }
        }
        vm.caller_option_keys = caller_keys;
    }

    // Re-register builtins in new scope
    crate::builtins::functions::register(vm);

    let exec_result = defs.and_then(|_| run_subproject_file(vm, &build_file));

    let sp_project = vm.project.clone();
    let sp_vars = vm.variables.clone();

    // Restore state regardless of success/failure
    vm.current_subdir = old_subdir;
    vm.project_subdir = old_project_subdir;
    vm.project = old_project;
    vm.variables = old_vars;
    vm.is_subproject = old_is_subproject;
    vm.subproject_name = old_subproject_name;
    vm.options = old_options;
    vm.caller_option_keys = old_caller_option_keys;
    vm.yielded_project_options = old_yielded_project_options;

    // Re-register builtins for the parent scope
    crate::builtins::functions::register(vm);

    // Handle execution failure
    if let Err(e) = exec_result {
        if required {
            return Err(format!("Subproject '{}' failed: {}", name, e));
        }
        // Nothing a failed subproject declared is built, tested or installed.
        let definition_files = std::mem::take(&mut vm.build_data.definition_files);
        vm.build_data = BuildData { definition_files, ..old_build_data };
        vm.configured_project_options = old_configured_project_options;
        eprintln!("WARNING: Subproject '{}' is disabled: {}", name, e);
        let sp = Object::Subproject(SubprojectData {
            name: name.clone(),
            version: String::new(),
            found: false,
            variables: HashMap::new(),
        });
        vm.build_data.subprojects.insert(name, sp.clone());
        return Ok(sp);
    }

    let sp = Object::Subproject(SubprojectData {
        name: name.clone(),
        version: sp_project.map(|p| p.version).unwrap_or_default(),
        found: true,
        variables: sp_vars,
    });
    vm.build_data.subprojects.insert(name, sp.clone());
    Ok(sp)
}

fn builtin_environment(_vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    let env = EnvData::new();
    if let Some(initial) = VM::get_positional_args(args).first() {
        let method = VM::get_arg_str(args, "method", usize::MAX).unwrap_or("set");
        let separator = VM::get_arg_str(args, "separator", usize::MAX).unwrap_or(":");
        *env.values.borrow_mut() = env_changes(initial, method, separator)?;
    }
    Ok(Object::Environment(env))
}

fn builtin_generator(_vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    let positional = VM::get_positional_args(args);
    let exe = positional
        .first()
        .ok_or("generator() requires executable")?
        .clone();
    let arguments = VM::get_arg_string_array(args, "arguments");
    let output = VM::get_arg_string_array(args, "output");
    let depfile = VM::get_arg_str(args, "depfile", usize::MAX).map(String::from);
    let capture = VM::get_arg_bool(args, "capture", false);

    Ok(Object::Generator(GeneratorData {
        exe: Box::new(exe.clone()),
        arguments,
        output,
        depfile,
        capture,
    }))
}

fn builtin_run_command(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    let positional = VM::get_positional_args(args);
    let check = VM::get_arg_bool(args, "check", false);
    let capture = VM::get_arg_bool(args, "capture", true);

    let mut cmd_parts = Vec::new();
    for arg in &positional {
        run_command_push_arg(vm, arg, &mut cmd_parts);
    }

    if cmd_parts.is_empty() {
        return Err("run_command() requires at least one argument".to_string());
    }

    // A program next to this meson.build comes before one on PATH.
    let source_dir = Path::new(&vm.source_root).join(&vm.current_subdir);
    let in_source = source_dir.join(&cmd_parts[0]);
    if in_source.is_file() {
        cmd_parts[0] = in_source.to_string_lossy().into_owned();
    }

    vm.add_command_definition_files(&cmd_parts, &source_dir);

    // Python scripts need to be run with python3
    if cmd_parts[0].ends_with(".py") {
        cmd_parts.insert(0, "python3".to_string());
    }

    let mut env: crate::mtest::plan::Environment = std::env::vars_os().collect();
    for (name, value) in crate::install::script_environment(&vm.source_root, &vm.build_root) {
        env.insert(name.into(), value.into());
    }
    env.insert("MESON_SUBDIR".into(), vm.current_subdir.clone().into());
    let env = crate::mtest::plan::changed(&env, &env_argument(args)?);

    let result = Command::new(&cmd_parts[0])
        .args(&cmd_parts[1..])
        .env_clear()
        .envs(env)
        .current_dir(&source_dir)
        .output();

    match result {
        Ok(output) => {
            let returncode = output.status.code().unwrap_or(-1) as i64;
            let stdout = if capture {
                String::from_utf8_lossy(&output.stdout).to_string()
            } else {
                String::new()
            };
            let stderr = String::from_utf8_lossy(&output.stderr).to_string();

            if check && returncode != 0 {
                return Err(format!(
                    "Command '{}' failed with status {}\nstdout: {}\nstderr: {}",
                    cmd_parts.join(" "),
                    returncode,
                    stdout,
                    stderr
                ));
            }

            Ok(Object::RunResult(RunResultData {
                compiled: true,
                returncode,
                stdout,
                stderr,
            }))
        }
        Err(e) => {
            if check {
                return Err(format!("Failed to execute '{}': {}", cmd_parts[0], e));
            }
            Ok(Object::RunResult(RunResultData {
                compiled: true,
                returncode: -1,
                stdout: String::new(),
                stderr: e.to_string(),
            }))
        }
    }
}

fn run_command_push_arg(vm: &VM, arg: &Object, cmd_parts: &mut Vec<String>) {
    match arg {
        Object::String(s) => cmd_parts.push(s.clone()),
        Object::ExternalProgram(p) => cmd_parts.push(p.path.clone()),
        Object::File(f) => cmd_parts.push(resolved_file_path(vm, f)),
        Object::Array(arr) => {
            for item in arr {
                run_command_push_arg(vm, item, cmd_parts);
            }
        }
        other => cmd_parts.push(other.to_string_value()),
    }
}

const SOURCE_INCLUDE_ERROR: &str = "Tried to form an absolute path to a dir in the source tree.
You should not do that but use relative paths instead, for
directories that are part of your project.

To get include path to any directory relative to the current dir do

incdir = include_directories(dirname)

After this incdir will contain both the current source dir as well as the
corresponding build dir. It can then be used in any subdirectory and
Meson will take care of all the busywork to make paths work.

Dirname can even be '.' to mark the current directory. Though you should
remember that the current source and build directories are always
put in the include directories by default so you only need to do
include_directories('.') if you intend to use the result in a
different subdirectory.

Note that this error message can also be triggered by
external dependencies being installed within your source
tree - it's not recommended to do this.";

fn declared_include_dir(vm: &VM, s: &str) -> Result<String, String> {
    // Retain the declaration's existing refusal and subdirectory handling.
    if Path::new(s).starts_with(&vm.source_root) {
        return Err(SOURCE_INCLUDE_ERROR.to_string());
    }
    Ok(join_subdir(&vm.current_subdir, s))
}

pub(crate) fn raw_probe_include_dir(vm: &VM, s: &str) -> Result<String, String> {
    let dir = declared_include_dir(vm, s)?;
    if !Path::new(&vm.source_root).join(&dir).is_dir()
        && !Path::new(&vm.build_root).join(&dir).is_dir()
    {
        return Err(format!("Include dir {s} does not exist."));
    }
    Ok(dir)
}

fn builtin_include_directories(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    // Meson flattens the positional arguments, so include_directories(['a', 'b'])
    // names both directories.
    let mut positional = Vec::new();
    for arg in VM::get_positional_args(args) {
        flatten_objects(arg, &mut positional);
    }
    let is_system = VM::get_arg_bool(args, "is_system", false);

    let mut dirs = Vec::new();
    for arg in &positional {
        if let Object::String(s) = arg {
            dirs.push(declared_include_dir(vm, s)?);
        }
    }

    Ok(Object::IncludeDirs(IncludeDirsData { dirs, pkgconfig_dirs: None, is_system }))
}

fn builtin_import(_vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    let positional = VM::get_positional_args(args);
    let name = positional
        .first()
        .and_then(|v| {
            if let Object::String(s) = v {
                Some(s.clone())
            } else {
                None
            }
        })
        .ok_or("import() requires module name")?;

    // Handle required: can be bool or Feature (from get_option)
    let required_val = VM::get_arg_value(args, "required");
    let (required, disabled_by_feature) = match required_val {
        Some(Object::Bool(b)) => (*b, false),
        Some(Object::Feature(FeatureState::Disabled)) => (false, true),
        Some(Object::Feature(FeatureState::Auto)) => (false, false),
        Some(Object::Feature(FeatureState::Enabled)) => (true, false),
        _ => (true, false),
    };

    // Known stabilized modules (can be imported directly without unstable- prefix)
    const STABILIZED_MODULES: &[&str] = &[
        "python",
        "python3",
        "java",
        "keyval",
        "i18n",
        "gnome",
        "pkgconfig",
        "cmake",
        "qt4",
        "qt5",
        "qt6",
        "sourceset",
        "fs",
        "dlang",
        "cuda",
        "rust",
        "hotdoc",
        "wayland",
        "external_project",
        "modtest",
    ];

    // Known unstable-only modules (must be imported with unstable- prefix)
    const UNSTABLE_ONLY_MODULES: &[&str] = &["icestorm", "simd"];

    // Normalize: handle unstable_ (underscore) -> unstable- (dash)
    let normalized = if name.starts_with("unstable_") {
        format!("unstable-{}", &name["unstable_".len()..])
    } else {
        name.clone()
    };

    // Resolve the canonical module name
    let canonical = if let Some(base) = normalized.strip_prefix("unstable-") {
        // unstable- prefix: check if the base module is known (either stabilized or unstable-only)
        if STABILIZED_MODULES.contains(&base) || UNSTABLE_ONLY_MODULES.contains(&base) {
            Some(base.to_string())
        } else {
            None
        }
    } else if STABILIZED_MODULES.contains(&normalized.as_str()) {
        // Direct import of a stabilized module
        Some(normalized.clone())
    } else {
        // Not a known module (could be unstable-only without prefix -> invalid)
        None
    };

    let use_disabler = VM::get_arg_bool(args, "disabler", false);

    match canonical {
        Some(resolved) => {
            if disabled_by_feature {
                // Feature is disabled, so return not-found module or disabler
                if use_disabler {
                    Ok(Object::Disabler)
                } else {
                    Ok(Object::Module(String::new()))
                }
            } else {
                Ok(Object::Module(resolved))
            }
        }
        None => {
            if required {
                Err(format!("Module '{}' not found", name))
            } else if use_disabler {
                Ok(Object::Disabler)
            } else {
                // Return a not-found module (empty name signals not-found)
                Ok(Object::Module(String::new()))
            }
        }
    }
}

fn builtin_files(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    let mut files = Vec::new();
    for arg in VM::get_positional_args(args) {
        collect_files(vm, arg, &mut files)?;
    }
    Ok(Object::Array(files))
}

fn collect_files(vm: &VM, arg: &Object, files: &mut Vec<Object>) -> Result<(), String> {
    match arg {
        Object::String(s) => {
            named_source(vm, s)?;
            files.push(Object::File(FileData {
                path: s.clone(),
                subdir: vm.current_subdir.clone(),
                is_built: false,
            }));
        }
        Object::File(_) => files.push(arg.clone()),
        Object::Array(items) => {
            for item in items {
                collect_files(vm, item, files)?;
            }
        }
        other => {
            return Err(format!(
                "files() takes strings or files, not {}",
                other.type_name()
            ))
        }
    }
    Ok(())
}

fn builtin_join_paths(_vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    let positional = VM::get_positional_args(args);

    // Collect the string parts: support both join_paths('a', 'b') and join_paths(['a', 'b'])
    let parts: Vec<String> = if positional.len() == 1 {
        match &positional[0] {
            Object::Array(arr) => arr.iter().map(|v| v.to_string_value()).collect(),
            other => return Ok(Object::String(other.to_string_value())),
        }
    } else {
        positional.iter().map(|v| v.to_string_value()).collect()
    };

    if parts.is_empty() {
        return Err("join_paths requires at least one argument".to_string());
    }

    // Implement os.path.join semantics:
    // - Absolute components discard everything before them
    // - Otherwise join with '/'
    // - Empty last component adds trailing '/'
    let mut result = String::new();
    for (i, part) in parts.iter().enumerate() {
        if part.starts_with('/') {
            result = part.clone();
        } else if i == 0 {
            result = part.clone();
        } else {
            if !result.ends_with('/') {
                result.push('/');
            }
            result.push_str(part);
        }
    }

    Ok(Object::String(result))
}

fn builtin_get_option(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    let positional = VM::get_positional_args(args);
    let name = positional
        .first()
        .and_then(|v| {
            if let Object::String(s) = v {
                Some(s.clone())
            } else {
                None
            }
        })
        .ok_or("get_option() requires option name")?;

    // Validate option name: must not start with '.' and must have at most one '.'
    if name.starts_with('.') || name.matches('.').count() > 1 {
        return Err(format!("Invalid option name '{}'", name));
    }

    if name == "cpp_debugstl" {
        if !supports_cpp_debugstl(vm) {
            return Err("Tried to access unknown option 'cpp_debugstl'".to_string());
        }
        return crate::options::cpp_debugstl_value(vm.options.get(&name)).map(Object::Bool);
    }

    if let Some(val) = vm.options.get(&name) {
        // Apply auto_features override for feature options with Auto value
        if let Object::Feature(FeatureState::Auto) = val {
            // A command-line value arrives as a string.
            match vm.options.get("auto_features").map(|v| v.to_string_value()).as_deref() {
                Some("disabled") => return Ok(Object::Feature(FeatureState::Disabled)),
                Some("enabled") => return Ok(Object::Feature(FeatureState::Enabled)),
                _ => {}
            }
        }
        return Ok(val.clone());
    }

    crate::options::builtin_default(&name, &vm.options)
}

fn builtin_configuration_data(_vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    let data = ConfigData::new();
    if let Some(Object::Dict(entries)) = VM::get_positional_args(args).first() {
        let mut values = data.values.borrow_mut();
        for (k, v) in entries {
            values.insert(k.clone(), (v.clone(), None));
        }
    }
    Ok(Object::ConfigurationData(data))
}

fn builtin_is_variable(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    let positional = VM::get_positional_args(args);
    let name = positional
        .first()
        .and_then(|v| {
            if let Object::String(s) = v {
                Some(s.clone())
            } else {
                None
            }
        })
        .ok_or("is_variable() requires variable name")?;
    Ok(Object::Bool(vm.variables.contains_key(&name)))
}

fn builtin_get_variable(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    let positional = VM::get_positional_args(args);
    // If the name argument is a disabler, propagate it
    if matches!(positional.first(), Some(Object::Disabler)) {
        return Ok(Object::Disabler);
    }

    let name = positional
        .first()
        .and_then(|v| {
            if let Object::String(s) = v {
                Some(s.clone())
            } else {
                None
            }
        })
        .ok_or("get_variable() requires variable name")?;

    if let Some(val) = vm.variables.get(&name) {
        return Ok(val.clone());
    }
    if let Some(val) = vm.globals.get(&name) {
        return Ok(val.clone());
    }

    // Check for default value
    if let Some(default) = positional.get(1) {
        return Ok((*default).clone());
    }

    Err(format!("Variable '{}' not found", name))
}

fn builtin_set_variable(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    let positional = VM::get_positional_args(args);
    let name = positional
        .first()
        .and_then(|v| {
            if let Object::String(s) = v {
                Some(s.clone())
            } else {
                None
            }
        })
        .ok_or("set_variable() requires variable name")?;
    let value = positional
        .get(1)
        .ok_or("set_variable() requires a value")?
        .clone();
    vm.variables.insert(name, value.clone());
    Ok(Object::None)
}

fn builtin_unset_variable(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    let positional = VM::get_positional_args(args);
    let name = positional
        .first()
        .and_then(|v| {
            if let Object::String(s) = v {
                Some(s.clone())
            } else {
                None
            }
        })
        .ok_or("unset_variable() requires variable name")?;
    vm.variables.remove(&name);
    Ok(Object::None)
}

fn builtin_assert(_vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    let positional = VM::get_positional_args(args);
    let condition = positional.first().ok_or("assert() requires condition")?;
    if !condition.is_truthy() {
        let msg = positional
            .get(1)
            .map(|v| v.to_display_string())
            .unwrap_or_else(|| format!("Assert failed: {}", condition.to_display_string()));
        return Err(msg);
    }
    Ok(Object::None)
}

fn builtin_range(_vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    let positional = VM::get_positional_args(args);
    let (start, stop, step) = match positional.len() {
        1 => {
            let stop = match positional[0] {
                Object::Int(n) => *n,
                _ => return Err("range() requires integer arguments".to_string()),
            };
            (0, stop, 1)
        }
        2 => {
            let start = match positional[0] {
                Object::Int(n) => *n,
                _ => return Err("range() requires integer arguments".to_string()),
            };
            let stop = match positional[1] {
                Object::Int(n) => *n,
                _ => return Err("range() requires integer arguments".to_string()),
            };
            (start, stop, 1)
        }
        3 => {
            let start = match positional[0] {
                Object::Int(n) => *n,
                _ => return Err("range() requires integer arguments".to_string()),
            };
            let stop = match positional[1] {
                Object::Int(n) => *n,
                _ => return Err("range() requires integer arguments".to_string()),
            };
            let step = match positional[2] {
                Object::Int(n) => *n,
                _ => return Err("range() requires integer arguments".to_string()),
            };
            if step == 0 {
                return Err("range() step cannot be zero".to_string());
            }
            (start, stop, step)
        }
        _ => return Err("range() requires 1-3 arguments".to_string()),
    };
    Ok(Object::Range(start, stop, step))
}

fn builtin_structured_sources(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    let positional = VM::get_positional_args(args);
    let mut groups = Vec::new();

    for arg in &positional {
        if let Object::Dict(entries) = arg {
            for (k, v) in entries {
                let mut sources = Vec::new();
                collect_sources(vm, v, &mut sources)?;
                groups.push((k.clone(), sources));
            }
        } else {
            let mut sources = Vec::new();
            collect_sources(vm, arg, &mut sources)?;
            groups.push((String::new(), sources));
        }
    }

    Ok(Object::StructuredSources(groups))
}

fn collect_argument_strings(obj: &Object, out: &mut Vec<String>) {
    match obj {
        Object::String(s) => out.push(s.clone()),
        Object::File(f) => out.push(f.path.clone()),
        Object::Array(items) => {
            for item in items {
                collect_argument_strings(item, out);
            }
        }
        Object::None => {}
        other => out.push(other.to_string_value()),
    }
}

fn argument_languages(args: &[CallArg]) -> Result<Vec<String>, String> {
    let mut languages = Vec::new();
    match VM::get_arg_value(args, "language") {
        Some(Object::String(language)) => languages.push(language.clone()),
        Some(Object::Array(items)) => {
            for item in items {
                if let Object::String(language) = item {
                    languages.push(language.clone());
                }
            }
        }
        _ => return Err("missing required keyword argument \"language\"".to_string()),
    }
    Ok(languages)
}

fn add_arguments(
    vm: &mut VM,
    args: &[CallArg],
    global: bool,
    link: bool,
) -> Result<Object, String> {
    let mut values = Vec::new();
    for arg in VM::get_positional_args(args) {
        collect_argument_strings(arg, &mut values);
    }
    let languages = argument_languages(args)?;
    if global {
        let target = if link {
            &mut vm.build_data.global_link_args
        } else {
            &mut vm.build_data.global_args
        };
        for language in languages {
            target.entry(language).or_default().extend(values.clone());
        }
    } else {
        let project = vm
            .project
            .as_ref()
            .map(|p| p.name.clone())
            .unwrap_or_default();
        let target = if link {
            &mut vm.build_data.project_link_args
        } else {
            &mut vm.build_data.project_args
        };
        let per_language = target.entry(project).or_default();
        for language in languages {
            per_language
                .entry(language)
                .or_default()
                .extend(values.clone());
        }
    }
    Ok(Object::None)
}

fn builtin_add_project_arguments(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    add_arguments(vm, args, false, false)
}

fn builtin_add_project_link_arguments(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    add_arguments(vm, args, false, true)
}

fn builtin_add_global_arguments(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    add_arguments(vm, args, true, false)
}

fn builtin_add_global_link_arguments(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    add_arguments(vm, args, true, true)
}

fn builtin_add_languages(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    let mut positional = Vec::new();
    for arg in VM::get_positional_args(args) {
        flatten_objects(arg, &mut positional);
    }
    let required_obj = VM::get_arg_value(args, "required");
    let is_feature_disabled = matches!(required_obj, Some(Object::Feature(FeatureState::Disabled)));
    let required = match required_obj {
        Some(Object::Bool(b)) => *b,
        Some(Object::Feature(state)) => *state == FeatureState::Enabled,
        _ => true,
    };
    let _native = VM::get_arg_bool(args, "native", false);

    // If disabled via feature, skip detection entirely
    if is_feature_disabled {
        return Ok(Object::Bool(false));
    }

    let mut all_found = true;
    for arg in &positional {
        if let Object::String(lang) = arg {
            let found = crate::compilers::detect_compiler(vm, lang);
            if !found {
                if required {
                    return Err(format!("No compiler for language '{}'", lang));
                }
                all_found = false;
            }
        }
    }
    normalize_cpp_debugstl(vm)?;
    Ok(Object::Bool(all_found))
}

fn builtin_add_test_setup(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    let name = match VM::get_positional_args(args)[..] {
        [Object::String(name)] => name,
        _ => return Err("add_test_setup() requires exactly one name".to_string()),
    };
    let is_identifier = |part: &str| {
        !part.is_empty()
            && !part.starts_with(|c: char| c.is_ascii_digit())
            && part.chars().all(|c| c == '_' || c.is_ascii_alphanumeric())
    };
    let name = match name.split_once(':') {
        Some((project, setup)) if is_identifier(project) && is_identifier(setup) => name.clone(),
        None if is_identifier(name) => format!("{}:{name}", test_project(vm)),
        _ => return Err("Setup name may only contain alphanumeric characters.".to_string()),
    };
    let mut wrapper = Vec::new();
    if let Some(value) = VM::get_arg_value(args, "exe_wrapper") {
        push_test_arg(vm, value, None, &mut wrapper, &mut Vec::new())?;
    }
    if VM::get_arg_bool(args, "is_default", false) {
        if let Some(default) = &vm.build_data.default_test_setup {
            return Err(format!("'{default}' is already set as default. is_default can be set to true only once"));
        }
        vm.build_data.default_test_setup = Some(name.clone());
    }
    vm.build_data.test_setups.push(TestSetup {
        name,
        wrapper,
        gdb: VM::get_arg_bool(args, "gdb", false),
        timeout_multiplier: VM::get_arg_int(args, "timeout_multiplier", 1),
        exclude_suites: VM::get_arg_string_array(args, "exclude_suites"),
        env: VM::get_arg_value(args, "env").map_or(Ok(Vec::new()), |env| env_changes(env, "set", ":"))?,
    });
    Ok(Object::None)
}

fn builtin_disabler(_vm: &mut VM, _args: &[CallArg]) -> Result<Object, String> {
    Ok(Object::Disabler)
}

fn builtin_install_tag(_vm: &mut VM, _args: &[CallArg]) -> Result<Object, String> {
    Ok(Object::None)
}

fn builtin_is_disabler(_vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    if args.is_empty() {
        return Err("is_disabler() requires exactly 1 argument".to_string());
    }
    Ok(Object::Bool(matches!(args[0].value, Object::Disabler)))
}

fn builtin_build_target(vm: &mut VM, args: &[CallArg]) -> Result<Object, String> {
    // build_target() is like executable() but with target_type kwarg
    // Default to executable if not specified
    let target_type_str = VM::get_arg_str(args, "target_type", usize::MAX).unwrap_or("executable");
    // Delegate to the appropriate implementation based on target_type kwarg
    match target_type_str {
        "executable" => builtin_executable(vm, args),
        "shared_library" => builtin_shared_library(vm, args),
        "static_library" => builtin_static_library(vm, args),
        "shared_module" => builtin_shared_module(vm, args),
        "both_libraries" => builtin_both_libraries(vm, args),
        "library" => builtin_library(vm, args),
        "jar" => builtin_executable(vm, args), // Treat jar as executable for now
        other => Err(format!("Unknown target type: '{}'", other)),
    }
}

fn builtin_subdir_done(_vm: &mut VM, _args: &[CallArg]) -> Result<Object, String> {
    // subdir_done() causes the rest of the current meson.build to be skipped
    // We signal this with a special error that the subdir handler catches
    Err("SUBDIR_DONE".to_string())
}

fn builtin_add_project_dependencies(_vm: &mut VM, _args: &[CallArg]) -> Result<Object, String> {
    // add_project_dependencies() adds dependencies to all targets in the project
    // For now, accept the arguments silently
    Ok(Object::None)
}

pub(crate) fn flatten_objects(value: &Object, out: &mut Vec<Object>) {
    match value {
        Object::Array(items) => {
            for item in items {
                flatten_objects(item, out);
            }
        }
        Object::None => {}
        other => out.push(other.clone()),
    }
}

pub(crate) fn resolved_file_path(vm: &VM, f: &FileData) -> String {
    if Path::new(&f.path).is_absolute() {
        f.path.clone()
    } else if f.is_built {
        if f.subdir.is_empty() {
            format!("{}/{}", vm.build_root, f.path)
        } else {
            format!("{}/{}/{}", vm.build_root, f.subdir, f.path)
        }
    } else if f.subdir.is_empty() {
        format!("{}/{}", vm.source_root, f.path)
    } else {
        format!("{}/{}/{}", vm.source_root, f.subdir, f.path)
    }
}

pub(crate) fn resolve_program_path(vm: &VM, name: &str) -> Option<String> {
    if name.starts_with('/') {
        return Path::new(name).is_file().then(|| name.to_string());
    }
    let in_subdir = if vm.current_subdir.is_empty() {
        format!("{}/{}", vm.source_root, name)
    } else {
        format!("{}/{}/{}", vm.source_root, vm.current_subdir, name)
    };
    if Path::new(&in_subdir).is_file() {
        return Some(in_subdir);
    }
    if let Ok(path_env) = std::env::var("PATH") {
        for dir in path_env.split(':') {
            let candidate = format!("{}/{}", dir, name);
            if Path::new(&candidate).is_file() {
                return Some(candidate);
            }
        }
    }
    None
}

pub(crate) fn resolve_command_program(vm: &VM, name: &str) -> Result<Object, String> {
    if let Some(prog) = vm.build_data.find_program_overrides.get(name) {
        return Ok(prog.clone());
    }
    match resolve_program_path(vm, name) {
        Some(path) => Ok(Object::ExternalProgram(ExternalProgramData {
            name: name.to_string(),
            path,
            found: true,
            version: None,
        })),
        None => Err(format!("Program '{}' not found or not executable", name)),
    }
}

fn script_interpreter(path: &str) -> Option<Vec<String>> {
    let meta = std::fs::metadata(path).ok()?;
    if !meta.is_file() {
        return None;
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        if meta.permissions().mode() & 0o111 != 0 {
            return None;
        }
    }
    let content = std::fs::read_to_string(path).ok()?;
    let shebang = content.lines().next()?.strip_prefix("#!")?.trim();
    let mut parts: Vec<String> = shebang.split_whitespace().map(String::from).collect();
    if parts.is_empty() {
        return None;
    }
    if parts[0].ends_with("/env") && parts.len() > 1 {
        let program = parts[1].clone();
        if let Ok(path_env) = std::env::var("PATH") {
            for dir in path_env.split(':') {
                let candidate = format!("{}/{}", dir, program);
                if Path::new(&candidate).is_file() {
                    return Some(vec![candidate]);
                }
            }
        }
        return Some(vec![program]);
    }
    Some(parts)
}

pub(crate) fn wrap_script_command(command: &mut Vec<String>) {
    if let Some(first) = command.first() {
        if let Some(interpreter) = script_interpreter(first) {
            let script = first.clone();
            let mut wrapped = interpreter;
            wrapped.push(script);
            command.splice(0..1, wrapped);
        }
    }
}

pub(crate) fn script_command_from_path(path: &str) -> Result<Vec<String>, String> {
    let metadata = std::fs::metadata(path)
        .map_err(|_| format!("Program '{}' not found or not executable", path))?;
    if !metadata.is_file() {
        return Err(format!("Program '{}' not found or not executable", path));
    }
    if let Some(mut interpreter) = script_interpreter(path) {
        interpreter.push(path.to_string());
        return Ok(interpreter);
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        if metadata.permissions().mode() & 0o111 == 0 {
            return Err(format!("Program '{}' not found or not executable", path));
        }
    }
    Ok(vec![path.to_string()])
}

pub(crate) fn target_output_path(root: &str, subdir: &str, output: &str) -> String {
    if Path::new(output).is_absolute() {
        output.to_string()
    } else if subdir.is_empty() {
        format!("{}/{}", root, output)
    } else {
        format!("{}/{}/{}", root, subdir, output)
    }
}

fn collect_command_parts(
    vm: &VM,
    obj: &Object,
    command: &mut Vec<String>,
    deps: &mut Vec<Object>,
) {
    match obj {
        Object::Array(items) => {
            for item in items {
                collect_command_parts(vm, item, command, deps);
            }
        }
        Object::File(f) => {
            let path = resolved_file_path(vm, f);
            deps.push(Object::File(FileData {
                path: path.clone(),
                subdir: String::new(),
                is_built: false,
            }));
            command.push(match path.strip_prefix(&format!("{}/", vm.source_root)) {
                Some(relative) if !command.is_empty() && !f.is_built => format!("@SOURCE_ROOT@/{}", relative),
                _ => path,
            });
        }
        Object::ExternalProgram(p) => {
            command.push(p.path.clone());
            if Path::new(&p.path).is_absolute() {
                deps.push(Object::File(FileData {
                    path: p.path.clone(),
                    subdir: String::new(),
                    is_built: false,
                }));
            }
        }
        Object::BuildTarget(t) => {
            let output = t.outputs.first().unwrap_or(&t.name);
            deps.push(built_target_file(t));
            command.push(target_output_path(&vm.build_root, &t.subdir, output));
        }
        Object::BothLibraries(preferred, _) => collect_command_parts(vm, preferred, command, deps),
        Object::CustomTarget(r) => {
            if let Some(output) = r.outputs.first() {
                deps.push(Object::File(FileData {
                    path: output.clone(),
                    subdir: r.subdir.clone(),
                    is_built: true,
                }));
                command.push(target_output_path(&vm.build_root, &r.subdir, output));
            }
        }
        Object::CustomTargetIndex(r, idx) => {
            if let Some(output) = r.outputs.get(*idx) {
                deps.push(Object::File(FileData {
                    path: output.clone(),
                    subdir: r.subdir.clone(),
                    is_built: true,
                }));
                command.push(target_output_path(&vm.build_root, &r.subdir, output));
            }
        }
        other => command.push(other.to_string_value()),
    }
}

fn push_custom_target_depends(value: &Object, depends: &mut Vec<Object>) {
    match value {
        Object::Array(items) => {
            for item in items {
                push_custom_target_depends(item, depends);
            }
        }
        Object::BothLibraries(preferred, _) => push_custom_target_depends(preferred, depends),
        Object::BuildTarget(target) => depends.push(built_target_file(target)),
        Object::ExternalProgram(program) => {
            if Path::new(&program.path).is_absolute() {
                depends.push(Object::File(FileData {
                    path: program.path.clone(),
                    subdir: String::new(),
                    is_built: false,
                }));
            }
        }
        other => depends.push(other.clone()),
    }
}

fn built_target_file(target: &BuildTargetRef) -> Object {
    Object::File(FileData {
        path: target.outputs.first().unwrap_or(&target.name).clone(),
        subdir: target.subdir.clone(),
        is_built: true,
    })
}

pub(crate) fn collect_input_parts(vm: &VM, obj: &Object, input: &mut Vec<String>) -> Result<(), String> {
    match obj {
        Object::Array(items) => {
            for item in items {
                collect_input_parts(vm, item, input)?;
            }
        }
        Object::File(f) => input.push(resolved_file_path(vm, f)),
        Object::CustomTarget(r) => {
            for output in &r.outputs {
                input.push(target_output_path(&vm.build_root, &r.subdir, output));
            }
        }
        Object::CustomTargetIndex(r, idx) => {
            if let Some(output) = r.outputs.get(*idx) {
                input.push(target_output_path(&vm.build_root, &r.subdir, output));
            }
        }
        Object::String(name) => {
            named_source(vm, name)?;
            input.push(name.clone());
        }
        Object::BuildTarget(t) => {
            input.push(target_output_path(&vm.build_root, &t.subdir, t.outputs.first().unwrap_or(&t.name)));
        }
        Object::BothLibraries(preferred, _) => collect_input_parts(vm, preferred, input)?,
        Object::GeneratedList(list) => {
            input.extend(list.outputs.iter().map(|output| target_output_path(&vm.build_root, &list.subdir, output)));
        }
        other => input.push(other.to_string_value()),
    }
    Ok(())
}

fn resolve_command_first(vm: &VM, obj: &Object) -> Result<Object, String> {
    match obj {
        Object::Array(items) => {
            let mut items = items.clone();
            if let Some(Object::String(name)) = items.first().cloned() {
                items[0] = resolve_command_program(vm, &name)?;
            }
            Ok(Object::Array(items))
        }
        Object::String(name) => resolve_command_program(vm, name),
        other => Ok(other.clone()),
    }
}

fn same_dependency(a: &Object, b: &Object) -> bool {
    match (a, b) {
        (Object::File(x), Object::File(y)) => x.path == y.path && x.subdir == y.subdir,
        _ => a == b,
    }
}

fn append_dependency_tree(dep: &Object, out: &mut Vec<Object>) {
    out.push(dep.clone());
    if let Object::Dependency(d) = dep {
        for nested in &d.dependencies {
            if matches!(nested, Object::Dependency(_)) {
                append_dependency_tree(nested, out);
            }
        }
    }
}
