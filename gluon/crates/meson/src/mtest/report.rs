//! What `meson test` prints, and the logs it leaves in `meson-logs`.

use std::ffi::OsStr;
use std::fmt::Write as _;
use std::fs::File;
use std::io::{self, Write as _};
use std::path::{Path, PathBuf};
use std::time::UNIX_EPOCH;

use deser_value::{Map, Value};

use super::outcome::{Judgement, TestResult};
use super::{Finished, Run, TestOptions};
use crate::install::shell_quote;

const RULE_WIDTH: usize = 78;
/// The length of the longest result name.
const RESULT_WIDTH: usize = 14;

/// Prints a line. A closed stdout must not stop the run, because that would
/// leave tests behind.
pub fn say(line: &str) {
    let mut stdout = io::stdout().lock();
    let _ = writeln!(stdout, "{line}").and_then(|()| stdout.flush());
}

pub struct Report {
    total: usize,
    printed: usize,
    /// The numbers that verbose tests got when they started.
    numbers: Vec<Option<usize>>,
    title_width: usize,
    timeout_width: usize,
    quiet: bool,
    print_errorlogs: bool,
    max_lines: usize,
    split_output: bool,
    counts: [usize; 7],
    /// Interrupted tests are no news once `--maxfail` stopped the run.
    interrupts_expected: bool,
    bad_lines: Vec<String>,
    log: File,
    log_path: PathBuf,
    json: File,
    junit_path: PathBuf,
    junit: Vec<JunitSuite>,
}

/// Which line of the summary counts a result.
fn counter(result: TestResult) -> usize {
    match result {
        TestResult::Ok => 0,
        TestResult::ExpectedFail => 1,
        TestResult::Fail | TestResult::Error | TestResult::Interrupt => 2,
        TestResult::UnexpectedPass => 3,
        TestResult::Skip => 4,
        TestResult::Timeout => 6,
    }
}

const COUNTERS: [&str; 7] =
    ["Ok:", "Expected Fail:", "Fail:", "Unexpected Pass:", "Skipped:", "Ignored:", "Timeout:"];

impl Report {
    pub fn open(options: &TestOptions, build_dir: &Path, name: String, runs: &[Run]) -> Result<Self, String> {
        let logs = build_dir.join("meson-logs");
        std::fs::create_dir_all(&logs).map_err(|e| format!("Cannot create {}: {e}", logs.display()))?;
        let create = |extension: &str| {
            let path = logs.join(format!("{name}.{extension}"));
            match File::create(&path) {
                Ok(file) => Ok((path, file)),
                Err(e) => Err(format!("Cannot write {}: {e}", path.display())),
            }
        };
        let (log_path, mut log) = create("txt")?;
        let (_, json) = create("json")?;
        let junit_path = logs.join(format!("{name}.junit.xml"));
        let inherited: String =
            std::env::vars_os().map(|(name, value)| assignment(&name, &value)).collect();
        write_log(&mut log, &format!("Log of Meson test suite run\n\nInherited environment: {inherited}\n\n"));
        Ok(Self {
            total: runs.len(),
            printed: 0,
            numbers: vec![None; runs.len()],
            title_width: runs.iter().map(|run| run.title.chars().count()).max().unwrap_or(0),
            timeout_width: runs
                .iter()
                .map(|run| (run.timeout.unwrap_or(99.0) as u64).to_string().len())
                .max()
                .unwrap_or(0),
            quiet: options.quiet,
            print_errorlogs: options.print_errorlogs,
            max_lines: options.max_lines,
            split_output: options.split_output,
            counts: [0; 7],
            interrupts_expected: false,
            bad_lines: Vec::new(),
            log,
            log_path,
            json,
            junit_path,
            junit: Vec::new(),
        })
    }

    pub fn expect_interrupts(&mut self) {
        self.interrupts_expected = true;
    }

    /// Failures as `--repeat` and `--maxfail` count them.
    pub fn failures(&self) -> usize {
        self.counts[counter(TestResult::Fail)]
    }

    pub fn failed(&self) -> bool {
        [TestResult::Fail, TestResult::UnexpectedPass, TestResult::Timeout]
            .into_iter()
            .any(|result| self.counts[counter(result)] > 0)
    }

