//! The registered tests, as `meson setup` leaves them for `meson test`.

use std::collections::BTreeMap;
use std::ffi::OsString;
use std::path::Path;

use deser_json::{Indent, SerializerConfig};
use deser_value::{Value, value};

use crate::objects::EnvOp;

const PLAN_FILE: &str = "meson-private/test_plan.json";
const JSON_PRETTY: SerializerConfig = SerializerConfig::builder().pretty(Indent::Spaces(2)).build();

pub type Environment = BTreeMap<OsString, OsString>;

/// Changes to an environment in the order `meson.build` made them.
pub type EnvChanges = Vec<(String, EnvOp)>;

#[derive(Debug, Clone, Default, PartialEq)]
pub struct TestPlan {
    pub project: String,
    /// The `project:name` of the setup marked `is_default`.
    pub default_setup: Option<String>,
    pub setups: Vec<TestSetup>,
    pub tests: Vec<Test>,
    pub benchmarks: Vec<Test>,
}

/// An `add_test_setup()` call.
#[derive(Debug, Clone, PartialEq)]
pub struct TestSetup {
    /// `project:name`
    pub name: String,
    pub wrapper: Vec<String>,
    pub gdb: bool,
    pub timeout_multiplier: i64,
    pub exclude_suites: Vec<String>,
    pub env: EnvChanges,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Test {
    pub name: String,
    pub project: String,
    /// `project` or `project:suite`, never empty.
    pub suites: Vec<String>,
    pub command: Vec<String>,
    /// The program is a build output.
    pub built: bool,
    pub machine: Machine,
    /// The cross file's `exe_wrapper`, for programs of the host machine.
    pub exe_wrapper: Vec<String>,
    pub args: Vec<String>,
    /// Ninja targets that the test needs.
    pub depends: Vec<String>,
    pub env: EnvChanges,
    pub expected_fail: bool,
    pub expected_exitcode: Option<i64>,
    /// Seconds; zero or less disables the limit.
    pub timeout: i64,
    pub workdir: Option<String>,
    pub protocol: Protocol,
    pub parallel: bool,
    pub verbose: bool,
}

/// How a test program runs on this machine.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Machine {
    Native,
    /// Cross built, through `exe_wrapper`.
    Wrapped,
    /// Cross built, without a wrapper that could run it.
    Foreign,
}

impl Machine {
    fn name(self) -> &'static str {
        match self {
            Self::Native => "native",
            Self::Wrapped => "wrapped",
            Self::Foreign => "foreign",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Protocol {
    ExitCode,
    Tap,
    Gtest,
    Rust,
}

impl Protocol {
    pub fn from_name(name: &str) -> Option<Self> {
        match name {
            "exitcode" => Some(Self::ExitCode),
            "tap" => Some(Self::Tap),
            "gtest" => Some(Self::Gtest),
            "rust" => Some(Self::Rust),
            _ => None,
        }
    }

    pub fn name(self) -> &'static str {
        match self {
            Self::ExitCode => "exitcode",
            Self::Tap => "tap",
            Self::Gtest => "gtest",
            Self::Rust => "rust",
        }
    }

    /// The result comes from the output, not only from the exit status.
    pub fn parses_output(self) -> bool {
        matches!(self, Self::Tap | Self::Rust)
    }
}

/// `env` after `changes`.
pub fn changed(env: &Environment, changes: &EnvChanges) -> Environment {
    let mut env = env.clone();
    for (name, op) in changes {
        let name = OsString::from(name);
        let current = env.get(&name).cloned();
        let joined = |first: Option<OsString>, separator: &str, last: OsString| match first {
            Some(mut first) => {
                first.push(separator);
                first.push(last);
                first
            }
            None => last,
        };
        let value = match op {
            EnvOp::Set(value) => OsString::from(value),
            EnvOp::Append(value, separator) => joined(current, separator, value.into()),
            EnvOp::Prepend(value, separator) => match current {
                Some(current) => joined(Some(value.into()), separator, current),
                None => value.into(),
            },
            EnvOp::Unset => {
                env.remove(&name);
                continue;
            }
        };
        env.insert(name, value);
    }
    env
}

pub fn write(build_root: &str, plan: &TestPlan) -> Result<(), String> {
    let path = Path::new(build_root).join(PLAN_FILE);
    std::fs::write(&path, JSON_PRETTY.to_string(&plan.to_value()).unwrap())
        .map_err(|e| format!("Cannot write {}: {e}", path.display()))
}

pub fn read(build_root: &Path) -> Result<TestPlan, String> {
    let path = build_root.join(PLAN_FILE);
    let text = std::fs::read_to_string(&path).map_err(|e| match e.kind() {
        std::io::ErrorKind::NotFound => {
            format!("Directory '{}' does not seem to be a Meson build directory.", build_root.display())
        }
        _ => format!("Cannot read {}: {e}", path.display()),
    })?;
    let value: Value = deser_json::from_str(&text).map_err(|e| format!("Cannot parse {}: {e}", path.display()))?;
    TestPlan::from_value(&value).map_err(|e| format!("Invalid test plan {}: {e}", path.display()))
}

impl TestPlan {
    fn to_value(&self) -> Value {
        value!({
            "project": self.project.clone(),
            "default_setup": self.default_setup.clone(),
            "setups": self.setups.iter().map(TestSetup::to_value).collect::<Vec<_>>(),
            "tests": self.tests.iter().map(Test::to_value).collect::<Vec<_>>(),
            "benchmarks": self.benchmarks.iter().map(Test::to_value).collect::<Vec<_>>(),
        })
    }

