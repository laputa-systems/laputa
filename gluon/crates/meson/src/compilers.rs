use crate::check_args::{CheckArgs, CheckMode, check_command_args};
use crate::objects::*;
use crate::vm::*;
use std::io::Write;
/// Compiler detection and compiler check functions.
use std::process::Command;

/// Detect a compiler for the given language and register it in the VM.
/// Returns true if found.
pub fn detect_compiler(vm: &mut VM, language: &str) -> bool {
    let candidates = match language {
        "c" => vec![
            ("cc", "gcc"),
            ("gcc", "gcc"),
            ("clang", "clang"),
            ("cc", "clang"),
            ("cl", "msvc"),
        ],
        "cpp" | "c++" => vec![
            ("c++", "gcc"),
            ("g++", "gcc"),
            ("clang++", "clang"),
            ("c++", "clang"),
            ("cl", "msvc"),
        ],
        "objc" => vec![("cc", "gcc"), ("clang", "clang")],
        "objcpp" => vec![("c++", "gcc"), ("clang++", "clang")],
        "rust" => vec![("rustc", "rustc")],
        "d" => vec![("ldc2", "llvm"), ("dmd", "dmd"), ("gdc", "gcc")],
        "fortran" => vec![("gfortran", "gcc"), ("flang", "flang")],
        "java" => vec![("javac", "javac")],
        "cs" | "csharp" => vec![("mcs", "mono"), ("csc", "csc")],
        "vala" => vec![("valac", "valac")],
        "swift" => vec![("swiftc", "swiftc")],
        "nasm" => vec![("nasm", "nasm")],
        "masm" => vec![("ml", "ml"), ("ml64", "ml")],
        "cython" => vec![("cython", "cython")],
        "cuda" => vec![("nvcc", "nvcc")],
        _ => return false,
    };

    let from_env = compiler_env_var(language)
        .and_then(|var| std::env::var(var).ok())
        .map(|value| crate::cli::split_command(&value))
        .filter(|words| !words.is_empty());
    let candidates: Vec<(Vec<String>, &str)> = match from_env {
        Some(words) => {
            let id = candidates.first().map(|(_, id)| *id).unwrap_or("gcc");
            vec![(words, id)]
        }
        None => candidates
            .into_iter()
            .map(|(cmd, id)| (vec![cmd.to_string()], id))
            .collect(),
    };

    for (cmd_words, guessed_id) in candidates {
        let cmd = cmd_words[0].as_str();
        let compiler_id = if matches!(language, "c" | "cpp" | "c++" | "objc" | "objcpp")
            && guessed_id == "gcc"
        {
            detect_c_family_id(cmd)
        } else {
            guessed_id
        };
        if let Some(version) = get_compiler_version(cmd, compiler_id) {
            let mut compiler = CompilerData {
                id: compiler_id.to_string(),
                language: language.to_string(),
                version: version.clone(),
                cmd: cmd_words.clone(),
                linker_id: detect_linker(cmd, compiler_id),
                full_version: version,
                defines: Default::default(),
                cpp_stdlib: None,
                external_args: Vec::new(),
                external_link_args: Vec::new(),
            };
            set_external_args(&mut compiler, &vm.options);
            if matches!(language, "cpp" | "c++") && matches!(compiler_id, "gcc" | "clang") {
                let Some(defines) = compiler_defines(&compiler) else {
                    continue;
                };
                compiler.defines = defines;
                let header = if check_header(&compiler, "version", &CheckArgs::default()) { "version" } else { "ciso646" };
                compiler.cpp_stdlib = Some(if check_header_symbol(&compiler, header, "_LIBCPP_VERSION", &CheckArgs::default()) {
                    "c++".to_string()
                } else {
                    "stdc++".to_string()
                });
            }
            let key = format!("compiler_{}", language);
            vm.globals.insert(key, Object::Compiler(compiler.clone()));
            vm.build_data
                .compiler_ids
                .insert(language.to_string(), compiler_id.to_string());
            let canonical = match language {
                "c++" => "cpp",
                other => other,
            };
            vm.build_data
                .compiler_ids
                .insert(canonical.to_string(), compiler_id.to_string());
            vm.build_data.compilers.insert(canonical.to_string(), compiler);
            return true;
        }
    }
    false
}

