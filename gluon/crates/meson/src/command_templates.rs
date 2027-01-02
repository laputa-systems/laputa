//! The `@INPUT@`-style templates of commands and output names, filled in as Meson does.

use std::path::Path;

/// The value of `@name@`, or None for a name that isn't a template here. `@INPUT@` and `@OUTPUT@`
/// stand for all files only as a whole argument, which the caller handles.
fn value(name: &str, inputs: &[String], outputs: &[String]) -> Option<String> {
    let numbered = |prefix: &str| name.strip_prefix(prefix)?.parse::<usize>().ok();
    match name {
        "INPUT" => return inputs.first().cloned(),
        "OUTPUT" => return outputs.first().cloned(),
        "PLAINNAME" if inputs.len() == 1 => return Some(file_name(&inputs[0])),
        "BASENAME" if inputs.len() == 1 => return Some(file_stem(&inputs[0])),
        "OUTDIR" => {
            let directory = Path::new(outputs.first()?).parent()?.to_string_lossy().into_owned();
            return Some(if directory.is_empty() { ".".to_string() } else { directory });
        }
        _ => {}
    }
    if let Some(index) = numbered("INPUT") {
        inputs.get(index).cloned()
    } else if let Some(index) = numbered("OUTPUT") {
        outputs.get(index).cloned()
    } else if let Some(index) = numbered("PLAINNAME") {
        inputs.get(index).map(|input| file_name(input))
    } else if let Some(index) = numbered("BASENAME") {
        inputs.get(index).map(|input| file_stem(input))
    } else {
        None
    }
}

pub fn file_name(path: &str) -> String {
    Path::new(path).file_name().map_or_else(|| path.to_string(), |name| name.to_string_lossy().into_owned())
}

pub fn file_stem(path: &str) -> String {
    let name = file_name(path);
    Path::new(&name).file_stem().map_or_else(|| name.clone(), |stem| stem.to_string_lossy().into_owned())
}

/// Calls `replace` with each `NAME` of an `@NAME@` in `text`, and puts what it returns there.
fn replace_templates(text: &str, mut replace: impl FnMut(&str) -> Option<String>) -> String {
    let mut result = String::with_capacity(text.len());
    let mut rest = text;
    while let Some(start) = rest.find('@') {
        result.push_str(&rest[..start]);
        rest = &rest[start + 1..];
        let length = rest.bytes().take_while(|byte| byte.is_ascii_uppercase() || byte.is_ascii_digit() || *byte == b'_').count();
        match rest[length..].starts_with('@').then(|| replace(&rest[..length])).flatten() {
            Some(text) => {
                result.push_str(&text);
                rest = &rest[length + 1..];
            }
            None => result.push('@'),
        }
    }
    result + rest
}

fn is_numbered(name: &str, prefix: &str) -> bool {
    name.strip_prefix(prefix).is_some_and(|digits| digits.bytes().all(|byte| byte.is_ascii_digit()))
}

fn check(argument: &str, inputs: &[String], outputs: &[String]) -> Result<(), String> {
    let mut found = Ok(());
    replace_templates(argument, |name| {
        let of_input = is_numbered(name, "INPUT") || matches!(name, "PLAINNAME" | "BASENAME");
        let of_output = is_numbered(name, "OUTPUT") || name == "OUTDIR";
        let problem = if of_input && inputs.is_empty() {
            Some(", since no input files were specified".to_string())
        } else if matches!(name, "PLAINNAME" | "BASENAME") && inputs.len() > 1 {
            Some(" when there is more than one input file".to_string())
        } else if of_input && value(name, inputs, outputs).is_none() {
            Some(format!(" since there are only {} inputs", inputs.len()))
        } else if of_output && outputs.is_empty() {
            Some(" since there are no outputs".to_string())
        } else if of_output && value(name, inputs, outputs).is_none() {
            Some(format!(" since there are only {} outputs", outputs.len()))
        } else {
            None
        };
        if let (Some(problem), Ok(())) = (problem, &found) {
            found = Err(format!("Command cannot have '@{name}@'{problem}"));
        }
        None
    });
    for (whole, files, kind) in [("@INPUT@", inputs, "input"), ("@OUTPUT@", outputs, "output")] {
        if found.is_ok() && files.len() > 1 && argument != whole && argument.contains(whole) {
            found = Err(format!("Command has '{whole}' as part of a string and more than one {kind} file"));
        }
    }
    found
}

/// Fills in the templates of `command`. An argument that is only `@INPUT@` or `@OUTPUT@` becomes
/// one argument for each file.
pub fn substitute(command: &[String], inputs: &[String], outputs: &[String]) -> Result<Vec<String>, String> {
    let mut result = Vec::with_capacity(command.len());
    for argument in command {
        check(argument, inputs, outputs)?;
        match argument.as_str() {
            "@INPUT@" => result.extend_from_slice(inputs),
            "@OUTPUT@" => result.extend_from_slice(outputs),
            _ => result.push(replace_templates(argument, |name| value(name, inputs, outputs))),
        }
    }
    Ok(result)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn words(values: &[&str]) -> Vec<String> {
        values.iter().map(|value| value.to_string()).collect()
    }

    #[test]
    fn files_and_their_names_are_filled_in() {
        let inputs = words(&["../dir/one.c.in", "two"]);
        let outputs = words(&["sub/a.h", "sub/b.h"]);
        let filled = |command: &[&str], inputs: &[String]| substitute(&words(command), inputs, &outputs).unwrap();
        assert_eq!(
            filled(&["@INPUT@", "--in=@INPUT1@", "@PLAINNAME0@", "@BASENAME0@.x", "@OUTPUT@", "@OUTPUT1@", "@OUTDIR@/c", "a@b", "@@OUTPUT0@", "@NAME@"], &inputs),
            words(&["../dir/one.c.in", "two", "--in=two", "one.c.in", "one.c.x", "sub/a.h", "sub/b.h", "sub/b.h", "sub/c", "a@b", "@sub/a.h", "@NAME@"]),
        );
        assert_eq!(filled(&["@PLAINNAME@", "x@BASENAME@", "-i@INPUT@"], &inputs[..1]), words(&["one.c.in", "xone.c", "-i../dir/one.c.in"]));
        assert_eq!(substitute(&words(&["@OUTDIR@"]), &[], &words(&["a"])).unwrap(), words(&["."]));
    }

    #[test]
    fn templates_without_a_file_are_refused() {
        let files = words(&["a", "b"]);
        for (argument, inputs, outputs, message) in [
            ("@BASENAME@", 0, 1, "Command cannot have '@BASENAME@', since no input files were specified"),
            ("@PLAINNAME@", 2, 1, "Command cannot have '@PLAINNAME@' when there is more than one input file"),
            ("@INPUT3@", 2, 1, "Command cannot have '@INPUT3@' since there are only 2 inputs"),
            ("@OUTPUT0@", 1, 0, "Command cannot have '@OUTPUT0@' since there are no outputs"),
            ("@OUTPUT1@", 1, 1, "Command cannot have '@OUTPUT1@' since there are only 1 outputs"),
            ("x@INPUT@", 2, 1, "Command has '@INPUT@' as part of a string and more than one input file"),
            ("x@OUTPUT@", 1, 2, "Command has '@OUTPUT@' as part of a string and more than one output file"),
        ] {
            assert_eq!(substitute(&words(&[argument]), &files[..inputs], &files[..outputs]).unwrap_err(), message);
        }
    }
}
