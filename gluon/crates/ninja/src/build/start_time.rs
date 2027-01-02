//! Command start times on the clock that dates the build's files.
//!
//! File times can come from a coarser clock than `SystemTime::now`, or from
//! another machine. Writing an empty file and reading its time, as Ninja does,
//! gives a start that compares correctly with the inputs and outputs.

use std::fs::{self, File};
use std::io;
use std::time::SystemTime;

const LOCK_FILE: &str = ".ninja_lock";

/// Removes the file it wrote when the build ends.
#[derive(Default)]
pub(super) struct StartTimes {
    written: bool,
}

impl StartTimes {
    /// `None` if the file cannot be written or read back.
    pub(super) fn now(&mut self) -> Option<SystemTime> {
        let read = |file: io::Result<File>| file?.metadata()?.modified();
        let file = File::create(LOCK_FILE);
        self.written |= file.is_ok();
        read(file).ok()
    }
}

impl Drop for StartTimes {
    fn drop(&mut self) {
        if self.written {
            let _ = fs::remove_file(LOCK_FILE);
        }
    }
}