/// Takes over `c_args` and `c_link_args`, which hold CFLAGS and LDFLAGS too, or those of another
/// language. Every check uses them, as every target does.
fn set_external_args(compiler: &mut CompilerData, options: &std::collections::HashMap<String, Object>) {
    let language = if compiler.language == "c++" { "cpp" } else { compiler.language.as_str() };
    compiler.external_args = crate::backend::option_string_array(options, &format!("{language}_args"));
    compiler.external_link_args = crate::backend::option_string_array(options, &format!("{language}_link_args"));
}

/// CFLAGS is for linking too, as with Autotools. `c_args` isn't.
pub fn link_with_env_compile_args(vm: &mut VM) {
    for language in ["c", "cpp", "objc", "objcpp"] {
        let key = format!("{language}_args");
        if !vm.env_option_keys.contains(&key) || vm.cmdline_option_keys.contains(&key) {
            continue;
        }
        let link_key = format!("{language}_link_args");
        let mut args = crate::backend::option_string_array(&vm.options, &link_key);
        args.extend(crate::backend::option_string_array(&vm.options, &key));
        vm.options.insert(link_key, Object::Array(args.into_iter().map(Object::String).collect()));
    }
}

/// `default_options:` can set the arguments after the compilers are found.
pub fn update_external_args(vm: &mut VM) {
    for value in vm.globals.values_mut() {
        if let Object::Compiler(compiler) = value {
            set_external_args(compiler, &vm.options);
        }
    }
    for compiler in vm.build_data.compilers.values_mut() {
        set_external_args(compiler, &vm.options);
    }
}

fn compiler_defines(compiler: &CompilerData) -> Option<std::collections::HashMap<String, String>> {
    let mut args = if compiler.id == "gcc" { vec!["-cpp", "-x", "c++"] } else { vec!["-x", "c++"] };
    args.extend(["-E", "-dM", "-"]);
    let run = |args: &[&str]| compiler_command(compiler).args(args).stdin(std::process::Stdio::null()).output().ok().filter(|output| output.status.success());
    let output = run(&args).or_else(|| run(&["-E", "-dM", "-"]))?;
    Some(String::from_utf8_lossy(&output.stdout).lines().filter_map(|line| {
        let rest = line.strip_prefix("#define ")?;
        let (name, value) = rest.split_once(' ').unwrap_or((rest, ""));
        Some((name.to_string(), value.to_string()))
    }).collect())
}

fn compiler_env_var(language: &str) -> Option<&'static str> {
    match language {
        "c" => Some("CC"),
        "cpp" | "c++" => Some("CXX"),
        "objc" => Some("OBJC"),
        "objcpp" => Some("OBJCXX"),
        "rust" => Some("RUSTC"),
        "fortran" => Some("FC"),
        "d" => Some("DC"),
        "vala" => Some("VALAC"),
        _ => None,
    }
}

fn detect_c_family_id(cmd: &str) -> &'static str {
    if let Ok(output) = Command::new(cmd).arg("--version").output() {
        let mut text = String::from_utf8_lossy(&output.stdout).into_owned();
        text.push_str(&String::from_utf8_lossy(&output.stderr));
        if text.to_lowercase().contains("clang") {
            return "clang";
        }
    }
    "gcc"
}

fn get_compiler_version(cmd: &str, compiler_id: &str) -> Option<String> {
    let output = match compiler_id {
        "rustc" => Command::new(cmd).arg("--version").output().ok()?,
        "javac" => Command::new(cmd).arg("-version").output().ok()?,
        "valac" => Command::new(cmd).arg("--version").output().ok()?,
        _ => Command::new(cmd).arg("--version").output().ok()?,
    };

    if !output.status.success() && compiler_id != "javac" {
        return None;
    }

    let text = String::from_utf8_lossy(&output.stdout);
    let text = if text.is_empty() {
        String::from_utf8_lossy(&output.stderr)
    } else {
        text
    };

    // Extract version number
    for word in text.split_whitespace() {
        if word.chars().next().map_or(false, |c| c.is_ascii_digit()) {
            // Strip trailing junk
            let version: String = word
                .chars()
                .take_while(|c| c.is_ascii_digit() || *c == '.')
                .collect();
            if !version.is_empty() {
                return Some(version);
            }
        }
    }
    // Fallback: return first line
    text.lines().next().map(|s| s.trim().to_string())
}

