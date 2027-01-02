//! The command line of `meson test`.

/// Options of the reference that this command refuses by name.
const UNSUPPORTED: [&str; 4] = ["--gdb", "--gdb-path", "-i", "--interactive"];

#[derive(Debug, Clone, PartialEq)]
pub struct TestOptions {
    pub build_dir: String,
    /// `name`, `subproject:name` or `subproject:`, where a name may be a glob.
    pub tests: Vec<String>,
    pub suites: Vec<String>,
    pub exclude_suites: Vec<String>,
    pub exclude: Vec<String>,
    /// Which part, counting from 1, of how many.
    pub slice: Option<(usize, usize)>,
    pub setup: Option<String>,
    pub wrapper: Vec<String>,
    pub test_args: Vec<String>,
    pub timeout_multiplier: Option<f64>,
    pub num_processes: Option<usize>,
    pub repeat: usize,
    pub maxfail: usize,
    pub benchmark: bool,
    pub list: bool,
    pub no_rebuild: bool,
    pub verbose: bool,
    pub quiet: bool,
    pub print_errorlogs: bool,
    pub max_lines: usize,
    pub split_output: bool,
    pub logbase: String,
}

impl Default for TestOptions {
    fn default() -> Self {
        Self {
            build_dir: ".".to_string(),
            tests: Vec::new(),
            suites: Vec::new(),
            exclude_suites: Vec::new(),
            exclude: Vec::new(),
            slice: None,
            setup: None,
            wrapper: Vec::new(),
            test_args: Vec::new(),
            timeout_multiplier: None,
            num_processes: None,
            repeat: 1,
            maxfail: 0,
            benchmark: false,
            list: false,
            no_rebuild: false,
            verbose: false,
            quiet: false,
            print_errorlogs: false,
            max_lines: 100,
            split_output: true,
            logbase: "testlog".to_string(),
        }
    }
}

impl TestOptions {
    /// `None` asks for the help text.
    pub fn parse(args: &[String]) -> Result<Option<Self>, String> {
        let mut options = Self::default();
        let mut args = args.iter();
        while let Some(arg) = args.next() {
            if arg == "--" {
                options.tests.extend(args.cloned());
                break;
            }
            if !arg.starts_with('-') || arg == "-" {
                options.tests.push(arg.clone());
                continue;
            }
            let (flag, attached) = split_flag(arg);
            if UNSUPPORTED.contains(&flag) {
                return Err(format!("argument {flag}: not supported by this implementation of meson test"));
            }
            let switch = match flag {
                cli_short_h!() | cli_long_help!() => return Ok(None),
                cli_short_v!() | cli_long_verbose!() => Some(&mut options.verbose),
                cli_short_q!() | cli_long_quiet!() => Some(&mut options.quiet),
                cli_long_list!() => Some(&mut options.list),
                cli_long_benchmark!() => Some(&mut options.benchmark),
                cli_long_no_rebuild!() => Some(&mut options.no_rebuild),
                cli_long_print_errorlogs!() => Some(&mut options.print_errorlogs),
                _ => None,
            };
            if switch.is_some() || flag == cli_long_no_stdsplit!() {
                if let Some(value) = attached {
                    return Err(format!("argument {flag}: ignored explicit argument '{value}'"));
                }
                match switch {
                    Some(switch) => *switch = true,
                    None => options.split_output = false,
                }
                continue;
            }
            let mut value = || {
                attached
                    .map(str::to_string)
                    .or_else(|| args.next().cloned())
                    .ok_or_else(|| format!("argument {flag}: expected one argument"))
            };
            match flag {
                cli_short_C!() => options.build_dir = value()?,
                cli_long_suite!() => options.suites.push(value()?),
                cli_long_no_suite!() => options.exclude_suites.push(value()?),
                cli_long_exclude!() => options.exclude.push(value()?),
                cli_long_slice!() => options.slice = Some(slice(&value()?)?),
                cli_long_setup!() => options.setup = Some(value()?),
                cli_long_wrapper!() => options.wrapper = split_words(&value()?)?,
                cli_long_test_args!() => options.test_args = split_words(&value()?)?,
                cli_short_t!() | cli_long_timeout_multiplier!() => {
                    options.timeout_multiplier = Some(number(flag, &value()?)?);
                }
                cli_short_j!() | cli_long_num_processes!() => {
                    let count = number(flag, &value()?)?;
                    if count == 0 {
                        return Err(format!("argument {flag}: must be at least 1"));
                    }
                    options.num_processes = Some(count);
                }
                cli_long_repeat!() => options.repeat = number(flag, &value()?)?,
                cli_short_k!() | cli_long_maxfail!() => options.maxfail = number(flag, &value()?)?,
                cli_long_max_lines!() => options.max_lines = number(flag, &value()?)?,
                cli_long_logbase!() => options.logbase = value()?,
                _ => return Err(format!("unrecognized arguments: {arg}")),
            }
        }
        Ok(Some(options))
    }
}

