use crate::builtins::functions::{collect_input_parts, resolved_file_path, target_output_path};
use crate::check_args::CheckArgs;
use crate::compilers::Source;
use crate::objects::*;
use crate::vm::*;
/// Methods on built-in types (str, list, dict, bool, int, etc.)
use std::collections::HashMap;

pub fn register(vm: &mut VM) {
    // String methods
    vm.method_registry
        .insert(("str".to_string(), "contains".to_string()), str_contains);
    vm.method_registry.insert(
        ("str".to_string(), "startswith".to_string()),
        str_startswith,
    );
    vm.method_registry
        .insert(("str".to_string(), "endswith".to_string()), str_endswith);
    vm.method_registry
        .insert(("str".to_string(), "format".to_string()), str_format);
    vm.method_registry
        .insert(("str".to_string(), "join".to_string()), str_join);
    vm.method_registry
        .insert(("str".to_string(), "replace".to_string()), str_replace);
    vm.method_registry
        .insert(("str".to_string(), "split".to_string()), str_split);
    vm.method_registry.insert(
        ("str".to_string(), "splitlines".to_string()),
        str_splitlines,
    );
    vm.method_registry
        .insert(("str".to_string(), "strip".to_string()), str_strip);
    vm.method_registry
        .insert(("str".to_string(), "to_lower".to_string()), str_to_lower);
    vm.method_registry
        .insert(("str".to_string(), "to_upper".to_string()), str_to_upper);
    vm.method_registry
        .insert(("str".to_string(), "to_int".to_string()), str_to_int);
    vm.method_registry.insert(
        ("str".to_string(), "underscorify".to_string()),
        str_underscorify,
    );
    vm.method_registry.insert(
        ("str".to_string(), "version_compare".to_string()),
        str_version_compare,
    );
    vm.method_registry
        .insert(("str".to_string(), "substring".to_string()), str_substring);
    vm.method_registry
        .insert(("str".to_string(), "length".to_string()), str_length);

    // Array/list methods
    vm.method_registry
        .insert(("list".to_string(), "contains".to_string()), list_contains);
    vm.method_registry
        .insert(("list".to_string(), "length".to_string()), list_length);
    vm.method_registry
        .insert(("list".to_string(), "get".to_string()), list_get);
    vm.method_registry
        .insert(("list".to_string(), "flatten".to_string()), list_flatten);

    // Dict methods
    vm.method_registry
        .insert(("dict".to_string(), "has_key".to_string()), dict_has_key);
    vm.method_registry
        .insert(("dict".to_string(), "get".to_string()), dict_get);
    vm.method_registry
        .insert(("dict".to_string(), "keys".to_string()), dict_keys);
    vm.method_registry
        .insert(("dict".to_string(), "values".to_string()), dict_values);
    vm.method_registry
        .insert(("dict".to_string(), "length".to_string()), dict_length);
    vm.method_registry
        .insert(("dict".to_string(), "add".to_string()), dict_add);

    // Int methods
    vm.method_registry
        .insert(("int".to_string(), "is_even".to_string()), int_is_even);
    vm.method_registry
        .insert(("int".to_string(), "is_odd".to_string()), int_is_odd);
    vm.method_registry
        .insert(("int".to_string(), "to_string".to_string()), int_to_string);

    // Bool methods
    vm.method_registry.insert(
        ("bool".to_string(), "to_string".to_string()),
        bool_to_string,
    );
    vm.method_registry
        .insert(("bool".to_string(), "to_int".to_string()), bool_to_int);

    // Feature methods
    vm.method_registry.insert(
        ("feature".to_string(), "enabled".to_string()),
        feature_enabled,
    );
    vm.method_registry.insert(
        ("feature".to_string(), "disabled".to_string()),
        feature_disabled,
    );
    vm.method_registry
        .insert(("feature".to_string(), "auto".to_string()), feature_auto);
    vm.method_registry.insert(
        ("feature".to_string(), "allowed".to_string()),
        feature_allowed,
    );
    vm.method_registry.insert(
        ("feature".to_string(), "disable_auto_if".to_string()),
        feature_disable_auto_if,
    );
    vm.method_registry.insert(
        ("feature".to_string(), "enable_auto_if".to_string()),
        feature_enable_auto_if,
    );
    vm.method_registry.insert(
        ("feature".to_string(), "require".to_string()),
        feature_require,
    );
    vm.method_registry.insert(
        ("feature".to_string(), "enable_if".to_string()),
        feature_enable_if,
    );
    vm.method_registry.insert(
        ("feature".to_string(), "disable_if".to_string()),
        feature_disable_if,
    );

    // Dependency methods
    vm.method_registry
        .insert(("dep".to_string(), "found".to_string()), dep_found);
    vm.method_registry
        .insert(("dep".to_string(), "name".to_string()), dep_name);
    vm.method_registry
        .insert(("dep".to_string(), "version".to_string()), dep_version);
    vm.method_registry.insert(
        ("dep".to_string(), "get_variable".to_string()),
        dep_get_variable,
    );
    vm.method_registry.insert(
        ("dep".to_string(), "get_pkgconfig_variable".to_string()),
        dep_get_pkgconfig_variable,
    );
    vm.method_registry.insert(
        ("dep".to_string(), "get_configtool_variable".to_string()),
        dep_get_configtool_variable,
    );
    vm.method_registry
        .insert(("dep".to_string(), "type_name".to_string()), dep_type_name);
    vm.method_registry.insert(
        ("dep".to_string(), "partial_dependency".to_string()),
        dep_partial_dependency,
    );
    vm.method_registry.insert(
        ("dep".to_string(), "include_type".to_string()),
        dep_include_type,
    );
    vm.method_registry
        .insert(("dep".to_string(), "as_system".to_string()), dep_as_system);
    vm.method_registry.insert(
        ("dep".to_string(), "as_link_whole".to_string()),
        dep_as_link_whole,
    );

    // Build target methods
    vm.method_registry.insert(
        ("build_tgt".to_string(), "full_path".to_string()),
        target_full_path,
    );
    vm.method_registry.insert(
        ("build_tgt".to_string(), "path".to_string()),
        target_full_path,
    );
    vm.method_registry.insert(
        ("build_tgt".to_string(), "outdir".to_string()),
        target_outdir,
    );
    vm.method_registry
        .insert(("build_tgt".to_string(), "name".to_string()), target_name);
    vm.method_registry
        .insert(("build_tgt".to_string(), "found".to_string()), target_found);
    vm.method_registry.insert(
        ("build_tgt".to_string(), "extract_objects".to_string()),
        target_extract_objects,
    );
    vm.method_registry.insert(
        ("build_tgt".to_string(), "extract_all_objects".to_string()),
        target_extract_all_objects,
    );
    vm.method_registry.insert(
        ("build_tgt".to_string(), "private_dir_include".to_string()),
        target_private_dir_include,
    );

    // Custom target methods
    vm.method_registry.insert(
        ("custom_tgt".to_string(), "full_path".to_string()),
        custom_target_full_path,
    );
    vm.method_registry.insert(
        ("custom_tgt".to_string(), "to_list".to_string()),
        custom_target_to_list,
    );
    vm.method_registry.insert(
        ("custom_tgt".to_string(), "found".to_string()),
        custom_target_found,
    );

    // Custom target index methods
    vm.method_registry.insert(
        ("custom_idx".to_string(), "full_path".to_string()),
        custom_idx_full_path,
    );

    // External program methods
    vm.method_registry.insert(
        ("external_program".to_string(), "found".to_string()),
        program_found,
    );
    vm.method_registry.insert(
        ("external_program".to_string(), "full_path".to_string()),
        program_full_path,
    );
    vm.method_registry.insert(
        ("external_program".to_string(), "path".to_string()),
        program_full_path,
    );
    vm.method_registry.insert(
        ("external_program".to_string(), "version".to_string()),
        program_version,
    );
    vm.method_registry.insert(
        (
            "external_program".to_string(),
            "language_version".to_string(),
        ),
        program_version,
    );
    vm.method_registry.insert(
        (
            "external_program".to_string(),
            "install_sources".to_string(),
        ),
        program_install_sources,
    );

    // Configuration data methods
    vm.method_registry
        .insert(("cfg_data".to_string(), "set".to_string()), cfg_set);
    vm.method_registry
        .insert(("cfg_data".to_string(), "set10".to_string()), cfg_set10);
    vm.method_registry.insert(
        ("cfg_data".to_string(), "set_quoted".to_string()),
        cfg_set_quoted,
    );
    vm.method_registry
        .insert(("cfg_data".to_string(), "has".to_string()), cfg_has);
    vm.method_registry
        .insert(("cfg_data".to_string(), "get".to_string()), cfg_get);
    vm.method_registry.insert(
        ("cfg_data".to_string(), "get_unquoted".to_string()),
        cfg_get_unquoted,
    );
    vm.method_registry
        .insert(("cfg_data".to_string(), "keys".to_string()), cfg_keys);
    vm.method_registry.insert(
        ("cfg_data".to_string(), "merge_from".to_string()),
        cfg_merge_from,
    );

    // Environment methods
    vm.method_registry
        .insert(("env".to_string(), "set".to_string()), env_set);
    vm.method_registry
        .insert(("env".to_string(), "prepend".to_string()), env_prepend);
    vm.method_registry
        .insert(("env".to_string(), "append".to_string()), env_append);
    vm.method_registry
        .insert(("env".to_string(), "unset".to_string()), env_unset);

    // Meson object methods
    vm.method_registry
        .insert(("meson".to_string(), "version".to_string()), meson_version);
    vm.method_registry.insert(
        ("meson".to_string(), "project_name".to_string()),
        meson_project_name,
    );
    vm.method_registry.insert(
        ("meson".to_string(), "project_version".to_string()),
        meson_project_version,
    );
    vm.method_registry.insert(
        ("meson".to_string(), "project_license".to_string()),
        meson_project_license,
    );
    vm.method_registry.insert(
        ("meson".to_string(), "project_license_files".to_string()),
        meson_project_license_files,
    );
    vm.method_registry.insert(
        ("meson".to_string(), "source_root".to_string()),
        meson_global_source_root,
    );
    vm.method_registry.insert(
        ("meson".to_string(), "project_source_root".to_string()),
        meson_source_root,
    );
    vm.method_registry.insert(
        ("meson".to_string(), "global_source_root".to_string()),
        meson_global_source_root,
    );
    vm.method_registry.insert(
        ("meson".to_string(), "build_root".to_string()),
        meson_global_build_root,
    );
    vm.method_registry.insert(
        ("meson".to_string(), "project_build_root".to_string()),
        meson_build_root,
    );
    vm.method_registry.insert(
        ("meson".to_string(), "global_build_root".to_string()),
        meson_global_build_root,
    );
    vm.method_registry.insert(
        ("meson".to_string(), "current_source_dir".to_string()),
        meson_current_source_dir,
    );
    vm.method_registry.insert(
        ("meson".to_string(), "current_build_dir".to_string()),
        meson_current_build_dir,
    );
    vm.method_registry.insert(
        ("meson".to_string(), "is_cross_build".to_string()),
        meson_is_cross_build,
    );
    vm.method_registry.insert(
        ("meson".to_string(), "is_subproject".to_string()),
        meson_is_subproject,
    );
    vm.method_registry
        .insert(("meson".to_string(), "backend".to_string()), meson_backend);
    vm.method_registry.insert(
        ("meson".to_string(), "is_unity".to_string()),
        meson_is_unity,
    );
    vm.method_registry.insert(
        ("meson".to_string(), "get_compiler".to_string()),
        meson_get_compiler,
    );
    vm.method_registry.insert(
        ("meson".to_string(), "get_cross_property".to_string()),
        meson_get_cross_property,
    );
    vm.method_registry.insert(
        ("meson".to_string(), "get_external_property".to_string()),
        meson_get_external_property,
    );
    vm.method_registry.insert(
        ("meson".to_string(), "has_external_property".to_string()),
        meson_has_external_property,
    );
    vm.method_registry.insert(
        ("meson".to_string(), "can_run_host_binaries".to_string()),
        meson_can_run_host_binaries,
    );
    vm.method_registry.insert(
        ("meson".to_string(), "add_install_script".to_string()),
        meson_add_install_script,
    );
    vm.method_registry.insert(
        ("meson".to_string(), "add_postconf_script".to_string()),
        meson_add_postconf_script,
    );
    vm.method_registry.insert(
        ("meson".to_string(), "add_dist_script".to_string()),
        meson_add_dist_script,
    );
    vm.method_registry.insert(
        ("meson".to_string(), "add_devenv".to_string()),
        meson_noop,
    );
    vm.method_registry.insert(
        (
            "meson".to_string(),
            "install_dependency_manifest".to_string(),
        ),
        meson_noop,
    );
    vm.method_registry.insert(
        ("meson".to_string(), "override_dependency".to_string()),
        meson_override_dependency,
    );
    vm.method_registry.insert(
        ("meson".to_string(), "override_find_program".to_string()),
        meson_override_find_program,
    );

    // Machine info methods
    vm.method_registry.insert(
        ("build_machine".to_string(), "system".to_string()),
        machine_system,
    );
    vm.method_registry.insert(
        ("build_machine".to_string(), "cpu_family".to_string()),
        machine_cpu_family,
    );
    vm.method_registry.insert(
        ("build_machine".to_string(), "cpu".to_string()),
        machine_cpu,
    );
    vm.method_registry.insert(
        ("build_machine".to_string(), "endian".to_string()),
        machine_endian,
    );
    vm.method_registry.insert(
        ("build_machine".to_string(), "kernel".to_string()),
        machine_kernel,
    );
    vm.method_registry.insert(
        ("build_machine".to_string(), "subsystem".to_string()),
        machine_subsystem,
    );

    // Subproject methods
    vm.method_registry.insert(
        ("subproject".to_string(), "found".to_string()),
        subproject_found,
    );
    vm.method_registry.insert(
        ("subproject".to_string(), "get_variable".to_string()),
        subproject_get_variable,
    );
    vm.method_registry.insert(
        ("subproject".to_string(), "dependency".to_string()),
        subproject_dependency,
    );

    // Run result methods
    vm.method_registry.insert(
        ("runresult".to_string(), "returncode".to_string()),
        run_result_returncode,
    );
    vm.method_registry.insert(
        ("runresult".to_string(), "compiled".to_string()),
        run_result_compiled,
    );
    vm.method_registry.insert(
        ("runresult".to_string(), "stdout".to_string()),
        run_result_stdout,
    );
    vm.method_registry.insert(
        ("runresult".to_string(), "stderr".to_string()),
        run_result_stderr,
    );

    // Generator methods
    vm.method_registry.insert(
        ("generator".to_string(), "process".to_string()),
        generator_process,
    );

    // Both libraries methods
    vm.method_registry.insert(
        ("both_libs".to_string(), "get_shared_lib".to_string()),
        both_libs_shared,
    );
    vm.method_registry.insert(
        ("both_libs".to_string(), "get_static_lib".to_string()),
        both_libs_static,
    );

    // File methods
    vm.method_registry.insert(
        ("file".to_string(), "full_path".to_string()),
        file_full_path,
    );
    vm.method_registry
        .insert(("file".to_string(), "found".to_string()), file_found);

    // Compiler methods
    register_compiler_methods(vm);

    // Module methods
    vm.method_registry
        .insert(("module".to_string(), "found".to_string()), module_found);

    // Module methods are registered in modules/
    crate::modules::register_methods(vm);
}