fn detect_linker(cmd: &str, compiler_id: &str) -> String {
    match compiler_id {
        "msvc" => "link".to_string(),
        "rustc" => if cfg!(target_os = "linux") {
            "ld"
        } else if cfg!(target_os = "macos") {
            "ld64"
        } else {
            "link"
        }
        .to_string(),
        _ => {
            // Try to detect from -Wl,--version
            if let Ok(output) = Command::new(cmd)
                .args(["-Wl,--version", "-x", "c", "/dev/null", "-o", "/dev/null"])
                .output()
            {
                // The linker prints its version on standard output; GCC adds its own on the other.
                let version = String::from_utf8_lossy(&output.stdout);
                let first = version.lines().next().unwrap_or_default();
                if first.contains("LLD") {
                    return "ld.lld".to_string();
                }
                if first.starts_with("mold") {
                    return "ld.mold".to_string();
                }
                if first.starts_with("GNU gold") {
                    return "ld.gold".to_string();
                }
                if first.contains("GNU") {
                    return "ld.bfd".to_string();
                }
            }
            if cfg!(target_os = "macos") {
                "ld64".to_string()
            } else {
                "ld".to_string()
            }
        }
    }
}

/// Check if a header can be included
pub fn check_header(compiler: &CompilerData, header: &str, args: &CheckArgs) -> bool {
    compiles(compiler, &format!("{}\n#include <{header}>", args.prefix), args)
}

/// Whether there is a header of that name, which may not be usable.
pub fn has_header(compiler: &CompilerData, header: &str, args: &CheckArgs) -> bool {
    let code = format!(
        "{}\n#ifdef __has_include\n#if !__has_include(\"{header}\")\n#error \"Header '{header}' could not be found\"\n#endif\n#else\n#include <{header}>\n#endif",
        args.prefix
    );
    succeeds(run_compiler(compiler, CheckMode::Preprocess, Source::Code(&code), args))
}

/// Check if a symbol exists in a header
pub fn check_header_symbol(compiler: &CompilerData, header: &str, symbol: &str, args: &CheckArgs) -> bool {
    let prefix = &args.prefix;
    let code = format!(
        "{prefix}\n#include <{header}>\nint main(void) {{\n#ifndef {symbol}\n{symbol};\n#endif\nreturn 0;\n}}"
    );
    if compiles(compiler, &code, args) {
        return true;
    }
    // A class or a template isn't an expression.
    is_cpp(compiler)
        && compiles(
            compiler,
            &format!("{prefix}\n#include <{header}>\nusing {symbol};\nint main(void) {{ return 0; }}"),
            args,
        )
}

pub fn first_supported_std(compiler: &CompilerData, list: &str) -> Result<String, String> {
    if !list.contains(',') {
        return Ok(list.to_string());
    }
    for candidate in list.split(',').map(str::trim).filter(|c| !c.is_empty()) {
        if candidate == "none"
            || compiles(
                compiler,
                "int main(void) { return 0; }\n",
                &CheckArgs::with_args([format!("-std={candidate}")]),
            )
        {
            return Ok(candidate.to_string());
        }
    }
    Err(format!(
        "None of values {list} are supported by the {} compiler",
        compiler.language.to_uppercase()
    ))
}

struct ProbeDir(std::path::PathBuf);

impl ProbeDir {
    fn new() -> Self {
        static NEXT: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);
        let n = NEXT.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        let dir = std::env::temp_dir().join(format!("gluon-probe-{}-{}", std::process::id(), n));
        std::fs::create_dir(&dir).unwrap_or_else(|e| {
            panic!(
                "cannot create compiler probe directory {}: {e}",
                dir.display()
            )
        });
        Self(dir)
    }

    fn path(&self, name: impl AsRef<std::path::Path>) -> std::path::PathBuf {
        self.0.join(name)
    }
}

impl Drop for ProbeDir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

fn compiler_command(compiler: &CompilerData) -> Command {
    let mut command = Command::new(&compiler.cmd[0]);
    command.args(&compiler.cmd[1..]);
    command
}

