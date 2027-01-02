//! Modification times as Ninja's nodes keep them.
//!
//! Every file the plan names is read once, before the first command runs, and
//! read again only when a command that writes it has finished. A change that
//! any other command makes is left for the next build to notice.

use super::deps_log::DepsLog;
use crate::graph::Edge;
use std::collections::HashMap;
use std::ffi::OsStr;
use std::rc::Rc;
use std::time::SystemTime;

#[derive(Clone, Copy)]
pub(super) struct FileId(usize);

struct File {
    path: Rc<OsStr>,
    mtime: Option<SystemTime>,
}

#[derive(Default)]
pub(super) struct Files {
    ids: HashMap<Rc<OsStr>, FileId>,
    files: Vec<File>,
    /// The file behind each path number of the deps log.
    logged: Vec<Option<FileId>>,
}

impl Files {
    pub(super) fn id(&mut self, path: impl AsRef<OsStr>) -> FileId {
        let path = path.as_ref();
        if let Some(&id) = self.ids.get(path) {
            return id;
        }
        let id = FileId(self.files.len());
        let shared = Rc::<OsStr>::from(path);
        self.files.push(File { path: shared.clone(), mtime: read_mtime(path) });
        self.ids.insert(shared, id);
        id
    }

    /// The file that the deps log numbers `dep`. The log only appends paths,
    /// so its numbers stay valid while edges record new ones.
    pub(super) fn logged(&mut self, deps_log: &DepsLog, dep: u32) -> FileId {
        let index = dep as usize;
        if let Some(&Some(id)) = self.logged.get(index) {
            return id;
        }
        let id = self.id(deps_log.path(dep));
        self.logged.resize(self.logged.len().max(index + 1), None);
        self.logged[index] = Some(id);
        id
    }

    pub(super) fn read_edge(&mut self, edge: &Edge) {
        for path in edge.inputs.iter().chain(&edge.implicit_inputs).chain(&edge.outputs).chain(&edge.implicit_outputs) {
            self.id(path);
        }
    }

    pub(super) fn path(&self, id: FileId) -> &OsStr {
        &self.files[id.0].path
    }

    pub(super) fn mtime(&self, id: FileId) -> Option<SystemTime> {
        self.files[id.0].mtime
    }

    pub(super) fn mtime_of(&mut self, path: impl AsRef<OsStr>) -> Option<SystemTime> {
        let id = self.id(path);
        self.mtime(id)
    }

    /// Read the time of a file that a finished command may have written.
    pub(super) fn reread(&mut self, path: impl AsRef<OsStr>) -> Option<SystemTime> {
        let id = self.id(path);
        let file = &mut self.files[id.0];
        file.mtime = read_mtime(&file.path);
        file.mtime
    }
}

/// Values that belong to files, found by number.
pub(super) struct PerFile<T>(Vec<Option<T>>);

impl<T: Copy> PerFile<T> {
    pub(super) fn new() -> Self {
        Self(Vec::new())
    }

    pub(super) fn get_or_insert_with(&mut self, id: FileId, value: impl FnOnce() -> T) -> T {
        if self.0.len() <= id.0 {
            self.0.resize(id.0 + 1, None);
        }
        *self.0[id.0].get_or_insert_with(value)
    }
}

pub(super) fn read_mtime(path: &OsStr) -> Option<SystemTime> {
    std::fs::metadata(path).ok().and_then(|metadata| metadata.modified().ok())
}
