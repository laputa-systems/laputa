//! `meson test`: selects, rebuilds and runs the registered tests.

mod options;
mod outcome;
pub mod plan;
mod process;
mod report;

use std::ffi::{OsStr, OsString};
use std::hash::{BuildHasher, RandomState};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::mpsc::{Sender, channel};
use std::thread;
use std::time::{Duration, Instant, SystemTime};

use rustix::process::{getpgrp, getpid};
use signal_hook::consts::{SIGHUP, SIGINT, SIGTERM};
use signal_hook::iterator::Signals;

pub use options::TestOptions;
pub(crate) use options::split_flag;
use outcome::{Expectation, Judgement, SKIP_STATUS, TestResult, judge};
use plan::{Environment, Machine, Protocol, Test, TestPlan, TestSetup, changed};
use process::{Canceller, Exit, Program};
use report::{Report, say};

use crate::install::shell_quote;

/// Git bisect skips a commit when the command exits with this status.
const BUILD_FAILED: i32 = 125;
const NO_NINJA: i32 = 127;
/// This many Ctrl-C within a second stop the whole run.
const INTERRUPTS_TO_STOP: usize = 3;

/// Stops the command with this exit status, after printing the message.
struct Failure(i32, String);

impl From<String> for Failure {
    fn from(message: String) -> Self {
        Self(1, message)
    }
}

pub fn run(options: &TestOptions, ninja: &str) -> i32 {
    match execute(options, ninja) {
        Ok(status) => status,
        Err(Failure(status, message)) => {
            eprintln!("ERROR: {message}");
            status
        }
    }
}

fn execute(options: &TestOptions, ninja: &str) -> Result<i32, Failure> {
    if options.verbose && options.quiet {
        return Err("Can not be both quiet and verbose at the same time.".to_string().into());
    }
    if let Some(wrapper) = options.wrapper.first().filter(|wrapper| find_program(wrapper).is_none()) {
        return Err(format!("Could not find requested program: '{wrapper}'").into());
    }
    let build_dir =
        std::fs::canonicalize(&options.build_dir).map_err(|e| format!("Cannot open {}: {e}", options.build_dir))?;
    if !options.no_rebuild {
        // A missing plan is reported before a missing or useless ninja.
        plan::read(&build_dir)?;
        if find_program(ninja).is_none() {
            return Err(Failure(NO_NINJA, "Can't find ninja, can't rebuild test.".to_string()));
        }
        regenerate(ninja, &build_dir, options.list)?;
    }

    let plan = plan::read(&build_dir)?;
    let all = if options.benchmark { &plan.benchmarks } else { &plan.tests };
    let tests = select(options, &plan, all)?;
    if tests.is_empty() {
        let message = if all.is_empty() { "No tests defined." } else { "No suitable tests defined." };
        if options.list {
            eprintln!("{message}");
            return Ok(1);
        }
        say(message);
        return Ok(0);
    }
    if options.list {
        for test in &tests {
            say(&title(test));
        }
        return Ok(0);
    }
    if !options.no_rebuild {
        rebuild(ninja, &build_dir, &tests, tests.len() == all.len(), options.benchmark)?;
    }

    let jobs = if options.benchmark { 1 } else { options.num_processes.unwrap_or_else(worker_count) };
    let jobs = jobs.min(tests.len() * options.repeat);
    let mut runs = Vec::new();
    for iteration in 1..=options.repeat {
        for &test in &tests {
            runs.push(prepare(options, &plan, test, iteration, jobs, &build_dir)?);
        }
    }
    let report = Report::open(options, &build_dir, logfile_name(options, &plan), &runs)?;
    Ok(Runner { options, jobs, runs, build_dir, report }.run()?)
}

fn find_program(name: &str) -> Option<PathBuf> {
    crate::tool_path::find(OsStr::new(name), std::env::var_os("PATH").as_deref())
}