    pub fn started(&mut self, run: &Run, index: usize) {
        if !run.verbose || run.argv.is_none() {
            return;
        }
        let line = self.line(run, index, "RUNNING");
        say(&line);
        say(&format!(">>> {}", command_line(run)));
        if run.echoes() {
            say(&rule("output", '-'));
        }
    }

    pub fn finished(&mut self, run: &Run, index: usize, finished: &Finished) {
        let result = finished.judgement.result;
        self.counts[counter(result)] += 1;
        let seconds = finished.duration.as_secs_f64();
        let width = self.timeout_width + 3;
        let mut outcome = format!("{:RESULT_WIDTH$} {seconds:width$.2}s", result.name());
        let details = details(finished);
        if !details.is_empty() {
            let _ = write!(outcome, "   {details}");
        }
        let line = self.line(run, index, &outcome);
        let bad = result.is_bad() && !(result == TestResult::Interrupt && self.interrupts_expected);
        if bad {
            self.bad_lines.push(line.clone());
        }
        self.print(run, finished, &line, bad);
        self.write(run, index, finished);
        self.record_junit(run, finished);
    }

    fn print(&self, run: &Run, finished: &Finished, line: &str, bad: bool) {
        let result = finished.judgement.result;
        if self.quiet && result.is_ok() {
            return;
        }
        let show_log = run.verbose || self.print_errorlogs;
        if run.echoes() && run.argv.is_some() {
            say(&rule("", '-'));
            say(line);
        } else {
            for subtest in &finished.judgement.subtests {
                if run.verbose || (self.print_errorlogs && subtest.result.is_bad()) {
                    say(&format!("| {} {}", subtest.name, subtest.result.name()));
                    if let Some(explanation) = &subtest.explanation {
                        say(&format!("  Reason: {explanation}"));
                    }
                }
            }
            say(line);
            if bad && !run.verbose && run.argv.is_some() {
                say(&format!(">>> {}", command_line(run)));
            }
            if show_log && (run.verbose || bad) {
                let log = shown_log(run, finished);
                let lines: Vec<&str> = log.lines().collect();
                if !lines.is_empty() {
                    say(&rule("output", '-'));
                    if run.verbose || lines.len() < self.max_lines {
                        say(log.trim_end_matches('\n'));
                    } else {
                        say(&format!("Listing only the last {} lines from a long log.", self.max_lines));
                        say(&lines[lines.len() - self.max_lines..].join("\n"));
                    }
                    say(&rule("", '-'));
                }
            }
        }
        for warning in &finished.judgement.warnings {
            say(warning);
        }
        if run.verbose || result.is_bad() {
            say("");
        }
    }

    /// `number/total title outcome`, aligned with the other tests.
    fn line(&mut self, run: &Run, index: usize, outcome: &str) -> String {
        let number = *self.numbers[index].get_or_insert_with(|| {
            self.printed += 1;
            self.printed
        });
        let width = self.total.to_string().len();
        let padding = " ".repeat(self.title_width - run.title.chars().count() + 1);
        format!("{number:width$}/{} {}{padding}{outcome}", self.total, run.title)
    }

    fn write(&mut self, run: &Run, index: usize, finished: &Finished) {
        let start = finished.start.duration_since(UNIX_EPOCH).unwrap_or_default();
        let (stdout, stderr) = (&finished.stdout, with_errors(&finished.stderr, &finished.judgement));

        let day = start.as_secs() % 86400;
        let mut entry = format!(
            "{}\ntest:         {}\nstart time:   {:02}:{:02}:{:02}\nduration:     {:.2}s\nresult:       {}\n",
            rule(&format!("{}/{}", self.numbers[index].unwrap_or(0), self.total), '='),
            run.title,
            day / 3600,
            day / 60 % 60,
            day % 60,
            finished.duration.as_secs_f64(),
            status_text(finished.status),
        );
        if run.argv.is_some() {
            let _ = writeln!(entry, "command:      {}", command_line(run));
        }
        for (name, output) in [(if self.split_output { "stdout" } else { "output" }, stdout), ("stderr", &stderr)] {
            if !output.is_empty() {
                let _ = write!(entry, "{}\n{output}", rule(name, '-'));
            }
        }
        let _ = write!(entry, "{}\n\n", rule("", '='));
        write_log(&mut self.log, &entry);

        let mut json = Map::new();
        json.insert("name", run.title.clone());
        json.insert("stdout", stdout.clone());
        json.insert("result", finished.judgement.result.name());
        json.insert("is_fail", finished.judgement.result.is_bad());
        json.insert("starttime", start.as_secs_f64());
        json.insert("duration", finished.duration.as_secs_f64());
        json.insert("returncode", i64::from(finished.status));
        let mut env = Map::new();
        for (name, value) in &run.env {
            env.insert(name.to_string_lossy().into_owned(), value.to_string_lossy().into_owned());
        }
        json.insert("env", env);
        let command = run.argv.as_ref().map(|argv| {
            argv.iter().map(|word| word.to_string_lossy().into_owned()).collect::<Vec<_>>()
        });
        json.insert("command", command);
        if !stderr.is_empty() {
            json.insert("stderr", stderr);
        }
        let line = deser_json::to_string(&Value::from(json)).expect("a string-keyed map is JSON");
        write_log(&mut self.json, &format!("{line}\n"));
    }

