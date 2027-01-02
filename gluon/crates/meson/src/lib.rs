#![allow(dead_code, unused_imports, unused_variables, unused_mut, unused_assignments, unknown_lints, suspicious_double_ref_op)]

pub const VERSION: &str = "1.12.1";

#[macro_use]
mod cli_names;
pub mod ast;
pub mod backend;
pub mod builtins;
mod check_args;
pub mod cli;
mod command_templates;
pub mod help;
pub mod compiler;
pub mod compilers;
pub mod dependencies;
mod pkgconfig;
mod file_hash;
mod function_attributes;
pub mod elf;
pub mod install;
pub mod install_options;
pub mod internal;
pub mod interpreter;
pub mod lexer;
pub mod modules;
pub mod mtest;
pub mod objects;
pub mod options;
pub mod parser;
mod symbol_extractor;
pub mod vm;
pub mod wrap;

pub use cli::Cli;

mod tool_path;
