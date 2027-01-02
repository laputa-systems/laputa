//! Runs one test program, with a time limit, in a process group of its own.

use std::ffi::OsString;
use std::io::{self, PipeReader, Read, Write};
use std::os::unix::process::{CommandExt, ExitStatusExt};
use std::path::PathBuf;
use std::process::{Child, Command, Stdio};
use std::sync::mpsc::{Receiver, RecvTimeoutError, Sender, channel};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use rustix::io::Errno;
use rustix::process::{Pid, Signal, WaitId, WaitIdOptions, kill_process_group, waitid};

use super::outcome::TestResult;
use super::plan::Environment;

/// How long a test may take to clean up after SIGTERM.
const TERMINATE_GRACE: Duration = Duration::from_millis(500);
/// How long to wait for the kernel after SIGKILL.
const KILL_GRACE: Duration = Duration::from_secs(2);
/// How long to wait for output that a process outside the group may hold open.
const OUTPUT_GRACE: Duration = Duration::from_millis(100);

pub struct Program {
    pub argv: Vec<OsString>,
    pub env: Environment,
    pub dir: PathBuf,
    pub timeout: Option<Duration>,
    pub merge_stderr: bool,
    /// Copy the output to stdout as it arrives.
    pub echo: bool,
}

pub struct Exit {
    /// The exit status, or the negated number of the signal that ended it.
    pub status: i32,
    /// Set when the runner ended the test.
    pub killed: Option<TestResult>,
    pub stdout: Vec<u8>,
    pub stderr: Vec<u8>,
    pub error: Option<String>,
}

enum Note {
    Exited,
    /// Every process that held one of the output pipes has closed it.
    Closed,
    Cancel,
}

/// Stops a running test.
#[derive(Clone)]
pub struct Canceller(Sender<Note>);

impl Canceller {
    pub fn cancel(&self) {
        let _ = self.0.send(Note::Cancel);
    }
}

pub struct Running {
    child: Child,
    group: Pid,
    notes: Receiver<Note>,
    canceller: Canceller,
    stdout: Arc<Mutex<Vec<u8>>>,
    stderr: Arc<Mutex<Vec<u8>>>,
    open_pipes: usize,
    exited: bool,
    deadline: Option<Instant>,
}

pub fn start(program: Program) -> io::Result<Running> {
    let deadline = program.timeout.and_then(|timeout| Instant::now().checked_add(timeout));
    let (stdout, stdout_writer) = io::pipe()?;
    let (stderr, stderr_writer) = if program.merge_stderr {
        (None, stdout_writer.try_clone()?)
    } else {
        let (reader, writer) = io::pipe()?;
        (Some(reader), writer)
    };
    let mut command = Command::new(&program.argv[0]);
    command
        .args(&program.argv[1..])
        .env_clear()
        .envs(&program.env)
        .current_dir(&program.dir)
        .process_group(0)
        .stdin(Stdio::null())
        .stdout(stdout_writer)
        .stderr(stderr_writer);
    let child = command.spawn()?;
    // The command owns the parent's copies of the writers.
    drop(command);

    let group = Pid::from_child(&child);
    let (sender, notes) = channel();
    let exited = sender.clone();
    thread::spawn(move || {
        // Leaves the process unreaped, so that its group number stays taken.
        let options = WaitIdOptions::EXITED | WaitIdOptions::NOWAIT;
        while waitid(WaitId::Pid(group), options).is_err_and(|e| e == Errno::INTR) {}
        let _ = exited.send(Note::Exited);
    });
    let collect = |pipe: PipeReader| {
        let output = Arc::new(Mutex::new(Vec::new()));
        let (copy, closed) = (output.clone(), sender.clone());
        thread::spawn(move || {
            read_output(pipe, &copy, program.echo);
            let _ = closed.send(Note::Closed);
        });
        output
    };
    let open_pipes = 1 + usize::from(stderr.is_some());
    let stdout = collect(stdout);
    let stderr = stderr.map(collect).unwrap_or_default();
    Ok(Running { child, group, notes, canceller: Canceller(sender), stdout, stderr, open_pipes, exited: false, deadline })
}

fn read_output(mut pipe: PipeReader, output: &Mutex<Vec<u8>>, echo: bool) {
    let mut buffer = [0; 8192];
    loop {
        match pipe.read(&mut buffer) {
            Ok(0) => return,
            Ok(count) => {
                output.lock().unwrap().extend_from_slice(&buffer[..count]);
                if echo {
                    let mut terminal = io::stdout().lock();
                    let _ = terminal.write_all(&buffer[..count]).and_then(|()| terminal.flush());
                }
            }
            Err(e) if e.kind() == io::ErrorKind::Interrupted => {}
            Err(_) => return,
        }
    }
}

impl Running {
    pub fn canceller(&self) -> Canceller {
        self.canceller.clone()
    }

    /// Waits until the program has exited and its output is closed, the time
    /// is up, or it is cancelled. In the last two cases nothing of its process
    /// group is left afterwards.
    pub fn wait(mut self) -> Exit {
        let killed = loop {
            if self.finished() {
                break None;
            }
            match self.next_note(self.deadline) {
                Ok(Note::Cancel) => break Some(TestResult::Interrupt),
                Err(RecvTimeoutError::Timeout) => break Some(TestResult::Timeout),
                _ => {}
            }
        };
        if killed.is_some() {
            self.kill();
        }
        let status = self.exited.then(|| self.child.wait());
        let (status, error) = match status {
            Some(Ok(status)) => (status.code().or(status.signal().map(|signal| -signal)).unwrap_or(0), None),
            Some(Err(e)) => (0, Some(format!("Cannot read the exit status: {e}"))),
            None => (0, Some("Test process could not be killed.".to_string())),
        };
        let take = |output: &Mutex<Vec<u8>>| std::mem::take(&mut *output.lock().unwrap());
        Exit { status, killed, stdout: take(&self.stdout), stderr: take(&self.stderr), error }
    }