/// Check if a function exists: first whether something that is linked has the symbol, then
/// whether the compiler has a builtin of that name, with or without `__builtin_`.
pub fn check_function(compiler: &CompilerData, func: &str, args: &CheckArgs) -> bool {
    let mut args = args.clone();
    // Without it, functions that the oldest supported macOS lacks count as there.
    if compiler.id == "clang" && compiler.linker_id == "ld64" {
        args.args.push("-Wl,-no_weak_imports".to_string());
    }
    let prefix = &args.prefix;
    let has_include = prefix.contains("#include");
    // glibc has stubs for functions that Linux lacks, which only fail when they are called.
    let stubs_fail = format!(
        "#if defined __stub_{func} || defined __stub___{func}\n\
         fail fail fail this function is not going to work\n\
         #endif\n"
    );
    let code = if has_include {
        // The headers have the prototype. An undeclared name doesn't compile.
        format!(
            "{prefix}\n#include <limits.h>\n{stubs_fail}\
             int main(void) {{\n\
             void *a = (void*) &{func};\n\
             long long b = (long long) a;\n\
             return (int) b;\n}}\n"
        )
    } else {
        // Any prototype does. The macro hides one that limits.h or the prefix brings along.
        format!(
            "#define {func} meson_disable_define_of_{func}\n{prefix}\n#include <limits.h>\n#undef {func}\n\
             #ifdef __cplusplus\nextern \"C\"\n#endif\nchar {func} (void);\n{stubs_fail}\
             int main(void) {{ return {func} (); }}\n"
        )
    };
    if links(compiler, &code, &args) {
        return true;
    }
    if matches!(compiler.id.as_str(), "msvc" | "intel-cl") {
        return false;
    }
    let is_builtin = func.starts_with("__builtin_");
    let builtin = if is_builtin { func.to_string() } else { format!("__builtin_{func}") };
    let undefined = if has_include && !is_builtin {
        format!("#if !defined({func})\n#error \"No definition for {builtin} found in the prefix\"\n#endif\n")
    } else {
        String::new()
    };
    let code = format!(
        "{prefix}\nint main(void) {{\n{undefined}\
         #ifdef __has_builtin\n\
         #if !__has_builtin({builtin})\n\
         #error \"{builtin} not found\"\n\
         #endif\n\
         #elif ! defined({func})\n\
         {builtin};\n\
         #endif\n\
         return 0;\n}}\n"
    );
    links(compiler, &code, &args)
}

/// Check if a type has all members
pub fn check_members(compiler: &CompilerData, typename: &str, members: &[String], args: &CheckArgs) -> bool {
    let members: String = members.iter().map(|member| format!("(void) ( foo.{member} );\n")).collect();
    let prefix = &args.prefix;
    compiles(compiler, &format!("{prefix}\nvoid bar(void) {{\n{typename} foo;\n{members}(void) foo;\n}}"), args)
}

/// Check if a type exists
pub fn check_type(compiler: &CompilerData, typename: &str, args: &CheckArgs) -> bool {
    let prefix = &args.prefix;
    compiles(compiler, &format!("{prefix}\nvoid bar(void) {{\n(void) sizeof({typename});\n}}"), args)
}

/// Get sizeof a type, or -1 if there is no such type
pub fn get_sizeof(compiler: &CompilerData, typename: &str, args: &CheckArgs) -> Result<i64, String> {
    computed_int(compiler, &format!("sizeof({typename})"), args, "sizeof")
}

/// Compute an integer expression, or -1 if it doesn't compile
pub fn compute_int(compiler: &CompilerData, expression: &str, args: &CheckArgs) -> Result<i64, String> {
    computed_int(compiler, expression, args, "compute_int")
}

fn computed_int(compiler: &CompilerData, expression: &str, args: &CheckArgs, check: &str) -> Result<i64, String> {
    let code = format!(
        "{}\n#include<stddef.h>\n#include<stdio.h>\nint main(void) {{\nprintf(\"%ld\\n\", (long)({expression}));\nreturn 0;\n}}",
        args.prefix
    );
    let result = run(compiler, Source::Code(&code), args);
    if !result.compiled {
        return Ok(-1);
    }
    let value = if result.returncode == 0 { result.stdout.trim().parse().ok() } else { None };
    value.ok_or_else(|| format!("Could not run {check} test binary."))
}

/// Get alignment of a type
pub fn get_alignment(compiler: &CompilerData, typename: &str, args: &CheckArgs) -> Result<i64, String> {
    let code = format!(
        "{}\n#include <stdio.h>\n#include <stddef.h>\nstruct tmp {{ char c; {typename} target; }};\n\
         int main(void) {{ printf(\"%d\", (int)offsetof(struct tmp, target)); return 0; }}\n",
        args.prefix
    );
    let result = run(compiler, Source::Code(&code), args);
    if !result.compiled {
        return Err("Could not compile alignment test.".to_string());
    }
    let value = if result.returncode == 0 { result.stdout.trim().parse().ok() } else { None };
    value.ok_or_else(|| "Could not run alignment test binary.".to_string())
}