// ---- Required feature check helper ----

/// Check the `required` kwarg and wrap a boolean check result accordingly.
/// - Feature(Disabled): return Ok(Bool(false)) without running the check
/// - Feature(Enabled) + failed: return Err
/// - Bool(true) + failed: return Err
/// - otherwise: return Ok(Bool(result))
///
/// Returns Some(result) if handled early (disabled), None if the check should proceed.
fn check_required_disabled(args: &[CallArg], method_name: &str) -> Option<Result<Object, String>> {
    let required = VM::get_arg_value(args, "required");
    match required {
        Some(Object::Feature(FeatureState::Disabled)) => Some(Ok(Object::Bool(false))),
        Some(Object::Bool(_)) | Some(Object::Feature(_)) | None => None,
        Some(other) => Some(Err(format!(
            "{} keyword argument 'required' was of type {} but should have been one of: bool, UserFeatureOption",
            method_name,
            other.type_name()
        ))),
    }
}

fn check_required_result(
    args: &[CallArg],
    result: bool,
    error_msg: &str,
) -> Result<Object, String> {
    let required = VM::get_arg_value(args, "required");
    match required {
        Some(Object::Feature(FeatureState::Enabled)) if !result => Err(error_msg.to_string()),
        Some(Object::Bool(true)) if !result => Err(error_msg.to_string()),
        _ => Ok(Object::Bool(result)),
    }
}

// ---- String methods ----

fn str_contains(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    let s = obj.to_string_value();
    let substr = VM::get_positional_args(args)
        .first()
        .map(|v| v.to_string_value())
        .unwrap_or_default();
    Ok(Object::Bool(s.contains(&substr)))
}

fn str_startswith(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    let s = obj.to_string_value();
    let prefix = VM::get_positional_args(args)
        .first()
        .map(|v| v.to_string_value())
        .unwrap_or_default();
    Ok(Object::Bool(s.starts_with(&prefix)))
}

fn str_endswith(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    let s = obj.to_string_value();
    let suffix = VM::get_positional_args(args)
        .first()
        .map(|v| v.to_string_value())
        .unwrap_or_default();
    Ok(Object::Bool(s.ends_with(&suffix)))
}

fn str_format(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    let template = obj.to_string_value();
    let positional = VM::get_positional_args(args);
    // Phase 1: Single-pass replacement of @N@ patterns.
    // @N@ (where N is digits) takes priority over @@ at each position.
    let mut result = String::new();
    let chars: Vec<char> = template.chars().collect();
    let mut i = 0;
    while i < chars.len() {
        if chars[i] == '@' {
            // Try to match @N@ where N is one or more digits
            let start = i + 1;
            let mut j = start;
            while j < chars.len() && chars[j].is_ascii_digit() {
                j += 1;
            }
            if j > start && j < chars.len() && chars[j] == '@' {
                // Found @N@ pattern
                let idx: usize = chars[start..j].iter().collect::<String>().parse().unwrap();
                if idx < positional.len() {
                    result.push_str(&positional[idx].to_display_string());
                } else {
                    // Index out of range - keep original text
                    for c in &chars[i..=j] {
                        result.push(*c);
                    }
                }
                i = j + 1;
            } else {
                // Not an @N@ pattern, just output @
                result.push('@');
                i += 1;
            }
        } else {
            result.push(chars[i]);
            i += 1;
        }
    }
    // Phase 2: Replace @@ with literal @
    let result = result.replace("@@", "@");
    Ok(Object::String(result))
}

fn str_join(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    let sep = obj.to_string_value();
    let positional = VM::get_positional_args(args);
    let mut parts = Vec::new();
    for arg in &positional {
        flatten_into(arg, &mut parts);
    }
    Ok(Object::String(parts.join(&sep)))
}

fn flatten_into(obj: &Object, out: &mut Vec<String>) {
    match obj {
        Object::Array(arr) => {
            for item in arr {
                flatten_into(item, out);
            }
        }
        Object::String(s) => out.push(s.clone()),
        other => out.push(other.to_display_string()),
    }
}

fn str_replace(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    let s = obj.to_string_value();
    let positional = VM::get_positional_args(args);
    let old = positional
        .first()
        .map(|v| v.to_string_value())
        .unwrap_or_default();
    let new = positional
        .get(1)
        .map(|v| v.to_string_value())
        .unwrap_or_default();
    Ok(Object::String(s.replace(&old, &new)))
}

fn str_split(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    let s = obj.to_string_value();
    let positional = VM::get_positional_args(args);
    let sep = positional.first().map(|v| v.to_string_value());
    let parts: Vec<Object> = if let Some(sep) = sep {
        s.split(&sep)
            .map(|p| Object::String(p.to_string()))
            .collect()
    } else {
        s.split_whitespace()
            .map(|p| Object::String(p.to_string()))
            .collect()
    };
    Ok(Object::Array(parts))
}

fn str_splitlines(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    let s = obj.to_string_value();
    // Custom splitlines that handles \r\n, \r, and \n as line separators
    // (Rust's str::lines() does not treat lone \r as a separator)
    // Trailing line separator does not produce an extra empty line.
    let mut lines = Vec::new();
    let mut current = String::new();
    let bytes = s.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'\r' {
            lines.push(Object::String(std::mem::take(&mut current)));
            // Consume \r\n as a single separator
            if i + 1 < bytes.len() && bytes[i + 1] == b'\n' {
                i += 2;
            } else {
                i += 1;
            }
        } else if bytes[i] == b'\n' {
            lines.push(Object::String(std::mem::take(&mut current)));
            i += 1;
        } else {
            current.push(bytes[i] as char);
            i += 1;
        }
    }
    // Only add the last segment if it's non-empty (trailing separator doesn't add empty line)
    if !current.is_empty() {
        lines.push(Object::String(current));
    }
    Ok(Object::Array(lines))
}

fn str_strip(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    let s = obj.to_string_value();
    let chars = VM::get_positional_args(args)
        .first()
        .map(|v| v.to_string_value());
    let result = if let Some(chars) = chars {
        let chars: Vec<char> = chars.chars().collect();
        s.trim_matches(|c| chars.contains(&c)).to_string()
    } else {
        s.trim().to_string()
    };
    Ok(Object::String(result))
}

fn str_to_lower(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    Ok(Object::String(obj.to_string_value().to_lowercase()))
}

fn str_to_upper(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    Ok(Object::String(obj.to_string_value().to_uppercase()))
}

fn str_to_int(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    let s = obj.to_string_value();
    let s = s.trim();
    let val = if s.starts_with("0x") || s.starts_with("0X") {
        i64::from_str_radix(&s[2..], 16)
    } else if s.starts_with("0o") || s.starts_with("0O") {
        i64::from_str_radix(&s[2..], 8)
    } else if s.starts_with("0b") || s.starts_with("0B") {
        i64::from_str_radix(&s[2..], 2)
    } else {
        s.parse()
    };
    val.map(Object::Int)
        .map_err(|e| format!("Cannot convert '{}' to int: {}", s, e))
}

fn str_underscorify(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    let s = obj.to_string_value();
    let result: String = s
        .chars()
        .map(|c| if c.is_ascii_alphanumeric() { c } else { '_' })
        .collect();
    Ok(Object::String(result))
}

fn str_version_compare(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    let version = obj.to_string_value();
    let positional = VM::get_positional_args(args);
    let result = positional
        .iter()
        .all(|constraint| crate::options::version_compare(&version, &constraint.to_string_value()));
    Ok(Object::Bool(result))
}

fn str_substring(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    let s = obj.to_string_value();
    let chars: Vec<char> = s.chars().collect();
    let len = chars.len() as i64;
    let positional = VM::get_positional_args(args);
    let start_raw = positional
        .first()
        .and_then(|v| {
            if let Object::Int(n) = v {
                Some(*n)
            } else {
                None
            }
        })
        .unwrap_or(0);
    let end_raw = positional
        .get(1)
        .and_then(|v| {
            if let Object::Int(n) = v {
                Some(*n)
            } else {
                None
            }
        })
        .unwrap_or(len);
    // Handle negative indices
    let start = if start_raw < 0 {
        (len + start_raw).max(0)
    } else {
        start_raw.min(len)
    } as usize;
    let end = if end_raw < 0 {
        (len + end_raw).max(0)
    } else {
        end_raw.min(len)
    } as usize;
    if start >= end {
        Ok(Object::String(String::new()))
    } else {
        Ok(Object::String(chars[start..end].iter().collect()))
    }
}

fn str_length(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    Ok(Object::Int(obj.to_string_value().len() as i64))
}

// ---- List methods ----

fn list_contains_recursive(arr: &[Object], item: &Object) -> bool {
    for elem in arr {
        if elem == item {
            return true;
        }
        // Recursively search nested arrays for non-array items
        if let Object::Array(nested) = elem {
            if !matches!(item, Object::Array(_)) {
                if list_contains_recursive(nested, item) {
                    return true;
                }
            }
        }
    }
    false
}

fn list_contains(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::Array(arr) = obj {
        let item = VM::get_positional_args(args)
            .first()
            .cloned()
            .cloned()
            .unwrap_or(Object::None);
        Ok(Object::Bool(list_contains_recursive(arr, &item)))
    } else {
        Err("list.contains() called on non-list".to_string())
    }
}

fn list_length(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::Array(arr) = obj {
        Ok(Object::Int(arr.len() as i64))
    } else {
        Err("list.length() called on non-list".to_string())
    }
}

fn list_get(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::Array(arr) = obj {
        let positional = VM::get_positional_args(args);
        let idx = positional
            .first()
            .and_then(|v| {
                if let Object::Int(n) = v {
                    Some(*n)
                } else {
                    None
                }
            })
            .unwrap_or(0);
        let default = positional.get(1).cloned();
        let uidx = if idx < 0 {
            (arr.len() as i64 + idx) as usize
        } else {
            idx as usize
        };
        match arr.get(uidx) {
            Some(val) => Ok(val.clone()),
            None => default
                .cloned()
                .ok_or(format!("Index {} out of range", idx)),
        }
    } else {
        Err("list.get() called on non-list".to_string())
    }
}

// ---- Dict methods ----

fn list_flatten_recursive(arr: &[Object], out: &mut Vec<Object>) {
    for item in arr {
        if let Object::Array(nested) = item {
            list_flatten_recursive(nested, out);
        } else {
            out.push(item.clone());
        }
    }
}

fn list_flatten(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::Array(arr) = obj {
        let mut result = Vec::new();
        list_flatten_recursive(arr, &mut result);
        Ok(Object::Array(result))
    } else {
        Err("list.flatten() called on non-list".to_string())
    }
}

fn dict_has_key(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::Dict(entries) = obj {
        let key = VM::get_positional_args(args)
            .first()
            .map(|v| v.to_string_value())
            .unwrap_or_default();
        Ok(Object::Bool(entries.iter().any(|(k, _)| k == &key)))
    } else {
        Err("dict.has_key() called on non-dict".to_string())
    }
}

fn dict_get(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::Dict(entries) = obj {
        let positional = VM::get_positional_args(args);
        let key = positional
            .first()
            .map(|v| v.to_string_value())
            .unwrap_or_default();
        let default = positional.get(1).cloned();
        match entries.iter().find(|(k, _)| k == &key) {
            Some((_, v)) => Ok(v.clone()),
            None => default
                .cloned()
                .ok_or(format!("Key '{}' not found in dict", key)),
        }
    } else {
        Err("dict.get() called on non-dict".to_string())
    }
}

fn dict_keys(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::Dict(entries) = obj {
        Ok(Object::Array(
            entries
                .iter()
                .map(|(k, _)| Object::String(k.clone()))
                .collect(),
        ))
    } else {
        Err("dict.keys() called on non-dict".to_string())
    }
}

fn dict_values(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::Dict(entries) = obj {
        Ok(Object::Array(
            entries.iter().map(|(_, v)| v.clone()).collect(),
        ))
    } else {
        Err("dict.values() called on non-dict".to_string())
    }
}

fn dict_length(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::Dict(entries) = obj {
        Ok(Object::Int(entries.len() as i64))
    } else {
        Err("dict.length() called on non-dict".to_string())
    }
}

fn dict_add(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::Dict(entries) = obj {
        let positional = VM::get_positional_args(args);
        if let Some(Object::Dict(other)) = positional.first() {
            let mut result = entries.clone();
            for (k, v) in other {
                if let Some(existing) = result.iter_mut().find(|(ek, _)| ek == k) {
                    existing.1 = v.clone();
                } else {
                    result.push((k.clone(), v.clone()));
                }
            }
            Ok(Object::Dict(result))
        } else {
            Err("dict.add() requires a dict argument".to_string())
        }
    } else {
        Err("dict.add() called on non-dict".to_string())
    }
}

// ---- Int methods ----

fn int_is_even(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::Int(n) = obj {
        Ok(Object::Bool(n % 2 == 0))
    } else {
        Err("Not an int".to_string())
    }
}

fn int_is_odd(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::Int(n) = obj {
        Ok(Object::Bool(n % 2 != 0))
    } else {
        Err("Not an int".to_string())
    }
}