    pub fn close(mut self, options: &TestOptions) {
        let mut summary = String::from("\n");
        for (name, count) in COUNTERS.iter().zip(self.counts) {
            if count > 0 || matches!(*name, "Ok:" | "Fail:") {
                let _ = writeln!(summary, "{name:19}{count:<4}");
            }
        }
        let failures = format!("\nSummary of Failures:\n\n{}\n", self.bad_lines.join("\n"));
        if !self.bad_lines.is_empty() {
            write_log(&mut self.log, &failures);
            if options.print_errorlogs || options.verbose {
                say(&failures);
            }
        }
        write_log(&mut self.log, &summary);
        self.write_junit();
        say(&summary);
        say(&format!("Full log written to {}", self.log_path.display()));
    }
}

/// A full disk must not stop the run either.
fn write_log(file: &mut File, text: &str) {
    if let Err(e) = file.write_all(text.as_bytes()) {
        eprintln!("Cannot write the test log: {e}");
    }
}

fn rule(title: &str, dash: char) -> String {
    let title = if title.is_empty() { String::new() } else { format!(" {title} ") };
    let left = RULE_WIDTH.saturating_sub(title.len()) / 2;
    let right = RULE_WIDTH.saturating_sub(title.len() + left);
    let dashes = |count| std::iter::repeat_n(dash, count).collect::<String>();
    format!("{}{title}{}", dashes(left), dashes(right))
}

fn assignment(name: &OsStr, value: &OsStr) -> String {
    format!("{}={} ", name.to_string_lossy(), shell_quote(&value.to_string_lossy()))
}

/// The command with the variables that differ from the inherited ones.
fn command_line(run: &Run) -> String {
    let env = run.env.iter().filter(|(name, value)| std::env::var_os(name).as_ref() != Some(value));
    let mut line: String = env.map(|(name, value)| assignment(name, value)).collect();
    let words: Vec<String> =
        run.argv.iter().flatten().map(|word| shell_quote(&word.to_string_lossy())).collect();
    line.push_str(&words.join(" "));
    line
}

fn with_errors(stderr: &str, judgement: &Judgement) -> String {
    let mut text = stderr.to_string();
    for error in &judgement.errors {
        text.push_str(error);
        text.push('\n');
    }
    text
}

fn shown_log(run: &Run, finished: &Finished) -> String {
    let stderr = with_errors(&finished.stderr, &finished.judgement);
    let stdout = if run.protocol.parses_output() { "" } else { finished.stdout.as_str() };
    if stderr.is_empty() {
        return stdout.to_string();
    }
    let heading = if stdout.is_empty() { "" } else { "stdout:\n" };
    format!("{heading}{stdout}stderr:\n{stderr}")
}

fn details(finished: &Finished) -> String {
    if finished.status != 0 {
        return status_text(finished.status);
    }
    let subtests = &finished.judgement.subtests;
    if subtests.is_empty() {
        return String::new();
    }
    let passed = subtests.iter().filter(|subtest| subtest.result.is_ok()).count();
    let ran = subtests.iter().filter(|subtest| subtest.result != TestResult::Skip).count();
    if passed == ran {
        format!("{passed} subtests passed")
    } else {
        format!("{passed}/{ran} subtests passed")
    }
}

