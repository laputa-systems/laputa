//! Stops the running commands when SIGINT, SIGTERM or SIGHUP arrives.

use rustix::io::Errno;
use rustix::process::{Pid, Signal, WaitId, WaitIdOptions, kill_process_group, waitid};
use signal_hook::consts::{SIGHUP, SIGINT, SIGTERM};
use signal_hook::iterator::Signals;
use std::io;
use std::os::unix::process::CommandExt;
use std::process::{Command, Output, Stdio};
use std::sync::{Condvar, Mutex, MutexGuard, OnceLock};
use std::thread;

struct Build {
    /// Wakes the scheduler. Present while a [`Watch`] exists.
    wake: Option<Box<dyn Fn() + Send>>,
    signal: Option<Signal>,
    /// Commands being spawned, which are not in `running` yet.
    starting: usize,
    /// Each command leads its own process group.
    running: Vec<Pid>,
}

static BUILD: Mutex<Build> = Mutex::new(Build { wake: None, signal: None, starting: 0, running: Vec::new() });
static STARTED: Condvar = Condvar::new();

fn build() -> MutexGuard<'static, Build> {
    BUILD.lock().unwrap()
}

/// Turns the signals into an interrupted build for as long as it exists.
/// Without one they end the process as usual.
pub(super) struct Watch(());

impl Watch {
    pub(super) fn start(wake: impl Fn() + Send + 'static) -> Result<Self, String> {
        static LISTENER: OnceLock<Result<(), String>> = OnceLock::new();
        LISTENER
            .get_or_init(|| {
                let mut signals =
                    Signals::new([SIGHUP, SIGINT, SIGTERM]).map_err(|e| format!("watching for signals: {e}"))?;
                thread::spawn(move || signals.forever().for_each(interrupt));
                Ok(())
            })
            .clone()?;
        build().wake = Some(Box::new(wake));
        Ok(Self(()))
    }

    pub(super) fn interrupted(&self) -> bool {
        build().signal.is_some()
    }

    /// Waits for every signalled command to exit. It does not wait for a
    /// background process that keeps the command's output open.
    pub(super) fn wait_for_commands(&self) {
        let mut build = STARTED.wait_while(build(), |build| build.starting > 0).unwrap();
        let running = std::mem::take(&mut build.running);
        drop(build);
        for command in running {
            let exited = WaitIdOptions::EXITED | WaitIdOptions::NOWAIT;
            while waitid(WaitId::Pid(command), exited).is_err_and(|e| e == Errno::INTR) {}
        }
    }
}

impl Drop for Watch {
    fn drop(&mut self) {
        let mut build = build();
        build.wake = None;
        build.signal = None;
    }
}

fn interrupt(number: i32) {
    let mut build = build();
    if build.wake.is_none() {
        drop(build);
        let _ = signal_hook::low_level::emulate_default_handler(number);
        return;
    }
    if build.signal.is_some() {
        return;
    }
    let signal = match number {
        SIGINT => Signal::INT,
        SIGTERM => Signal::TERM,
        _ => Signal::HUP,
    };
    build.signal = Some(signal);
    for command in &build.running {
        let _ = kill_process_group(*command, signal);
    }
    if let Some(wake) = &build.wake {
        wake();
    }
}

/// Runs `command` in its own process group and collects its output. Refuses
/// to start it once the build is interrupted.
pub(super) fn output(command: &mut Command) -> io::Result<Output> {
    command.process_group(0).stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::piped());
    {
        let mut build = build();
        if build.signal.is_some() {
            return Err(io::ErrorKind::Interrupted.into());
        }
        build.starting += 1;
    }
    let spawned = command.spawn();
    let mut build = build();
    build.starting -= 1;
    STARTED.notify_all();
    let child = spawned?;
    let group = Pid::from_child(&child);
    build.running.push(group);
    if let Some(signal) = build.signal {
        let _ = kill_process_group(group, signal);
    }
    drop(build);
    let output = child.wait_with_output();
    self::build().running.retain(|running| *running != group);
    output
}