/// What a check compiles: its own code, or a file where it is, so that `#include "..."` works.
#[derive(Clone, Copy)]
pub enum Source<'a> {
    Code(&'a str),
    File(&'a str),
}

fn compiles(compiler: &CompilerData, code: &str, args: &CheckArgs) -> bool {
    try_compile(compiler, Source::Code(code), args)
}

fn links(compiler: &CompilerData, code: &str, args: &CheckArgs) -> bool {
    try_link(compiler, None, Source::Code(code), args)
}

pub fn try_compile(compiler: &CompilerData, source: Source, args: &CheckArgs) -> bool {
    succeeds(run_compiler(compiler, CheckMode::Compile, source, args))
}

/// Compile and link. `source_compiler` compiles a file in another language than `compiler`.
pub fn try_link(
    compiler: &CompilerData,
    source_compiler: Option<&CompilerData>,
    source: Source,
    args: &CheckArgs,
) -> bool {
    let Some(source_compiler) = source_compiler else {
        return succeeds(run_compiler(compiler, CheckMode::Link, source, args));
    };
    let dependencies = CheckArgs { args: Vec::new(), ..args.clone() };
    let Some(object) = run_compiler(source_compiler, CheckMode::Compile, source, &dependencies) else {
        return false;
    };
    object.output.status.success()
        && succeeds(run_compiler(compiler, CheckMode::Link, Source::File(&object.path), args))
}

/// Compile, link and run
pub fn run(compiler: &CompilerData, source: Source, args: &CheckArgs) -> RunResultData {
    let program = run_compiler(compiler, CheckMode::Link, source, args)
        .filter(|program| program.output.status.success());
    match program.and_then(|program| Command::new(&program.path).output().ok()) {
        Some(output) => RunResultData {
            compiled: true,
            returncode: exit_code(output.status),
            stdout: String::from_utf8_lossy(&output.stdout).into_owned(),
            stderr: String::from_utf8_lossy(&output.stderr).into_owned(),
        },
        // Meson's own values for a program that isn't there.
        None => RunResultData {
            compiled: false,
            returncode: 999,
            stdout: "UNDEFINED".to_string(),
            stderr: "UNDEFINED".to_string(),
        },
    }
}

/// The exit status, or the negative number of the signal that ended the program.
fn exit_code(status: std::process::ExitStatus) -> i64 {
    #[cfg(unix)]
    if let Some(signal) = std::os::unix::process::ExitStatusExt::signal(&status) {
        return -i64::from(signal);
    }
    i64::from(status.code().unwrap_or(1))
}

/// Check if the compiler supports all arguments together
pub fn has_arguments(compiler: &CompilerData, args: &[String]) -> bool {
    takes_arguments(compiler, CheckMode::Compile, "extern int i;\nint i;\n", with_enabling_flags(args))
}

/// Puts `-Wfoo` in front of `-Wno-foo`: GCC says nothing about turning off a warning that it
/// doesn't know.
fn with_enabling_flags(args: &[String]) -> Vec<String> {
    let mut result = Vec::new();
    for arg in args {
        if let Some(warning) = arg.strip_prefix("-Wno-") {
            match warning {
                "alloc-size-larger-than" | "alloca-larger-than" | "frame-larger-than" | "stack-usage"
                | "vla-larger-than" => result.push(format!("-W{warning}=1000")),
                // There is no -Wattributes=foo.
                _ if warning.starts_with("attributes=") => {}
                _ => result.push(format!("-W{warning}")),
            }
        }
        result.push(arg.clone());
    }
    result
}

/// GCC only warns about an argument that is valid for another language.
fn takes_arguments(compiler: &CompilerData, mode: CheckMode, code: &str, args: Vec<String>) -> bool {
    let other = match (compiler.id.as_str(), compiler.language.as_str()) {
        ("gcc", "c" | "objc") => Some("is valid for C++/ObjC++"),
        ("gcc", "cpp" | "c++" | "objcpp") => Some("is valid for C/ObjC"),
        _ => None,
    };
    run_compiler(compiler, mode, Source::Code(code), &CheckArgs::with_args(args)).is_some_and(|compiled| {
        compiled.output.status.success()
            && !other.is_some_and(|other| String::from_utf8_lossy(&compiled.output.stderr).contains(other))
    })
}

/// Check if the linker supports all arguments together
pub fn has_link_arguments(compiler: &CompilerData, args: &[String]) -> bool {
    let mut all: Vec<String> = fatal_linker_warnings(compiler).iter().map(|arg| arg.to_string()).collect();
    all.extend_from_slice(args);
    takes_arguments(compiler, CheckMode::Link, "int main(void) { return 0; }\n", all)
}

/// Linkers only warn about some arguments that they don't know.
fn fatal_linker_warnings(compiler: &CompilerData) -> &'static [&'static str] {
    match compiler.linker_id.as_str() {
        "ld64" if apple_linker_takes_duplicates(compiler) => {
            &["-Wl,-fatal_warnings", "-Wl,-no_warn_duplicate_libraries"]
        }
        "ld64" => &["-Wl,-fatal_warnings"],
        id if id == "ld" || id.starts_with("ld.") => &["-Wl,--fatal-warnings"],
        _ => &[],
    }
}

