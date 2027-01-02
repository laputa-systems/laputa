//! Built-in ninja subtools (`-t <name>`).
//!
//! Each tool lives in its own submodule. Dispatch happens here.

mod clean;
mod compdb;
mod compdb_data;
mod compdb_targets;
mod graph_json;
mod inputs;
mod multi_inputs;
mod query;
mod recompact;
mod targets;

pub use compdb_data::render_rules as render_compdb_rules;

use crate::cli::Options;
use crate::graph::{Edge, State};

pub fn run(name: &str, state: &State, opts: &Options) -> Result<u8, String> {
    match name {
        cli_command_recompact!() | cli_command_restat!() => recompact::run(),
        cli_command_inputs!() => inputs::run(state, &opts.tool_args),
        cli_command_multi_inputs!() => multi_inputs::run(state, &opts.tool_args),
        cli_command_compdb!() => compdb::run(state, &opts.tool_args),
        cli_command_compdb_targets!() => compdb_targets::run(state, &opts.tool_args),
        cli_command_graph_json!() => graph_json::run(state, &opts.tool_args),
        cli_command_clean!() => clean::run(state, &opts.tool_args),
        cli_command_query!() => query::run(state, &opts.tool_args),
        cli_command_targets!() => targets::run(state, &opts.tool_args),
        other => Err(format!("unknown tool: {other}")),
    }
}

fn outputs(edge: &Edge) -> impl DoubleEndedIterator<Item = &str> {
    edge.outputs.iter().chain(&edge.implicit_outputs).map(String::as_str)
}

fn inputs(edge: &Edge) -> impl DoubleEndedIterator<Item = &str> {
    edge.inputs
        .iter()
        .chain(&edge.implicit_inputs)
        .chain(&edge.order_only_inputs)
        .map(String::as_str)
}

fn rule_name<'a>(state: &'a State, edge: &'a Edge) -> &'a str {
    state.rules.get(&edge.rule).map_or(edge.rule.as_str(), |rule| &rule.name)
}

fn suggest<'a>(word: &str, choices: impl IntoIterator<Item = &'a str>) -> String {
    choices
        .into_iter()
        .filter_map(|choice| {
            if word.len().abs_diff(choice.len()) > 3 {
                return None;
            }
            let mut row: Vec<_> = (0..=word.len()).collect();
            for (i, c) in choice.bytes().enumerate() {
                let mut diagonal = row[0];
                row[0] = i + 1;
                for (j, w) in word.bytes().enumerate() {
                    let above = row[j + 1];
                    row[j + 1] = (diagonal + usize::from(c != w))
                        .min(above + 1)
                        .min(row[j] + 1);
                    diagonal = above;
                }
            }
            let distance = row[word.len()];
            (distance <= 3).then_some((distance, choice))
        })
        .min_by_key(|(distance, _)| *distance)
        .map_or_else(String::new, |(_, choice)| format!(", did you mean '{choice}'?"))
}