fn signal_name(number: i32) -> String {
    let name = signal_hook::low_level::signal_name(number);
    name.map_or("SIGinvalid".to_string(), str::to_string)
}

fn status_text(status: i32) -> String {
    if status < 0 {
        return format!("killed by signal {} {}", -status, signal_name(-status));
    }
    // A shell reports a program that a signal ended this way.
    match status - 128 {
        ..=0 => format!("exit status {status}"),
        signal @ 1..32 => format!("(exit status {status} or signal {signal} {})", signal_name(signal)),
        _ => format!("(exit status {status} or {status:#x})"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn junit_cases_escape_and_record_outcomes() {
        let case = junit_case("a<b", "proj", Some(0.5), TestResult::Fail, None, "out\n", "");
        assert_eq!(
            case,
            "<testcase name=\"a&lt;b\" classname=\"proj\" time=\"0.5\"><failure /><system-out>out</system-out></testcase>"
        );
        assert_eq!(junit_outcome(TestResult::ExpectedFail), None);
        assert_eq!(junit_outcome(TestResult::Timeout).map(|(tag, _)| tag), Some("error"));
    }

    #[test]
    fn gtest_xml_parses_and_strips_rejected_attributes() {
        let mut root = Xml::parse(
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<testsuites><testsuite name=\"Math\" tests=\"1\">\
             <testcase name=\"Adds &amp; more\" classname=\"Math\" result=\"completed\" file=\"m.cc\"/></testsuite></testsuites>",
        )
        .unwrap();
        root.strip_testcase_attrs();
        let mut suites = Vec::new();
        root.find_suites(&mut suites);
        assert_eq!(suites.len(), 1);
        assert_eq!(suites[0].attr("name"), "Math");
        assert_eq!(
            suites[0].children_xml(),
            "<testcase name=\"Adds &amp; more\" classname=\"Math\" />"
        );
        assert!(Xml::parse("<testsuite>").is_none());
    }

    #[test]
    fn statuses_read_as_a_shell_user_expects() {
        assert_eq!(status_text(3), "exit status 3");
        assert_eq!(status_text(128), "exit status 128");
        assert_eq!(status_text(-15), "killed by signal 15 SIGTERM");
        assert_eq!(status_text(139), "(exit status 139 or signal 11 SIGSEGV)");
        assert_eq!(status_text(255), "(exit status 255 or 0xff)");
    }
}

/// One `testsuite` element of the JUnit log, built as tests finish because
/// the counts in its attributes are only known at the end.
struct JunitSuite {
    name: String,
    tests: usize,
    errors: usize,
    failures: usize,
    skipped: usize,
    time: f64,
    /// Serialized `testcase` elements.
    cases: String,
    system_out: String,
    system_err: String,
    /// Meson does not count embedded gtest suites in the root totals.
    count_in_root: bool,
}

/// The JUnit element and text a result is recorded with, as Meson records it.
/// `Ok` and `ExpectedFail` have none.
fn junit_outcome(result: TestResult) -> Option<(&'static str, Option<&'static str>)> {
    match result {
        TestResult::Ok | TestResult::ExpectedFail => None,
        TestResult::Skip => Some(("skipped", None)),
        TestResult::Error => Some(("error", None)),
        TestResult::Fail => Some(("failure", None)),
        TestResult::UnexpectedPass => Some(("failure", Some("Test unexpectedly passed."))),
        TestResult::Interrupt => Some(("error", Some("Test was interrupted by user."))),
        TestResult::Timeout => Some(("error", Some("Test did not finish before configured timeout."))),
    }
}

fn xml_clean(text: &str) -> String {
    text.chars()
        .filter(|c| matches!(c, '\t' | '\n' | '\r') || !c.is_control())
        .collect()
}

fn xml_escape(text: &str, attribute: bool) -> String {
    let mut out = String::new();
    for c in xml_clean(text).chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' if attribute => out.push_str("&quot;"),
            _ => out.push(c),
        }
    }
    out
}