fn int_to_string(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::Int(n) = obj {
        let fill = VM::get_arg_int(args, "fill", 0);
        if fill > 0 {
            Ok(Object::String(format!(
                "{:0width$}",
                n,
                width = fill as usize
            )))
        } else {
            Ok(Object::String(n.to_string()))
        }
    } else {
        Err("Not an int".to_string())
    }
}

fn bool_to_string(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::Bool(b) = obj {
        let positional = VM::get_positional_args(args);
        if positional.len() >= 2 {
            let true_str = positional[0].to_string_value();
            let false_str = positional[1].to_string_value();
            Ok(Object::String(if *b { true_str } else { false_str }))
        } else {
            Ok(Object::String(if *b {
                "true".to_string()
            } else {
                "false".to_string()
            }))
        }
    } else {
        Err("Not a bool".to_string())
    }
}

fn bool_to_int(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::Bool(b) = obj {
        Ok(Object::Int(if *b { 1 } else { 0 }))
    } else {
        Err("Not a bool".to_string())
    }
}

// ---- Feature methods ----

fn feature_enabled(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::Feature(f) = obj {
        Ok(Object::Bool(*f == FeatureState::Enabled))
    } else {
        Err("Not a feature".to_string())
    }
}

fn feature_disabled(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::Feature(f) = obj {
        Ok(Object::Bool(*f == FeatureState::Disabled))
    } else {
        Err("Not a feature".to_string())
    }
}

fn feature_auto(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::Feature(f) = obj {
        Ok(Object::Bool(*f == FeatureState::Auto))
    } else {
        Err("Not a feature".to_string())
    }
}

fn feature_allowed(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::Feature(f) = obj {
        Ok(Object::Bool(*f != FeatureState::Disabled))
    } else {
        Err("Not a feature".to_string())
    }
}

fn feature_disable_auto_if(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::Feature(f) = obj {
        let cond = VM::get_positional_args(args)
            .first()
            .map(|v| v.is_truthy())
            .unwrap_or(false);
        if *f == FeatureState::Auto && cond {
            Ok(Object::Feature(FeatureState::Disabled))
        } else {
            Ok(obj.clone())
        }
    } else {
        Err("Not a feature".to_string())
    }
}

fn feature_enable_auto_if(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::Feature(f) = obj {
        let cond = VM::get_positional_args(args)
            .first()
            .map(|v| v.is_truthy())
            .unwrap_or(false);
        if *f == FeatureState::Auto && cond {
            Ok(Object::Feature(FeatureState::Enabled))
        } else {
            Ok(obj.clone())
        }
    } else {
        Err("Not a feature".to_string())
    }
}

fn feature_require(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::Feature(f) = obj {
        let cond = VM::get_positional_args(args)
            .first()
            .map(|v| v.is_truthy())
            .unwrap_or(true);
        if *f == FeatureState::Enabled && !cond {
            let msg =
                VM::get_arg_str(args, "error_message", usize::MAX).unwrap_or("requirement not met");
            return Err(format!("Feature requirement not met: {}", msg));
        }
        if !cond {
            Ok(Object::Feature(FeatureState::Disabled))
        } else {
            Ok(obj.clone())
        }
    } else {
        Err("Not a feature".to_string())
    }
}

fn feature_enable_if(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::Feature(f) = obj {
        let cond = VM::get_positional_args(args)
            .first()
            .map(|v| v.is_truthy())
            .unwrap_or(false);
        if cond && *f != FeatureState::Disabled {
            Ok(Object::Feature(FeatureState::Enabled))
        } else {
            Ok(obj.clone())
        }
    } else {
        Err("Not a feature".to_string())
    }
}

fn feature_disable_if(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::Feature(f) = obj {
        let cond = VM::get_positional_args(args)
            .first()
            .map(|v| v.is_truthy())
            .unwrap_or(false);
        if cond && *f != FeatureState::Enabled {
            Ok(Object::Feature(FeatureState::Disabled))
        } else {
            Ok(obj.clone())
        }
    } else {
        Err("Not a feature".to_string())
    }
}

// ---- Dependency methods ----

fn dep_found(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::Dependency(d) = obj {
        Ok(Object::Bool(d.found))
    } else {
        Err("Not a dependency".to_string())
    }
}

fn dep_name(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::Dependency(d) = obj {
        Ok(Object::String(d.name.clone()))
    } else {
        Err("Not a dependency".to_string())
    }
}

fn dep_version(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::Dependency(d) = obj {
        Ok(Object::String(d.version.clone()))
    } else {
        Err("Not a dependency".to_string())
    }
}

fn dep_get_variable(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::Dependency(d) = obj {
        let positional = VM::get_positional_args(args);

        // For internal dependencies, prefer 'internal' kwarg, then positional arg
        if d.is_internal {
            let var_name = VM::get_arg_str(args, "internal", usize::MAX)
                .map(String::from)
                .or_else(|| positional.first().map(|v| v.to_string_value()));

            if let Some(name) = var_name {
                if let Some(val) = d.variables.get(&name) {
                    return Ok(Object::String(val.clone()));
                }
            }
        } else {
            // For external deps, try type-specific kwargs, falling back to stored variables
            // Try pkgconfig kwarg
            if let Some(var) = VM::get_arg_str(args, "pkgconfig", usize::MAX) {
                if let Some(val) = d.variables.get(var) {
                    return Ok(Object::String(val.clone()));
                }
            }
            // Try configtool kwarg
            if let Some(var) = VM::get_arg_str(args, "configtool", usize::MAX) {
                if let Some(val) = d.variables.get(var) {
                    return Ok(Object::String(val.clone()));
                }
                if let Some(config_tool) = &d.config_tool {
                    if let Ok(output) = std::process::Command::new(config_tool)
                        .arg(format!("--{}", var))
                        .output()
                    {
                        if output.status.success() {
                            let val = String::from_utf8_lossy(&output.stdout).trim().to_string();
                            if !val.is_empty() {
                                return Ok(Object::String(val));
                            }
                        }
                    }
                }
            }
            // Try cmake kwarg
            if let Some(var) = VM::get_arg_str(args, "cmake", usize::MAX) {
                if let Some(val) = d.variables.get(var) {
                    return Ok(Object::String(val.clone()));
                }
            }
            // Try positional arg as generic lookup
            if let Some(first) = positional.first() {
                let var = first.to_string_value();
                if let Some(val) = d.variables.get(&var) {
                    return Ok(Object::String(val.clone()));
                }
            }
        }

        // Fall back to default_value
        let default = VM::get_arg_str(args, "default_value", usize::MAX)
            .map(|s| Object::String(s.to_string()));
        default.ok_or_else(|| "Variable not found in dependency".to_string())
    } else {
        Err("Not a dependency".to_string())
    }
}

pub(crate) fn dep_get_pkgconfig_variable(
    _vm: &mut VM,
    obj: &Object,
    args: &[CallArg],
) -> Result<Object, String> {
    if let Object::Dependency(d) = obj {
        let positional = VM::get_positional_args(args);
        let var_name = positional.first().map(|v| v.to_string_value());

        if let Some(var) = var_name {
            // First check stored variables
            if let Some(val) = d.variables.get(&var) {
                return Ok(Object::String(val.clone()));
            }
        }

        let default = VM::get_arg_str(args, "default_value", usize::MAX)
            .map(|s| Object::String(s.to_string()));
        default.ok_or_else(|| "Variable not found in dependency".to_string())
    } else {
        Err("Not a dependency".to_string())
    }
}

fn dep_get_configtool_variable(
    _vm: &mut VM,
    obj: &Object,
    args: &[CallArg],
) -> Result<Object, String> {
    if let Object::Dependency(d) = obj {
        let positional = VM::get_positional_args(args);
        let var_name = positional
            .first()
            .map(|v| v.to_string_value())
            .or_else(|| VM::get_arg_str(args, "configtool", usize::MAX).map(String::from));

        if let Some(var) = var_name {
            // First check stored variables
            if let Some(val) = d.variables.get(&var) {
                return Ok(Object::String(val.clone()));
            }
            // Try running the config tool
            if let Some(config_tool) = &d.config_tool {
                if let Ok(output) = std::process::Command::new(config_tool)
                    .arg(format!("--{}", var))
                    .output()
                {
                    if output.status.success() {
                        let val = String::from_utf8_lossy(&output.stdout).trim().to_string();
                        return Ok(Object::String(val));
                    }
                }
            }
        }

        let default = VM::get_arg_str(args, "default_value", usize::MAX)
            .map(|s| Object::String(s.to_string()));
        default.ok_or_else(|| "Variable not found in dependency".to_string())
    } else {
        Err("Not a dependency".to_string())
    }
}

fn dep_type_name(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::Dependency(d) = obj {
        let t = if !d.found {
            "not-found".to_string()
        } else if !d.kind.is_empty() {
            d.kind.clone()
        } else if d.is_internal {
            "internal".to_string()
        } else {
            "pkgconfig".to_string()
        };
        Ok(Object::String(t))
    } else {
        Err("Not a dependency".to_string())
    }
}

fn dep_partial_dependency(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::Dependency(d) = obj {
        Ok(Object::Dependency(partial_dependency(d, &PartialDependency {
            compile_args: VM::get_arg_bool(args, "compile_args", false),
            link_args: VM::get_arg_bool(args, "link_args", false),
            links: VM::get_arg_bool(args, "links", false),
            includes: VM::get_arg_bool(args, "includes", false),
            sources: VM::get_arg_bool(args, "sources", false),
        })))
    } else {
        Err("Not a dependency".to_string())
    }
}

/// The parts that `partial_dependency()` keeps.
struct PartialDependency {
    compile_args: bool,
    link_args: bool,
    links: bool,
    includes: bool,
    sources: bool,
}

/// `dependency` without the parts that aren't asked for. It keeps its name, kind and version
/// requirements, so that a generated pkg-config file still lists it.
fn partial_dependency(dependency: &DependencyData, keep: &PartialDependency) -> DependencyData {
    let mut partial = dependency.clone();
    if !keep.compile_args {
        partial.compile_args.clear();
        partial.pkgconfig_compile_args = None;
    }
    if !keep.link_args {
        partial.link_args.clear();
    }
    if !keep.links {
        partial.link_with.clear();
        partial.link_whole.clear();
    }
    // The directories of an external dependency come from its compile arguments.
    if !(if dependency.is_internal { keep.includes } else { keep.compile_args }) {
        partial.include_dirs.clear();
        partial.include_dir_system = None;
        partial.pkgconfig_include_dirs = None;
    }
    if !keep.sources {
        partial.sources.clear();
    }
    for nested in &mut partial.dependencies {
        if let Object::Dependency(nested) = nested {
            *nested = partial_dependency(nested, keep);
        }
    }
    partial
}

fn dep_include_type(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    let Object::Dependency(dependency) = obj else { return Err("Not a dependency".to_string()); };
    Ok(Object::String(dependency.include_type.name().to_string()))
}

fn dep_as_system(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    let Object::Dependency(dependency) = obj else { return Err("Not a dependency".to_string()); };
    let include_type = match args {
        [] => DependencyIncludeType::System,
        [CallArg { name: None, value: Object::String(value) }] => DependencyIncludeType::parse(value)
            .ok_or_else(|| format!("Dependency.as_system must be preserve, system, or non-system, not {value}"))?,
        _ => return Err("Dependency.as_system takes at most one string argument".to_string()),
    };
    let mut view = dependency.clone();
    view.include_type = include_type;
    Ok(Object::Dependency(view))
}

fn dep_as_link_whole(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    let Object::Dependency(dependency) = obj else {
        return Err("Not a dependency".to_string());
    };
    if !dependency.is_internal {
        return Err("as_link_whole method is only supported on declare_dependency() objects".to_string());
    }
    let mut whole = dependency.clone();
    let mut libraries = Vec::new();
    for library in std::mem::take(&mut whole.link_with) {
        crate::builtins::functions::flatten_objects(&library, &mut libraries);
    }
    for library in &mut libraries {
        if let Object::BothLibraries(preferred, _) = library {
            *library = preferred.as_ref().clone();
        }
    }
    if libraries.iter().any(|library| library.library("shared_library").is_some()) {
        return Err("Cannot convert a dependency to link_whole when it contains a SharedLibrary".to_string());
    }
    whole.link_whole.extend(libraries);
    Ok(Object::Dependency(whole))
}

// ---- Build target methods ----

fn target_full_path(vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::BuildTarget(t) = obj {
        let output = t.outputs.first().unwrap_or(&t.name);
        Ok(Object::String(target_output_path(&vm.build_root, &t.subdir, output)))
    } else {
        Err("Not a build target".to_string())
    }
}

/// The target's directory, relative to the build directory.
fn target_outdir(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::BuildTarget(t) = obj {
        Ok(Object::String(t.subdir.clone()))
    } else {
        Err("Not a build target".to_string())
    }
}

fn target_name(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::BuildTarget(t) = obj {
        Ok(Object::String(t.name.clone()))
    } else {
        Err("Not a build target".to_string())
    }
}

fn target_found(_vm: &mut VM, _obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    Ok(Object::Bool(true))
}

fn target_extract_objects(
    vm: &mut VM,
    obj: &Object,
    args: &[CallArg],
) -> Result<Object, String> {
    let Object::BuildTarget(reference) = obj else {
        return Err("Not a build target".to_string());
    };
    let output = reference.outputs.first();
    let target = vm.build_data.targets.iter()
        .find(|target| target.id == reference.id && output == Some(&target.output_name))
        .ok_or_else(|| format!("Unknown extracted object target: {}", reference.id))?;
    // A string names a file from the directory of the target, not of this call.
    let absolute = |source: &str| target_output_path(&vm.source_root, &target.subdir, source);
    let mut wanted = Vec::new();
    for argument in VM::get_positional_args(args) {
        crate::builtins::functions::flatten_objects(argument, &mut wanted);
    }
    let mut sources = Vec::new();
    for object in &wanted {
        let mut named = Vec::new();
        match object {
            Object::String(source) => named.push(source.clone()),
            Object::File(_) | Object::CustomTarget(_) | Object::CustomTargetIndex(..) | Object::GeneratedList(_) => {
                crate::builtins::functions::collect_sources(vm, object, &mut named)?;
            }
            other => {
                return Err(format!(
                    "Object extraction arguments must be strings, Files or targets (got {}).",
                    other.type_name()
                ))
            }
        }
        for name in named {
            let known = target.sources.iter().find(|source| **source == name || absolute(source) == absolute(&name));
            sources.push(known.ok_or_else(|| format!("Tried to extract unknown source {name}."))?.clone());
        }
    }
    Ok(Object::ExtractedObjects(ExtractedObjects {
        target: reference.clone(),
        recursive: false,
        sources: Some(sources),
    }))
}

