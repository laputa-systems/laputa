use std::collections::{BTreeSet, HashMap, HashSet};
use std::ffi::OsStr;

use crate::build::dyndep;
use crate::graph::{Edge, State};
use state::depfile::canonical_path;
use state::deps_log::DepsLog;

use super::{inputs, outputs, rule_name, suggest};

#[derive(Default)]
struct Uses {
    inputs: Vec<usize>,
    validations: Vec<usize>,
}

pub(super) fn run(state: &State, args: &[String]) -> Result<u8, String> {
    if args.is_empty() {
        return Err("error: expected a target to query".into());
    }
    let deps_path = std::path::Path::new(state.bindings.get("builddir").map_or("", String::as_str))
        .join(".ninja_deps");
    let deps = DepsLog::load(&deps_path.to_string_lossy());
    let mut uses = HashMap::<String, Uses>::new();
    for (index, edge) in state.edges.iter().enumerate() {
        for path in inputs(edge) {
            uses.entry(path.to_owned()).or_default().inputs.push(index);
        }
        for path in &edge.validations {
            uses.entry(path.clone()).or_default().validations.push(index);
        }
    }

    let mut producers = state.producers.clone();
    let mut loaded = HashSet::new();
    let mut updated = HashMap::<usize, Edge>::new();
    for arg in args {
        if arg.is_empty() {
            return Err("error: empty path".into());
        }
        let path = String::from_utf8_lossy(&canonical_path(arg.as_bytes().into())).into_owned();
        let target = path.strip_suffix('^').unwrap_or(&path);
        if !producers.contains_key(target) && !uses.contains_key(target) &&
            !deps.paths().any(|path| path == target)
        {
            let suggestion = match target {
                "clean" => ", did you mean 'ninja -t clean'?".to_owned(),
                "help" => ", did you mean 'ninja -h'?".to_owned(),
                _ => {
                    let paths: BTreeSet<_> = producers.keys().chain(uses.keys())
                        .map(String::as_str).chain(deps.paths().filter_map(OsStr::to_str)).collect();
                    suggest(target, paths)
                }
            };
            return Err(format!("error: unknown target '{target}'{suggestion}"));
        }
        let target = if target != path {
            uses.get(target)
                .and_then(|usage| usage.inputs.first())
                .and_then(|index| outputs(updated.get(index).unwrap_or(&state.edges[*index])).next())
                .or_else(|| deps.first_dependent(target))
                .ok_or_else(|| format!("error: '{target}' has no out edge"))?
                .to_owned()
        } else {
            path
        };

        println!("{target}:");
        if let Some(&index) = producers.get(&target) {
            if let Some(path) = state.edges[index].dyndep.as_deref()
                && loaded.insert(path)
                && let Err(error) = load_dyndep(path, state, &mut updated, &mut producers, &mut uses)
            {
                eprintln!("ninja: warning: {error}\n");
            }
            let edge = updated.get(&index).unwrap_or(&state.edges[index]);
            println!("  input: {}", rule_name(state, edge));
            for (paths, prefix) in [
                (&edge.inputs, ""), (&edge.implicit_inputs, "| "), (&edge.order_only_inputs, "|| "),
            ] {
                for path in paths {
                    println!("    {prefix}{path}");
                }
            }
            if !edge.validations.is_empty() {
                println!("  validations:");
                for path in &edge.validations {
                    println!("    {path}");
                }
            }
        }
        println!("  outputs:");
        if let Some(usage) = uses.get(&target) {
            for (edges, heading) in [(&usage.inputs, None), (&usage.validations, Some("  validation for:"))] {
                if !edges.is_empty() {
                    if let Some(heading) = heading {
                        println!("{heading}");
                    }
                    for index in edges {
                        for path in outputs(updated.get(index).unwrap_or(&state.edges[*index])) {
                            println!("    {path}");
                        }
                    }
                }
            }
        }
    }
    Ok(0)
}

fn load_dyndep(
    path: &str,
    state: &State,
    updated: &mut HashMap<usize, Edge>,
    producers: &mut HashMap<String, usize>,
    uses: &mut HashMap<String, Uses>,
) -> Result<(), String> {
    let source = std::fs::read_to_string(path).map_err(|error| {
        let detail = error.to_string();
        let detail = detail.split_once(" (os error ").map_or(detail.as_str(), |(message, _)| message);
        format!("loading '{path}': {detail}")
    })?;
    let file = dyndep::parse(&source)?;
    for (index, edge) in state.edges.iter().enumerate() {
        if edge.dyndep.as_deref() != Some(path) {
            continue;
        }
        let Some(entry) = file.entry_for(&edge.outputs) else {
            return Err(format!("'{}' not mentioned in its dyndep file '{path}'", edge.outputs[0]));
        };
        let edge = updated.entry(index).or_insert_with(|| edge.clone());
        for output in &entry.implicit_outputs {
            if producers.contains_key(output) {
                return Err(format!("multiple rules generate {output}"));
            }
            producers.insert(output.clone(), index);
            edge.implicit_outputs.push(output.clone());
        }
        for input in &entry.implicit_inputs {
            uses.entry(input.clone()).or_default().inputs.push(index);
            edge.implicit_inputs.push(input.clone());
        }
    }
    Ok(())
}
