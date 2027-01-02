//! Meson's symbolextractor: writes the exported symbols of a shared library to a file, and leaves
//! the file alone when they are the same as before. The links of programs and libraries that use
//! the library depend on that file, so they run again only when its interface changes.

use std::path::Path;
use std::process::{Command, Stdio};

const RELINKING: &str = "Relinking will always happen on source changes.";

/// A tool of the binary utilities. `NM`, for example, replaces `nm`.
struct Tool {
    argv: Vec<String>,
}

impl Tool {
    fn named(name: &str) -> Self {
        let argv = std::env::var(name.to_uppercase()).ok().map(|value| crate::options::split_shell_args(&value));
        Self { argv: argv.filter(|argv| !argv.is_empty()).unwrap_or_else(|| vec![name.to_string()]) }
    }

    fn output(&self, args: &[&str]) -> Result<String, String> {
        let run = Command::new(&self.argv[0]).args(&self.argv[1..]).args(args).stdin(Stdio::null()).output()
            .map_err(|error| match error.kind() {
                std::io::ErrorKind::NotFound => format!("{:?} not found", self.argv),
                _ => format!("{:?} not usable", self.argv),
            })?;
        if !run.status.success() {
            return Err(format!("{:?} does not work.\n{}", self.argv, String::from_utf8_lossy(&run.stderr)));
        }
        Ok(String::from_utf8_lossy(&run.stdout).into_owned())
    }
}

/// The soname, and each symbol with its type. Data symbols have their size too, because a copy
/// relocation in a program holds the size that the symbol had when the program was linked.
fn elf_interface(dynamic_section: &str, symbols: &str) -> String {
    let mut lines: Vec<String> = dynamic_section.lines().filter(|line| line.contains("SONAME")).map(str::to_string).collect();
    for line in symbols.lines() {
        let fields: Vec<&str> = line.split_whitespace().collect();
        let mut kept = fields.iter().take(2).copied().collect::<Vec<_>>();
        if let [_, kind, _, size, ..] = fields[..] {
            if matches!(kind.to_ascii_uppercase().as_str(), "B" | "G" | "D") {
                kept.push(size);
            }
        }
        if !kept.is_empty() {
            lines.push(kept.join(" "));
        }
    }
    lines.join("\n") + "\n"
}

/// The install name and the compatibility version, and each symbol with its type.
fn mach_o_interface(load_commands: &str, symbols: &str) -> Option<String> {
    let commands: Vec<&str> = load_commands.lines().collect();
    let id = commands.iter().position(|line| line.contains("LC_ID_DYLIB"))?;
    let mut lines = vec![commands.get(id + 2)?.to_string(), commands.get(id + 5)?.to_string()];
    lines.extend(symbols.lines().map(|line| line.split_whitespace().take(2).collect::<Vec<_>>().join(" ")));
    Some(lines.join("\n") + "\n")
}

fn interface(library: &str) -> Result<String, String> {
    if cfg!(target_os = "macos") {
        let commands = Tool::named("otool").output(&["-l", library])?;
        let symbols = Tool::named("nm").output(&["-g", "-U", "-P", library])?;
        // A module that is loaded by path has no name of its own.
        return Ok(mach_o_interface(&commands, &symbols).unwrap_or_default());
    }
    let dynamic_section = Tool::named("readelf").output(&["-d", library])?;
    let symbols = Tool::named("nm").output(&["--dynamic", "--extern-only", "--defined-only", "--format=posix", library])?;
    // Without symbols there is nothing to compare, as in Meson.
    Ok(if symbols.is_empty() { symbols } else { elf_interface(&dynamic_section, &symbols) })
}

/// `symbolextractor BUILD_DIR LIBRARY OUTPUT`. An interface that can't be read writes an empty
/// file each time, so that everything that uses the library is linked again.
pub fn run(args: &[String]) -> Result<i32, String> {
    let [build_dir, library, output] = args else {
        return Err("symbolextractor requires BUILD_DIR LIBRARY OUTPUT".to_string());
    };
    let text = interface(library).unwrap_or_else(|message| {
        let warned = Path::new(build_dir).join("meson-private/symbolextractor_tool_warning_printed");
        if !warned.exists() {
            eprintln!("WARNING: {message}. {RELINKING}");
            // One warning for the build is enough, and a failure to note it only repeats it.
            let _ = std::fs::write(warned, "");
        }
        String::new()
    });
    if text.is_empty() || std::fs::read_to_string(output).ok().as_deref() != Some(text.as_str()) {
        std::fs::write(output, text).map_err(|error| format!("cannot write {output}: {error}"))?;
    }
    Ok(0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn elf_interface_keeps_sizes_of_data_only() {
        let dynamic = " 0x1 (NEEDED) Shared library: [libc.so.6]\n 0xe (SONAME) Library soname: [liba.so.1]\n";
        let interface = |symbols| elf_interface(dynamic, symbols);
        let text = interface("call T 1109 b\ntable D 4010 8\nzero B 4020 4\nweak W 1120\n");
        assert_eq!(text, " 0xe (SONAME) Library soname: [liba.so.1]\ncall T\ntable D 8\nzero B 4\nweak W\n");
        assert_eq!(text, interface("call T 2222 ff\ntable D 5010 8\nzero B 5020 4\nweak W 2120\n"));
        assert_ne!(text, interface("call T 1109 b\ntable D 4010 10\nzero B 4020 4\nweak W 1120\n"));
    }

    #[test]
    fn mach_o_interface_keeps_the_name_and_the_compatibility_version() {
        let commands = "Load command 3\n          cmd LC_ID_DYLIB\n      cmdsize 48\n         name @rpath/liba.dylib (offset 24)\n   time stamp 1\n      current version 2.0.0\ncompatibility version 1.0.0\n";
        assert_eq!(
            mach_o_interface(commands, "_call T 3f00 0\n").as_deref(),
            Some("         name @rpath/liba.dylib (offset 24)\ncompatibility version 1.0.0\n_call T\n"),
        );
        assert_eq!(mach_o_interface("Load command 1\n", "_call T 3f00 0\n"), None);
    }
}