/// Apple's linker warns about a library that is named twice, which is harmless. Since version 907
/// it has a flag that turns this off.
fn apple_linker_takes_duplicates(compiler: &CompilerData) -> bool {
    let Ok(output) = compiler_command(compiler).arg("-Wl,-v").output() else {
        return false;
    };
    let text = String::from_utf8_lossy(&output.stderr);
    // The line is like: @(#)PROGRAM:ld PROJECT:ld-1015.7
    text.lines()
        .find(|line| line.contains("PROJECT:ld") || line.contains("PROJECT:dyld"))
        .and_then(|line| line.split('-').nth(1))
        .and_then(|version| version.split('.').next()?.parse::<u32>().ok())
        .is_some_and(|major| major >= 907)
}

/// The value of a preprocessor define, or None if there is no such define
pub fn get_define(compiler: &CompilerData, name: &str, args: &CheckArgs) -> Result<Option<String>, String> {
    const START: &str = "\"MESON_GET_DEFINE_DELIMITER_START\"\n";
    const END: &str = "\n\"MESON_GET_DEFINE_DELIMITER_END\"";
    const UNDEFINED: &str = "\"MESON_GET_DEFINE_UNDEFINED_SENTINEL\"";
    let code = format!("{}\n#ifndef {name}\n# define {name} {UNDEFINED}\n#endif\n{START}{name}{END}", args.prefix);
    let result = run_compiler(compiler, CheckMode::Preprocess, Source::Code(&code), args)
        .filter(|result| result.output.status.success())
        .ok_or_else(|| format!("Could not get define '{name}'"))?;
    let text = String::from_utf8_lossy(&result.output.stdout);
    let (Some(start), Some(end)) = (text.find(START), text.rfind(END)) else {
        return Err("Delimiters not found in preprocessor output.".to_string());
    };
    // Clang drops the empty line of a define without a value, so the two can share a line end.
    let value = text.get(start + START.len()..end).unwrap_or("");
    Ok((value != UNDEFINED).then(|| concatenate_string_literals(value).trim().to_string()))
}

/// Concatenate adjacent C string literals in preprocessor output.
/// e.g., \x22ab\x22 \x22cd\x22 → \x22abcd\x22
fn concatenate_string_literals(input: &str) -> String {
    if !input.contains('\x22') {
        return input.to_string();
    }
    let mut result = String::new();
    let mut chars = input.chars().peekable();
    let mut in_string = false;
    let mut current_string = String::new();
    let mut pending_close = false;
    let mut pending_whitespace = String::new();

    while let Some(c) = chars.next() {
        if pending_close {
            if c.is_ascii_whitespace() {
                // Buffer whitespace — might be between adjacent strings
                pending_whitespace.push(c);
                continue;
            } else if c == '\x22' && !pending_whitespace.is_empty() {
                // Another string literal follows — concatenate (discard whitespace)
                pending_whitespace.clear();
                pending_close = false;
                in_string = true;
                continue;
            } else {
                // Not an adjacent string — emit the string + buffered whitespace
                result.push('\x22');
                result.push_str(&current_string);
                result.push('\x22');
                result.push_str(&pending_whitespace);
                current_string.clear();
                pending_whitespace.clear();
                pending_close = false;
                if c == '\x22' {
                    in_string = true;
                } else {
                    result.push(c);
                }
                continue;
            }
        }

        if !in_string && c == '\x22' {
            // Start of a string literal
            in_string = true;
            continue;
        }

        if in_string {
            if c == '\x5c' {
                // Backslash escape in string
                current_string.push(c);
                if let Some(next) = chars.next() {
                    current_string.push(next);
                }
            } else if c == '\x22' {
                // End of string literal — but might be followed by another
                pending_close = true;
                in_string = false;
            } else {
                current_string.push(c);
            }
        } else {
            result.push(c);
        }
    }

    if pending_close || in_string {
        // Flush remaining string
        result.push('\x22');
        result.push_str(&current_string);
        result.push('\x22');
    }

    result
}