fn target_extract_all_objects(
    _vm: &mut VM,
    obj: &Object,
    args: &[CallArg],
) -> Result<Object, String> {
    let Object::BuildTarget(target) = obj else {
        return Err("Not a build target".to_string());
    };
    Ok(Object::ExtractedObjects(ExtractedObjects {
        target: target.clone(),
        recursive: VM::get_arg_bool(args, "recursive", false),
        sources: None,
    }))
}

fn target_private_dir_include(
    vm: &mut VM,
    obj: &Object,
    _args: &[CallArg],
) -> Result<Object, String> {
    if let Object::BuildTarget(t) = obj {
        let output = t.outputs.first().ok_or("build target has no output")?;
        // The backend puts the target's private objects and generated files
        // in <subdir>/<output>.p under the backend's top build root.
        let relative = std::path::Path::new(&t.subdir).join(format!("{output}.p"));
        let path = std::path::Path::new(&vm.build_root).join(&relative);
        Ok(Object::IncludeDirs(IncludeDirsData {
            dirs: vec![path.to_string_lossy().into_owned()],
            pkgconfig_dirs: Some(vec![relative.to_string_lossy().into_owned()]),
            is_system: false,
        }))
    } else {
        Err("Not a build target".to_string())
    }
}

// ---- Custom target methods ----

fn custom_target_full_path(vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::CustomTarget(t) = obj {
        let output = t.outputs.first().cloned().unwrap_or_default();
        Ok(Object::String(target_output_path(&vm.build_root, &t.subdir, &output)))
    } else {
        Err("Not a custom target".to_string())
    }
}

fn custom_target_to_list(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::CustomTarget(t) = obj {
        let list: Vec<Object> = t
            .outputs
            .iter()
            .enumerate()
            .map(|(i, _)| Object::CustomTargetIndex(t.clone(), i))
            .collect();
        Ok(Object::Array(list))
    } else {
        Err("Not a custom target".to_string())
    }
}

fn custom_target_found(_vm: &mut VM, _obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    Ok(Object::Bool(true))
}

// ---- Custom target index methods ----

fn custom_idx_full_path(vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::CustomTargetIndex(t, index) = obj {
        let output = t.outputs.get(*index)
            .ok_or_else(|| format!("Custom target {} has no output {index}", t.name))?;
        Ok(Object::String(target_output_path(&vm.build_root, &t.subdir, output)))
    } else {
        Err("full_path() called on non-custom-target-index".to_string())
    }
}

// ---- External program methods ----

fn program_found(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::ExternalProgram(p) = obj {
        Ok(Object::Bool(p.found))
    } else {
        Err("Not a program".to_string())
    }
}

fn program_full_path(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::ExternalProgram(p) = obj {
        Ok(Object::String(p.path.clone()))
    } else {
        Err("Not a program".to_string())
    }
}

fn program_version(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::ExternalProgram(p) = obj {
        Ok(Object::String(p.version.clone().unwrap_or_default()))
    } else {
        Err("Not a program".to_string())
    }
}

fn program_install_sources(
    _vm: &mut VM,
    _obj: &Object,
    _args: &[CallArg],
) -> Result<Object, String> {
    // This is a Python module method; we accept and ignore it
    Ok(Object::None)
}

// ---- Configuration data methods ----

fn cfg_set(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    let positional = VM::get_positional_args(args);
    // Deprecated: conf.set(['key', 'value']) - first arg is an array to be flattened
    let (key, value) = if positional.len() == 1 {
        if let Object::Array(arr) = positional[0] {
            let k = arr.first().map(|v| v.to_string_value()).unwrap_or_default();
            let v = arr.get(1).cloned().unwrap_or(Object::None);
            (k, v)
        } else {
            (positional[0].to_string_value(), Object::None)
        }
    } else {
        let k = positional
            .first()
            .map(|v| v.to_string_value())
            .unwrap_or_default();
        let v = positional
            .get(1)
            .map(|v| (*v).clone())
            .unwrap_or(Object::None);
        (k, v)
    };
    let description = VM::get_arg_str(args, "description", usize::MAX).map(String::from);

    if let Object::ConfigurationData(data) = obj {
        data.values.borrow_mut().insert(key, (value, description));
        Ok(obj.clone())
    } else {
        Err("Not configuration data".to_string())
    }
}

fn cfg_set10(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    let positional = VM::get_positional_args(args);
    let key = positional
        .first()
        .map(|v| v.to_string_value())
        .unwrap_or_default();
    let cond = positional.get(1).map(|v| v.is_truthy()).unwrap_or(false);
    let description = VM::get_arg_str(args, "description", usize::MAX).map(String::from);

    if let Object::ConfigurationData(data) = obj {
        data.values
            .borrow_mut()
            .insert(key, (Object::Int(if cond { 1 } else { 0 }), description));
        Ok(obj.clone())
    } else {
        Err("Not configuration data".to_string())
    }
}

fn cfg_set_quoted(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    let positional = VM::get_positional_args(args);
    let key = positional
        .first()
        .map(|v| v.to_string_value())
        .unwrap_or_default();
    let value = positional
        .get(1)
        .map(|v| format!("\"{}\"", v.to_string_value()))
        .unwrap_or_default();
    let description = VM::get_arg_str(args, "description", usize::MAX).map(String::from);

    if let Object::ConfigurationData(data) = obj {
        data.values
            .borrow_mut()
            .insert(key, (Object::String(value), description));
        Ok(obj.clone())
    } else {
        Err("Not configuration data".to_string())
    }
}

fn cfg_has(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::ConfigurationData(data) = obj {
        let key = VM::get_positional_args(args)
            .first()
            .map(|v| v.to_string_value())
            .unwrap_or_default();
        Ok(Object::Bool(data.values.borrow().contains_key(&key)))
    } else {
        Err("Not configuration data".to_string())
    }
}

fn cfg_get(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::ConfigurationData(data) = obj {
        let positional = VM::get_positional_args(args);
        let key = positional
            .first()
            .map(|v| v.to_string_value())
            .unwrap_or_default();
        let default = positional.get(1);
        let values = data.values.borrow();
        match values.get(&key) {
            Some((val, _)) => Ok(val.clone()),
            None => default
                .map(|v| (*v).clone())
                .ok_or(format!("Key '{}' not found in configuration data", key)),
        }
    } else {
        Err("Not configuration data".to_string())
    }
}

fn cfg_get_unquoted(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::ConfigurationData(data) = obj {
        let key = VM::get_positional_args(args)
            .first()
            .map(|v| v.to_string_value())
            .unwrap_or_default();
        let values = data.values.borrow();
        match values.get(&key) {
            Some((Object::String(s), _)) => {
                let unquoted = s.trim_matches('"').to_string();
                Ok(Object::String(unquoted))
            }
            Some((val, _)) => Ok(val.clone()),
            None => Err(format!("Key '{}' not found", key)),
        }
    } else {
        Err("Not configuration data".to_string())
    }
}

fn cfg_keys(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::ConfigurationData(data) = obj {
        let values = data.values.borrow();
        let mut keys: Vec<String> = values.keys().cloned().collect();
        keys.sort();
        let keys: Vec<Object> = keys.into_iter().map(Object::String).collect();
        Ok(Object::Array(keys))
    } else {
        Err("Not configuration data".to_string())
    }
}

fn cfg_merge_from(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::ConfigurationData(data) = obj {
        if let Some(Object::ConfigurationData(other)) =
            VM::get_positional_args(args).first().map(|v| *v)
        {
            let other_values = other.values.borrow();
            let mut my_values = data.values.borrow_mut();
            for (k, v) in other_values.iter() {
                my_values.insert(k.clone(), v.clone());
            }
        }
        Ok(obj.clone())
    } else {
        Err("Not configuration data".to_string())
    }
}

// ---- Environment methods ----

fn env_set(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::Environment(env) = obj {
        let positional = VM::get_positional_args(args);
        let key = positional
            .first()
            .map(|v| v.to_string_value())
            .unwrap_or_default();
        let sep = VM::get_arg_str(args, "separator", usize::MAX)
            .unwrap_or(":")
            .to_string();
        let value = positional
            .iter()
            .skip(1)
            .map(|v| v.to_string_value())
            .collect::<Vec<_>>()
            .join(&sep);
        // Check if the variable was previously unset
        let values = env.values.borrow();
        let was_unset = values
            .iter()
            .any(|(k, op)| k == &key && matches!(op, EnvOp::Unset));
        drop(values);
        if was_unset {
            return Err(format!(
                "You cannot set the already unset variable '{}'",
                key
            ));
        }
        env.values.borrow_mut().push((key, EnvOp::Set(value)));
        Ok(obj.clone())
    } else {
        Err("Not an environment".to_string())
    }
}

fn env_prepend(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::Environment(env) = obj {
        let positional = VM::get_positional_args(args);
        let key = positional
            .first()
            .map(|v| v.to_string_value())
            .unwrap_or_default();
        let sep = VM::get_arg_str(args, "separator", usize::MAX)
            .unwrap_or(":")
            .to_string();
        let value = positional
            .iter()
            .skip(1)
            .map(|v| v.to_string_value())
            .collect::<Vec<_>>()
            .join(&sep);
        // Check if the variable was previously unset
        let values = env.values.borrow();
        let was_unset = values
            .iter()
            .any(|(k, op)| k == &key && matches!(op, EnvOp::Unset));
        drop(values);
        if was_unset {
            return Err(format!("You cannot prepend to unset variable '{}'", key));
        }
        env.values
            .borrow_mut()
            .push((key, EnvOp::Prepend(value, sep)));
        Ok(obj.clone())
    } else {
        Err("Not an environment".to_string())
    }
}

fn env_append(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::Environment(env) = obj {
        let positional = VM::get_positional_args(args);
        let key = positional
            .first()
            .map(|v| v.to_string_value())
            .unwrap_or_default();
        let sep = VM::get_arg_str(args, "separator", usize::MAX)
            .unwrap_or(":")
            .to_string();
        let value = positional
            .iter()
            .skip(1)
            .map(|v| v.to_string_value())
            .collect::<Vec<_>>()
            .join(&sep);
        // Check if the variable was previously unset
        let values = env.values.borrow();
        let was_unset = values
            .iter()
            .any(|(k, op)| k == &key && matches!(op, EnvOp::Unset));
        drop(values);
        if was_unset {
            return Err(format!("You cannot append to unset variable '{}'", key));
        }
        env.values
            .borrow_mut()
            .push((key, EnvOp::Append(value, sep)));
        Ok(obj.clone())
    } else {
        Err("Not an environment".to_string())
    }
}

fn env_unset(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::Environment(env) = obj {
        let positional = VM::get_positional_args(args);
        for arg in &positional {
            if let Object::String(key) = arg {
                // Check if the variable has already been set/appended/prepended
                let values = env.values.borrow();
                let already_set = values
                    .iter()
                    .any(|(k, op)| k == key && !matches!(op, EnvOp::Unset));
                drop(values);
                if already_set {
                    return Err(format!(
                        "You cannot unset the '{}' variable because it is already set",
                        key
                    ));
                }
                env.values.borrow_mut().push((key.clone(), EnvOp::Unset));
            }
        }
    }
    Ok(Object::None)
}

// ---- Meson object methods ----

fn meson_version(_vm: &mut VM, _obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    Ok(Object::String(crate::VERSION.to_string()))
}

fn meson_project_name(vm: &mut VM, _obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    Ok(Object::String(
        vm.project
            .as_ref()
            .map(|p| p.name.clone())
            .unwrap_or_default(),
    ))
}

fn meson_project_version(vm: &mut VM, _obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    Ok(Object::String(
        vm.project
            .as_ref()
            .map(|p| p.version.clone())
            .unwrap_or_default(),
    ))
}

fn meson_project_license(vm: &mut VM, _obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    let licenses = vm
        .project
        .as_ref()
        .map(|p| p.license.clone())
        .unwrap_or_default();
    Ok(Object::Array(
        licenses.into_iter().map(Object::String).collect(),
    ))
}

fn meson_project_license_files(
    vm: &mut VM,
    _obj: &Object,
    _args: &[CallArg],
) -> Result<Object, String> {
    let files = vm
        .project
        .as_ref()
        .map(|p| p.license_files.clone())
        .unwrap_or_default();
    Ok(Object::Array(
        files.into_iter().map(Object::String).collect(),
    ))
}

fn meson_source_root(vm: &mut VM, _obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    Ok(Object::String(vm.project_source_dir()))
}

fn meson_build_root(vm: &mut VM, _obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    Ok(Object::String(vm.project_build_dir()))
}

fn meson_global_source_root(
    vm: &mut VM,
    _obj: &Object,
    _args: &[CallArg],
) -> Result<Object, String> {
    Ok(Object::String(vm.source_root.clone()))
}

fn meson_global_build_root(
    vm: &mut VM,
    _obj: &Object,
    _args: &[CallArg],
) -> Result<Object, String> {
    Ok(Object::String(vm.build_root.clone()))
}

fn meson_current_source_dir(
    vm: &mut VM,
    _obj: &Object,
    _args: &[CallArg],
) -> Result<Object, String> {
    if vm.current_subdir.is_empty() {
        Ok(Object::String(vm.source_root.clone()))
    } else {
        Ok(Object::String(format!(
            "{}/{}",
            vm.source_root, vm.current_subdir
        )))
    }
}

fn meson_current_build_dir(
    vm: &mut VM,
    _obj: &Object,
    _args: &[CallArg],
) -> Result<Object, String> {
    if vm.current_subdir.is_empty() {
        Ok(Object::String(vm.build_root.clone()))
    } else {
        Ok(Object::String(format!(
            "{}/{}",
            vm.build_root, vm.current_subdir
        )))
    }
}

