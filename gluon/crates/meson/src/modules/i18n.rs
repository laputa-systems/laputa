/// Internationalization module: merge_file, gettext.
use crate::builtins::functions::{record_run_target, resolve_command_program, resolved_file_path};
use crate::objects::*;
use crate::vm::*;
use std::path::Path;

pub fn register(vm: &mut VM) {
    vm.method_registry.insert(
        ("module".to_string(), "i18n.merge_file".to_string()),
        i18n_merge_file,
    );
    vm.method_registry.insert(
        ("module".to_string(), "i18n.gettext".to_string()),
        i18n_gettext,
    );
}

fn i18n_merge_file(vm: &mut VM, _obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    let positional = VM::get_positional_args(args);

    let output = match positional.first() {
        Some(Object::String(s)) => s.clone(),
        _ => VM::get_arg_str(args, "output", 0)
            .ok_or("i18n.merge_file: 'output' is required")?
            .to_string(),
    };

    let input = match VM::get_arg_value(args, "input") {
        Some(Object::String(s)) => vec![s.clone()],
        Some(Object::File(f)) => vec![resolved_file_path(vm, f)],
        Some(Object::Array(arr)) => arr
            .iter()
            .filter_map(|o| match o {
                Object::String(s) => Some(s.clone()),
                Object::File(f) => Some(resolved_file_path(vm, f)),
                _ => None,
            })
            .collect(),
        _ => Vec::new(),
    };

    let po_dir = VM::get_arg_str(args, "po_dir", 99)
        .unwrap_or("po")
        .to_string();
    let _data_dirs = VM::get_arg_string_array(args, "data_dirs");
    let file_type = VM::get_arg_str(args, "type", 99)
        .unwrap_or("xml")
        .to_string();
    let install = VM::get_arg_bool(args, "install", false);
    let install_dir = VM::get_arg_str(args, "install_dir", 99).map(|s| s.to_string());
    let install_tag = VM::get_arg_str(args, "install_tag", 99).map(|s| s.to_string());

    let mut command = vec![
        "msgfmt".to_string(),
        format!("--{}", file_type),
        "-d".to_string(),
        po_dir.clone(),
        "--template".to_string(),
        "@INPUT@".to_string(),
        "-o".to_string(),
        "@OUTPUT@".to_string(),
    ];

    let id = format!("i18n_merge_{}", output.replace('/', "_"));
    let ct = CustomTargetRef {
        name: output.clone(),
        id: id.clone(),
        outputs: vec![output.clone()],
        subdir: vm.current_subdir.clone(),
    };

    vm.build_data.custom_targets.push(CustomTarget {
        name: output.clone(),
        id,
        command,
        input,
        output: vec![output],
        depends: Vec::new(),
        depend_files: Vec::new(),
        depfile: None,
        capture: false,
        feed: false,
        install,
        install_dir: install_dir.into_iter().collect(),
        install_mode: None,
        install_tag: install_tag.into_iter().map(Some).collect(),
        subproject: vm.subproject_name.clone(),
        build_by_default: true,
        build_always_stale: false,
        env: Vec::new(),
        subdir: vm.current_subdir.clone(),
    });

    Ok(Object::CustomTarget(ct))
}