/// Splits `--flag=value` and `-fvalue`.
pub(crate) fn split_flag(arg: &str) -> (&str, Option<&str>) {
    if arg.starts_with("--") {
        return arg.split_once('=').map_or((arg, None), |(flag, value)| (flag, Some(value)));
    }
    let end = arg.char_indices().nth(2).map_or(arg.len(), |(end, _)| end);
    let (flag, value) = arg.split_at(end);
    (flag, (!value.is_empty()).then_some(value))
}

fn number<T: std::str::FromStr>(flag: &str, value: &str) -> Result<T, String> {
    value.parse().map_err(|_| format!("argument {flag}: invalid value: '{value}'"))
}

fn slice(value: &str) -> Result<(usize, usize), String> {
    let error = |reason: &str| format!("argument --slice: {reason}");
    let (part, parts) =
        value.split_once('/').ok_or_else(|| error("value does not conform to format 'SLICE/NUM_SLICES'"))?;
    let positive = |name: &str, text: &str| match text.parse() {
        Ok(number) if number > 0 => Ok(number),
        _ => Err(error(&format!("{name} is not a positive integer"))),
    };
    let parts = positive("NUM_SLICES", parts)?;
    let part = positive("SLICE", part)?;
    if part > parts {
        return Err(error("SLICE exceeds NUM_SLICES"));
    }
    Ok((part, parts))
}

/// Splits a command line into words as a POSIX shell does, without expansions.
fn split_words(text: &str) -> Result<Vec<String>, String> {
    let mut words = Vec::new();
    let mut word: Option<String> = None;
    let mut chars = text.chars();
    let unfinished = || format!("unbalanced quoting in '{text}'");
    while let Some(c) = chars.next() {
        match c {
            _ if c.is_ascii_whitespace() => words.extend(word.take()),
            '\'' => {
                let word = word.get_or_insert_default();
                loop {
                    match chars.next().ok_or_else(unfinished)? {
                        '\'' => break,
                        c => word.push(c),
                    }
                }
            }
            '"' => {
                let word = word.get_or_insert_default();
                loop {
                    match chars.next().ok_or_else(unfinished)? {
                        '"' => break,
                        '\\' => match chars.next().ok_or_else(unfinished)? {
                            c @ ('"' | '\\') => word.push(c),
                            c => word.extend(['\\', c]),
                        },
                        c => word.push(c),
                    }
                }
            }
            '\\' => word.get_or_insert_default().push(chars.next().ok_or_else(unfinished)?),
            c => word.get_or_insert_default().push(c),
        }
    }
    words.extend(word);
    Ok(words)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn parse(args: &[&str]) -> Result<Option<TestOptions>, String> {
        TestOptions::parse(&args.iter().map(|arg| arg.to_string()).collect::<Vec<_>>())
    }

    #[test]
    fn values_may_be_attached_or_separate() {
        let options = TestOptions {
            build_dir: "b".into(),
            suites: vec!["x".into(), "y".into()],
            num_processes: Some(4),
            timeout_multiplier: Some(0.5),
            tests: vec!["one".into(), "-v".into()],
            test_args: vec!["a b".into(), "c".into()],
            slice: Some((2, 3)),
            split_output: false,
            ..TestOptions::default()
        };
        let rest = ["--no-stdsplit", "--test-args='a b' c", "--slice", "2/3", "one", "--", "-v"];
        let short = [&["-C", "b", "--suite", "x", "--suite=y", "-j4", "-t", "0.5"][..], &rest].concat();
        let long = [&["-Cb", "--suite=x", "--suite", "y", "--num-processes=4", "--timeout-multiplier", "0.5"][..], &rest].concat();
        assert_eq!(parse(&short), Ok(Some(options.clone())));
        assert_eq!(parse(&long), Ok(Some(options)));
        assert_eq!(parse(&["t", "--help"]), Ok(None));
    }

    #[test]
    fn options_that_do_nothing_here_are_refused_by_name() {
        for args in [&["--gdb"][..], &["--gdb-path=/bin/gdb"], &["-i"], &["--interactive"], &["--bogus"], &["-x"]] {
            let error = parse(args).unwrap_err();
            assert!(error.contains(args[0].split('=').next().unwrap()), "{error}");
        }
        for args in [
            &["--suite"][..],
            &["--list=yes"],
            &["-j", "0"],
            &["-j", "many"],
            &["--repeat", "-1"],
            &["--slice", "3/2"],
            &["--slice", "1"],
            &["--wrapper", "'open"],
        ] {
            assert!(parse(args).is_err(), "{args:?}");
        }
    }

    #[test]
    fn words_split_like_a_shell() {
        assert_eq!(split_words(r#" a  'b "c' "d\"e\f" g\ h '' "#).unwrap(), ["a", "b \"c", "d\"e\\f", "g h", ""]);
    }
}