    fn from_value(value: &Value) -> Result<Self, String> {
        Ok(Self {
            project: string(value, "project")?,
            default_setup: optional_string(value, "default_setup"),
            setups: list(value, "setups")?.iter().map(TestSetup::from_value).collect::<Result<_, _>>()?,
            tests: list(value, "tests")?.iter().map(Test::from_value).collect::<Result<_, _>>()?,
            benchmarks: list(value, "benchmarks")?.iter().map(Test::from_value).collect::<Result<_, _>>()?,
        })
    }
}

impl TestSetup {
    fn to_value(&self) -> Value {
        value!({
            "name": self.name.clone(),
            "wrapper": self.wrapper.clone(),
            "gdb": self.gdb,
            "timeout_multiplier": self.timeout_multiplier,
            "exclude_suites": self.exclude_suites.clone(),
            "env": env_to_value(&self.env),
        })
    }

    fn from_value(value: &Value) -> Result<Self, String> {
        Ok(Self {
            name: string(value, "name")?,
            wrapper: strings(value, "wrapper")?,
            gdb: boolean(value, "gdb")?,
            timeout_multiplier: integer(value, "timeout_multiplier")?,
            exclude_suites: strings(value, "exclude_suites")?,
            env: env_from_value(value)?,
        })
    }
}

impl Test {
    fn to_value(&self) -> Value {
        value!({
            "name": self.name.clone(),
            "project": self.project.clone(),
            "suites": self.suites.clone(),
            "command": self.command.clone(),
            "built": self.built,
            "machine": self.machine.name(),
            "exe_wrapper": self.exe_wrapper.clone(),
            "args": self.args.clone(),
            "depends": self.depends.clone(),
            "env": env_to_value(&self.env),
            "expected_fail": self.expected_fail,
            "expected_exitcode": self.expected_exitcode,
            "timeout": self.timeout,
            "workdir": self.workdir.clone(),
            "protocol": self.protocol.name(),
            "parallel": self.parallel,
            "verbose": self.verbose,
        })
    }

