use std::fs::File;
use std::path::Path;
use std::process::{Command, Stdio};

use crate::mtest::plan::{EnvChanges, changed};
use crate::objects::EnvOp;

/// The `meson --internal` helpers generated build edges run, so that an
/// edge needing capture, feed, an environment, a copy or a fresh archive
/// stays a plain argument list instead of shell syntax.
pub fn run(args: &[String]) -> i32 {
    let result = match args.split_first() {
        Some((name, rest)) if name == cli_command_exe!() => exe(rest),
        Some((name, rest)) if name == cli_command_copy!() => copy(rest),
        Some((name, rest)) if name == cli_command_static_link!() => static_link(rest),
        Some((name, rest)) if name == cli_command_symbolextractor!() => crate::symbol_extractor::run(rest),
        Some((name, rest)) if name == cli_command_vcstagger!() => vcstagger(rest),
        Some((name, rest)) if name == cli_command_gettext!() => gettext(rest),
        Some((name, _)) => Err(format!("unknown internal command '{name}'")),
        None => Err("meson --internal requires a command".to_string()),
    };
    match result {
        Ok(code) => code,
        Err(message) => {
            eprintln!("meson --internal: {message}");
            1
        }
    }
}

#[derive(Debug, Default, PartialEq)]
pub struct ExeRequest {
    pub capture: Option<String>,
    pub feed: Option<String>,
    pub env: EnvChanges,
    pub argv: Vec<String>,
}

pub fn parse_exe(args: &[String]) -> Result<ExeRequest, String> {
    let mut request = ExeRequest::default();
    let mut index = 0;
    while index < args.len() {
        let flag = args[index].as_str();
        let nth = |n: usize| args.get(index + n).cloned().ok_or_else(|| format!("{flag} requires a value"));
        let value = || nth(1);
        match flag {
            "--" => {
                request.argv = args[index + 1..].to_vec();
                break;
            }
            cli_long_capture!() => request.capture = Some(value()?),
            cli_long_feed!() => request.feed = Some(value()?),
            cli_long_env!() => {
                let pair = value()?;
                let (key, val) = pair.split_once('=').ok_or_else(|| format!("--env needs KEY=VALUE, got '{pair}'"))?;
                request.env.push((key.to_string(), EnvOp::Set(val.to_string())));
            }
            cli_long_env_prepend!() => {
                request.env.push((nth(1)?, EnvOp::Prepend(nth(2)?, nth(3)?)));
                index += 2;
            }
            cli_long_env_append!() => {
                request.env.push((nth(1)?, EnvOp::Append(nth(2)?, nth(3)?)));
                index += 2;
            }
            cli_long_env_unset!() => request.env.push((value()?, EnvOp::Unset)),
            other => return Err(format!("unexpected argument '{other}' before --")),
        }
        index += 2;
    }
    if request.argv.is_empty() {
        return Err("exe requires a command after --".to_string());
    }
    Ok(request)
}

/// The arguments that make `exe` change its environment like this.
pub fn exe_env_args(changes: &EnvChanges) -> Vec<String> {
    let mut args = Vec::new();
    for (name, op) in changes {
        match op {
            EnvOp::Set(value) => args.extend([cli_long_env!().to_string(), format!("{name}={value}")]),
            EnvOp::Prepend(value, separator) => {
                args.extend([cli_long_env_prepend!(), name, value, separator].map(str::to_string));
            }
            EnvOp::Append(value, separator) => {
                args.extend([cli_long_env_append!(), name, value, separator].map(str::to_string));
            }
            EnvOp::Unset => args.extend([cli_long_env_unset!(), name].map(str::to_string)),
        }
    }
    args
}

/// The generated sidecar is an alternative to the inline executor arguments,
/// never a recursive or mixed argument expansion.
fn exe_request(args: &[String]) -> Result<ExeRequest, String> {
    match args {
        [flag, path] if flag == cli_long_args_file!() => {
            let text = std::fs::read_to_string(path).map_err(|e| format!("cannot read {path}: {e}"))?;
            let value: deser_value::Value = deser_json::from_str(&text)
                .map_err(|e| format!("invalid argument file {path}: {e}"))?;
            let invalid = || format!("argument file {path} must contain an array of strings");
            let words = value.as_seq().ok_or_else(invalid)?.iter()
                .map(|item| item.as_str().map(str::to_owned).ok_or_else(invalid))
                .collect::<Result<Vec<_>, _>>()?;
            parse_exe(&words)
        }
        [flag, ..] if flag == cli_long_args_file!() => Err("--args-file requires exactly one file and no other arguments".to_string()),
        _ => parse_exe(args),
    }
}