fn worker_count() -> usize {
    // The second variable prevails when both are set.
    let configured = ["MESON_TESTTHREADS", "MESON_NUM_PROCESSES"].iter().fold(0, |count, name| {
        let Ok(value) = std::env::var(name) else {
            return count;
        };
        value.trim().parse().unwrap_or_else(|_| {
            eprintln!("Invalid value in {name}, using 1 thread.");
            1
        })
    });
    match configured {
        0 => thread::available_parallelism().map_or(1, usize::from),
        count => count,
    }
}

/// Updates `build.ninja` first, because that can change the registered tests.
fn regenerate(ninja: &str, build_dir: &Path, list: bool) -> Result<(), Failure> {
    let manifest = std::fs::read_to_string(build_dir.join("build.ninja"))
        .map_err(|e| format!("Cannot read {}: {e}", build_dir.join("build.ninja").display()))?;
    if !manifest.lines().any(|line| line.starts_with("build build.ninja:")) {
        return Ok(());
    }
    let ninja = |args: &[&str]| {
        let mut command = Command::new(ninja);
        command.args(args).current_dir(build_dir);
        command
    };
    let failed = |e: std::io::Error| format!("Failed to run ninja: {e}");
    let preview = ninja(&["-n", "build.ninja"]).output().map_err(failed)?;
    let preview = String::from_utf8_lossy(&preview.stdout);
    if preview.contains("ninja: no work to do.") || preview.contains("samu: nothing to do") {
        return Ok(());
    }
    let mut command = ninja(&["build.ninja"]);
    if list {
        // The list of tests has stdout for itself.
        command.stdout(std::io::stderr());
    }
    if !command.status().map_err(failed)?.success() {
        return Err(format!("Could not configure '{}'", build_dir.display()).into());
    }
    Ok(())
}

fn rebuild(ninja: &str, build_dir: &Path, tests: &[&Test], all: bool, benchmark: bool) -> Result<(), Failure> {
    let mut targets: Vec<&str> = if !all {
        tests.iter().flat_map(|test| &test.depends).map(String::as_str).collect()
    } else if benchmark {
        vec!["meson-benchmark-prereq"]
    } else {
        vec!["meson-test-prereq"]
    };
    targets.sort_unstable();
    targets.dedup();
    if targets.is_empty() {
        // Without a target, ninja would build everything.
        return Ok(());
    }
    let status = Command::new(ninja).arg("-C").arg(build_dir).args(targets).status();
    match status {
        Ok(status) if status.success() => Ok(()),
        Ok(_) => Err(Failure(BUILD_FAILED, format!("Could not rebuild {}", build_dir.display()))),
        Err(e) => Err(Failure(BUILD_FAILED, format!("Failed to run ninja: {e}"))),
    }
}

/// `suite+suite - project:name`
fn title(test: &Test) -> String {
    let project = split_suite(&test.suites[0]).0;
    let suites: Vec<&str> =
        test.suites.iter().map(|suite| split_suite(suite).1).filter(|suite| !suite.is_empty()).collect();
    let name = format!("{project}:{}", test.name);
    if suites.is_empty() { name } else { format!("{} - {name}", suites.join("+")) }
}

fn split_suite(suite: &str) -> (&str, &str) {
    suite.split_once(':').unwrap_or((suite, ""))
}

/// A wanted suite is `name` for a project or a suite, `:suite`, or
/// `project:suite`.
fn in_suites(test: &Test, wanted: &[String]) -> bool {
    wanted.iter().any(|wanted| {
        let (wanted_project, wanted_suite) = split_suite(wanted);
        test.suites.iter().any(|suite| {
            let (project, suite) = split_suite(suite);
            match (wanted_project, wanted_suite) {
                (name, "") => name == project || name == suite,
                ("", name) => name == suite,
                names => names == (project, suite),
            }
        })
    })
}

