/// The command line of a compiler check, put together as Meson does.
use crate::objects::CompilerData;

/// What a check asks the compiler for.
#[derive(Clone, Copy, PartialEq)]
pub enum CheckMode {
    Preprocess,
    Compile,
    Link,
}

/// What the caller of a check adds to it.
#[derive(Clone, Default)]
pub struct CheckArgs {
    /// Goes in front of the code of the check.
    pub prefix: String,
    /// Include directories, the language standard and `args:`.
    pub args: Vec<String>,
    /// What each dependency compiles with. An include directory of a later group is searched first.
    pub dependency_args: Vec<Vec<String>>,
    /// What the dependencies link to, which goes behind everything else.
    pub link_args: Vec<String>,
}

impl CheckArgs {
    pub fn with_prefix(prefix: impl Into<String>) -> Self {
        Self { prefix: prefix.into(), ..Self::default() }
    }

    pub fn with_args(args: impl IntoIterator<Item = String>) -> Self {
        Self { args: args.into_iter().collect(), ..Self::default() }
    }
}

/// Everything behind the compiler and the source of a check. Later arguments win over earlier
/// ones, so `args:` can take back what the environment or a dependency sets.
pub fn check_command_args(compiler: &CompilerData, mode: CheckMode, check: &CheckArgs) -> Vec<String> {
    let mut args = ArgumentList::default();
    for group in &check.dependency_args {
        args.add(group);
    }
    let external = without_linker_args(&compiler.external_args);
    args.add(&external);
    args.add(&mode_args(compiler, mode));
    args.add(&default_check_args(compiler, mode));
    args.add(&check.args);
    if mode == CheckMode::Link {
        args.add(&check.link_args);
        let external_link: Vec<_> =
            compiler.external_link_args.iter().filter(|arg| !external.contains(arg)).cloned().collect();
        args.add(&external_link);
    }
    let gnu_like_linker = compiler.linker_id == "ld" || compiler.linker_id.starts_with("ld.");
    if gnu_like_linker { crate::backend::group_libraries(args.0) } else { args.0 }
}

fn is_c_family(compiler: &CompilerData) -> bool {
    matches!(compiler.language.as_str(), "c" | "cpp" | "c++" | "objc" | "objcpp")
        && matches!(compiler.id.as_str(), "gcc" | "clang")
}

fn mode_args(compiler: &CompilerData, mode: CheckMode) -> Vec<String> {
    let mut args = Vec::new();
    if is_c_family(compiler) && !cfg!(target_os = "macos") {
        args.push("-D_FILE_OFFSET_BITS=64");
    }
    match mode {
        CheckMode::Preprocess => args.extend(["-E", "-P"]),
        CheckMode::Compile => args.push("-c"),
        CheckMode::Link => {}
    }
    args.into_iter().map(str::to_string).collect()
}

/// A check doesn't optimize, and accepts code that a strict compiler only complains about. Clang
/// only warns about arguments and functions that it doesn't know, which GCC refuses.
fn default_check_args(compiler: &CompilerData, mode: CheckMode) -> Vec<String> {
    if !is_c_family(compiler) {
        return Vec::new();
    }
    let mut args = vec!["-O0", "-U_FORTIFY_SOURCE"];
    if compiler.id == "gcc" {
        if matches!(compiler.language.as_str(), "cpp" | "c++" | "objcpp") {
            args.push("-fpermissive");
        }
    } else {
        args.push("-Werror=implicit-function-declaration");
        if mode == CheckMode::Compile {
            args.extend([
                "-Werror=unknown-warning-option",
                "-Werror=unused-command-line-argument",
                "-Werror=ignored-optimization-argument",
            ]);
        }
    }
    args.into_iter().map(str::to_string).collect()
}

/// CFLAGS often has flags for the linker, which break a check that only compiles.
fn without_linker_args(args: &[String]) -> Vec<String> {
    let mut kept = Vec::new();
    let mut args = args.iter();
    while let Some(arg) = args.next() {
        if matches!(arg.as_str(), "-L" | "-framework") {
            args.next();
        } else if arg != "-headerpad_max_install_names"
            && !(arg.starts_with("-Wl,") && arg != "-Wl,")
            && !arg.starts_with("-L")
        {
            kept.push(arg.clone());
        }
    }
    kept
}

/// Arguments in the order of Meson's `CLikeCompilerArgs`: search directories that are added later
/// go in front, and of an argument that counts only once the last or the first one stays.
#[derive(Default)]
struct ArgumentList(Vec<String>);

