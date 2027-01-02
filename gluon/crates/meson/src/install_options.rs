//! The command line of `meson install`.

use crate::mtest::split_flag;

#[derive(Debug, Clone, Default, PartialEq)]
pub struct InstallOptions {
    pub build_dir: String,
    pub destdir: Option<String>,
    /// `*` stands for all of them.
    pub skip_subprojects: Vec<String>,
    /// Empty to install everything.
    pub tags: Vec<String>,
    pub strip: bool,
    pub no_rebuild: bool,
    pub only_changed: bool,
    pub dry_run: bool,
    pub quiet: bool,
}

impl InstallOptions {
    /// `None` asks for the help text.
    pub fn parse(args: &[String]) -> Result<Option<Self>, String> {
        let mut options = Self { build_dir: ".".to_string(), ..Self::default() };
        let mut args = args.iter().peekable();
        while let Some(arg) = args.next() {
            let (flag, attached) = split_flag(arg);
            let switch = match flag {
                cli_short_h!() | cli_long_help!() => return Ok(None),
                cli_long_strip!() => Some(&mut options.strip),
                cli_long_no_rebuild!() => Some(&mut options.no_rebuild),
                cli_long_only_changed!() => Some(&mut options.only_changed),
                cli_short_n!() | cli_long_dry_run!() => Some(&mut options.dry_run),
                cli_short_q!() | cli_long_quiet!() => Some(&mut options.quiet),
                _ => None,
            };
            if let Some(switch) = switch {
                if let Some(value) = attached {
                    return Err(format!("argument {flag}: ignored explicit argument '{value}'"));
                }
                *switch = true;
                continue;
            }
            if flag == cli_long_skip_subprojects!() {
                let names = attached.or_else(|| args.next_if(|next| !next.starts_with('-')).map(String::as_str));
                options.skip_subprojects = list(names.unwrap_or("*"));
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
                cli_long_destdir!() => options.destdir = Some(value()?),
                cli_long_tags!() => options.tags = list(&value()?),
                _ => return Err(format!("unrecognized arguments: {arg}")),
            }
        }
        Ok(Some(options))
    }

    pub fn selects(&self, subproject: &str, tag: Option<&str>) -> bool {
        let skipped = !subproject.is_empty()
            && self.skip_subprojects.iter().any(|name| name == "*" || name == subproject);
        !skipped && (self.tags.is_empty() || tag.is_some_and(|tag| self.tags.iter().any(|name| name == tag)))
    }
}

fn list(value: &str) -> Vec<String> {
    if value.is_empty() {
        return Vec::new();
    }
    value.split(',').map(|item| item.trim().to_string()).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn parse(line: &str) -> Result<InstallOptions, String> {
        let args: Vec<String> = line.split_whitespace().map(str::to_string).collect();
        InstallOptions::parse(&args).map(Option::unwrap)
    }

    #[test]
    fn a_name_after_skip_subprojects_is_not_the_build_directory() {
        assert_eq!(parse("--skip-subprojects").unwrap().skip_subprojects, ["*"]);
        let options = parse("--skip-subprojects -C out").unwrap();
        assert_eq!((options.skip_subprojects, options.build_dir), (vec!["*".to_string()], "out".to_string()));
        for line in ["--skip-subprojects a,b", "--skip-subprojects=a,b"] {
            let options = parse(line).unwrap();
            assert_eq!((options.skip_subprojects.len(), options.build_dir.as_str()), (2, "."));
        }
    }

    #[test]
    fn options_without_an_effect_are_refused() {
        for line in ["out", "--profile-self", "--gdb", "--strip=no", "-nq", "--destdir", "-C"] {
            assert!(parse(line).is_err(), "{line}");
        }
    }

    #[test]
    fn tags_and_subprojects_select_together() {
        let options = parse("--tags runtime,devel --skip-subprojects sub").unwrap();
        assert!(options.selects("", Some("devel")) && options.selects("other", Some("runtime")));
        assert!(!options.selects("sub", Some("devel")) && !options.selects("", Some("man")) && !options.selects("", None));
        assert!(parse("--tags=").unwrap().selects("sub", None));
    }
}
