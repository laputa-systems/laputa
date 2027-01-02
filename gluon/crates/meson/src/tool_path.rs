//! Locate requested native tools without spawning a platform `which`.

use std::ffi::OsStr;
use std::path::{Path, PathBuf};

pub(crate) fn find(program: &OsStr, search: Option<&OsStr>) -> Option<PathBuf> {
    if program.is_empty() {
        return None;
    }
    let path = Path::new(program);
    if path.is_absolute() || path.parent().is_some_and(|parent| !parent.as_os_str().is_empty()) {
        return executable(path).then(|| path.to_path_buf());
    }
    std::env::split_paths(search?)
        .map(|dir| if dir.as_os_str().is_empty() { PathBuf::from(".") } else { dir })
        .map(|dir| dir.join(program))
        .find(|candidate| executable(candidate))
}

#[cfg(unix)]
fn executable(path: &Path) -> bool {
    use rustix::fs::{Access, AtFlags, CWD, accessat};
    path.is_file() && accessat(CWD, path, Access::EXEC_OK, AtFlags::EACCESS).is_ok()
}

#[cfg(not(unix))]
fn executable(path: &Path) -> bool {
    path.is_file()
}