fn exe(args: &[String]) -> Result<i32, String> {
    let request = exe_request(args)?;
    let mut command = Command::new(&request.argv[0]);
    command.args(&request.argv[1..]);
    if !request.env.is_empty() {
        command.env_clear().envs(changed(&std::env::vars_os().collect(), &request.env));
    }
    if let Some(feed) = &request.feed {
        command.stdin(File::open(feed).map_err(|e| format!("cannot open {feed}: {e}"))?);
    }
    if request.capture.is_some() {
        command.stdout(Stdio::piped());
    }
    let output = command.spawn().and_then(|child| child.wait_with_output()).map_err(|e| format!("cannot run {}: {e}", request.argv[0]))?;
    if let Some(capture) = &request.capture {
        let unchanged = std::fs::read(capture).is_ok_and(|existing| existing == output.stdout);
        if !unchanged {
            std::fs::write(capture, &output.stdout).map_err(|e| format!("cannot write {capture}: {e}"))?;
        }
    }
    Ok(output.status.code().unwrap_or(1))
}

fn copy(args: &[String]) -> Result<i32, String> {
    let [source, dest] = args else {
        return Err("copy requires SOURCE and DEST".to_string());
    };
    if let Some(parent) = Path::new(dest).parent().filter(|p| !p.as_os_str().is_empty()) {
        std::fs::create_dir_all(parent).map_err(|e| format!("cannot create {}: {e}", parent.display()))?;
    }
    std::fs::copy(source, dest).map_err(|e| format!("cannot copy {source} to {dest}: {e}"))?;
    Ok(0)
}

fn static_link(args: &[String]) -> Result<i32, String> {
    let (archive, argv) = match args {
        [archive, separator, argv @ ..] if separator == "--" && !argv.is_empty() => (archive, argv),
        _ => return Err("static-link requires ARCHIVE -- ARCHIVER ARGS...".to_string()),
    };
    match std::fs::remove_file(archive) {
        Ok(()) => {}
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
        Err(e) => return Err(format!("cannot remove {archive}: {e}")),
    }
    let status = Command::new(&argv[0]).args(&argv[1..]).status().map_err(|e| format!("cannot run {}: {e}", argv[0]))?;
    Ok(status.code().unwrap_or(1))
}

/// Meson's vcstagger: the tag is the first line of COMMAND's output in
/// SOURCE_DIR, or FALLBACK when there is no command or it fails.
fn vcstagger(args: &[String]) -> Result<i32, String> {
    let [input, output, fallback, source_dir, replace_string, selector, command @ ..] = args else {
        return Err("vcstagger requires INPUT OUTPUT FALLBACK SOURCE_DIR REPLACE_STRING SELECTOR [COMMAND...]".to_string());
    };
    if selector != "(.*)" {
        return Err(format!("vcstagger supports only the (.*) selector, got '{selector}'"));
    }
    let tag = command
        .split_first()
        .and_then(|(program, rest)| {
            Command::new(program)
                .args(rest)
                .current_dir(source_dir)
                .stdin(Stdio::null())
                .stderr(Stdio::null())
                .output()
                .ok()
        })
        .filter(|run| run.status.success())
        .and_then(|run| String::from_utf8(run.stdout).ok())
        .map(|stdout| stdout.split('\n').next().unwrap_or_default().trim_end_matches('\r').to_string())
        .unwrap_or_else(|| fallback.clone());
    let template = std::fs::read_to_string(input).map_err(|e| format!("cannot read {input}: {e}"))?;
    let content = template.replace(replace_string.as_str(), &tag);
    if std::fs::read_to_string(output).ok().as_deref() != Some(content.as_str()) {
        std::fs::write(output, &content).map_err(|e| format!("cannot write {output}: {e}"))?;
    }
    Ok(0)
}

pub(crate) fn validate_gettext_name(name: &str) -> Result<(), String> {
    if name.is_empty() || name == "." || name == ".." || name.contains('/') || name.contains('\\') {
        return Err(format!("i18n.gettext: unsupported locale or domain name {name:?}"));
    }
    Ok(())
}

pub(crate) fn gettext_languages(source: &Path) -> Result<Vec<String>, String> {
    let file = source.join("LINGUAS");
    match std::fs::read_to_string(&file) {
        Ok(text) => Ok(text.lines().map(str::trim)
            .filter(|line| !line.is_empty() && !line.starts_with('#'))
            .flat_map(str::split_whitespace).map(str::to_string).collect()),
        Err(error) if matches!(error.kind(), std::io::ErrorKind::NotFound | std::io::ErrorKind::PermissionDenied) => {
            eprintln!("Could not find file LINGUAS in {}", source.display());
            Ok(Vec::new())
        }
        Err(error) => Err(format!("i18n.gettext: cannot read {}: {error}", file.display())),
    }
}