    fn from_value(value: &Value) -> Result<Self, String> {
        let protocol = string(value, "protocol")?;
        let command = strings(value, "command")?;
        if command.is_empty() {
            return Err("empty field 'command'".to_string());
        }
        let suites = strings(value, "suites")?;
        if suites.is_empty() {
            return Err("empty field 'suites'".to_string());
        }
        Ok(Self {
            name: string(value, "name")?,
            project: string(value, "project")?,
            suites,
            command,
            built: boolean(value, "built")?,
            machine: match string(value, "machine")?.as_str() {
                "native" => Machine::Native,
                "wrapped" => Machine::Wrapped,
                "foreign" => Machine::Foreign,
                other => return Err(format!("unknown machine '{other}'")),
            },
            exe_wrapper: strings(value, "exe_wrapper")?,
            args: strings(value, "args")?,
            depends: strings(value, "depends")?,
            env: env_from_value(value)?,
            expected_fail: boolean(value, "expected_fail")?,
            expected_exitcode: value.get("expected_exitcode").and_then(|v| v.as_i64()),
            timeout: integer(value, "timeout")?,
            workdir: optional_string(value, "workdir"),
            protocol: Protocol::from_name(&protocol).ok_or_else(|| format!("unknown protocol '{protocol}'"))?,
            parallel: boolean(value, "parallel")?,
            verbose: boolean(value, "verbose")?,
        })
    }
}

fn env_to_value(changes: &EnvChanges) -> Value {
    let words = |words: &[&str]| Value::from(words.iter().map(|word| word.to_string()).collect::<Vec<_>>());
    Value::from(
        changes
            .iter()
            .map(|(name, op)| match op {
                EnvOp::Set(value) => words(&["set", name, value]),
                EnvOp::Prepend(value, separator) => words(&["prepend", name, value, separator]),
                EnvOp::Append(value, separator) => words(&["append", name, value, separator]),
                EnvOp::Unset => words(&["unset", name]),
            })
            .collect::<Vec<_>>(),
    )
}

fn env_from_value(value: &Value) -> Result<EnvChanges, String> {
    list(value, "env")?
        .iter()
        .map(|change| {
            let words: Vec<&str> = change.as_seq().into_iter().flatten().filter_map(|v| v.as_str()).collect();
            match words[..] {
                ["set", name, value] => Ok((name.to_string(), EnvOp::Set(value.to_string()))),
                ["prepend", name, value, separator] => {
                    Ok((name.to_string(), EnvOp::Prepend(value.to_string(), separator.to_string())))
                }
                ["append", name, value, separator] => {
                    Ok((name.to_string(), EnvOp::Append(value.to_string(), separator.to_string())))
                }
                ["unset", name] => Ok((name.to_string(), EnvOp::Unset)),
                _ => Err("bad field 'env'".to_string()),
            }
        })
        .collect()
}

fn field<'a, T>(value: &'a Value, name: &str, read: impl FnOnce(&'a Value) -> Option<T>) -> Result<T, String> {
    value.get(name).and_then(read).ok_or_else(|| format!("missing or bad field '{name}'"))
}

fn string(value: &Value, name: &str) -> Result<String, String> {
    field(value, name, |v| v.as_str().map(str::to_string))
}

fn optional_string(value: &Value, name: &str) -> Option<String> {
    string(value, name).ok()
}

fn boolean(value: &Value, name: &str) -> Result<bool, String> {
    field(value, name, |v| v.as_bool())
}

fn integer(value: &Value, name: &str) -> Result<i64, String> {
    field(value, name, |v| v.as_i64())
}

fn list<'a>(value: &'a Value, name: &str) -> Result<&'a deser_value::Seq, String> {
    field(value, name, |v| v.as_seq())
}

fn strings(value: &Value, name: &str) -> Result<Vec<String>, String> {
    list(value, name)?
        .iter()
        .map(|item| item.as_str().map(str::to_string).ok_or_else(|| format!("bad field '{name}'")))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_plan_survives_the_round_trip() {
        let test = Test {
            name: "t".into(),
            project: "p".into(),
            suites: vec!["p:s".into()],
            command: vec!["/b/t".into()],
            built: true,
            machine: Machine::Wrapped,
            exe_wrapper: vec!["qemu".into(), "-L".into()],
            args: vec!["".into(), "a b".into()],
            depends: vec!["t".into()],
            env: vec![
                ("A".into(), EnvOp::Set("1".into())),
                ("B".into(), EnvOp::Append("2".into(), ";".into())),
                ("C".into(), EnvOp::Prepend("3".into(), ":".into())),
                ("D".into(), EnvOp::Unset),
            ],
            expected_fail: true,
            expected_exitcode: Some(3),
            timeout: -1,
            workdir: Some("/w".into()),
            protocol: Protocol::Tap,
            parallel: false,
            verbose: true,
        };
        let foreign = Test { machine: Machine::Foreign, exe_wrapper: Vec::new(), expected_exitcode: None, workdir: None, ..test.clone() };
        let plan = TestPlan {
            project: "p".into(),
            default_setup: Some("p:slow".into()),
            setups: vec![TestSetup {
                name: "p:slow".into(),
                wrapper: vec!["env".into()],
                gdb: false,
                timeout_multiplier: 10,
                exclude_suites: vec!["fast".into()],
                env: Vec::new(),
            }],
            tests: vec![test],
            benchmarks: vec![foreign],
        };
        assert_eq!(TestPlan::from_value(&plan.to_value()), Ok(plan));
    }

    #[test]
    fn environment_changes_apply_in_order_to_the_inherited_values() {
        let env = Environment::from([("P".into(), "/bin".into()), ("E".into(), "".into()), ("U".into(), "x".into())]);
        let changes = vec![
            ("P".to_string(), EnvOp::Prepend("/a".into(), ":".into())),
            ("P".to_string(), EnvOp::Append("/z".into(), ":".into())),
            ("E".to_string(), EnvOp::Append("e".into(), ";".into())),
            ("N".to_string(), EnvOp::Prepend("n".into(), ";".into())),
            ("U".to_string(), EnvOp::Unset),
        ];
        let expected = Environment::from([
            ("P".into(), "/a:/bin:/z".into()),
            ("E".into(), ";e".into()),
            ("N".into(), "n".into()),
        ]);
        assert_eq!(changed(&env, &changes), expected);
    }
}