fn select<'a>(options: &TestOptions, plan: &'a TestPlan, tests: &'a [Test]) -> Result<Vec<&'a Test>, String> {
    if tests.is_empty() {
        return Ok(Vec::new());
    }
    let mut selected = Vec::new();
    for test in tests {
        let qualified = format!("{}:{}", test.project, test.name);
        let excluded = options
            .exclude
            .iter()
            .any(|name| *name == qualified || (test.project == plan.project && *name == test.name));
        if excluded || in_suites(test, &options.exclude_suites) {
            continue;
        }
        let suitable = if !options.suites.is_empty() {
            in_suites(test, &options.suites)
        } else if let Some(setup) = setup(options, plan, test)? {
            !in_suites(test, &setup.exclude_suites)
        } else {
            true
        };
        if suitable {
            selected.push(test);
        }
    }
    if !options.tests.is_empty() {
        selected = named(&options.tests, selected)?;
    }
    if let Some((part, parts)) = options.slice {
        if parts > selected.len() {
            return Err(format!("number of slices ({parts}) exceeds number of tests ({})", selected.len()));
        }
        selected = selected.into_iter().skip(part - 1).step_by(parts).collect();
    }
    Ok(selected)
}

/// The tests that a name on the command line matches. A name that matches
/// none is an error, so that a typo doesn't pass.
fn named<'a>(names: &[String], tests: Vec<&'a Test>) -> Result<Vec<&'a Test>, String> {
    let patterns: Vec<(&str, &str)> = names
        .iter()
        .map(|name| match name.split_once(':') {
            Some((project, name)) => {
                (if project.is_empty() { "*" } else { project }, if name.is_empty() { "*" } else { name })
            }
            None => ("*", name.as_str()),
        })
        .collect();
    let matches = |test: &Test, (project, name): (&str, &str)| glob(project, &test.project) && glob(name, &test.name);
    for pattern in &patterns {
        if !tests.iter().any(|test| matches(test, *pattern)) {
            return Err(format!("{}:{} test name does not match any test", pattern.0, pattern.1));
        }
    }
    Ok(tests.into_iter().filter(|test| patterns.iter().any(|pattern| matches(test, *pattern))).collect())
}

/// Shell wildcards: `*`, `?`, `[abc]`, `[a-z]` and `[!a]`.
fn glob(pattern: &str, text: &str) -> bool {
    fn matches(pattern: &[char], text: &[char]) -> bool {
        match pattern {
            [] => text.is_empty(),
            ['*', rest @ ..] => (0..=text.len()).any(|skipped| matches(rest, &text[skipped..])),
            ['?', rest @ ..] => !text.is_empty() && matches(rest, &text[1..]),
            ['[', rest @ ..] => {
                let negated = rest.first() == Some(&'!');
                let set = &rest[usize::from(negated)..];
                // A `]` that comes first belongs to the set.
                match set.iter().skip(1).position(|c| *c == ']') {
                    Some(end) => text.first().is_some_and(|c| in_set(&set[..=end], *c) != negated) && matches(&set[end + 2..], &text[1..]),
                    None => text.first() == Some(&'[') && matches(rest, &text[1..]),
                }
            }
            [literal, rest @ ..] => text.first() == Some(literal) && matches(rest, &text[1..]),
        }
    }
    fn in_set(set: &[char], c: char) -> bool {
        match set {
            [first, '-', last, rest @ ..] => (*first..=*last).contains(&c) || in_set(rest, c),
            [member, rest @ ..] => *member == c || in_set(rest, c),
            [] => false,
        }
    }
    matches(&pattern.chars().collect::<Vec<_>>(), &text.chars().collect::<Vec<_>>())
}

/// The setup that applies to `test`: `--setup`, or the project's default.
fn setup<'a>(options: &TestOptions, plan: &'a TestPlan, test: &Test) -> Result<Option<&'a TestSetup>, String> {
    let Some(wanted) = options.setup.as_ref().or(plan.default_setup.as_ref()) else {
        return Ok(None);
    };
    let find = |name: &str| plan.setups.iter().rev().find(|setup| setup.name == name);
    if wanted.contains(':') {
        return find(wanted).map(Some).ok_or_else(|| format!("Unknown test setup '{wanted}'."));
    }
    find(&format!("{}:{wanted}", test.project))
        .map(Some)
        .ok_or_else(|| format!("Test setup '{wanted}' not found from project '{}'.", test.project))
}