fn junit_case(
    name: &str,
    classname: &str,
    time: Option<f64>,
    result: TestResult,
    explanation: Option<&str>,
    stdout: &str,
    stderr: &str,
) -> String {
    let mut case = format!(
        "<testcase name=\"{}\" classname=\"{}\"",
        xml_escape(name, true),
        xml_escape(classname, true)
    );
    if let Some(time) = time {
        let _ = write!(case, " time=\"{time}\"");
    }
    let mut inner = String::new();
    if let Some((tag, text)) = junit_outcome(result) {
        match text {
            Some(text) => {
                let _ = write!(inner, "<{tag}>{}</{tag}>", xml_escape(text, false));
            }
            None => {
                let _ = write!(inner, "<{tag} />");
            }
        }
    }
    if let Some(explanation) = explanation {
        let _ = write!(inner, "<system-out>{}</system-out>", xml_escape(explanation, false));
    }
    if !stdout.is_empty() {
        let _ = write!(inner, "<system-out>{}</system-out>", xml_escape(stdout.trim_end(), false));
    }
    if !stderr.is_empty() {
        let _ = write!(inner, "<system-err>{}</system-err>", xml_escape(stderr.trim_end(), false));
    }
    if inner.is_empty() {
        case.push_str(" />");
    } else {
        let _ = write!(case, ">{inner}</testcase>");
    }
    case
}

impl Report {
    /// Records a finished test in the JUnit log, as Meson's JunitBuilder
    /// does: a test with subtests is its own suite, other tests share the
    /// suite named for their project, and a gtest program's own XML suites
    /// are embedded under the test's name.
    fn record_junit(&mut self, run: &Run, finished: &Finished) {
        if let Some(suites) = gtest_suites(run) {
            self.junit.extend(suites);
            return;
        }
        let subtests = &finished.judgement.subtests;
        if !subtests.is_empty() {
            let name = format!("{}.{}", run.project, run.title);
            let count = |results: &[TestResult]| {
                subtests.iter().filter(|subtest| results.contains(&subtest.result)).count()
            };
            let suite = JunitSuite {
                tests: subtests.len(),
                errors: count(&[TestResult::Interrupt, TestResult::Error]),
                failures: count(&[TestResult::Fail, TestResult::UnexpectedPass, TestResult::Timeout]),
                skipped: count(&[TestResult::Skip]),
                time: finished.duration.as_secs_f64(),
                cases: subtests
                    .iter()
                    .enumerate()
                    .map(|(index, subtest)| {
                        // Meson names a TAP or Rust case by its number and
                        // name; an unnamed TAP subtest has no name there.
                        let case_name = match run.protocol {
                            super::plan::Protocol::Tap
                                if subtest.name == format!("subtest {}", index + 1) =>
                            {
                                format!("{}", index + 1)
                            }
                            super::plan::Protocol::Tap | super::plan::Protocol::Rust => {
                                format!("{} {}", index + 1, subtest.name)
                            }
                            _ => subtest.name.clone(),
                        };
                        junit_case(
                            &case_name,
                            &name,
                            None,
                            subtest.result,
                            subtest.explanation.as_deref(),
                            "",
                            "",
                        )
                    })
                    .collect(),
                system_out: finished.stdout.trim_end().to_string(),
                system_err: finished.stderr.trim_end().to_string(),
                count_in_root: true,
                name,
            };
            // A repeated test replaces its earlier suite, as in Meson.
            match self.junit.iter_mut().find(|existing| existing.name == suite.name) {
                Some(existing) => *existing = suite,
                None => self.junit.push(suite),
            }
            return;
        }
        let result = finished.judgement.result;
        let case = junit_case(
            &run.title,
            &run.project,
            Some(finished.duration.as_secs_f64()),
            result,
            None,
            &finished.stdout,
            &finished.stderr,
        );
        let suite = match self.junit.iter_mut().find(|suite| suite.name == run.project) {
            Some(suite) => suite,
            None => {
                self.junit.push(JunitSuite {
                    name: run.project.clone(),
                    tests: 0,
                    errors: 0,
                    failures: 0,
                    skipped: 0,
                    time: finished.duration.as_secs_f64(),
                    cases: String::new(),
                    system_out: String::new(),
                    system_err: String::new(),
                    count_in_root: true,
                });
                self.junit.last_mut().expect("just pushed")
            }
        };
        suite.tests += 1;
        match result {
            TestResult::Skip => suite.skipped += 1,
            TestResult::Error | TestResult::Interrupt | TestResult::Timeout => suite.errors += 1,
            TestResult::Fail | TestResult::UnexpectedPass => suite.failures += 1,
            TestResult::Ok | TestResult::ExpectedFail => {}
        }
        suite.cases.push_str(&case);
    }