    fn finished(&self) -> bool {
        self.exited && self.open_pipes == 0
    }

    fn next_note(&mut self, deadline: Option<Instant>) -> Result<Note, RecvTimeoutError> {
        let note = match deadline {
            Some(deadline) => self.notes.recv_timeout(deadline.saturating_duration_since(Instant::now()))?,
            None => self.notes.recv().map_err(|_| RecvTimeoutError::Disconnected)?,
        };
        match note {
            Note::Exited => self.exited = true,
            Note::Closed => self.open_pipes -= 1,
            Note::Cancel => {}
        }
        Ok(note)
    }

    fn wait_until(&mut self, limit: Duration, done: impl Fn(&Self) -> bool) {
        let deadline = Instant::now().checked_add(limit);
        while !done(self) && self.next_note(deadline).is_ok() {}
    }

    /// Ends the process group: SIGTERM first, so that it can clean up, then
    /// SIGKILL for whatever is left, also when the program itself has exited.
    fn kill(&mut self) {
        let _ = kill_process_group(self.group, Signal::TERM);
        self.wait_until(TERMINATE_GRACE, Self::finished);
        let _ = kill_process_group(self.group, Signal::KILL);
        self.wait_until(KILL_GRACE, |running| running.exited);
        self.wait_until(OUTPUT_GRACE, Self::finished);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use rustix::process::test_kill_process;

    fn shell(script: &str, timeout: Option<u64>) -> Program {
        Program {
            argv: ["/bin/sh", "-c", script].map(OsString::from).to_vec(),
            env: Environment::from([("PATH".into(), "/usr/bin:/bin".into())]),
            dir: "/".into(),
            timeout: timeout.map(Duration::from_millis),
            merge_stderr: false,
            echo: false,
        }
    }

    fn pid(text: &[u8]) -> Pid {
        Pid::from_raw(String::from_utf8_lossy(text).trim().parse().unwrap()).unwrap()
    }

    fn gone(pid: Pid) -> bool {
        // An orphan stays a zombie until init reaps it.
        (0..200).any(|_| {
            let stopped = test_kill_process(pid).is_err()
                || std::fs::read_to_string(format!("/proc/{}/stat", pid.as_raw_nonzero()))
                    .is_ok_and(|stat| stat.rsplit(") ").next().is_some_and(|rest| rest.starts_with('Z')));
            if !stopped {
                thread::sleep(Duration::from_millis(10));
            }
            stopped
        })
    }

    #[test]
    fn collects_the_status_and_both_streams() {
        let exit = start(shell("echo out; echo err >&2; exit 3", None)).unwrap().wait();
        assert_eq!((exit.status, exit.killed), (3, None));
        assert_eq!((exit.stdout.as_slice(), exit.stderr.as_slice()), (&b"out\n"[..], &b"err\n"[..]));
        let merged = Program { merge_stderr: true, ..shell("echo out; echo err >&2; kill -9 $$", None) };
        let exit = start(merged).unwrap().wait();
        assert_eq!((exit.status, exit.stdout.as_slice(), exit.stderr.len()), (-9, &b"out\nerr\n"[..], 0));
        assert!(start(Program { argv: vec!["/missing".into()], ..shell("", None) }).is_err());
    }

    #[test]
    fn a_timeout_kills_the_whole_group() {
        // The grandchild ignores SIGTERM and does not hold the output open.
        let script = "(trap '' TERM; exec sleep 60 >/dev/null 2>&1) & echo $!; sleep 60";
        let exit = start(shell(script, Some(200))).unwrap().wait();
        assert_eq!((exit.status, exit.killed), (-15, Some(TestResult::Timeout)));
        assert!(gone(pid(&exit.stdout)));
    }

    #[test]
    fn a_background_process_that_holds_the_output_times_out() {
        let exit = start(shell("sleep 60 & echo $!", Some(200))).unwrap().wait();
        assert_eq!((exit.status, exit.killed), (0, Some(TestResult::Timeout)));
        assert!(gone(pid(&exit.stdout)));
    }

    #[test]
    fn a_program_can_clean_up_after_sigterm() {
        let script = "trap 'echo cleaned; exit 3' TERM; while :; do sleep 0.05; done";
        let exit = start(shell(script, Some(200))).unwrap().wait();
        assert_eq!((exit.status, exit.killed), (3, Some(TestResult::Timeout)));
        assert_eq!(exit.stdout, b"cleaned\n");
    }

    #[test]
    fn a_program_that_ignores_sigterm_is_killed() {
        let exit = start(shell("trap '' TERM; while :; do sleep 0.05; done", Some(100))).unwrap().wait();
        assert_eq!((exit.status, exit.killed), (-9, Some(TestResult::Timeout)));
    }

    #[test]
    fn cancelling_interrupts() {
        let running = start(shell("sleep 60", None)).unwrap();
        running.canceller().cancel();
        assert_eq!(running.wait().killed, Some(TestResult::Interrupt));
    }
}