/// Find a library, preferring a shared library unless explicitly specified.
pub fn find_library(compiler: &CompilerData, name: &str, dirs: &[String]) -> Option<Object> {
    find_library_with_mode(compiler, name, dirs, None)
}

pub(crate) fn find_library_with_mode(
    compiler: &CompilerData, name: &str, dirs: &[String], static_only: Option<bool>,
) -> Option<Object> {
    // The compiler driver owns lookup of its runtime libraries. For ordinary
    // libraries with no explicit search path, preserve the driver's usual
    // shared-first lookup unless the caller requested a specific kind.
    // These probes use C-family source and GCC-compatible driver flags.
    // Retain the previous explicit-directory behavior for other compilers;
    // do not reject their valid libraries based on an inapplicable C probe.
    let can_probe = matches!(compiler.language.as_str(), "c" | "cpp" | "c++" | "objc" | "objcpp")
        && matches!(compiler.id.as_str(), "gcc" | "clang");
    let driver_library = can_probe && matches!(name, "c" | "m" | "dl" | "pthread" | "rt" | "execinfo");
    let code = "int main(void) { return 0; }";
    if driver_library || (dirs.is_empty() && static_only.is_none()) {
        let link_args = vec![format!("-l{name}")];
        if links(compiler, code, &CheckArgs::with_args(link_args.iter().cloned())) {
            return Some(library_dependency(name, link_args));
        }
        if driver_library || !can_probe {
            return None;
        }
    }

    let mut patterns = Vec::new();
    if static_only != Some(true) {
        if cfg!(target_os = "macos") {
            patterns.extend(["lib{}.dylib", "lib{}.so", "{}.dylib", "{}.so"]);
        } else {
            patterns.extend(["lib{}.so", "{}.so"]);
        }
    }
    if static_only != Some(false) {
        patterns.extend(["lib{}.a", "{}.a"]);
    }
    let system_dirs = std::iter::once_with(|| {
        if can_probe { compiler_library_dirs(compiler) } else { Vec::new() }
    }).flatten();
    for dir in dirs.iter().cloned().chain(system_dirs) {
        for pattern in &patterns {
            let path = std::path::Path::new(&dir).join(pattern.replace("{}", name));
            if !path.is_file() {
                continue;
            }
            let path = path.to_string_lossy().into_owned();
            // A static-only request may intentionally select one part of a
            // toolchain's interdependent archives. Otherwise test a shared
            // link, which accepts underlinked ELF DSOs but rejects an invalid
            // object format or incompatible architecture.
            let link_args = vec![path];
            let shared = if cfg!(target_os = "macos") { "-dynamiclib" } else { "-shared" };
            let mut compile_args = vec!["-fPIC".to_string(), shared.to_string()];
            if cfg!(target_os = "macos") {
                compile_args.push("-Wl,-undefined,dynamic_lookup".to_string());
            }
            if !can_probe || static_only == Some(true) || links(compiler, code, &CheckArgs { args: compile_args.clone(), link_args: link_args.clone(), ..CheckArgs::default() }) {
                return Some(library_dependency(name, link_args));
            }
        }
    }
    None
}

fn compiler_library_dirs(compiler: &CompilerData) -> Vec<String> {
    let Ok(result) = compiler_command(compiler).arg("-print-search-dirs").output() else {
        return Vec::new();
    };
    if !result.status.success() {
        return Vec::new();
    }
    let stdout = String::from_utf8_lossy(&result.stdout);
    let Some(paths) = stdout.lines().find_map(|line| line.strip_prefix("libraries:")) else {
        return Vec::new();
    };
    let mut dirs = Vec::new();
    for path in std::env::split_paths(paths.trim().trim_start_matches('=')) {
        if let Ok(path) = path.canonicalize() && path.is_dir() {
            let path = path.to_string_lossy().into_owned();
            if !dirs.contains(&path) {
                dirs.push(path);
            }
        }
    }
    dirs
}

fn library_dependency(name: &str, link_args: Vec<String>) -> Object {
    Object::Dependency(DependencyData {
        name: name.to_string(),
        found: true,
        version: String::new(),
        compile_args: Vec::new(),
        link_args,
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
        kind: "library".to_string(),
        link_with: Vec::new(),
        link_whole: Vec::new(),
        config_tool: None,
    })
}