fn meson_is_cross_build(_vm: &mut VM, _obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    Ok(Object::Bool(false))
}

fn meson_is_subproject(vm: &mut VM, _obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    Ok(Object::Bool(vm.is_subproject))
}

fn meson_backend(_vm: &mut VM, _obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    Ok(Object::String("ninja".to_string()))
}

fn meson_is_unity(_vm: &mut VM, _obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    Ok(Object::Bool(false))
}

fn meson_get_compiler(vm: &mut VM, _obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    let lang = VM::get_positional_args(args)
        .first()
        .map(|v| v.to_string_value())
        .unwrap_or_default();
    let key = format!("compiler_{}", lang);
    vm.variables
        .get(&key)
        .cloned()
        .or_else(|| vm.globals.get(&key).cloned())
        .ok_or(format!("No compiler for language '{}'", lang))
}

fn meson_get_cross_property(
    _vm: &mut VM,
    _obj: &Object,
    args: &[CallArg],
) -> Result<Object, String> {
    let positional = VM::get_positional_args(args);
    positional
        .get(1)
        .cloned()
        .cloned()
        .ok_or("No cross property found".to_string())
}

fn meson_get_external_property(
    vm: &mut VM,
    _obj: &Object,
    args: &[CallArg],
) -> Result<Object, String> {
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
        .ok_or("get_external_property() requires a property name")?;

    let fallback = positional.get(1).cloned().cloned();

    // Look up in native properties
    if let Some(val) = vm.native_properties.get(&name) {
        return Ok(val.clone());
    }

    // Return fallback if provided
    if let Some(fb) = fallback {
        return Ok(fb);
    }

    Err(format!("External property '{}' not found", name))
}

fn meson_has_external_property(
    vm: &mut VM,
    _obj: &Object,
    args: &[CallArg],
) -> Result<Object, String> {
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
    Ok(Object::Bool(vm.native_properties.contains_key(&name)))
}

fn meson_can_run_host_binaries(
    _vm: &mut VM,
    _obj: &Object,
    _args: &[CallArg],
) -> Result<Object, String> {
    Ok(Object::Bool(true))
}

fn flatten_script_arg(value: &Object, out: &mut Vec<Object>) {
    match value {
        Object::Array(items) => {
            for item in items {
                flatten_script_arg(item, out);
            }
        }
        other => out.push(other.clone()),
    }
}

fn script_target_output(vm: &VM, subdir: &str, output: &str) -> String {
    if subdir.is_empty() {
        format!("{}/{}", vm.build_root, output)
    } else {
        format!("{}/{}/{}", vm.build_root, subdir, output)
    }
}

fn script_target_argument(subdir: &str, output: &str) -> String {
    if subdir.is_empty() {
        output.to_string()
    } else {
        format!("{}/{}", subdir, output)
    }
}

fn script_program_command(vm: &VM, program: &Object) -> Result<Vec<String>, String> {
    match program {
        Object::String(name) => {
            if let Some(overridden) = vm.build_data.find_program_overrides.get(name) {
                return script_program_command(vm, overridden);
            }
            match crate::builtins::functions::resolve_program_path(vm, name) {
                Some(path) => crate::builtins::functions::script_command_from_path(&path),
                None => Err(format!("Program '{}' not found or not executable", name)),
            }
        }
        Object::ExternalProgram(program) => {
            if !program.found {
                return Err(format!(
                    "Program '{}' not found or not executable",
                    program.name
                ));
            }
            crate::builtins::functions::script_command_from_path(&program.path)
        }
        Object::File(file) => {
            let path = resolved_file_path(vm, file);
            crate::builtins::functions::script_command_from_path(&path)
        }
        Object::BuildTarget(target) => {
            if target.target_type != "executable" {
                return Err("meson script requires an executable build target".to_string());
            }
            let output = target
                .outputs
                .first()
                .ok_or("meson script executable target has no output")?;
            Ok(vec![script_target_output(vm, &target.subdir, output)])
        }
        other => Err(format!(
            "Meson script program must be a string, file, external program or executable, not {}",
            other.type_name()
        )),
    }
}

fn append_script_arguments(vm: &VM, value: &Object, out: &mut Vec<String>) -> Result<(), String> {
    match value {
        Object::Array(items) => {
            for item in items {
                append_script_arguments(vm, item, out)?;
            }
        }
        Object::String(string) => out.push(string.clone()),
        Object::File(file) => {
            if file.is_built {
                out.push(script_target_argument(&file.subdir, &file.path));
            } else {
                out.push(resolved_file_path(vm, file));
            }
        }
        Object::BuildTarget(target) => {
            for output in &target.outputs {
                out.push(script_target_argument(&target.subdir, output));
            }
        }
        Object::CustomTarget(target) => {
            for output in &target.outputs {
                out.push(script_target_argument(&target.subdir, output));
            }
        }
        Object::CustomTargetIndex(target, index) => {
            if let Some(output) = target.outputs.get(*index) {
                out.push(script_target_argument(&target.subdir, output));
            }
        }
        Object::ExternalProgram(program) => {
            let mut command = vec![program.path.clone()];
            crate::builtins::functions::wrap_script_command(&mut command);
            out.extend(command);
        }
        other => {
            return Err(format!(
                "Meson script argument has unsupported type {}",
                other.type_name()
            ));
        }
    }
    Ok(())
}

fn script_command(vm: &VM, args: &[CallArg], method: &str) -> Result<Vec<String>, String> {
    let mut positional = Vec::new();
    for argument in VM::get_positional_args(args) {
        flatten_script_arg(argument, &mut positional);
    }
    let program = positional
        .first()
        .ok_or_else(|| format!("{}() requires at least one argument", method))?;
    let mut command = script_program_command(vm, program)?;
    for argument in positional.iter().skip(1) {
        append_script_arguments(vm, argument, &mut command)?;
    }
    Ok(command)
}

fn meson_add_install_script(vm: &mut VM, _obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    let command = script_command(vm, args, "meson.add_install_script")?;
    vm.build_data.install_scripts.push(InstallScriptData {
        command,
        skip_if_destdir: VM::get_arg_bool(args, "skip_if_destdir", false),
        dry_run: VM::get_arg_bool(args, "dry_run", false),
        install_tag: VM::get_arg_str(args, "install_tag", usize::MAX).map(String::from),
        subproject: vm.subproject_name.clone(),
    });
    Ok(Object::None)
}

fn meson_add_postconf_script(
    vm: &mut VM,
    _obj: &Object,
    args: &[CallArg],
) -> Result<Object, String> {
    let command = script_command(vm, args, "meson.add_postconf_script")?;
    vm.build_data.postconf_scripts.push(command);
    Ok(Object::None)
}

fn meson_add_dist_script(vm: &mut VM, _obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    let command = script_command(vm, args, "meson.add_dist_script")?;
    vm.build_data.dist_scripts.push(command);
    Ok(Object::None)
}

fn meson_noop(_vm: &mut VM, _obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    Ok(Object::None)
}

fn meson_override_dependency(
    vm: &mut VM,
    _obj: &Object,
    args: &[CallArg],
) -> Result<Object, String> {
    let positional = VM::get_positional_args(args);
    let name = positional
        .first()
        .map(|v| v.to_string_value())
        .unwrap_or_default();
    let dep = positional.get(1).cloned().cloned().unwrap_or(Object::None);
    let static_flag: Option<bool> = match VM::get_arg_value(args, "static") {
        Some(Object::Bool(b)) => Some(*b),
        _ => {
            // If unspecified, inherit from the active project's default_library
            // option. This mirrors upstream meson's behavior where an override
            // declared inside a subproject built with `default_library=static`
            // is implicitly tagged static.
            if vm.is_subproject {
                match vm.options.get("default_library") {
                    Some(Object::String(s)) if s == "static" => Some(true),
                    Some(Object::String(s)) if s == "shared" => Some(false),
                    _ => None,
                }
            } else {
                None
            }
        }
    };
    let dep_with_name = match dep {
        Object::Dependency(mut d) => {
            d.name = name.clone();
            Object::Dependency(d)
        }
        other => other,
    };
    let entries = vm
        .build_data
        .dependency_overrides
        .entry(name.clone())
        .or_default();
    if let Some(slot) = entries.iter_mut().find(|(s, _)| *s == static_flag) {
        slot.1 = dep_with_name.clone();
    } else {
        entries.push((static_flag, dep_with_name.clone()));
    }
    if static_flag.is_none() || !vm.build_data.dependencies.contains_key(&name) {
        vm.build_data.dependencies.insert(name, dep_with_name);
    }
    Ok(Object::None)
}

fn meson_override_find_program(
    vm: &mut VM,
    _obj: &Object,
    args: &[CallArg],
) -> Result<Object, String> {
    let positional = VM::get_positional_args(args);
    let name = positional
        .first()
        .map(|v| v.to_string_value())
        .unwrap_or_default();
    let raw = positional.get(1).cloned().cloned().unwrap_or(Object::None);
    let prog = match raw {
        Object::File(ref f) => {
            let path = if f.is_built {
                if f.subdir.is_empty() {
                    format!("{}/{}", vm.build_root, f.path)
                } else {
                    format!("{}/{}/{}", vm.build_root, f.subdir, f.path)
                }
            } else {
                if f.subdir.is_empty() {
                    format!("{}/{}", vm.source_root, f.path)
                } else {
                    format!("{}/{}/{}", vm.source_root, f.subdir, f.path)
                }
            };
            Object::ExternalProgram(ExternalProgramData {
                name: name.clone(),
                path,
                found: true,
                version: None,
            })
        }
        other => other,
    };
    vm.build_data.find_program_overrides.insert(name, prog);
    Ok(Object::None)
}

// ---- Machine info methods ----

fn machine_system(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::MachineInfo(m) = obj {
        Ok(Object::String(m.system.clone()))
    } else {
        Err("Not machine info".to_string())
    }
}

fn machine_cpu_family(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::MachineInfo(m) = obj {
        Ok(Object::String(m.cpu_family.clone()))
    } else {
        Err("Not machine info".to_string())
    }
}

fn machine_cpu(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::MachineInfo(m) = obj {
        Ok(Object::String(m.cpu.clone()))
    } else {
        Err("Not machine info".to_string())
    }
}

fn machine_endian(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::MachineInfo(m) = obj {
        Ok(Object::String(m.endian.clone()))
    } else {
        Err("Not machine info".to_string())
    }
}

fn machine_kernel(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::MachineInfo(m) = obj {
        Ok(Object::String(m.kernel.clone()))
    } else {
        Err("Not machine info".to_string())
    }
}

fn machine_subsystem(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::MachineInfo(m) = obj {
        Ok(Object::String(m.subsystem.clone()))
    } else {
        Err("Not machine info".to_string())
    }
}

// ---- Subproject methods ----

fn subproject_found(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::Subproject(sp) = obj {
        Ok(Object::Bool(sp.found))
    } else {
        Err("Not a subproject".to_string())
    }
}

fn subproject_get_variable(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::Subproject(sp) = obj {
        let positional = VM::get_positional_args(args);
        let name = positional
            .first()
            .map(|v| v.to_string_value())
            .unwrap_or_default();
        let default = positional.get(1);
        match sp.variables.get(&name) {
            Some(val) => Ok(val.clone()),
            None => default.cloned().cloned().ok_or(format!(
                "Variable '{}' not found in subproject '{}'",
                name, sp.name
            )),
        }
    } else {
        Err("Not a subproject".to_string())
    }
}

fn subproject_dependency(vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::Subproject(sp) = obj {
        let positional = VM::get_positional_args(args);
        let dep_name = positional
            .first()
            .map(|v| v.to_string_value())
            .unwrap_or_default();

        // Check if the dependency was cached in build_data
        if let Some(dep) = vm.build_data.dependencies.get(&dep_name) {
            if matches!(dep, Object::Dependency(d) if d.found) {
                return Ok(dep.clone());
            }
        }

        // Try to get it from subproject variables
        let var_name = format!("{}_dep", dep_name);
        if let Some(dep) = sp.variables.get(&var_name) {
            return Ok(dep.clone());
        }
        if let Some(dep) = sp.variables.get(&dep_name) {
            return Ok(dep.clone());
        }

        let required = match VM::get_arg_value(args, "required") {
            Some(Object::Bool(b)) => *b,
            Some(Object::Feature(state)) => *state == FeatureState::Enabled,
            _ => true,
        };

        // External-project subprojects (registered by the
        // unstable-external_project module) don't expose meson-side variables
        // for their products. Synthesise a placeholder dep so configure-time
        // wiring (declare_dependency, executable links, etc.) succeeds.
        if sp.name.starts_with("external_") {
            let lib_flag = format!("-l{}", dep_name);
            return Ok(Object::Dependency(DependencyData {
                name: dep_name.clone(),
                found: true,
                version: String::new(),
                compile_args: Vec::new(),
                link_args: vec![lib_flag],
                link_with: Vec::new(),
                link_whole: Vec::new(),
                sources: Vec::new(),
                include_dirs: Vec::new(),
                include_dir_system: None,
                include_type: DependencyIncludeType::Preserve,
                pkgconfig_compile_args: None,
                pkgconfig_include_dirs: None,
                dependencies: Vec::new(),
                variables: std::collections::HashMap::new(),
                version_reqs: Vec::new(),
                is_internal: false,
                kind: "external_project".to_string(),
                config_tool: None,
            }));
        }

        if required {
            Err(format!(
                "Dependency '{}' not found in subproject '{}'",
                dep_name, sp.name
            ))
        } else {
            Ok(Object::Dependency(DependencyData::not_found(&dep_name)))
        }
    } else {
        Err("Not a subproject".to_string())
    }
}

// ---- Run result methods ----

fn run_result_returncode(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::RunResult(r) = obj {
        Ok(Object::Int(r.returncode))
    } else {
        Err("Not a run result".to_string())
    }
}

fn run_result_compiled(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::RunResult(r) = obj {
        Ok(Object::Bool(r.compiled))
    } else {
        Err("Not a run result".to_string())
    }
}

fn run_result_stdout(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::RunResult(r) = obj {
        Ok(Object::String(r.stdout.clone()))
    } else {
        Err("Not a run result".to_string())
    }
}

