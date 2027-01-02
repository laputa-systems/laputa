//! Edge-context variable expansion.
//!
//! Resolves `$in`, `$out`, plus any per-edge / per-rule / file-scope
//! binding referenced by a rule's `command`, `description`, `depfile`,
//! `rspfile`, etc.

use crate::graph::{Edge, State};
use crate::manifest::expand;
use std::borrow::Cow;
use std::cell::RefCell;

/// Quotes `path` for a POSIX shell when it holds a character Ninja does not
/// know to be safe.
pub(crate) fn shell_path(path: &str) -> Cow<'_, str> {
    if path.bytes().all(|c| c.is_ascii_alphanumeric() || b"_+-./".contains(&c)) {
        Cow::Borrowed(path)
    } else {
        Cow::Owned(format!("'{}'", path.replace('\'', "'\\''")))
    }
}

fn plain_path(path: &str) -> Cow<'_, str> {
    Cow::Borrowed(path)
}

fn join<'a>(paths: &'a [String], separator: &str, form: fn(&'a str) -> Cow<'a, str>) -> String {
    paths.iter().map(|path| form(path)).collect::<Vec<_>>().join(separator)
}

struct Scope<'a> {
    state: &'a State,
    edge: &'a Edge,
    form: for<'p> fn(&'p str) -> Cow<'p, str>,
    /// Rule bindings being expanded, outermost first.
    active: RefCell<Vec<&'a str>>,
}

impl Scope<'_> {
    fn expand(&self, value: &str) -> String {
        expand(value, &|name| self.lookup(name))
    }

    /// Look up `name` in the standard layered scope:
    ///   1. synthesized `$in` / `$out`, each path in this scope's form
    ///   2. per-edge bindings
    ///   3. rule bindings, expanded in this same scope
    ///   4. file-scope bindings
    fn lookup(&self, name: &str) -> Option<String> {
        match name {
            "in" => return Some(join(&self.edge.inputs, " ", self.form)),
            // `$in_newline` is the newline-separated form of `$in`. CMake's Ninja
            // generator puts a link edge's object files ONLY in the response file, via
            // `rspfile_content = $in_newline ...`; without this the rsp is written empty
            // and the link fails with "ld: no object files specified" (seen on the one
            // ~900-object link, libsystem_kernel_firstpass).
            "in_newline" => return Some(join(&self.edge.inputs, "\n", self.form)),
            "out" => return Some(join(&self.edge.outputs, " ", self.form)),
            _ => {}
        }
        if let Some(value) = self.edge.bindings.get(name) {
            return Some(value.clone());
        }
        let rule = self.state.rules.get(&self.edge.rule);
        let Some((key, value)) = rule.and_then(|rule| rule.bindings.get_key_value(name)) else {
            return self.state.binding(self.edge.subninja, name).cloned();
        };
        let first = self.active.borrow().iter().position(|active| active == key);
        self.active.borrow_mut().push(key);
        if let Some(first) = first {
            eprintln!("ninja: fatal: cycle in rule variables: {}", self.active.borrow()[first..].join(" -> "));
            std::process::exit(1);
        }
        let expanded = self.expand(value);
        self.active.borrow_mut().pop();
        Some(expanded)
    }
}

/// Expands `value` with `$in` and `$out` quoted for the shell.
pub fn expand_in_edge(state: &State, edge: &Edge, value: &str) -> String {
    Scope { state, edge, form: shell_path, active: RefCell::default() }.expand(value)
}

/// The value of `key` as Ninja evaluates it for this edge: a build-statement
/// binding was already evaluated when the manifest was parsed, and a rule
/// binding is expanded in the edge's scope. Bindings that name a file hold
/// `$in` and `$out` as they are; the others quote them for the shell.
pub(crate) fn edge_binding(state: &State, edge: &Edge, rule: &crate::graph::Rule, key: &str) -> Option<String> {
    if let Some(value) = edge.bindings.get(key) {
        return Some(value.clone());
    }
    let form = if matches!(key, "depfile" | "rspfile") { plain_path } else { shell_path };
    let scope = Scope { state, edge, form, active: RefCell::default() };
    rule.bindings.get(key).map(|value| scope.expand(value))
}

/// Look up `key` in `edge.bindings` first, falling back to `rule.bindings`.
/// Returns the raw (unexpanded) value.
pub(super) fn lookup_either(edge: &Edge, rule: &crate::graph::Rule, key: &str) -> Option<String> {
    edge.bindings
        .get(key)
        .or_else(|| rule.bindings.get(key))
        .cloned()
}

pub(crate) fn is_generator(state: &State, edge: &Edge) -> bool {
    state
        .rules
        .get(&edge.rule)
        .and_then(|rule| edge_binding(state, edge, rule, "generator"))
        .or_else(|| state.binding(edge.subninja, "generator").cloned())
        .is_some_and(|value| !value.is_empty())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::graph::{Edge, State};
    use std::collections::HashMap;

    fn edge(inputs: &[&str]) -> Edge {
        Edge {
            rule: "link".to_string(),
            outputs: vec!["libfoo.dylib".to_string()],
            implicit_outputs: vec![],
            inputs: inputs.iter().map(|s| s.to_string()).collect(),
            implicit_inputs: vec![],
            order_only_inputs: vec![],
            validations: vec![],
            bindings: HashMap::new(),
            dyndep: None,
            subninja: None,
        }
    }

    #[test]
    fn in_is_space_separated_and_in_newline_is_newline_separated() {
        let state = State::default();
        let e = edge(&["a.o", "b.o", "c.o"]);
        assert_eq!(expand_in_edge(&state, &e, "$in"), "a.o b.o c.o");
        assert_eq!(expand_in_edge(&state, &e, "$in_newline"), "a.o\nb.o\nc.o");
    }

    #[test]
    fn in_newline_uses_only_explicit_inputs() {
        // CMake's linker rsp uses `rspfile_content = $in_newline ...`; implicit
        // and order-only inputs must stay out of it, matching `$in`.
        let state = State::default();
        let mut e = edge(&["a.o", "b.o"]);
        e.implicit_inputs = vec!["header.h".to_string()];
        e.order_only_inputs = vec!["gen_stamp".to_string()];
        assert_eq!(expand_in_edge(&state, &e, "$in_newline"), "a.o\nb.o");
    }
}