fn logfile_name(options: &TestOptions, plan: &TestPlan) -> String {
    let suffix = match options.wrapper.first() {
        Some(wrapper) => Path::new(wrapper).file_name().map(|name| name.to_string_lossy().into_owned()),
        None => options.setup.as_ref().map(|setup| setup.replace(':', "_")),
    };
    match suffix {
        Some(suffix) => format!("{}-{}", options.logbase, suffix.replace(' ', "_")),
        None => options.logbase.clone(),
    }
}

/// One execution of a test.
struct Run {
    title: String,
    project: String,
    /// `None` for a cross-built program that this machine can't run.
    argv: Option<Vec<OsString>>,
    /// An argument that the logs leave out, as Meson's do.
    gtest_output: Option<OsString>,
    env: Environment,
    dir: PathBuf,
    /// Seconds
    timeout: Option<f64>,
    parallel: bool,
    verbose: bool,
    protocol: Protocol,
    expected: Expectation,
}

impl Run {
    /// The output goes to the terminal as it arrives.
    fn echoes(&self) -> bool {
        self.verbose && !self.parallel && !self.protocol.parses_output()
    }
}

fn prepare(
    options: &TestOptions,
    plan: &TestPlan,
    test: &Test,
    iteration: usize,
    jobs: usize,
    build_dir: &Path,
) -> Result<Run, String> {
    let mut env: Environment = std::env::vars_os().collect();
    let mut multiplier = options.timeout_multiplier;
    let mut wrapper = options.wrapper.clone();
    if let Some(setup) = setup(options, plan, test)? {
        if setup.gdb {
            return Err(format!("Test setup '{}' runs gdb, which meson test does not support here.", setup.name));
        }
        if !setup.wrapper.is_empty() {
            if !wrapper.is_empty() {
                return Err("Conflict: both test setup and command line specify an exe wrapper.".to_string());
            }
            wrapper = setup.wrapper.clone();
        }
        multiplier = multiplier.or(Some(setup.timeout_multiplier as f64));
        env = changed(&env, &setup.env);
    }
    // Like Meson, this lets a test change variables but not unset them.
    let test_env = changed(&env, &test.env);
    env.extend(test_env);
    let found = test.exe_wrapper.first().is_some_and(|program| find_program(program).is_some());
    if found {
        let words: Vec<String> = test.exe_wrapper.iter().map(|word| shell_quote(word)).collect();
        env.insert("MESON_EXE_WRAPPER".into(), words.join(" ").into());
    }
    env.insert("MESON_TEST_ITERATION".into(), iteration.to_string().into());
    let mut default = |name: &str, value: &str| {
        if env.get(OsStr::new(name)).is_none_or(|current| current.is_empty()) {
            env.insert(name.into(), value.into());
        }
    };
    if !options.benchmark {
        // Makes glibc fill freed memory with a byte that varies between runs.
        default("MALLOC_PERTURB_", &(RandomState::new().hash_one(iteration) % 255 + 1).to_string());
    }
    let sanitizer = "halt_on_error=1:abort_on_error=1:print_summary=1";
    default("ASAN_OPTIONS", sanitizer);
    default("UBSAN_OPTIONS", &format!("{sanitizer}:print_stacktrace=1"));
    default("MSAN_OPTIONS", &format!("{sanitizer}:print_stacktrace=1"));
    if wrapper.first().is_some_and(|wrapper| wrapper.contains("valgrind")) {
        default("VALGRIND_OPTS", "--error-exitcode=1");
    }

    let program = &test.command[0];
    if options.no_rebuild && test.built && !Path::new(program).is_file() {
        return Err(format!("The test program '{program}' does not exist. Cannot run tests before building them."));
    }
    if test.machine == Machine::Wrapped {
        if !found {
            let wrapper = test.exe_wrapper.join(" ");
            return Err(format!("The exe_wrapper '{wrapper}' defined in the cross file was not found."));
        }
        wrapper.extend_from_slice(&test.exe_wrapper);
    }
    let gtest_output = (test.protocol == Protocol::Gtest).then(|| {
        let file = format!("{}.xml", test.name);
        let file = test.workdir.as_ref().map_or(file.clone(), |dir| format!("{}/{file}", dir.trim_end_matches('/')));
        format!("--gtest_output=xml:{file}").into()
    });
    let argv = wrapper
        .iter()
        .chain(&test.command)
        .chain(&test.args)
        .chain(&options.test_args)
        .map(OsString::from)
        .collect();
    let timeout = test.timeout as f64 * multiplier.unwrap_or(1.0);
    Ok(Run {
        title: title(test),
        project: test.project.clone(),
        argv: (test.machine != Machine::Foreign).then_some(argv),
        gtest_output,
        env,
        dir: test.workdir.as_ref().map_or(build_dir.to_path_buf(), PathBuf::from),
        timeout: (test.timeout > 0 && timeout > 0.0).then_some(timeout),
        parallel: test.parallel && jobs > 1,
        verbose: (test.verbose || options.verbose) && !options.quiet,
        protocol: test.protocol,
        expected: Expectation { fail: test.expected_fail, exitcode: test.expected_exitcode },
    })
}