fn run_result_stderr(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::RunResult(r) = obj {
        Ok(Object::String(r.stderr.clone()))
    } else {
        Err("Not a run result".to_string())
    }
}

// ---- Generator methods ----

fn generator_process(vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::Generator(g) = obj {
        let positional = VM::get_positional_args(args);
        let mut sources = Vec::new();
        for arg in &positional {
            collect_input_parts(vm, arg, &mut sources)?;
        }
        let extra_args = VM::get_arg_string_array(args, "extra_args");
        let preserve_path_from =
            VM::get_arg_str(args, "preserve_path_from", usize::MAX).map(String::from);
        let mut depends: Vec<Object> = Vec::new();
        if let Some(dep_val) = VM::get_arg_value(args, "depends") {
            match dep_val {
                Object::Array(arr) => depends.extend(arr.iter().cloned()),
                Object::CustomTarget(_) | Object::CustomTargetIndex(_, _) => {
                    depends.push(dep_val.clone())
                }
                Object::File(_) => depends.push(dep_val.clone()),
                _ => {}
            }
        }

        if let Some(ref base_dir) = preserve_path_from {
            for source in &sources {
                let full_source = target_output_path(&vm.source_root, &vm.current_subdir, source);
                let base = std::path::Path::new(base_dir);
                let src = std::path::Path::new(&full_source);
                if !src.starts_with(base) {
                    return Err("generator.process: When using preserve_path_from, all input files must be in a subdirectory of the given dir.".to_string());
                }
            }
        }

        let exe_obj = match &*g.exe {
            Object::String(s) => crate::builtins::functions::resolve_command_program(vm, s)?,
            other => other.clone(),
        };
        let exe_str = match &exe_obj {
            Object::ExternalProgram(p) => p.path.clone(),
            Object::File(f) => resolved_file_path(vm, f),
            other => other.to_string_value(),
        };
        let mut outputs: Vec<String> = Vec::new();
        for source in &sources {
            let plainname = std::path::Path::new(source)
                .file_name()
                .map(|s| s.to_string_lossy().to_string())
                .unwrap_or_else(|| source.clone());
            let basename = std::path::Path::new(source)
                .file_stem()
                .map(|s| s.to_string_lossy().to_string())
                .unwrap_or_else(|| source.clone());
            let templates = if g.output.is_empty() {
                vec![plainname.clone()]
            } else {
                g.output.clone()
            };
            let mut source_outputs = Vec::new();
            for tmpl in &templates {
                let out = tmpl
                    .replace("@PLAINNAME@", &plainname)
                    .replace("@BASENAME@", &basename);
                source_outputs.push(out);
            }
            if source_outputs.is_empty() {
                continue;
            }
            // Meson passes process(extra_args:) only where the generator's
            // arguments name @EXTRA_ARGS@, and drops that placeholder otherwise.
            let mut command = vec![exe_str.clone()];
            for argument in &g.arguments {
                if argument == "@EXTRA_ARGS@" {
                    command.extend(extra_args.iter().cloned());
                } else {
                    command.push(argument.clone());
                }
            }
            crate::builtins::functions::wrap_script_command(&mut command);
            let id = format!("generator:{}@{}", source_outputs[0], vm.current_subdir);
            let ct = CustomTarget {
                name: source_outputs[0].clone(),
                id: id.clone(),
                command,
                input: vec![source.clone()],
                output: source_outputs.clone(),
                depends: depends.clone(),
                depend_files: Vec::new(),
                depfile: g.depfile.as_ref().map(|depfile| {
                    depfile
                        .replace("@PLAINNAME@", &plainname)
                        .replace("@BASENAME@", &basename)
                }),
                capture: g.capture,
                feed: false,
                install: false,
                install_dir: Vec::new(),
                install_mode: None,
                install_tag: Vec::new(),
                subproject: vm.subproject_name.clone(),
                build_by_default: true,
                build_always_stale: false,
                env: Vec::new(),
                subdir: vm.current_subdir.clone(),
            };
            vm.build_data.custom_targets.push(ct);
            outputs.extend(source_outputs);
        }

        Ok(Object::GeneratedList(GeneratedListData {
            generator: g.clone(),
            sources,
            extra_args,
            preserve_path_from,
            depends,
            outputs,
            subdir: vm.current_subdir.clone(),
        }))
    } else {
        Err("Not a generator".to_string())
    }
}

// ---- Both libraries methods ----

fn both_libs_shared(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    obj.library("shared_library").cloned().map(Object::BuildTarget).ok_or_else(|| "Not both_libraries".to_string())
}

fn both_libs_static(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    obj.library("static_library").cloned().map(Object::BuildTarget).ok_or_else(|| "Not both_libraries".to_string())
}

// ---- File methods ----

fn file_full_path(vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::File(f) = obj {
        Ok(Object::String(resolved_file_path(vm, f)))
    } else {
        Err("Not a file".to_string())
    }
}

fn file_found(_vm: &mut VM, _obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    // Files always exist (they are resolved at parse time)
    Ok(Object::Bool(true))
}

fn module_found(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::Module(name) = obj {
        // Empty module name signals not-found (from import with required: false)
        Ok(Object::Bool(!name.is_empty()))
    } else {
        Ok(Object::Bool(false))
    }
}
// ---- Compiler methods (registered separately) ----

fn resolve_direct_include_dirs(vm: &VM, args: &[CallArg]) -> Result<Vec<String>, String> {
    let mut result = Vec::new();
    let inc_value = VM::get_arg_value(args, "include_directories");

    let process_dir = |dir: &str, result: &mut Vec<String>| {
        if std::path::Path::new(dir).is_absolute() {
            result.push(format!("-I{dir}"));
        } else {
            // The declaration already includes its subdirectory. Direct
            // compiler include arguments search source before build.
            result.push(format!("-I{}/{dir}", vm.source_root));
            result.push(format!("-I{}/{dir}", vm.build_root));
        }
    };

    if let Some(value) = inc_value {
        // Listify nested arrays in order, but reject rather than coerce or
        // silently drop an invalid element.
        let mut pending = vec![value];
        while let Some(item) = pending.pop() {
            match item {
                Object::Array(items) => pending.extend(items.iter().rev()),
                Object::IncludeDirs(data) => {
                    for dir in &data.dirs {
                        process_dir(dir, &mut result);
                    }
                }
                Object::String(s) => {
                    let dir = super::functions::raw_probe_include_dir(vm, s)?;
                    process_dir(&dir, &mut result);
                }
                other => return Err(format!(
                    "include_directories takes strings or include_directories objects, not {}",
                    other.type_name()
                )),
            }
        }
    }

    Ok(result)
}

fn dependency_include_args(vm: &VM, dependency: &DependencyData) -> Vec<String> {
    let mut result = Vec::new();
    for dir in &dependency.include_dirs {
        if std::path::Path::new(dir).is_absolute() {
            result.push(format!("-I{dir}"));
        } else {
            result.push(format!("-I{}/{dir}", vm.source_root));
            if dependency.is_internal {
                result.push(format!("-I{}/{dir}", vm.build_root));
            }
        }
    }
    result
}

/// Flatten positional arguments into a list of strings.
/// Handles both individual string args and array args containing strings.
fn flatten_positional_strings(args: &[CallArg]) -> Vec<String> {
    let mut result = Vec::new();
    for obj in VM::get_positional_args(args) {
        match obj {
            Object::Array(arr) => {
                for item in arr {
                    result.push(item.to_string_value());
                }
            }
            other => {
                result.push(other.to_string_value());
            }
        }
    }
    result
}

fn register_compiler_methods(vm: &mut VM) {
    vm.method_registry.insert(
        ("compiler".to_string(), "get_id".to_string()),
        compiler_get_id,
    );
    vm.method_registry.insert(
        ("compiler".to_string(), "get_linker_id".to_string()),
        compiler_get_linker_id,
    );
    vm.method_registry.insert(
        ("compiler".to_string(), "version".to_string()),
        compiler_version,
    );
    vm.method_registry.insert(
        ("compiler".to_string(), "cmd_array".to_string()),
        compiler_cmd_array,
    );
    vm.method_registry.insert(
        ("compiler".to_string(), "has_header".to_string()),
        compiler_has_header,
    );
    vm.method_registry.insert(
        ("compiler".to_string(), "has_header_symbol".to_string()),
        compiler_has_header_symbol,
    );
    vm.method_registry.insert(
        ("compiler".to_string(), "check_header".to_string()),
        compiler_check_header,
    );
    vm.method_registry.insert(
        ("compiler".to_string(), "has_function".to_string()),
        compiler_has_function,
    );
    vm.method_registry.insert(
        ("compiler".to_string(), "has_member".to_string()),
        compiler_has_member,
    );
    vm.method_registry.insert(
        ("compiler".to_string(), "has_members".to_string()),
        compiler_has_members,
    );
    vm.method_registry.insert(
        ("compiler".to_string(), "has_type".to_string()),
        compiler_has_type,
    );
    vm.method_registry.insert(
        ("compiler".to_string(), "sizeof".to_string()),
        compiler_sizeof,
    );
    vm.method_registry.insert(
        ("compiler".to_string(), "alignment".to_string()),
        compiler_alignment,
    );
    vm.method_registry.insert(
        ("compiler".to_string(), "compiles".to_string()),
        compiler_compiles,
    );
    vm.method_registry.insert(
        ("compiler".to_string(), "links".to_string()),
        compiler_links,
    );
    vm.method_registry
        .insert(("compiler".to_string(), "runs".to_string()), compiler_runs);
    vm.method_registry.insert(
        ("compiler".to_string(), "has_argument".to_string()),
        compiler_has_argument,
    );
    vm.method_registry.insert(
        ("compiler".to_string(), "has_multi_arguments".to_string()),
        compiler_has_multi_arguments,
    );
    vm.method_registry.insert(
        ("compiler".to_string(), "has_link_argument".to_string()),
        compiler_has_link_argument,
    );
    vm.method_registry.insert(
        (
            "compiler".to_string(),
            "has_multi_link_arguments".to_string(),
        ),
        compiler_has_multi_link_arguments,
    );
    vm.method_registry.insert(
        (
            "compiler".to_string(),
            "first_supported_argument".to_string(),
        ),
        compiler_first_supported_argument,
    );
    vm.method_registry.insert(
        (
            "compiler".to_string(),
            "first_supported_link_argument".to_string(),
        ),
        compiler_first_supported_link_argument,
    );
    vm.method_registry.insert(
        (
            "compiler".to_string(),
            "get_supported_arguments".to_string(),
        ),
        compiler_get_supported_arguments,
    );
    vm.method_registry.insert(
        (
            "compiler".to_string(),
            "get_supported_link_arguments".to_string(),
        ),
        compiler_get_supported_link_arguments,
    );
    vm.method_registry.insert(
        ("compiler".to_string(), "get_define".to_string()),
        compiler_get_define,
    );
    vm.method_registry.insert(
        ("compiler".to_string(), "find_library".to_string()),
        compiler_find_library,
    );
    vm.method_registry.insert(
        ("compiler".to_string(), "has_function_attribute".to_string()),
        compiler_has_function_attribute,
    );
    vm.method_registry.insert(
        (
            "compiler".to_string(),
            "get_supported_function_attributes".to_string(),
        ),
        compiler_get_supported_function_attributes,
    );
    vm.method_registry.insert(
        ("compiler".to_string(), "get_argument_syntax".to_string()),
        compiler_get_argument_syntax,
    );
    vm.method_registry.insert(
        ("compiler".to_string(), "compute_int".to_string()),
        compiler_compute_int,
    );
    vm.method_registry.insert(
        ("compiler".to_string(), "preprocess".to_string()),
        compiler_preprocess,
    );
    vm.method_registry.insert(
        (
            "compiler".to_string(),
            "symbols_have_underscore_prefix".to_string(),
        ),
        compiler_symbols_have_underscore_prefix,
    );
    vm.method_registry.insert(
        ("compiler".to_string(), "has_define".to_string()),
        compiler_has_define,
    );
    vm.method_registry
        .insert(("compiler".to_string(), "run".to_string()), compiler_run);
}

fn compiler_get_id(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::Compiler(c) = obj {
        Ok(Object::String(c.id.clone()))
    } else {
        Err("Not a compiler".to_string())
    }
}

fn compiler_get_linker_id(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::Compiler(c) = obj {
        Ok(Object::String(c.linker_id.clone()))
    } else {
        Err("Not a compiler".to_string())
    }
}

fn compiler_version(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::Compiler(c) = obj {
        Ok(Object::String(c.version.clone()))
    } else {
        Err("Not a compiler".to_string())
    }
}

fn compiler_cmd_array(_vm: &mut VM, obj: &Object, _args: &[CallArg]) -> Result<Object, String> {
    if let Object::Compiler(c) = obj {
        Ok(Object::Array(
            c.cmd.iter().map(|s| Object::String(s.clone())).collect(),
        ))
    } else {
        Err("Not a compiler".to_string())
    }
}

fn compiler_has_header(vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    compiler_header_probe(vm, obj, args, false)
}

/// The selected C/C++ GNU-style compiler methods have separate existence and
/// usability probes; internal detection retains the historical check_header.
fn compiler_header_probe(
    vm: &VM,
    obj: &Object,
    args: &[CallArg],
    usable: bool,
) -> Result<Object, String> {
    let Object::Compiler(c) = obj else {
        return Err("Not a compiler".to_string());
    };
    let c_like = matches!(c.language.as_str(), "c" | "cpp" | "c++")
        && matches!(c.id.as_str(), "gcc" | "clang");
    let method = if usable && c_like { "compiler.check_header" } else { "compiler.has_header" };
    if c_like {
        if let Some(other) = VM::get_arg_value(args, "required") {
            if !matches!(other, Object::Bool(_) | Object::Feature(_)) {
                return Err(format!(
                    "{method} keyword argument 'required' was of type {} but should have been one of: bool, Feature",
                    other.type_name()
                ));
            }
        }
    }
    if let Some(result) = check_required_disabled(args, method) {
        return result;
    }
    let header = VM::get_positional_args(args)
        .first()
        .map(|v| v.to_string_value())
        .unwrap_or_default();
    let result = if c_like {
        let args = check_args(vm, c, args)?;
        if usable { crate::compilers::check_header(c, &header, &args) } else { crate::compilers::has_header(c, &header, &args) }
    } else {
        crate::compilers::check_header(c, &header, &CheckArgs::default())
    };
    let failure = if usable && c_like { "not usable" } else { "not found" };
    let language = if c_like && matches!(c.language.as_str(), "cpp" | "c++") {
        "C++".to_string()
    } else {
        c.language.to_uppercase()
    };
    check_required_result(args, result, &format!("{language} header '{header}' {failure}"))
}

