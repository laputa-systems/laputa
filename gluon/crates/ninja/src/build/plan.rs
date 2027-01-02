//! Target resolution + dependency-order scheduling.
//!
//! Produces a topological order over the edges needed to satisfy the
//! requested build targets. Phony edges are kept in the plan so the
//! runner can correctly count them as "done" without dispatching work.

use crate::cli::Options;
use crate::graph::State;
use std::collections::{HashMap, HashSet};

/// Pick which targets to build:
///   1. explicit CLI targets, if any
///   2. else `default` statements
///   3. else every output node not consumed as input (the "root" set)
pub fn resolve_targets(state: &State, opts: &Options) -> Vec<String> {
    if !opts.targets.is_empty() {
        return opts.targets.clone();
    }
    if !state.defaults.is_empty() {
        return state.defaults.clone();
    }
    let mut consumed = HashSet::new();
    for e in &state.edges {
        for i in e
            .inputs
            .iter()
            .chain(&e.implicit_inputs)
            .chain(&e.order_only_inputs)
        {
            consumed.insert(i.clone());
        }
    }
    let mut roots = Vec::new();
    for e in &state.edges {
        for o in &e.outputs {
            if !consumed.contains(o) {
                roots.push(o.clone());
            }
        }
    }
    roots
}

/// Topologically order the edges needed to produce `targets`. Returns
/// edge indices; phony edges are kept (the runner skips dispatch for
/// them) so accounting and dependency wiring stay consistent.
pub fn build_plan(state: &State, targets: &[String]) -> Result<Vec<usize>, String> {
    build_plan_with_producers(state, targets, &state.producers, |_| Ok(Vec::new()))
}

/// `recorded` names the outputs of other edges that an edge's depfile reported.
/// It is asked once for each edge, before that edge joins the order.
pub(super) fn build_plan_with_producers<'a>(
    state: &'a State,
    targets: &'a [String],
    producers: &'a HashMap<String, usize>,
    recorded: impl FnMut(usize) -> Result<Vec<&'a str>, String>,
) -> Result<Vec<usize>, String> {
    let mut planner = Planner {
        state,
        producers,
        recorded,
        order: Vec::new(),
        visits: vec![Visit::Pending; state.edges.len()],
        stack: Vec::new(),
    };
    for target in targets {
        planner.visit(target)?;
    }
    // Validations are additional top-level work selected by any edge in
    // the transitive dependency graph, not inputs of that edge. Add them
    // only after their requesting edge has left the recursion stack: a
    // validation may itself depend on the artifact it validates.
    let mut cursor = 0;
    while cursor < planner.order.len() {
        for validation in &state.edges[planner.order[cursor]].validations {
            planner.visit(validation)?;
        }
        cursor += 1;
    }
    Ok(planner.order)
}

#[derive(Clone, Copy, PartialEq)]
enum Visit {
    Pending,
    OnStack,
    Done,
}

struct Planner<'a, R> {
    state: &'a State,
    producers: &'a HashMap<String, usize>,
    recorded: R,
    order: Vec<usize>,
    visits: Vec<Visit>,
    /// The outputs being visited, each with the edge that makes it.
    stack: Vec<(usize, &'a str)>,
}

impl<'a, R: FnMut(usize) -> Result<Vec<&'a str>, String>> Planner<'a, R> {
    fn visit(&mut self, target: &'a str) -> Result<(), String> {
        let Some(&idx) = self.producers.get(target) else {
            return Ok(()); // source file
        };
        match self.visits[idx] {
            Visit::Pending => {}
            Visit::OnStack => return Err(self.cycle(idx, target)),
            Visit::Done => return Ok(()),
        }
        self.visits[idx] = Visit::OnStack;
        self.stack.push((idx, target));
        let edge = &self.state.edges[idx];
        let recorded = (self.recorded)(idx)?;
        for input in edge.inputs.iter().chain(&edge.implicit_inputs) {
            self.visit(input)?;
        }
        for input in recorded {
            self.visit(input)?;
        }
        // The dyndep file (if any) must be produced before this edge runs,
        // so include its producer in the plan as a real dependency.
        for input in edge.order_only_inputs.iter().chain(&edge.dyndep) {
            self.visit(input)?;
        }
        self.stack.pop();
        self.visits[idx] = Visit::Done;
        self.order.push(idx);
        Ok(())
    }

    fn cycle(&self, idx: usize, target: &str) -> String {
        let between = self.stack.iter().skip_while(|(edge, _)| *edge != idx).skip(1).map(|(_, output)| *output);
        let path: Vec<_> = std::iter::once(target).chain(between).chain([target]).collect();
        format!("error: dependency cycle: {}", path.join(" -> "))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::graph::Edge;
    use std::collections::HashMap;

    fn edge(out: &str, input: &str) -> Edge {
        Edge {
            rule: "phony".to_string(),
            outputs: vec![out.to_string()],
            implicit_outputs: vec![],
            inputs: vec![input.to_string()],
            implicit_inputs: vec![],
            order_only_inputs: vec![],
            validations: vec![],
            bindings: HashMap::new(),
            dyndep: None,
            subninja: None,
        }
    }

    fn state_of(edges: Vec<Edge>) -> State {
        let mut state = State::default();
        for (idx, edge) in edges.iter().enumerate() {
            state.producers.insert(edge.outputs[0].clone(), idx);
        }
        state.edges = edges;
        state
    }

    #[test]
    fn cycle_is_rejected() {
        let state = state_of(vec![edge("a", "b"), edge("b", "a")]);
        let err = build_plan(&state, &["a".to_string()]).unwrap_err();
        assert!(err.contains("cycle"), "{err}");
    }

    #[test]
    fn self_cycle_is_rejected() {
        let state = state_of(vec![edge("a", "a")]);
        let err = build_plan(&state, &["a".to_string()]).unwrap_err();
        assert!(err.contains("cycle"), "{err}");
    }

    #[test]
    fn shared_dependency_is_not_a_cycle() {
        let state = state_of(vec![
            edge("c", "src"),
            edge("a", "c"),
            edge("b", "c"),
            Edge {
                rule: "phony".to_string(),
                outputs: vec!["top".to_string()],
                implicit_outputs: vec![],
                inputs: vec!["a".to_string(), "b".to_string()],
                implicit_inputs: vec![],
                order_only_inputs: vec![],
                validations: vec![],
                bindings: HashMap::new(),
                dyndep: None,
                subninja: None,
            },
        ]);
        let order = build_plan(&state, &["top".to_string()]).unwrap();
        assert_eq!(order, vec![0, 1, 2, 3]);
    }
}