/// Check if a function attribute is supported
pub fn has_function_attribute(compiler: &CompilerData, attribute: &str) -> Result<bool, String> {
    let code = crate::function_attributes::attribute_check_code(attribute, is_cpp(compiler))
        .ok_or_else(|| format!("Unknown function attribute \"{attribute}\""))?;
    if matches!(attribute, "dllimport" | "dllexport") && !cfg!(windows) {
        return Ok(false);
    }
    let fatal = if matches!(compiler.id.as_str(), "gcc" | "clang") { "-Werror=attributes" } else { "-Werror" };
    Ok(compiles(compiler, code, &CheckArgs::with_args([fatal.to_string()])))
}

/// Whether the compiler puts an underscore in front of the names of C symbols
pub fn symbols_have_underscore_prefix(compiler: &CompilerData) -> bool {
    match get_define(compiler, "__USER_LABEL_PREFIX__", &CheckArgs::default()) {
        Ok(Some(prefix)) => prefix == "_",
        _ => cfg!(target_os = "macos"),
    }
}

// ---- Internal helpers ----

fn is_cpp(compiler: &CompilerData) -> bool {
    matches!(compiler.language.as_str(), "cpp" | "c++" | "objcpp")
}

fn get_source_suffix(compiler: &CompilerData) -> &str {
    match compiler.language.as_str() {
        "c" => ".c",
        "objc" => ".m",
        "cpp" | "c++" => ".cpp",
        "objcpp" => ".mm",
        "fortran" => ".f90",
        "d" => ".d",
        "rust" => ".rs",
        "vala" => ".vala",
        "swift" => ".swift",
        "cuda" => ".cu",
        _ => ".c",
    }
}

/// What the compiler of a check said, and what it made. The file is there as long as this is.
struct Compiled {
    output: std::process::Output,
    path: String,
    _dir: ProbeDir,
}

fn succeeds(compiled: Option<Compiled>) -> bool {
    compiled.is_some_and(|compiled| compiled.output.status.success())
}

fn run_compiler(compiler: &CompilerData, mode: CheckMode, source: Source, args: &CheckArgs) -> Option<Compiled> {
    let dir = ProbeDir::new();
    let mut command = compiler_command(compiler);
    match source {
        Source::Code(code) => {
            let path = dir.path(format!("testfile{}", get_source_suffix(compiler)));
            std::fs::write(&path, format!("{code}\n")).ok()?;
            command.arg(path);
        }
        Source::File(path) => {
            command.arg(path);
        }
    }
    // The preprocessor writes to its standard output.
    let path = dir.path(if mode == CheckMode::Link { "output.exe" } else { "output.obj" });
    if mode != CheckMode::Preprocess {
        command.arg("-o").arg(&path);
    }
    command.args(check_command_args(compiler, mode, args)).current_dir(&dir.0).env("LC_ALL", "C");
    if matches!(source, Source::Code(_)) {
        command.env("CCACHE_DISABLE", "1");
    }
    let output = command.output().ok()?;
    Some(Compiled { output, path: path.to_string_lossy().into_owned(), _dir: dir })
}

#[cfg(test)]
mod probe_tests {
    use super::*;

    fn host_cc() -> CompilerData {
        CompilerData {
            id: "gcc".into(),
            language: "c".into(),
            version: String::new(),
            cmd: vec!["cc".into()],
            linker_id: String::new(),
            full_version: String::new(),
            defines: Default::default(),
            cpp_stdlib: None,
            external_args: Vec::new(),
            external_link_args: Vec::new(),
        }
    }

    #[test]
    fn a_standard_fallback_list_picks_the_first_supported_entry() {
        let cc = host_cc();
        assert_eq!(first_supported_std(&cc, "c11").unwrap(), "c11");
        assert_eq!(
            first_supported_std(&cc, "gnu-no-such-std,c11,c99").unwrap(),
            "c11"
        );
        assert!(first_supported_std(&cc, "no-such-a,no-such-b").is_err());
    }

    #[test]
    fn concurrent_header_probes_answer_for_their_own_source() {
        let cc = host_cc();
        let threads: Vec<_> = (0..16)
            .map(|i| {
                let cc = cc.clone();
                std::thread::spawn(move || {
                    for _ in 0..10 {
                        if i % 2 == 0 {
                            assert!(check_header(&cc, "stdio.h", &CheckArgs::default()), "stdio.h must be found");
                        } else {
                            assert!(
                                !check_header(&cc, "gluon/no-such-header.h", &CheckArgs::default()),
                                "a missing header must not be found"
                            );
                        }
                    }
                })
            })
            .collect();
        for t in threads {
            t.join().unwrap();
        }
    }
}