/// A check's own dependencies and those that they were declared with.
fn checked_dependencies<'a>(args: &'a [CallArg]) -> Vec<&'a DependencyData> {
    let mut pending: Vec<&Object> = VM::get_arg_value(args, "dependencies").into_iter().collect();
    let mut found = Vec::new();
    let mut next = 0;
    while next < pending.len() {
        match pending[next] {
            Object::Array(items) => pending.extend(items),
            Object::Dependency(dependency) => {
                found.push(dependency);
                pending.extend(&dependency.dependencies);
            }
            _ => {}
        }
        next += 1;
    }
    found
}

/// The arguments of a check, in the order in which Meson puts them on the command line.
fn check_args(vm: &VM, compiler: &CompilerData, args: &[CallArg]) -> Result<CheckArgs, String> {
    let mut own = resolve_direct_include_dirs(vm, args)?;
    if !VM::get_arg_bool(args, "no_builtin_args", false) {
        own.extend(language_option_args(vm, compiler));
    }
    if VM::get_arg_bool(args, "werror", false) {
        own.push("-Werror".to_string());
    }
    own.extend(strings_argument(args, "args"));
    let dependencies = checked_dependencies(args);
    let mut dependency_args = Vec::new();
    for dependency in &dependencies {
        let c_family = matches!(compiler.language.as_str(), "c" | "cpp" | "c++" | "objc" | "objcpp")
            && matches!(compiler.id.as_str(), "gcc" | "clang");
        if let Some(converted) = c_family.then(|| dependency.converted_pkgconfig_args()).flatten() {
            dependency_args.push(converted);
        } else {
            dependency_args.push(dependency.compile_args.clone());
            dependency_args.extend(dependency_include_args(vm, dependency).into_iter().map(|arg| vec![arg]));
        }
    }
    Ok(CheckArgs {
        prefix: strings_argument(args, "prefix").join("\n"),
        args: own,
        dependency_args,
        link_args: dependencies.iter().flat_map(|dependency| dependency.link_args.iter().cloned()).collect(),
    })
}

/// A keyword argument that takes a string or an array of strings.
fn strings_argument(args: &[CallArg], name: &str) -> Vec<String> {
    match VM::get_arg_value(args, name) {
        Some(Object::Array(items)) => items.iter().map(Object::to_string_value).collect(),
        Some(Object::String(value)) => vec![value.clone()],
        _ => Vec::new(),
    }
}

fn compiler_has_header_symbol(
    vm: &mut VM,
    obj: &Object,
    args: &[CallArg],
) -> Result<Object, String> {
    if let Object::Compiler(c) = obj {
        if let Some(result) = check_required_disabled(args, "compiler.has_header_symbol") {
            return result;
        }
        let positional = VM::get_positional_args(args);
        let header = positional
            .first()
            .map(|v| v.to_string_value())
            .unwrap_or_default();
        let symbol = positional
            .get(1)
            .map(|v| v.to_string_value())
            .unwrap_or_default();
        let result = crate::compilers::check_header_symbol(c, &header, &symbol, &check_args(vm, c, args)?);
        check_required_result(
            args,
            result,
            &format!(
                "{} symbol {} not found in header {}",
                c.language.to_uppercase(),
                symbol,
                header
            ),
        )
    } else {
        Err("Not a compiler".to_string())
    }
}

fn compiler_check_header(vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    compiler_header_probe(vm, obj, args, true)
}

/// What the options of a language, like `cpp_std`, add to every check.
fn language_option_args(vm: &VM, compiler: &CompilerData) -> Vec<String> {
    let is_cpp = matches!(compiler.language.as_str(), "cpp" | "c++");
    let mut result = Vec::new();
    if is_cpp {
        if matches!(vm.options.get("cpp_eh"), Some(Object::String(value)) if value == "none") {
            result.push("-fno-exceptions".to_string());
        }
        let rtti = !matches!(vm.options.get("cpp_rtti"), Some(Object::Bool(false)));
        let debugstl = matches!(vm.options.get("cpp_debugstl"), Some(Object::Bool(true)));
        result.extend(crate::options::cpp_rtti_debugstl_args(&compiler.id, &compiler.version, rtti, debugstl));
    }
    let std = match compiler.language.as_str() {
        "c" => vm.build_data.c_std.as_str(),
        _ if is_cpp => vm.build_data.cpp_std.as_str(),
        _ => return result,
    };
    if let Ok(std) = crate::compilers::first_supported_std(compiler, std)
        && !std.is_empty()
        && std != "none"
    {
        result.push(format!("-std={std}"));
    }
    result
}

fn compiler_has_function(vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::Compiler(c) = obj {
        if let Some(result) = check_required_disabled(args, "compiler.has_function") {
            return result;
        }
        let func = VM::get_positional_args(args)
            .first()
            .map(|v| v.to_string_value())
            .unwrap_or_default();
        let result = crate::compilers::check_function(c, &func, &check_args(vm, c, args)?);
        check_required_result(
            args,
            result,
            &format!(
                "{} function '{}' not usable",
                c.language.to_uppercase(),
                func
            ),
        )
    } else {
        Err("Not a compiler".to_string())
    }
}

fn compiler_has_member(vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::Compiler(c) = obj {
        if let Some(result) = check_required_disabled(args, "compiler.has_member") {
            return result;
        }
        let positional = VM::get_positional_args(args);
        let typename = positional
            .first()
            .map(|v| v.to_string_value())
            .unwrap_or_default();
        let member = positional
            .get(1)
            .map(|v| v.to_string_value())
            .unwrap_or_default();
        let result = crate::compilers::check_members(c, &typename, &[member.clone()], &check_args(vm, c, args)?);
        check_required_result(
            args,
            result,
            &format!(
                "{} member '{}' of '{}' not found",
                c.language.to_uppercase(),
                member,
                typename
            ),
        )
    } else {
        Err("Not a compiler".to_string())
    }
}

fn compiler_has_members(vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::Compiler(c) = obj {
        if let Some(result) = check_required_disabled(args, "compiler.has_members") {
            return result;
        }
        let positional = VM::get_positional_args(args);
        let typename = positional
            .first()
            .map(|v| v.to_string_value())
            .unwrap_or_default();
        // Collect all member names, flattening arrays
        let mut members: Vec<String> = Vec::new();
        for member_obj in positional.iter().skip(1) {
            match member_obj {
                Object::Array(arr) => {
                    for item in arr {
                        members.push(item.to_string_value());
                    }
                }
                _ => members.push(member_obj.to_string_value()),
            }
        }
        let result = crate::compilers::check_members(c, &typename, &members, &check_args(vm, c, args)?);
        check_required_result(
            args,
            result,
            &format!("{} members of '{}' not found", c.language.to_uppercase(), typename),
        )
    } else {
        Err("Not a compiler".to_string())
    }
}

fn compiler_has_type(vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::Compiler(c) = obj {
        if let Some(result) = check_required_disabled(args, "compiler.has_type") {
            return result;
        }
        let typename = VM::get_positional_args(args)
            .first()
            .map(|v| v.to_string_value())
            .unwrap_or_default();
        let result = crate::compilers::check_type(c, &typename, &check_args(vm, c, args)?);
        check_required_result(
            args,
            result,
            &format!(
                "{} type '{}' not found",
                c.language.to_uppercase(),
                typename
            ),
        )
    } else {
        Err("Not a compiler".to_string())
    }
}

fn compiler_sizeof(vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::Compiler(c) = obj {
        let typename = VM::get_positional_args(args)
            .first()
            .map(|v| v.to_string_value())
            .unwrap_or_default();
        crate::compilers::get_sizeof(c, &typename, &check_args(vm, c, args)?).map(Object::Int)
    } else {
        Err("Not a compiler".to_string())
    }
}

fn compiler_alignment(vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::Compiler(c) = obj {
        let typename = VM::get_positional_args(args)
            .first()
            .map(|v| v.to_string_value())
            .unwrap_or_default();
        // Meson leaves out the language standard here.
        let checked = CheckArgs { args: strings_argument(args, "args"), ..check_args(vm, c, args)? };
        crate::compilers::get_alignment(c, &typename, &checked).map(Object::Int)
    } else {
        Err("Not a compiler".to_string())
    }
}

/// The code that a compiler check gets.
enum CheckedCode {
    Text(String),
    File(String),
}

impl CheckedCode {
    fn new(vm: &VM, args: &[CallArg]) -> Self {
        let code = match VM::get_positional_args(args).first().copied() {
            // files() returns an array.
            Some(Object::Array(items)) => items.first(),
            other => other,
        };
        match code {
            Some(Object::File(file)) => Self::File(resolved_file_path(vm, file)),
            other => Self::Text(other.unwrap_or(&Object::None).to_string_value()),
        }
    }

    fn source(&self) -> Source<'_> {
        match self {
            Self::Text(code) => Source::Code(code),
            Self::File(path) => Source::File(path),
        }
    }

    /// The compiler for a file in another language than the check's.
    fn other_compiler<'a>(&self, vm: &'a VM, compiler: &CompilerData) -> Option<&'a CompilerData> {
        let Self::File(path) = self else {
            return None;
        };
        let language = match std::path::Path::new(path).extension()?.to_str()? {
            "c" => "c",
            "cpp" | "cc" | "cxx" | "c++" | "C" | "CPP" => "cpp",
            _ => return None,
        };
        let own = if compiler.language == "c++" { "cpp" } else { compiler.language.as_str() };
        if language == own { None } else { vm.build_data.compilers.get(language) }
    }
}

fn compiler_compiles(vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::Compiler(c) = obj {
        if let Some(result) = check_required_disabled(args, "compiler.compiles") {
            return result;
        }
        let code = CheckedCode::new(vm, args);
        let result = crate::compilers::try_compile(c, code.source(), &check_args(vm, c, args)?);
        let check_name = VM::get_arg_str(args, "name", usize::MAX).unwrap_or("code");
        check_required_result(args, result, &format!("Could not compile {}", check_name))
    } else {
        Err("Not a compiler".to_string())
    }
}

fn compiler_links(vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::Compiler(c) = obj {
        if let Some(result) = check_required_disabled(args, "compiler.links") {
            return result;
        }
        let code = CheckedCode::new(vm, args);
        let other = code.other_compiler(vm, c);
        let result = crate::compilers::try_link(c, other, code.source(), &check_args(vm, c, args)?);
        let check_name = VM::get_arg_str(args, "name", usize::MAX).unwrap_or("code");
        check_required_result(args, result, &format!("Could not link {}", check_name))
    } else {
        Err("Not a compiler".to_string())
    }
}

fn compiler_runs(vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::Compiler(c) = obj {
        let required = VM::get_arg_value(args, "required");
        if matches!(required, Some(Object::Feature(FeatureState::Disabled))) {
            return Ok(Object::RunResult(RunResultData {
                compiled: true,
                returncode: 0,
                stdout: String::new(),
                stderr: String::new(),
            }));
        }
        let result = crate::compilers::run(c, CheckedCode::new(vm, args).source(), &check_args(vm, c, args)?);
        let required = VM::get_arg_value(args, "required");
        if result.returncode != 0 {
            if matches!(
                required,
                Some(Object::Feature(FeatureState::Enabled)) | Some(Object::Bool(true))
            ) {
                let check_name = VM::get_arg_str(args, "name", usize::MAX).unwrap_or("code");
                return Err(format!("Could not run {}", check_name));
            }
        }
        Ok(Object::RunResult(result))
    } else {
        Err("Not a compiler".to_string())
    }
}

fn compiler_has_argument(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::Compiler(c) = obj {
        if let Some(result) = check_required_disabled(args, "compiler.has_argument") {
            return result;
        }
        let arg = VM::get_positional_args(args)
            .first()
            .map(|v| v.to_string_value())
            .unwrap_or_default();
        let result = crate::compilers::has_arguments(c, &[arg.clone()]);
        check_required_result(
            args,
            result,
            &format!("Compiler argument '{}' not supported", arg),
        )
    } else {
        Err("Not a compiler".to_string())
    }
}

fn compiler_has_multi_arguments(
    _vm: &mut VM,
    obj: &Object,
    args: &[CallArg],
) -> Result<Object, String> {
    if let Object::Compiler(c) = obj {
        if let Some(result) = check_required_disabled(args, "compiler.has_multi_arguments") {
            return result;
        }
        let test_args = flatten_positional_strings(args);
        let result = crate::compilers::has_arguments(c, &test_args);
        check_required_result(args, result, "Compiler arguments not supported")
    } else {
        Err("Not a compiler".to_string())
    }
}

fn compiler_has_link_argument(
    _vm: &mut VM,
    obj: &Object,
    args: &[CallArg],
) -> Result<Object, String> {
    if let Object::Compiler(c) = obj {
        if let Some(result) = check_required_disabled(args, "compiler.has_link_argument") {
            return result;
        }
        let arg = VM::get_positional_args(args)
            .first()
            .map(|v| v.to_string_value())
            .unwrap_or_default();
        let result = crate::compilers::has_link_arguments(c, &[arg.clone()]);
        check_required_result(
            args,
            result,
            &format!("Linker argument '{}' not supported", arg),
        )
    } else {
        Err("Not a compiler".to_string())
    }
}

fn compiler_has_multi_link_arguments(
    _vm: &mut VM,
    obj: &Object,
    args: &[CallArg],
) -> Result<Object, String> {
    if let Object::Compiler(c) = obj {
        if let Some(result) = check_required_disabled(args, "compiler.has_multi_link_arguments") {
            return result;
        }
        let test_args = flatten_positional_strings(args);
        let result = crate::compilers::has_link_arguments(c, &test_args);
        check_required_result(args, result, "Linker arguments not supported")
    } else {
        Err("Not a compiler".to_string())
    }
}

