//! Build orchestration. Log and deps state live in the `state` crate and are
//! re-exported here.

pub use state::depfile;
pub use state::deps_log;
pub use state::log;
mod command;
pub(crate) mod dyndep;
mod expand;
mod files;
mod interrupt;
mod jobserver;
pub mod plan;
mod runner;
mod start_time;

pub use expand::expand_in_edge as expand_in_edge_pub;
pub(crate) use expand::{edge_binding, is_generator, shell_path};
pub(crate) use runner::run_selection;
pub use runner::{RunReport, run, run_targets};