/// What a finished test did.
struct Finished {
    start: SystemTime,
    duration: Duration,
    status: i32,
    judgement: Judgement,
    stdout: String,
    stderr: String,
}

enum Event {
    Finished(usize, Box<Finished>),
    Signal(i32),
}

struct Active {
    run: usize,
    /// `None` once it has been cancelled.
    canceller: Option<Canceller>,
}

struct Runner<'a> {
    options: &'a TestOptions,
    jobs: usize,
    runs: Vec<Run>,
    build_dir: PathBuf,
    report: Report,
}

impl Runner<'_> {
    fn run(mut self) -> Result<i32, String> {
        let (events, received) = channel();
        let signals = events.clone();
        let mut listener =
            Signals::new([SIGHUP, SIGINT, SIGTERM]).map_err(|e| format!("Cannot watch for signals: {e}"))?;
        thread::spawn(move || {
            for signal in listener.forever() {
                let _ = signals.send(Event::Signal(signal));
            }
        });

        // Oldest first.
        let mut active: Vec<Active> = Vec::new();
        let mut next = 0;
        let mut stopping = false;
        let mut interrupts: Vec<Instant> = Vec::new();
        loop {
            while !stopping && next < self.runs.len() && self.may_start(next, &active) {
                if self.options.repeat > 1 && self.report.failures() > 0 {
                    stopping = true;
                    break;
                }
                self.report.started(&self.runs[next], next);
                match start(&self.runs[next], next, self.options.split_output, events.clone()) {
                    Ok(canceller) => active.push(Active { run: next, canceller: Some(canceller) }),
                    Err(finished) => self.report.finished(&self.runs[next], next, &finished),
                }
                next += 1;
            }
            if active.is_empty() {
                break;
            }
            let cancel_all = match received.recv().expect("this function holds a sender") {
                Event::Finished(run, finished) => {
                    active.retain(|active| active.run != run);
                    let bad = finished.judgement.result.is_bad();
                    self.report.finished(&self.runs[run], run, &finished);
                    let limit = self.options.maxfail;
                    let reached = limit > 0 && bad && self.report.failures() >= limit;
                    if reached {
                        self.report.expect_interrupts();
                    }
                    reached
                }
                Event::Signal(_) if stopping => false,
                Event::Signal(SIGINT) if getpgrp() == getpid() => {
                    interrupts.push(Instant::now());
                    let burst = interrupts.iter().rev().nth(INTERRUPTS_TO_STOP - 1);
                    if burst.is_some_and(|first| first.elapsed() < Duration::from_secs(1)) {
                        say("WARNING: CTRL-C detected, exiting");
                        true
                    } else if let Some(oldest) = active.iter_mut().find(|active| active.canceller.is_some()) {
                        say(&format!("WARNING: CTRL-C detected, interrupting {}", self.runs[oldest.run].title));
                        cancel(oldest);
                        false
                    } else {
                        say("WARNING: CTRL-C detected, exiting");
                        true
                    }
                }
                Event::Signal(_) => {
                    say("WARNING: Received a signal, exiting");
                    true
                }
            };
            if cancel_all {
                stopping = true;
                active.iter_mut().for_each(cancel);
            }
        }
        let failed = self.report.failed();
        self.report.close(self.options);
        Ok(i32::from(failed))
    }

    /// A test that isn't parallel runs alone, after all the tests before it.
    fn may_start(&self, next: usize, active: &[Active]) -> bool {
        active.is_empty()
            || (active.len() < self.jobs && self.runs[next].parallel && self.runs[active[0].run].parallel)
    }
}