fn compiler_first_supported_argument(
    _vm: &mut VM,
    obj: &Object,
    args: &[CallArg],
) -> Result<Object, String> {
    if let Object::Compiler(c) = obj {
        let test_args = flatten_positional_strings(args);
        for arg in &test_args {
            if crate::compilers::has_arguments(c, &[arg.clone()]) {
                return Ok(Object::Array(vec![Object::String(arg.clone())]));
            }
        }
        Ok(Object::Array(Vec::new()))
    } else {
        Err("Not a compiler".to_string())
    }
}

fn compiler_first_supported_link_argument(
    _vm: &mut VM,
    obj: &Object,
    args: &[CallArg],
) -> Result<Object, String> {
    if let Object::Compiler(c) = obj {
        let test_args = flatten_positional_strings(args);
        for arg in &test_args {
            if crate::compilers::has_link_arguments(c, &[arg.clone()]) {
                return Ok(Object::Array(vec![Object::String(arg.clone())]));
            }
        }
        Ok(Object::Array(Vec::new()))
    } else {
        Err("Not a compiler".to_string())
    }
}

fn compiler_get_supported_arguments(
    _vm: &mut VM,
    obj: &Object,
    args: &[CallArg],
) -> Result<Object, String> {
    if let Object::Compiler(c) = obj {
        let test_args = flatten_positional_strings(args);
        let supported: Vec<Object> = test_args
            .into_iter()
            .filter(|a| crate::compilers::has_arguments(c, &[a.clone()]))
            .map(Object::String)
            .collect();
        Ok(Object::Array(supported))
    } else {
        Err("Not a compiler".to_string())
    }
}

fn compiler_get_supported_link_arguments(
    _vm: &mut VM,
    obj: &Object,
    args: &[CallArg],
) -> Result<Object, String> {
    if let Object::Compiler(c) = obj {
        let test_args = flatten_positional_strings(args);
        let supported: Vec<Object> = test_args
            .into_iter()
            .filter(|a| crate::compilers::has_link_arguments(c, &[a.clone()]))
            .map(Object::String)
            .collect();
        Ok(Object::Array(supported))
    } else {
        Err("Not a compiler".to_string())
    }
}

fn compiler_get_define(vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::Compiler(c) = obj {
        let name = VM::get_positional_args(args)
            .first()
            .map(|v| v.to_string_value())
            .unwrap_or_default();
        let value = crate::compilers::get_define(c, &name, &check_args(vm, c, args)?)?;
        Ok(Object::String(value.unwrap_or_default()))
    } else {
        Err("Not a compiler".to_string())
    }
}

fn compiler_find_library(_vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::Compiler(c) = obj {
        let name = VM::get_positional_args(args)
            .first()
            .map(|v| v.to_string_value())
            .unwrap_or_default();
        let required_obj = VM::get_arg_value(args, "required");
        let is_feature_disabled =
            matches!(required_obj, Some(Object::Feature(FeatureState::Disabled)));
        let required = match required_obj {
            Some(Object::Bool(b)) => *b,
            Some(Object::Feature(FeatureState::Disabled)) => false,
            Some(Object::Feature(FeatureState::Enabled)) => true,
            Some(Object::Feature(FeatureState::Auto)) => false,
            _ => true,
        };
        // If disabled via feature, return not-found without trying
        if is_feature_disabled {
            return Ok(Object::Dependency(DependencyData::not_found(&name)));
        }
        let dirs = VM::get_arg_string_array(args, "dirs");
        let static_only = match VM::get_arg_value(args, "static") {
            Some(Object::Bool(value)) => Some(*value),
            _ => None,
        };
        let result = crate::compilers::find_library_with_mode(c, &name, &dirs, static_only);
        if result.is_none() {
            // Handle disabler: true kwarg
            if VM::get_arg_bool(args, "disabler", false) {
                return Ok(Object::Disabler);
            }
            if required {
                return Err(format!("Library '{}' not found", name));
            }
        }
        Ok(result.unwrap_or(Object::Dependency(DependencyData::not_found(&name))))
    } else {
        Err("Not a compiler".to_string())
    }
}

fn compiler_has_function_attribute(
    _vm: &mut VM,
    obj: &Object,
    args: &[CallArg],
) -> Result<Object, String> {
    if let Object::Compiler(c) = obj {
        if let Some(result) = check_required_disabled(args, "compiler.has_function_attribute") {
            return result;
        }
        let attr = VM::get_positional_args(args)
            .first()
            .map(|v| v.to_string_value())
            .unwrap_or_default();
        let result = crate::compilers::has_function_attribute(c, &attr)?;
        check_required_result(
            args,
            result,
            &format!("Function attribute '{}' not supported", attr),
        )
    } else {
        Err("Not a compiler".to_string())
    }
}

fn compiler_get_supported_function_attributes(
    _vm: &mut VM,
    obj: &Object,
    args: &[CallArg],
) -> Result<Object, String> {
    if let Object::Compiler(c) = obj {
        let mut supported = Vec::new();
        for attr in flatten_positional_strings(args) {
            if crate::compilers::has_function_attribute(c, &attr)? {
                supported.push(Object::String(attr));
            }
        }
        Ok(Object::Array(supported))
    } else {
        Err("Not a compiler".to_string())
    }
}

fn argument_syntax(compiler_id: &str) -> &'static str {
    match compiler_id {
        "msvc" | "clang-cl" | "intel-cl" => "msvc",
        _ => "gcc",
    }
}

fn compiler_get_argument_syntax(
    _vm: &mut VM,
    obj: &Object,
    _args: &[CallArg],
) -> Result<Object, String> {
    if let Object::Compiler(c) = obj {
        Ok(Object::String(argument_syntax(&c.id).to_string()))
    } else {
        Err("Not a compiler".to_string())
    }
}

fn compiler_compute_int(vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::Compiler(c) = obj {
        let expr = VM::get_positional_args(args)
            .first()
            .map(|v| v.to_string_value())
            .unwrap_or_default();
        crate::compilers::compute_int(c, &expr, &check_args(vm, c, args)?).map(Object::Int)
    } else {
        Err("Not a compiler".to_string())
    }
}

fn normalize_preprocess_path(path: &str) -> String {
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

fn preprocess_join_subdir(subdir: &str, path: &str) -> String {
    if path.starts_with('/') || subdir.is_empty() {
        path.to_string()
    } else {
        format!("{}/{}", subdir, path)
    }
}

fn preprocess_include_dirs(vm: &VM, obj: &Object) -> Vec<String> {
    let mut dirs = Vec::new();
    match obj {
        Object::Array(items) => {
            for item in items {
                dirs.extend(preprocess_include_dirs(vm, item));
            }
        }
        Object::IncludeDirs(d) => dirs.extend(d.dirs.clone()),
        Object::String(s) => dirs.push(preprocess_join_subdir(&vm.current_subdir, s)),
        _ => {}
    }
    dirs
}

fn preprocess_built_path(vm: &VM, subdir: &str, output: &str) -> String {
    if std::path::Path::new(output).is_absolute() {
        output.to_string()
    } else if subdir.is_empty() {
        format!("{}/{}", vm.build_root, output)
    } else {
        format!("{}/{}/{}", vm.build_root, subdir, output)
    }
}

fn collect_preprocess_inputs(
    vm: &VM,
    obj: &Object,
    subdir: &str,
    inputs: &mut Vec<String>,
) {
    match obj {
        Object::Array(items) => {
            for item in items {
                collect_preprocess_inputs(vm, item, subdir, inputs);
            }
        }
        Object::String(s) => {
            if s.starts_with('/') {
                inputs.push(s.clone());
            } else if subdir.is_empty() {
                inputs.push(format!("{}/{}", vm.source_root, s));
            } else {
                inputs.push(format!("{}/{}/{}", vm.source_root, subdir, s));
            }
        }
        Object::File(f) => {
            let base = if f.is_built {
                &vm.build_root
            } else {
                &vm.source_root
            };
            let path = if f.subdir.is_empty() {
                f.path.clone()
            } else {
                format!("{}/{}", f.subdir, f.path)
            };
            inputs.push(format!("{}/{}", base, path));
        }
        Object::CustomTarget(r) => {
            for output in &r.outputs {
                inputs.push(preprocess_built_path(vm, &r.subdir, output));
            }
        }
        Object::CustomTargetIndex(r, idx) => {
            if let Some(output) = r.outputs.get(*idx) {
                inputs.push(preprocess_built_path(vm, &r.subdir, output));
            }
        }
        Object::GeneratedList(data) => {
            for output in &data.outputs {
                inputs.push(preprocess_built_path(vm, &data.subdir, output));
            }
        }
        _ => {}
    }
}

fn preprocess_depends(obj: &Object, depends: &mut Vec<Object>) {
    match obj {
        Object::Array(items) => {
            for item in items {
                preprocess_depends(item, depends);
            }
        }
        Object::CustomTarget(_) | Object::CustomTargetIndex(_, _) | Object::File(_) => {
            depends.push(obj.clone());
        }
        _ => {}
    }
}

fn preprocess_dependencies(obj: &Object, dependencies: &mut Vec<Object>) {
    match obj {
        Object::Array(items) => {
            for item in items {
                preprocess_dependencies(item, dependencies);
            }
        }
        Object::Dependency(_) => dependencies.push(obj.clone()),
        _ => {}
    }
}

fn compiler_preprocess(vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    let compiler = match obj {
        Object::Compiler(c) => c.clone(),
        _ => return Err("Not a compiler".to_string()),
    };

    let mut inputs = Vec::new();
    let subdir = vm.current_subdir.clone();
    for arg in VM::get_positional_args(args) {
        collect_preprocess_inputs(vm, arg, &subdir, &mut inputs);
    }
    if inputs.is_empty() {
        return Err("compiler.preprocess() requires at least one source".to_string());
    }

    let output_template = VM::get_arg_str(args, "output", usize::MAX)
        .unwrap_or("@PLAINNAME@.i")
        .to_string();
    let compile_args = VM::get_arg_string_array(args, "compile_args");
    let mut include_dirs = Vec::new();
    if let Some(value) = VM::get_arg_value(args, "include_directories") {
        include_dirs.extend(preprocess_include_dirs(vm, value));
    }

    let mut dependencies = Vec::new();
    if let Some(value) = VM::get_arg_value(args, "dependencies") {
        preprocess_dependencies(value, &mut dependencies);
    }
    let include_dirs: Vec<String> = include_dirs
        .into_iter()
        .map(|dir| normalize_preprocess_path(&dir))
        .collect();

    let mut depends = Vec::new();
    if let Some(value) = VM::get_arg_value(args, "depends") {
        preprocess_depends(value, &mut depends);
    }

    let counter = vm
        .build_data
        .preprocess_targets
        .iter()
        .filter(|t| t.subdir == subdir)
        .count();
    let name = format!("preprocessor_{}", counter);

    let mut outputs = Vec::new();
    for input in &inputs {
        let plainname = std::path::Path::new(input)
            .file_name()
            .map(|s| s.to_string_lossy().to_string())
            .unwrap_or_else(|| input.clone());
        let basename = std::path::Path::new(&plainname)
            .file_stem()
            .map(|s| s.to_string_lossy().to_string())
            .unwrap_or_else(|| plainname.clone());
        let output = output_template
            .replace("@PLAINNAME@", &plainname)
            .replace("@BASENAME@", &basename);
        let private = format!("{}.p/{}", name, output);
        if subdir.is_empty() {
            outputs.push(private);
        } else {
            outputs.push(format!("{}/{}", subdir, private));
        }
    }

    vm.build_data.preprocess_targets.push(PreprocessTarget {
        name: name.clone(),
        subdir: subdir.clone(),
        language: compiler.language.clone(),
        command: compiler.cmd.clone(),
        inputs,
        outputs: outputs.clone(),
        include_dirs,
        dependencies,
        compile_args,
        depends,
    });

    let target = CustomTargetRef {
        name: name.clone(),
        id: format!("preprocess:{}@{}", name, subdir),
        outputs,
        subdir: String::new(),
    };
    Ok(Object::Array(
        (0..target.outputs.len())
            .map(|i| Object::CustomTargetIndex(target.clone(), i))
            .collect(),
    ))
}

fn compiler_symbols_have_underscore_prefix(
    _vm: &mut VM,
    obj: &Object,
    _args: &[CallArg],
) -> Result<Object, String> {
    if let Object::Compiler(c) = obj {
        Ok(Object::Bool(crate::compilers::symbols_have_underscore_prefix(c)))
    } else {
        Err("Not a compiler".to_string())
    }
}

fn compiler_has_define(vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::Compiler(c) = obj {
        let positional = VM::get_positional_args(args);
        let define = positional
            .first()
            .map(|v| v.to_string_value())
            .unwrap_or_default();
        let value = crate::compilers::get_define(c, &define, &check_args(vm, c, args)?)?;
        Ok(Object::Bool(value.is_some()))
    } else {
        Err("Not a compiler".to_string())
    }
}

fn compiler_run(vm: &mut VM, obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    if let Object::Compiler(c) = obj {
        let required = VM::get_arg_value(args, "required");
        if matches!(required, Some(Object::Feature(FeatureState::Disabled))) {
            return Ok(Object::RunResult(RunResultData {
                compiled: true,
                returncode: 0,
                stdout: String::new(),
                stderr: String::new(),
            }));
        }
        let result = crate::compilers::run(c, CheckedCode::new(vm, args).source(), &check_args(vm, c, args)?);
        let required = VM::get_arg_value(args, "required");
        if result.returncode != 0 {
            if matches!(
                required,
                Some(Object::Feature(FeatureState::Enabled)) | Some(Object::Bool(true))
            ) {
                let check_name = VM::get_arg_str(args, "name", usize::MAX).unwrap_or("code");
                return Err(format!("Could not run {}", check_name));
            }
        }
        Ok(Object::RunResult(result))
    } else {
        Err("Not a compiler".to_string())
    }
}

#[cfg(test)]
mod tests {
    use super::argument_syntax;

    #[test]
    fn only_cl_style_compilers_take_msvc_arguments() {
        let syntaxes: Vec<_> = ["gcc", "clang", "msvc", "clang-cl", "intel-cl", "intel"]
            .iter()
            .map(|id| argument_syntax(id))
            .collect();
        assert_eq!(syntaxes, ["gcc", "gcc", "msvc", "msvc", "msvc", "gcc"]);
    }
}