/// Translator targets write in the source directory, but compiled messages
/// are ordinary build outputs. A failed merge must not overwrite a .po file.
fn gettext(args: &[String]) -> Result<i32, String> {
    let [mode, domain, source, project, xgettext, msgmerge, msginit, data_dirs, count, tail @ ..] = args else {
        return Err("gettext requires MODE DOMAIN SOURCE_DIR PROJECT_ROOT XGETTEXT MSGMERGE MSGINIT DATA_DIRS LANGUAGE_COUNT [LANGUAGE...] -- [ARG...]".to_string());
    };
    if mode != "pot" && mode != "update-po" {
        return Err(format!("gettext: unknown mode {mode:?}"));
    }
    validate_gettext_name(domain)?;
    let count: usize = count.parse().map_err(|_| "gettext: invalid language count")?;
    let (explicit, rest) = tail.split_at_checked(count).ok_or("gettext: missing languages")?;
    let [separator, extra @ ..] = rest else { return Err("gettext: missing --".to_string()); };
    if separator != "--" { return Err("gettext: missing --".to_string()); }
    let source = Path::new(source);
    let languages = if mode == "update-po" {
        if explicit.is_empty() { gettext_languages(source)? } else { explicit.to_vec() }
    } else {
        Vec::new()
    };
    for lang in &languages { validate_gettext_name(lang)?; }
    let files = ["POTFILES.in", "POTFILES"].into_iter().map(|name| source.join(name))
        .find(|file| file.is_file()).ok_or_else(|| format!("gettext: no POTFILES.in or POTFILES in {}", source.display()))?;
    let pot = source.join(format!("{domain}.pot"));
    let mut command = Command::new(xgettext);
    command.arg(format!("--package-name={domain}"))
        .arg("-p").arg(source).arg("-f").arg(files).arg("-D").arg(project)
        .arg("-k_").arg("-o").arg(&pot).args(extra);
    if !data_dirs.is_empty() { command.env("GETTEXTDATADIRS", data_dirs); }
    let status = command.status().map_err(|e| format!("cannot run {xgettext}: {e}"))?;
    if !status.success() || mode == "pot" { return Ok(status.code().unwrap_or(1)); }
    for lang in languages {
        let po = source.join(format!("{lang}.po"));
        if po.exists() {
            let output = Command::new(msgmerge).arg("-q").arg(&po).arg(&pot)
                .stderr(Stdio::inherit()).output().map_err(|e| format!("cannot run {msgmerge}: {e}"))?;
            if !output.status.success() { return Ok(output.status.code().unwrap_or(1)); }
            std::fs::write(&po, output.stdout).map_err(|e| format!("cannot write {}: {e}", po.display()))?;
        } else {
            let status = Command::new(msginit).arg("--input").arg(&pot).arg("--output-file").arg(&po)
                .arg("--locale").arg(lang).arg("--no-translator").status()
                .map_err(|e| format!("cannot run {msginit}: {e}"))?;
            if !status.success() { return Ok(status.code().unwrap_or(1)); }
        }
    }
    Ok(0)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn words(items: &[&str]) -> Vec<String> {
        items.iter().map(|s| s.to_string()).collect()
    }

    #[test]
    fn exe_reads_capture_feed_and_environment_before_the_command() {
        let request = parse_exe(&words(&["--capture", "out.h", "--feed", "in.txt", "--env", "A=1=2", "--", "gen", "-x"])).unwrap();
        assert_eq!(
            request,
            ExeRequest {
                capture: Some("out.h".into()),
                feed: Some("in.txt".into()),
                env: vec![("A".into(), EnvOp::Set("1=2".into()))],
                argv: words(&["gen", "-x"]),
            }
        );
        assert!(parse_exe(&words(&["--capture", "out.h"])).is_err());
        assert!(parse_exe(&words(&["--env", "NOEQUALS", "--", "gen"])).is_err());
    }

    #[test]
    fn exe_reads_back_every_environment_change() {
        let changes: EnvChanges = vec![
            ("A".into(), EnvOp::Set("1=2".into())),
            ("PATH".into(), EnvOp::Prepend("/x y".into(), ":".into())),
            ("PATH".into(), EnvOp::Append("--".into(), ";".into())),
            ("GONE".into(), EnvOp::Unset),
        ];
        let mut args = exe_env_args(&changes);
        args.extend(words(&["--", "gen"]));
        assert_eq!(parse_exe(&args).unwrap().env, changes);
    }

    #[test]
    fn exe_argument_file_is_strict_and_preserves_inline_argument_semantics() {
        let dir = std::env::temp_dir().join(format!("gluon-exe-args-{}", std::process::id()));
        std::fs::create_dir(&dir).unwrap();
        let file = dir.join("arguments with spaces.json");
        let name = file.to_str().unwrap();
        let input = dir.join("feed");
        let output = dir.join("captured");
        std::fs::write(&input, b"feed\n\0bytes\n").unwrap();
        let inline = words(&["--capture", output.to_str().unwrap(), "--feed", input.to_str().unwrap(),
            "--env", "TEST=line\nnext", "--env-append", "TEST", "end", ":",
            "--", "/bin/cat"]);
        std::fs::write(&file, deser_json::to_string(&deser_value::Value::from(inline.clone())).unwrap()).unwrap();
        let file_args = words(&["--args-file", name]);
        assert_eq!(exe_request(&file_args).unwrap(), parse_exe(&inline).unwrap());
        assert_eq!(exe(&file_args).unwrap(), 0);
        assert_eq!(std::fs::read(&output).unwrap(), b"feed\n\0bytes\n");
        let sentinel = dir.join("must-not-exist");
        for text in ["{", "null", "{\"args\":[]}", "[]", "[\"--\"]", "[\"--\", 7]", "[\"--args-file\", \"other\"]"] {
            std::fs::write(&file, text).unwrap();
            assert!(exe(&file_args).is_err(), "{text}");
        }
        let command = words(&["--", "/bin/sh", "-c", "exit 37"]);
        std::fs::write(&file, deser_json::to_string(&deser_value::Value::from(command)).unwrap()).unwrap();
        assert_eq!(exe(&file_args).unwrap(), 37);
        let command = words(&["--", "/bin/sh", "-c", "touch \"$1\"", "sh", sentinel.to_str().unwrap()]);
        std::fs::write(&file, deser_json::to_string(&deser_value::Value::from(command)).unwrap()).unwrap();
        for args in [words(&["--args-file"]), words(&["--args-file", name, "--"]), words(&["--args-file", name, "--help"]),
            words(&["--capture", output.to_str().unwrap(), "--args-file", name])] {
            assert!(exe(&args).is_err(), "{args:?}");
        }
        assert!(!sentinel.exists());
        std::fs::remove_file(&file).unwrap();
        assert!(exe(&file_args).is_err());
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn helpers_copy_capture_and_replace_an_archive() {
        let dir = std::env::temp_dir().join(format!("gluon-internal-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = |name: &str| dir.join(name).to_string_lossy().into_owned();
        std::fs::write(path("in.txt"), "fed\n").unwrap();

        assert_eq!(run(&words(&["copy", &path("in.txt"), &path("sub/copied.txt")])), 0);
        assert_eq!(std::fs::read_to_string(path("sub/copied.txt")).unwrap(), "fed\n");

        assert_eq!(run(&words(&["exe", "--feed", &path("in.txt"), "--capture", &path("captured.txt"), "--", "/bin/cat"])), 0);
        assert_eq!(std::fs::read_to_string(path("captured.txt")).unwrap(), "fed\n");

        std::fs::write(path("lib.a"), "stale").unwrap();
        assert_eq!(run(&words(&["static-link", &path("lib.a"), "--", "true"])), 0);
        assert!(!Path::new(&path("lib.a")).exists());

        std::fs::write(path("version.h.in"), "#define VERSION \"@VCS_TAG@\"\n").unwrap();
        let tag = |command: &[&str]| {
            let mut args = words(&["vcstagger", &path("version.h.in"), &path("version.h"), "1.2.3", &path(""), "@VCS_TAG@", "(.*)"]);
            args.extend(words(command));
            assert_eq!(run(&args), 0);
            std::fs::read_to_string(path("version.h")).unwrap()
        };
        assert_eq!(tag(&["/bin/sh", "-c", "printf 'v1-2-gabc\\r\\nsecond\\n'"]), "#define VERSION \"v1-2-gabc\"\n");
        assert_eq!(tag(&["/bin/sh", "-c", "echo partial; exit 1"]), "#define VERSION \"1.2.3\"\n");
        assert_eq!(tag(&[]), "#define VERSION \"1.2.3\"\n");
        assert_eq!(run(&words(&["vcstagger", &path("version.h.in"), &path("version.h"), "1", ".", "@VCS_TAG@", "Revision: (.*)"])), 1);

        std::fs::remove_dir_all(&dir).unwrap();
    }
}