fn cancel(active: &mut Active) {
    if let Some(canceller) = active.canceller.take() {
        canceller.cancel();
    }
}

/// Starts a test, or returns its result when there is nothing to wait for.
fn start(run: &Run, index: usize, split_output: bool, events: Sender<Event>) -> Result<Canceller, Box<Finished>> {
    let start = SystemTime::now();
    let clock = Instant::now();
    let immediate = |status, result, stdout: &str, stderr: String| {
        Box::new(Finished {
            start,
            duration: Duration::ZERO,
            status,
            judgement: Judgement { result, subtests: Vec::new(), errors: Vec::new(), warnings: Vec::new() },
            stdout: stdout.to_string(),
            stderr,
        })
    };
    let Some(mut argv) = run.argv.clone() else {
        let reason = "Not run because cannot execute cross compiled binaries.\n";
        return Err(immediate(SKIP_STATUS, TestResult::Skip, reason, String::new()));
    };
    argv.extend(run.gtest_output.clone());
    let program = Program {
        argv,
        env: run.env.clone(),
        dir: run.dir.clone(),
        timeout: run.timeout.map(|seconds| Duration::try_from_secs_f64(seconds).unwrap_or(Duration::MAX)),
        merge_stderr: !split_output && !run.protocol.parses_output(),
        echo: run.echoes(),
    };
    // Meson stops with a traceback here, and the other tests don't run.
    let running = process::start(program).map_err(|e| {
        immediate(1, TestResult::Error, "", format!("Cannot run the test program: {e}\n"))
    })?;
    let canceller = running.canceller();
    let protocol = run.protocol;
    let expected = Expectation { ..run.expected };
    thread::spawn(move || {
        let Exit { status, killed, stdout, stderr, error } = running.wait();
        let duration = clock.elapsed();
        let stdout = text(&stdout);
        let mut judgement = judge(protocol, &expected, status, killed, &stdout);
        judgement.errors.extend(error);
        let finished = Finished { start, duration, status, judgement, stdout, stderr: text(&stderr) };
        let _ = events.send(Event::Finished(index, Box::new(finished)));
    });
    Ok(canceller)
}

/// Each line as UTF-8, or as Latin-1 if it isn't, ending in a newline.
fn text(output: &[u8]) -> String {
    let mut text = String::with_capacity(output.len() + 1);
    for line in output.split_inclusive(|byte| *byte == b'\n') {
        match std::str::from_utf8(line) {
            Ok(line) => text.push_str(line),
            Err(_) => text.extend(line.iter().copied().map(char::from)),
        }
    }
    if text.contains("\r\n") {
        text = text.replace("\r\n", "\n");
    }
    if !text.is_empty() && !text.ends_with('\n') {
        text.push('\n');
    }
    text
}

#[cfg(test)]
mod tests {
    use super::*;

    fn test(project: &str, name: &str, suites: &[&str]) -> Test {
        Test {
            name: name.into(),
            project: project.into(),
            suites: suites.iter().map(|suite| suite.to_string()).collect(),
            command: vec!["true".into()],
            built: false,
            machine: Machine::Native,
            exe_wrapper: Vec::new(),
            args: Vec::new(),
            depends: Vec::new(),
            env: Vec::new(),
            expected_fail: false,
            expected_exitcode: None,
            timeout: 30,
            workdir: None,
            protocol: Protocol::ExitCode,
            parallel: true,
            verbose: false,
        }
    }

