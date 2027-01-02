use std::collections::{BTreeSet, HashSet};

use crate::graph::State;

use super::{inputs, outputs, rule_name, suggest};

pub(super) fn run(state: &State, args: &[String]) -> Result<u8, String> {
    match args.first().map(String::as_str) {
        Some("all") => {
            for edge in &state.edges {
                for path in outputs(edge) {
                    println!("{path}: {}", rule_name(state, edge));
                }
            }
        }
        Some("rule") => match args.get(1).map(String::as_str) {
            Some(rule) if !rule.is_empty() => {
                let paths: BTreeSet<_> = state.edges.iter()
                    .filter(|edge| rule_name(state, edge) == rule)
                    .flat_map(outputs)
                    .collect();
                for path in paths {
                    println!("{path}");
                }
            }
            _ => {
                for path in state.edges.iter().flat_map(inputs) {
                    if !state.producers.contains_key(path) {
                        println!("{path}");
                    }
                }
            }
        },
        None | Some("depth") => {
            let depth = args.get(1).map_or(1, |value| parse_depth(value));
            return list_depth(state, depth);
        }
        Some(mode) => {
            let suggestion = suggest(mode, ["rule", "depth", "all"]);
            return Err(format!("error: unknown target tool mode '{mode}'{suggestion}"));
        }
    }
    Ok(0)
}

fn parse_depth(value: &str) -> usize {
    let value = value.trim_start();
    let value = value.strip_prefix('+').unwrap_or(value);
    let digits = value.bytes().take_while(u8::is_ascii_digit).count();
    value[..digits].parse().unwrap_or(0)
}

fn list_depth(state: &State, depth: usize) -> Result<u8, String> {
    let used: HashSet<_> = state.edges.iter().flat_map(inputs).collect();
    let roots: Vec<_> = state.edges.iter().flat_map(outputs)
        .filter(|path| !used.contains(path))
        .collect();
    if roots.is_empty() && !state.edges.is_empty() {
        return Err("error: could not determine root nodes of build graph".into());
    }
    let mut stack: Vec<_> = roots.into_iter().rev().map(|path| (path, 0, false)).collect();
    let mut ancestors = HashSet::new();
    while let Some((path, indent, done)) = stack.pop() {
        if done {
            ancestors.remove(path);
            continue;
        }
        let padding = indent * 2;
        if let Some(&index) = state.producers.get(path) {
            let edge = &state.edges[index];
            println!("{:padding$}{path}: {}", "", rule_name(state, edge));
            if (depth == 0 || indent + 1 < depth) && ancestors.insert(path) {
                stack.push((path, indent, true));
                stack.extend(inputs(edge).rev().map(|input| (input, indent + 1, false)));
            }
        } else {
            println!("{:padding$}{path}", "");
        }
    }
    Ok(0)
}