fn i18n_gettext(vm: &mut VM, _obj: &Object, args: &[CallArg]) -> Result<Object, String> {
    let positional = VM::get_positional_args(args);

    let package_name = match positional.first() {
        Some(Object::String(s)) => s.clone(),
        _ => return Err("i18n.gettext: first argument must be a package name".to_string()),
    };

    let source_dir = Path::new(&vm.source_root).join(&vm.current_subdir);
    let Some(msgfmt) = gettext_program(vm, "msgfmt") else {
        eprintln!("WARNING: Gettext not found, all translation (po) targets will be ignored.");
        return Ok(Object::None);
    };
    let args_list = VM::get_arg_string_array(args, "args");
    let msgfmt_args = VM::get_arg_string_array(args, "msgfmt_args");
    let data_dirs = VM::get_arg_string_array(args, "data_dirs");
    let explicit_languages = VM::get_arg_string_array(args, "languages");
    let languages = if explicit_languages.is_empty() {
        crate::internal::gettext_languages(&source_dir)?
    } else {
        explicit_languages.clone()
    };
    let install = VM::get_arg_bool(args, "install", true);
    let install_dir = VM::get_arg_str(args, "install_dir", 99)
        .filter(|dir| !dir.is_empty())
        .map(str::to_string)
        .unwrap_or_else(|| crate::options::builtin_string(&vm.options, "localedir"));
    let _preset = VM::get_arg_str(args, "preset", 99).map(|s| s.to_string());

    // The locale and domain become path components in both the build and
    // install trees. Refuse path-like names instead of making a new path.
    for name in std::iter::once(&package_name).chain(languages.iter()) {
        crate::internal::validate_gettext_name(name)?;
    }

    let project_root = vm.project_source_dir();
    let source_path = source_dir.to_str().ok_or("i18n.gettext: source path is not UTF-8")?;
    let data_dirs = std::env::join_paths(data_dirs.iter().map(|dir| source_dir.join(dir)))
        .map_err(|e| format!("i18n.gettext: invalid data_dirs: {e}"))?;
    let data_dirs = data_dirs.into_string().map_err(|_| "i18n.gettext: data_dirs is not UTF-8")?;
    let mut command = crate::cli::meson_invocation();
    command.extend([cli_long_internal!().to_string(), cli_command_gettext!().to_string()]);
    let command_for = |mode: &str| {
        let mut invocation = command.clone();
        invocation.extend([
            mode.to_string(), package_name.clone(), source_path.to_string(), project_root.clone(),
            gettext_program(vm, "xgettext").unwrap_or_else(|| "xgettext".to_string()),
            gettext_program(vm, "msgmerge").unwrap_or_else(|| "msgmerge".to_string()),
            gettext_program(vm, "msginit").unwrap_or_else(|| "msginit".to_string()),
            data_dirs.clone(), explicit_languages.len().to_string(),
        ]);
        invocation.extend(explicit_languages.iter().cloned());
        invocation.push("--".to_string());
        invocation.extend(args_list.iter().cloned());
        invocation
    };
    let pot_command = command_for("pot");
    let update_command = command_for("update-po");
    let pot = record_run_target(vm, format!("{package_name}-pot"), pot_command, Vec::new(), Default::default());

    // For each language, compile .mo files
    let mut compiled = Vec::new();
    for lang in &languages {
        let po_file = source_dir.join(format!("{lang}.po"));
        if !po_file.is_file() {
            return Err(format!("i18n.gettext: file {} does not exist", po_file.display()));
        }
        let input = po_file.to_str().ok_or("i18n.gettext: translation path is not UTF-8")?;
        let locale_dir = format!("{lang}/LC_MESSAGES");
        let subdir = if vm.current_subdir.is_empty() {
            locale_dir.clone()
        } else {
            format!("{}/{}", vm.current_subdir, locale_dir)
        };
        // Separate build directories let every installed file use the gettext
        // domain name, even when several languages belong to the same domain.
        let mut command = vec![msgfmt.clone(), "-o".to_string(), "@OUTPUT@".to_string(), "@INPUT@".to_string()];
        command.extend(msgfmt_args.iter().cloned());
        let target = CustomTargetRef {
            name: format!("{package_name}-{lang}.mo"),
            id: format!("custom_target:{package_name}-{lang}.mo@{subdir}"),
            outputs: vec![format!("{package_name}.mo")],
            subdir: subdir.clone(),
        };
        vm.build_data.record_custom_target(CustomTarget {
            name: target.name.clone(),
            id: target.id.clone(),
            command,
            input: vec![input.to_string()],
            output: target.outputs.clone(),
            depends: Vec::new(),
            depend_files: Vec::new(),
            depfile: None,
            capture: false,
            feed: false,
            install,
            install_dir: vec![crate::options::join_install_path(&install_dir, &locale_dir)],
            install_mode: None,
            install_tag: vec![Some("i18n".to_string())],
            subproject: vm.subproject_name.clone(),
            build_by_default: install,
            build_always_stale: false,
            env: Vec::new(),
            subdir,
        });
        compiled.push(Object::CustomTarget(target));
    }

    record_run_target(vm, format!("{package_name}-gmo"), Vec::new(), compiled.clone(), Default::default());
    let update = record_run_target(vm, format!("{package_name}-update-po"), update_command, Vec::new(), Default::default());
    Ok(Object::Array(vec![Object::Array(compiled), pot, update]))
}

fn gettext_program(vm: &VM, name: &str) -> Option<String> {
    match resolve_command_program(vm, name) {
        Ok(Object::ExternalProgram(program)) => Some(program.path),
        Ok(Object::File(file)) => Some(resolved_file_path(vm, &file)),
        _ => None,
    }
}