impl ArgumentList {
    fn add(&mut self, args: &[String]) {
        let mut front: Vec<String> = Vec::new();
        let mut back: Vec<String> = Vec::new();
        for arg in args {
            if first_one_counts(arg) && (self.0.contains(arg) || back.contains(arg)) {
                continue;
            }
            let list = if arg.starts_with("-I") || arg.starts_with("-L") { &mut front } else { &mut back };
            list.push(arg.clone());
        }
        let mut result: Vec<String> = Vec::new();
        for arg in front {
            if !(last_one_counts(&arg) && result.contains(&arg)) {
                result.push(arg);
            }
        }
        let replaced: Vec<&String> = result.iter().chain(&back).filter(|arg| last_one_counts(arg)).collect();
        let kept: Vec<String> = self.0.iter().filter(|arg| !replaced.contains(arg)).cloned().collect();
        let back: Vec<String> = back
            .iter()
            .enumerate()
            .filter(|(index, arg)| !(last_one_counts(arg) && back[index + 1..].contains(arg)))
            .map(|(_, arg)| arg.clone())
            .collect();
        result.extend(kept);
        result.extend(back);
        self.0 = result;
    }
}

const LAST_COUNTS: &[&str] = &["-I", "-isystem", "-L", "-D", "-U"];
const FIRST_COUNTS: &[&str] = &["-l", "-Wl,-l", "-Wl,-rpath,", "-Wl,-rpath-link,"];

/// A bare prefix says something about the argument behind it, so it never counts as a repetition.
fn is_bare_prefix(arg: &str) -> bool {
    LAST_COUNTS.contains(&arg) || FIRST_COUNTS.contains(&arg)
}

fn last_one_counts(arg: &str) -> bool {
    !is_bare_prefix(arg) && LAST_COUNTS.iter().any(|prefix| arg.starts_with(prefix))
}

fn first_one_counts(arg: &str) -> bool {
    !is_bare_prefix(arg)
        && !last_one_counts(arg)
        && (FIRST_COUNTS.iter().any(|prefix| arg.starts_with(prefix))
            || [".lib", ".dll", ".so", ".dylib", ".a"].iter().any(|suffix| arg.ends_with(suffix))
            || matches!(arg, "-c" | "-S" | "-E" | "-pipe" | "-pthread" | "-Wl,--export-dynamic")
            || is_versioned_shared_library(arg))
}

/// Whether the argument is a path like `libfoo.so.1.2.3`.
fn is_versioned_shared_library(arg: &str) -> bool {
    let name = arg.rsplit(['/', '\\']).next().unwrap_or(arg);
    name.starts_with("lib")
        && name.rsplit_once(".so.").is_some_and(|(_, version)| {
            version.split('.').count() <= 3
                && version.split('.').all(|part| !part.is_empty() && part.bytes().all(|c| c.is_ascii_digit()))
        })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn joined(groups: &[&str]) -> String {
        let mut list = ArgumentList::default();
        for group in groups {
            list.add(&group.split_whitespace().map(str::to_string).collect::<Vec<_>>());
        }
        list.0.join(" ")
    }

    #[test]
    fn later_search_directories_go_in_front() {
        assert_eq!(joined(&["-Ia -Ib -Werror", "-Ic -Id"]), "-Ic -Id -Ia -Ib -Werror");
        assert_eq!(joined(&["-Ia -Ib", "-Ib"]), "-Ib -Ia");
        assert_eq!(joined(&["-Lx -lfoo", "-Ly -lbar"]), "-Ly -Lx -lfoo -lbar");
    }

    #[test]
    fn repeated_arguments_keep_the_one_that_counts() {
        assert_eq!(joined(&["-DA=1 -UB", "-DB -DA=1"]), "-UB -DB -DA=1");
        assert_eq!(joined(&["-lm -Wall", "-lm -Wall"]), "-lm -Wall -Wall");
        assert_eq!(joined(&["/x/libz.so.1.2 -c", "/x/libz.so.1.2 -c"]), "/x/libz.so.1.2 -c");
        assert_eq!(joined(&["-D A -D B"]), "-D A -D B");
    }

    #[test]
    fn linker_arguments_leave_cflags() {
        let args = ["-O2", "-L/x", "-L", "/y", "-Wl,-z,now", "-framework", "Foo", "-DX"].map(str::to_string);
        assert_eq!(without_linker_args(&args), ["-O2", "-DX"]);
    }
}