    fn sample() -> TestPlan {
        TestPlan {
            project: "main".into(),
            setups: vec![TestSetup {
                name: "main:quick".into(),
                wrapper: Vec::new(),
                gdb: false,
                timeout_multiplier: 1,
                exclude_suites: vec!["slow".into()],
                env: Vec::new(),
            }],
            tests: vec![
                test("main", "a", &["main"]),
                test("main", "b1", &["main:slow"]),
                test("main", "b2", &["main:slow", "main:net"]),
                test("sub", "a", &["sub:slow"]),
            ],
            ..TestPlan::default()
        }
    }

    fn selected(options: &TestOptions) -> Result<Vec<String>, String> {
        let plan = sample();
        Ok(select(options, &plan, &plan.tests)?.into_iter().map(title).collect())
    }

    fn strings(items: &[&str]) -> Vec<String> {
        items.iter().map(|item| item.to_string()).collect()
    }

    #[test]
    fn suites_select_by_project_and_suite() {
        let all = ["main:a", "slow - main:b1", "slow+net - main:b2", "slow - sub:a"];
        for (suites, expected) in [
            (&["main"][..], &all[..3]),
            (&["slow"], &all[1..]),
            (&[":slow"], &all[1..]),
            (&["sub:slow"], &all[3..]),
            (&["main:slow"], &all[1..3]),
            (&["none"], &[]),
        ] {
            let suites = strings(suites);
            let options = TestOptions { suites: suites.clone(), ..Default::default() };
            assert_eq!(selected(&options).unwrap(), expected, "{suites:?}");
        }
        let without = TestOptions { exclude_suites: strings(&["slow"]), ..Default::default() };
        assert_eq!(selected(&without).unwrap(), all[..1]);
        let quick = TestOptions { setup: Some("main:quick".into()), ..Default::default() };
        assert_eq!(selected(&quick).unwrap(), all[..1]);
        let missing = TestOptions { setup: Some("quick".into()), ..Default::default() };
        assert!(selected(&missing).unwrap_err().contains("not found from project 'sub'"));
    }

    #[test]
    fn names_select_and_a_name_without_a_test_fails() {
        let names = |names: &[&str]| selected(&TestOptions { tests: strings(names), ..Default::default() });
        assert_eq!(names(&["a"]).unwrap(), ["main:a", "slow - sub:a"]);
        assert_eq!(names(&["sub:"]).unwrap(), ["slow - sub:a"]);
        assert_eq!(names(&["main:b[!1]", "main:b1"]).unwrap(), ["slow - main:b1", "slow+net - main:b2"]);
        assert!(names(&["a", "typo"]).unwrap_err().contains("*:typo"));
        let exclude = |name: &str| selected(&TestOptions { exclude: strings(&[name]), ..Default::default() }).unwrap();
        assert_eq!(exclude("a").len(), 3);
        assert_eq!(exclude("a").last().unwrap(), "slow - sub:a");
        assert_eq!(exclude("sub:a").len(), 3);
        let slice = |slice| selected(&TestOptions { slice: Some(slice), ..Default::default() });
        assert_eq!(slice((2, 3)).unwrap(), ["slow - main:b1"]);
        assert_eq!(slice((1, 3)).unwrap(), ["main:a", "slow - sub:a"]);
        assert!(slice((1, 5)).is_err());
    }

    #[test]
    fn globs() {
        for (pattern, text, expected) in [
            ("*", "", true),
            ("a*c", "abbc", true),
            ("a*c", "abb", false),
            ("a?c", "abc", true),
            ("?", "", false),
            ("[a-c]x", "bx", true),
            ("[!a-c]x", "bx", false),
            ("[]]", "]", true),
            ("[a", "[a", true),
            ("A", "a", false),
        ] {
            assert_eq!(glob(pattern, text), expected, "{pattern} {text}");
        }
    }

    #[test]
    fn output_is_decoded_line_by_line() {
        assert_eq!(text(b"\xc3\xa9\r\n\xe9"), "é\né\n");
        assert_eq!(text(b""), "");
    }
}