    fn write_junit(&self) {
        let total = |pick: fn(&JunitSuite) -> usize| {
            self.junit.iter().filter(|suite| suite.count_in_root).map(pick).sum::<usize>()
        };
        let mut xml = format!(
            "<?xml version='1.0' encoding='utf-8'?>\n<testsuites tests=\"{}\" errors=\"{}\" failures=\"{}\">",
            total(|suite| suite.tests),
            total(|suite| suite.errors),
            total(|suite| suite.failures),
        );
        for suite in &self.junit {
            let _ = write!(
                xml,
                "<testsuite name=\"{}\" tests=\"{}\" errors=\"{}\" failures=\"{}\" skipped=\"{}\" time=\"{}\">{}",
                xml_escape(&suite.name, true),
                suite.tests,
                suite.errors,
                suite.failures,
                suite.skipped,
                suite.time,
                suite.cases,
            );
            if !suite.system_out.is_empty() {
                let _ = write!(xml, "<system-out>{}</system-out>", xml_escape(&suite.system_out, false));
            }
            if !suite.system_err.is_empty() {
                let _ = write!(xml, "<system-err>{}</system-err>", xml_escape(&suite.system_err, false));
            }
            xml.push_str("</testsuite>");
        }
        xml.push_str("</testsuites>");
        if let Err(e) = std::fs::write(&self.junit_path, xml) {
            eprintln!("Cannot write {}: {e}", self.junit_path.display());
        }
    }
}

/// The suites a gtest program wrote, renamed `project.title.suite` as Meson
/// renames them. `None` when there is no readable gtest XML, so the test is
/// recorded by its exit status instead.
fn gtest_suites(run: &Run) -> Option<Vec<JunitSuite>> {
    let argument = run.gtest_output.as_ref()?.to_string_lossy().into_owned();
    let file = argument.strip_prefix("--gtest_output=xml:")?;
    let path = run.dir.join(file);
    let text = std::fs::read_to_string(path).ok()?;
    let root = Xml::parse(&text)?;
    let mut suites = Vec::new();
    root.find_suites(&mut suites);
    if suites.is_empty() {
        return None;
    }
    Some(
        suites
            .into_iter()
            .map(|suite| {
                let mut suite = suite.clone();
                let name = format!("{}.{}.{}", run.project, run.title, suite.attr("name"));
                suite.set_attr("name", &name);
                suite.strip_testcase_attrs();
                let count = |attr: &str| suite.attr(attr).parse().unwrap_or(0);
                JunitSuite {
                    tests: count("tests"),
                    errors: count("errors"),
                    failures: count("failures"),
                    skipped: count("skipped"),
                    time: suite.attr("time").parse().unwrap_or(0.0),
                    cases: suite.children_xml(),
                    system_out: String::new(),
                    system_err: String::new(),
                    count_in_root: false,
                    name,
                }
            })
            .collect(),
    )
}

/// A small XML tree, enough for a gtest program's own JUnit output.
#[derive(Clone)]
struct Xml {
    name: String,
    attrs: Vec<(String, String)>,
    children: Vec<Xml>,
    text: String,
}

impl Xml {
    fn parse(text: &str) -> Option<Self> {
        let mut parser = XmlParser { rest: text };
        parser.skip_misc();
        let root = parser.element()?;
        parser.skip_misc();
        parser.rest.is_empty().then_some(root)
    }

    fn attr(&self, name: &str) -> &str {
        self.attrs.iter().find(|(key, _)| key == name).map_or("", |(_, value)| value)
    }

    fn set_attr(&mut self, name: &str, value: &str) {
        match self.attrs.iter_mut().find(|(key, _)| key == name) {
            Some((_, existing)) => *existing = value.to_string(),
            None => self.attrs.push((name.to_string(), value.to_string())),
        }
    }

