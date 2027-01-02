//! Turns what a test program did into Meson's test result.

use super::plan::Protocol;

/// Automake's exit status for a skipped test.
pub const SKIP_STATUS: i32 = 77;
/// Automake's exit status for a test that failed before it could test anything.
const ERROR_STATUS: i32 = 99;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TestResult {
    Ok,
    Timeout,
    Interrupt,
    Skip,
    Fail,
    ExpectedFail,
    UnexpectedPass,
    Error,
}

impl TestResult {
    pub fn name(self) -> &'static str {
        match self {
            Self::Ok => "OK",
            Self::Timeout => "TIMEOUT",
            Self::Interrupt => "INTERRUPT",
            Self::Skip => "SKIP",
            Self::Fail => "FAIL",
            Self::ExpectedFail => "EXPECTEDFAIL",
            Self::UnexpectedPass => "UNEXPECTEDPASS",
            Self::Error => "ERROR",
        }
    }

    pub fn is_ok(self) -> bool {
        matches!(self, Self::Ok | Self::ExpectedFail)
    }

    pub fn is_bad(self) -> bool {
        !self.is_ok() && self != Self::Skip
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct Subtest {
    pub name: String,
    pub result: TestResult,
    pub explanation: Option<String>,
}

#[derive(Debug, PartialEq)]
pub struct Judgement {
    pub result: TestResult,
    pub subtests: Vec<Subtest>,
    /// Lines that explain the result, after the test's stderr.
    pub errors: Vec<String>,
    pub warnings: Vec<String>,
}

pub struct Expectation {
    pub fail: bool,
    pub exitcode: Option<i64>,
}

/// `status` is the exit status, or the negated number of the signal that ended
/// the program. `killed` is the result when the runner ended it.
pub fn judge(
    protocol: Protocol,
    expected: &Expectation,
    status: i32,
    killed: Option<TestResult>,
    stdout: &str,
) -> Judgement {
    let mut judgement = match protocol {
        Protocol::ExitCode | Protocol::Gtest => Judgement {
            result: match status {
                _ if i64::from(status) == expected.exitcode.unwrap_or(0) => TestResult::Ok,
                SKIP_STATUS => TestResult::Skip,
                ERROR_STATUS => TestResult::Error,
                _ => TestResult::Fail,
            },
            subtests: Vec::new(),
            errors: Vec::new(),
            warnings: Vec::new(),
        },
        Protocol::Tap => {
            let mut tap = parse_tap(stdout);
            if status != 0 && killed.is_none() && !tap.result.is_bad() {
                tap.result = TestResult::Error;
                tap.errors.push(format!("(test program exited with status code {status})"));
            }
            tap
        }
        Protocol::Rust => parse_rust(stdout),
    };
    if let Some(killed) = killed {
        judgement.result = killed;
    }
    if expected.fail {
        judgement.result = match judgement.result {
            TestResult::Ok => TestResult::UnexpectedPass,
            TestResult::Fail => TestResult::ExpectedFail,
            other => other,
        };
    }
    judgement
}

fn all_skipped(subtests: &[Subtest]) -> bool {
    subtests.iter().all(|subtest| subtest.result == TestResult::Skip)
}

/// The result lines of Rust's test harness.
fn parse_rust(output: &str) -> Judgement {
    let mut subtests = Vec::new();
    for line in output.lines() {
        let Some((name, outcome)) = line.strip_prefix("test ").and_then(|rest| rest.rsplit_once(" ... ")) else {
            continue;
        };
        if name.starts_with("result") {
            continue;
        }
        let (result, explanation) = match outcome {
            "ok" => (TestResult::Ok, None),
            "FAILED" => (TestResult::Fail, None),
            _ if outcome.starts_with("ignored") => (TestResult::Skip, None),
            _ => (TestResult::Error, Some(format!("Unsupported output from rust test: {outcome}"))),
        };
        subtests.push(Subtest { name: name.trim_end().replace("::", "."), result, explanation });
    }
    let has = |result| subtests.iter().any(|subtest| subtest.result == result);
    let result = if all_skipped(&subtests) {
        TestResult::Skip
    } else if has(TestResult::Error) {
        TestResult::Error
    } else if has(TestResult::Fail) {
        TestResult::Fail
    } else {
        TestResult::Ok
    };
    Judgement { result, subtests, errors: Vec::new(), warnings: Vec::new() }
}

struct Plan {
    tests: u64,
    /// It came after the first test, so no test may follow it.
    late: bool,
}

#[derive(PartialEq)]
enum State {
    Main,
    AfterTest,
    /// Inside a YAML block with this indentation, which began on this line.
    Yaml(String, usize),
}

/// The Test Anything Protocol, versions 12 to 14, as Meson reads it.
struct Tap {
    version: u64,
    plan: Option<Plan>,
    subtests: Vec<Subtest>,
    last_number: u64,
    highest_number: u64,
    test_after_late_plan: bool,
    bailed_out: bool,
    /// The last failure or error, which decides the result.
    bad: Option<TestResult>,
    errors: Vec<String>,
    unknown: Vec<(usize, String)>,
}

fn parse_tap(output: &str) -> Judgement {
    let mut tap = Tap {
        version: 12,
        plan: None,
        subtests: Vec::new(),
        last_number: 0,
        highest_number: 0,
        test_after_late_plan: false,
        bailed_out: false,
        bad: None,
        errors: Vec::new(),
        unknown: Vec::new(),
    };
    let mut state = State::Main;
    for (index, line) in output.split_terminator('\n').enumerate() {
        state = tap.line(state, line, index + 1);
    }
    if let State::Yaml(_, start) = state {
        tap.error(format!("YAML block not terminated (started on line {start})"));
    }
    tap.finish()
}

impl Tap {
    fn error(&mut self, message: impl std::fmt::Display) {
        self.errors.push(format!("TAP parsing error: {message}"));
        self.bad = Some(TestResult::Error);
    }

    fn line(&mut self, state: State, line: &str, number: usize) -> State {
        match state {
            State::AfterTest if self.version >= 13 => {
                let text = line.trim_start();
                if text.len() < line.len() && text.starts_with("---") {
                    return State::Yaml(line[..line.len() - text.len()].to_string(), number);
                }
            }
            State::Yaml(indent, start) => {
                let text = line.trim_start();
                if text.len() < line.len() && text.starts_with("...") {
                    return State::Main;
                }
                if line.starts_with(&indent) {
                    return State::Yaml(indent, start);
                }
                self.error(format!("YAML block not terminated (started on line {start})"));
            }
            State::Main | State::AfterTest => {}
        }

        let line = line.trim_end();
        if line.is_empty() || line.starts_with('#') {
            return State::Main;
        }
        if let Some((passed, rest)) =
            line.strip_prefix("ok").map(|rest| (true, rest)).or_else(|| Some((false, line.strip_prefix("not ok")?)))
        {
            self.test(passed, rest);
            return State::AfterTest;
        }
        if let Some((tests, rest)) = line.strip_prefix("1..").and_then(leading_number) {
            self.plan(tests, rest);
        } else if let Some(reason) = line.strip_prefix("Bail out!") {
            self.bailed_out = true;
            self.bad = Some(TestResult::Error);
            self.errors.push(format!("Bail out! {}", reason.trim_start()));
        } else if let Some((version, _)) = line.strip_prefix("TAP version ").and_then(leading_number) {
            if number != 1 {
                self.error("version number must be on the first line");
            } else {
                self.version = version;
                if version < 13 {
                    self.error("version number should be at least 13");
                }
            }
        } else {
            self.unknown.push((number, line.to_string()));
        }
        State::Main
    }

    fn test(&mut self, passed: bool, rest: &str) {
        if self.plan.as_ref().is_some_and(|plan| plan.late) && !self.test_after_late_plan {
            self.error("unexpected test after late plan");
            self.test_after_late_plan = true;
        }
        let (number, rest) = match leading_number(rest.trim_start()) {
            Some((number, rest)) => (number, rest),
            None => (self.last_number + 1, rest),
        };
        self.last_number = number;
        self.highest_number = self.highest_number.max(number);
        if self.plan.as_ref().is_some_and(|plan| number > plan.tests) {
            self.error("test number exceeds maximum specified in test plan");
        }
        let (name, directive) = match rest.find('#') {
            Some(hash) => (&rest[..hash], directive(&rest[hash..])),
            None => (rest, None),
        };
        let (result, explanation) = match directive {
            Some((Directive::Skip, reason)) if passed => (TestResult::Skip, reason),
            Some((Directive::Todo, reason)) if passed => (TestResult::UnexpectedPass, reason),
            Some((Directive::Todo, reason)) => (TestResult::ExpectedFail, reason),
            Some((Directive::Skip, reason)) => (TestResult::Fail, reason),
            None if passed => (TestResult::Ok, None),
            None => (TestResult::Fail, None),
        };
        if result.is_bad() {
            self.bad = Some(TestResult::Fail);
        }
        let name = match name.trim() {
            "" => format!("subtest {number}"),
            name => name.to_string(),
        };
        self.subtests.push(Subtest { name, result, explanation });
    }

    fn plan(&mut self, tests: u64, rest: &str) {
        if self.plan.is_some() {
            self.error("more than one plan found");
            return;
        }
        match directive(rest.trim_start()) {
            Some((Directive::Skip, _)) if tests > 0 => self.error("invalid SKIP directive for plan"),
            Some((Directive::Todo, _)) => self.error("invalid directive for plan"),
            _ => {}
        }
        self.plan = Some(Plan { tests, late: !self.subtests.is_empty() });
    }

    fn finish(mut self) -> Judgement {
        let ran = self.subtests.len() as u64;
        if !self.bailed_out {
            match &self.plan {
                Some(plan) if ran != plan.tests => {
                    let count = if ran < plan.tests { "few" } else { "many" };
                    let message = format!("Too {count} tests run (expected {}, got {ran})", plan.tests);
                    self.error(message);
                }
                _ if self.highest_number != ran => {
                    let problem = if self.highest_number < ran { "Duplicate" } else { "Missing" };
                    let message =
                        format!("{problem} test numbers (expected {ran}, got test numbered {})", self.highest_number);
                    self.error(message);
                }
                _ => {}
            }
        }
        let result = self.bad.unwrap_or(if all_skipped(&self.subtests) { TestResult::Skip } else { TestResult::Ok });
        let mut warnings: Vec<String> =
            self.unknown.iter().map(|(number, line)| format!("stdout: {number}: UNKNOWN: {line}")).collect();
        if !warnings.is_empty() {
            warnings.push("WARNING: Unknown TAP output lines. Prefix them with a # if they are not TAP syntax.".into());
        }
        Judgement { result, subtests: self.subtests, errors: self.errors, warnings }
    }
}

/// The number `text` starts with, and what follows it.
fn leading_number(text: &str) -> Option<(u64, &str)> {
    let digits = text.bytes().take_while(u8::is_ascii_digit).count();
    let (number, rest) = text.split_at(digits);
    (digits > 0).then(|| (number.parse().unwrap_or(u64::MAX), rest))
}

enum Directive {
    Skip,
    Todo,
}

/// Reads `# SKIP reason` or `# TODO reason`. Any word that begins with "skip"
/// counts, and any other text after the `#` is a comment.
fn directive(text: &str) -> Option<(Directive, Option<String>)> {
    let text = text.strip_prefix('#')?.trim_start();
    let keyword = text.get(..4)?;
    let is_word = |c: char| c == '_' || c.is_alphanumeric();
    let (directive, rest) = if keyword.eq_ignore_ascii_case("todo") {
        if text[4..].starts_with(is_word) {
            return None;
        }
        (Directive::Todo, &text[4..])
    } else if keyword.eq_ignore_ascii_case("skip") {
        (Directive::Skip, text[4..].trim_start_matches(is_word))
    } else {
        return None;
    };
    let reason = rest.trim();
    Some((directive, (!reason.is_empty()).then(|| reason.to_string())))
}

#[cfg(test)]
mod tests {
    use super::*;

    const PLAIN: Expectation = Expectation { fail: false, exitcode: None };

    fn tap(output: &str) -> Judgement {
        judge(Protocol::Tap, &PLAIN, 0, None, output)
    }

    #[test]
    fn exit_statuses_follow_automake() {
        let result = |expected: &Expectation, status| judge(Protocol::ExitCode, expected, status, None, "").result;
        for (status, plain, expected_fail) in [
            (0, TestResult::Ok, TestResult::UnexpectedPass),
            (1, TestResult::Fail, TestResult::ExpectedFail),
            (77, TestResult::Skip, TestResult::Skip),
            (99, TestResult::Error, TestResult::Error),
            (-6, TestResult::Fail, TestResult::ExpectedFail),
        ] {
            assert_eq!(result(&PLAIN, status), plain, "{status}");
            assert_eq!(result(&Expectation { fail: true, exitcode: None }, status), expected_fail, "{status}");
        }
        let exits_77 = Expectation { fail: false, exitcode: Some(77) };
        assert_eq!(result(&exits_77, 77), TestResult::Ok);
        assert_eq!(result(&exits_77, 0), TestResult::Fail);
    }

    #[test]
    fn a_killed_test_keeps_the_reason_whatever_it_reported() {
        let should_fail = Expectation { fail: true, exitcode: None };
        for protocol in [Protocol::ExitCode, Protocol::Tap, Protocol::Rust] {
            let judged = judge(protocol, &should_fail, 0, Some(TestResult::Timeout), "1..1\nok 1\n");
            assert_eq!(judged.result, TestResult::Timeout);
        }
    }

    #[test]
    fn tap_results() {
        for (output, result) in [
            ("1..2\nok 1 - a\nok 2 - b\n", TestResult::Ok),
            ("ok\nok\n1..2\n", TestResult::Ok),
            ("ok 1 - a\nnot ok 2 - b\n1..2\n", TestResult::Fail),
            ("1..2\nnot ok 1 # TODO later\nok 2\n", TestResult::Ok),
            ("1..1\nok 1 # todo done\n", TestResult::Fail),
            ("1..2\nok 1 # SKIP no\nok 2 # Skipped: no\n", TestResult::Skip),
            ("1..1\nnot ok 1 # SKIP no\n", TestResult::Fail),
            ("1..0 # SKIP nothing here\n", TestResult::Skip),
            ("", TestResult::Skip),
            ("1..1\nok 1 # skirt\n", TestResult::Ok),
            ("1..1\nok 1 # todos\n", TestResult::Ok),
            ("1..2\nok 1\n", TestResult::Error),
            ("1..1\nok 1\nok 2\n", TestResult::Error),
            ("1..1\n1..1\nnot ok 1\n", TestResult::Fail),
            ("ok 1\nok 1\n", TestResult::Error),
            ("ok 1\nok 3\n", TestResult::Error),
            ("ok 1\n1..1\nok 2\n", TestResult::Error),
            ("1..1\n1..1\nok 1\n", TestResult::Error),
            ("1..1 # TODO\nok 1\n", TestResult::Error),
            ("1..3\nok 1\nBail out! gone\n", TestResult::Error),
            ("TAP version 13\n1..1\nok 1\n  ---\n  a: b\n  ...\n", TestResult::Ok),
            ("TAP version 13\n1..1\nok 1\n  ---\n  a: b\n", TestResult::Error),
            ("TAP version 13\n1..2\nok 1\n  ---\n  a: b\nok 2\n", TestResult::Error),
            ("TAP version 12\n1..1\nok 1\n", TestResult::Error),
            ("1..1\nTAP version 13\nok 1\n", TestResult::Error),
            ("1..1\nchatter\nok 1", TestResult::Ok),
        ] {
            assert_eq!(tap(output).result, result, "{output:?}");
        }
        assert_eq!(judge(Protocol::Tap, &PLAIN, 1, None, "1..1\nok 1\n").result, TestResult::Error);
        assert_eq!(judge(Protocol::Tap, &PLAIN, 1, None, "1..1\nnot ok 1\n").result, TestResult::Fail);
        assert_eq!(tap("1..1\nchatter\nok 1").warnings.len(), 2);
    }

    #[test]
    fn tap_subtests_keep_their_names_and_reasons() {
        let judged = tap("1..2\nok 1 - first # SKIP no network\nok\n");
        assert_eq!(
            judged.subtests,
            [
                Subtest { name: "- first".into(), result: TestResult::Skip, explanation: Some("no network".into()) },
                Subtest { name: "subtest 2".into(), result: TestResult::Ok, explanation: None },
            ]
        );
    }

    #[test]
    fn rust_results() {
        let result = |output| judge(Protocol::Rust, &PLAIN, 0, None, output).result;
        assert_eq!(result("running 2 tests\ntest a::b ... ok\ntest c ... ignored, slow\ntest result: ok. 1 passed\n"), TestResult::Ok);
        assert_eq!(result("test a ... ok\ntest b ... FAILED\n"), TestResult::Fail);
        assert_eq!(result("test a ... FAILED\ntest b ... bench: 1\n"), TestResult::Error);
        assert_eq!(result("test a ... ignored\n"), TestResult::Skip);
        assert_eq!(result(""), TestResult::Skip);
    }
}