    fn find_suites<'a>(&'a self, suites: &mut Vec<&'a Xml>) {
        if self.name == "testsuite" {
            suites.push(self);
        }
        for child in &self.children {
            child.find_suites(suites);
        }
    }

    /// GTest injects attributes JUnit readers reject; Meson deletes them.
    fn strip_testcase_attrs(&mut self) {
        if self.name == "testcase" {
            self.attrs.retain(|(key, _)| !matches!(key.as_str(), "result" | "timestamp" | "file" | "line"));
        }
        for child in &mut self.children {
            child.strip_testcase_attrs();
        }
    }

    fn children_xml(&self) -> String {
        let mut out = xml_escape(&self.text, false);
        for child in &self.children {
            out.push_str(&child.to_xml());
        }
        out
    }

    fn to_xml(&self) -> String {
        let mut out = format!("<{}", self.name);
        for (key, value) in &self.attrs {
            let _ = write!(out, " {key}=\"{}\"", xml_escape(value, true));
        }
        if self.children.is_empty() && self.text.is_empty() {
            out.push_str(" />");
        } else {
            let _ = write!(out, ">{}</{}>", self.children_xml(), self.name);
        }
        out
    }
}

struct XmlParser<'a> {
    rest: &'a str,
}

impl XmlParser<'_> {
    fn skip_misc(&mut self) {
        loop {
            self.rest = self.rest.trim_start();
            if let Some(rest) = self.rest.strip_prefix("<?") {
                match rest.find("?>") {
                    Some(end) => self.rest = &rest[end + 2..],
                    None => return,
                }
            } else if let Some(rest) = self.rest.strip_prefix("<!--") {
                match rest.find("-->") {
                    Some(end) => self.rest = &rest[end + 3..],
                    None => return,
                }
            } else {
                return;
            }
        }
    }

    fn name(&mut self) -> Option<String> {
        let end = self
            .rest
            .find(|c: char| !(c.is_ascii_alphanumeric() || matches!(c, '_' | '-' | '.' | ':')))?;
        if end == 0 {
            return None;
        }
        let (name, rest) = self.rest.split_at(end);
        self.rest = rest;
        Some(name.to_string())
    }

    fn element(&mut self) -> Option<Xml> {
        self.rest = self.rest.strip_prefix('<')?;
        let name = self.name()?;
        let mut attrs = Vec::new();
        loop {
            self.rest = self.rest.trim_start();
            if let Some(rest) = self.rest.strip_prefix("/>") {
                self.rest = rest;
                return Some(Xml { name, attrs, children: Vec::new(), text: String::new() });
            }
            if let Some(rest) = self.rest.strip_prefix('>') {
                self.rest = rest;
                break;
            }
            let key = self.name()?;
            self.rest = self.rest.trim_start().strip_prefix('=')?.trim_start();
            let quote = self.rest.chars().next().filter(|c| matches!(c, '"' | '\''))?;
            let rest = &self.rest[quote.len_utf8()..];
            let end = rest.find(quote)?;
            attrs.push((key, xml_unescape(&rest[..end])));
            self.rest = &rest[end + quote.len_utf8()..];
        }
        let mut children = Vec::new();
        let mut text = String::new();
        loop {
            if self.rest.is_empty() {
                return None;
            }
            if let Some(rest) = self.rest.strip_prefix("</") {
                self.rest = rest;
                if self.name()? != name {
                    return None;
                }
                self.rest = self.rest.trim_start().strip_prefix('>')?;
                return Some(Xml { name, attrs, children, text: xml_unescape(text.trim()) });
            }
            if let Some(rest) = self.rest.strip_prefix("<![CDATA[") {
                let end = rest.find("]]>")?;
                text.push_str(&rest[..end]);
                self.rest = &rest[end + 3..];
            } else if self.rest.starts_with("<!--") || self.rest.starts_with("<?") {
                self.skip_misc();
            } else if self.rest.starts_with('<') {
                children.push(self.element()?);
            } else {
                let end = self.rest.find('<').unwrap_or(self.rest.len());
                text.push_str(&self.rest[..end]);
                self.rest = &self.rest[end..];
            }
        }
    }
}

fn xml_unescape(text: &str) -> String {
    text.replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&quot;", "\"")
        .replace("&apos;", "'")
        .replace("&amp;", "&")
}
