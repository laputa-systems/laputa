//! Makefile-style depfile parser.
//!
//! Compilers write depfiles via `-MMD -MF $out.d`:
//!
//! ```text
//! target1 [target2...]: dep1 dep2 \
//!     dep3 dep4
//! ```
//!
//! This follows Ninja's `depfile_parser.in.cc`, which reads what GCC and
//! Clang emit rather than all of Make. Paths are bytes. A backslash is part
//! of the path except in these positions:
//!
//!   - 2N+1 backslashes and a space are N backslashes and a literal space;
//!     2N backslashes and a space are 2N backslashes that end the path
//!   - backslashes and `#`, or `:` inside a path, lose one backslash
//!   - one backslash before a newline continues the rule on the next line
//!
//! `$$` is a literal `$`. Every other byte outside the plain path characters,
//! such as `*` or `;`, separates paths. There are no comments.

use std::borrow::Cow;
use std::collections::HashSet;
use std::fmt;

/// The paths of every rule in a depfile, in source order without duplicates.
/// Ninja does not keep which target named which prerequisite.
#[derive(Debug, Default, PartialEq, Eq)]
pub struct Depfile<'a> {
    pub outs: Vec<Cow<'a, [u8]>>,
    pub ins: Vec<Cow<'a, [u8]>>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ParseError {
    /// The file names paths but no target.
    MissingColon,
    /// A prerequisite is also a target with prerequisites of its own.
    InputWithInputs,
}

impl fmt::Display for ParseError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Self::MissingColon => "expected ':' in depfile",
            Self::InputWithInputs => "inputs may not also have inputs",
        })
    }
}

impl std::error::Error for ParseError {}

pub fn parse(src: &[u8]) -> Result<Depfile<'_>, ParseError> {
    let mut depfile = Depfile::default();
    let mut known_ins = HashSet::new();
    let mut scanner = Scanner { src, pos: 0 };
    let mut have_target = false;
    let mut is_empty = true;
    let mut parsing_targets = true;
    let mut poisoned_input = false;
    while scanner.pos < src.len() {
        let (mut path, ends_rule) = scanner.next_path();
        let is_dependency = !parsing_targets;
        if path.last() == Some(&b':') {
            match &mut path {
                Cow::Borrowed(bytes) => *bytes = &bytes[..bytes.len() - 1],
                Cow::Owned(bytes) => {
                    bytes.pop();
                }
            }
            parsing_targets = false;
            have_target = true;
        }
        if !path.is_empty() {
            is_empty = false;
            if known_ins.contains(&path) {
                // `-MP` repeats each header as a target without prerequisites.
                poisoned_input |= !is_dependency;
            } else if is_dependency {
                if poisoned_input {
                    return Err(ParseError::InputWithInputs);
                }
                known_ins.insert(path.clone());
                depfile.ins.push(path);
            } else if !depfile.outs.contains(&path) {
                depfile.outs.push(path);
            }
        }
        if ends_rule {
            parsing_targets = true;
            poisoned_input = false;
        }
    }
    if !have_target && !is_empty {
        return Err(ParseError::MissingColon);
    }
    Ok(depfile)
}

struct Scanner<'a> {
    src: &'a [u8],
    pos: usize,
}

impl<'a> Scanner<'a> {
    /// The byte at `index`, reading the end of the file as NUL like Ninja.
    fn at(&self, index: usize) -> u8 {
        self.src.get(index).copied().unwrap_or(0)
    }

    /// Read one path and the separator after it, and report whether that
    /// separator ends the rule. The path is empty between two separators.
    fn next_path(&mut self) -> (Cow<'a, [u8]>, bool) {
        let mut path = Path { src: self.src, start: self.pos, end: self.pos, unescaped: None };
        loop {
            let start = self.pos;
            while is_plain(self.at(self.pos)) {
                self.pos += 1;
            }
            path.keep(start, self.pos);
            let start = self.pos;
            match self.at(start) {
                b'\\' => {}
                b'$' if self.at(start + 1) == b'$' => {
                    self.pos += 2;
                    path.replace(0, b'$');
                    continue;
                }
                b'\n' => {
                    self.pos += 1;
                    return (path.finish(), true);
                }
                b'\r' if self.at(start + 1) == b'\n' => {
                    self.pos += 2;
                    return (path.finish(), true);
                }
                _ => {
                    self.pos += 1;
                    return (path.finish(), false);
                }
            }

            while self.at(self.pos) == b'\\' {
                self.pos += 1;
            }
            let backslashes = self.pos - start;
            let next = self.at(self.pos);
            match next {
                b' ' if backslashes % 2 == 1 => {
                    self.pos += 1;
                    path.replace(backslashes / 2, b' ');
                }
                b' ' => {
                    path.keep(start, self.pos);
                    self.pos += 1;
                    return (path.finish(), false);
                }
                b'#' => {
                    self.pos += 1;
                    path.replace(backslashes - 1, b'#');
                }
                b':' => {
                    let after = self.at(self.pos + 1);
                    self.pos += 1;
                    if matches!(after, 0 | b' ' | b'\r' | b'\n' | b'\t') {
                        // The colon ends a target whose name ends in a backslash.
                        path.keep(start, self.pos);
                        self.pos += 1;
                        return (path.finish(), after == b'\n');
                    }
                    path.replace(backslashes - 1, b':');
                }
                0 | b'\r' | b'\n' if backslashes > 1 => path.keep(start, self.pos),
                b'\n' => {
                    self.pos += 1;
                    return (path.finish(), false);
                }
                b'\r' if self.at(self.pos + 1) == b'\n' => {
                    self.pos += 2;
                    return (path.finish(), false);
                }
                0 | b'\r' => return (path.finish(), false),
                _ => {
                    self.pos += 1;
                    path.keep(start, self.pos);
                }
            }
        }
    }
}

/// A path being read: a slice of the source until an escape changes it.
struct Path<'a> {
    src: &'a [u8],
    start: usize,
    end: usize,
    unescaped: Option<Vec<u8>>,
}

impl<'a> Path<'a> {
    /// Append `src[start..end]`, which directly follows what was read so far.
    fn keep(&mut self, start: usize, end: usize) {
        match &mut self.unescaped {
            Some(bytes) => bytes.extend_from_slice(&self.src[start..end]),
            None => self.end = end,
        }
    }

    /// Append `backslashes` backslashes and `byte` in place of an escape.
    fn replace(&mut self, backslashes: usize, byte: u8) {
        let bytes = self.unescaped.get_or_insert_with(|| self.src[self.start..self.end].to_vec());
        bytes.extend(std::iter::repeat_n(b'\\', backslashes));
        bytes.push(byte);
    }

    fn finish(self) -> Cow<'a, [u8]> {
        match self.unescaped {
            Some(bytes) => Cow::Owned(bytes),
            None => Cow::Borrowed(&self.src[self.start..self.end]),
        }
    }
}

const PLAIN: [bool; 256] = {
    let mut table = [false; 256];
    let mut byte = 0;
    while byte < 256 {
        table[byte] = byte >= 0x80 || (byte as u8).is_ascii_alphanumeric();
        byte += 1;
    }
    let punctuation = b"+?\"'&,/_:.~()}{%=@[]!-";
    let mut index = 0;
    while index < punctuation.len() {
        table[punctuation[index] as usize] = true;
        index += 1;
    }
    table
};

fn is_plain(byte: u8) -> bool {
    PLAIN[byte as usize]
}

/// Resolve `.`, `..` and empty components as Ninja does before it compares paths.
pub fn canonical_path(path: Cow<'_, [u8]>) -> Cow<'_, [u8]> {
    let absolute = path.first() == Some(&b'/');
    let mut rest = &path[usize::from(absolute)..];
    while !absolute && let Some(parent) = rest.strip_prefix(b"../") {
        rest = parent;
    }
    let is_component = |part: &[u8]| !matches!(part, b"" | b"." | b"..");
    if path.is_empty() || rest.split(|&byte| byte == b'/').all(is_component) {
        return path;
    }
    let mut parts: Vec<&[u8]> = Vec::new();
    for part in path.split(|&byte| byte == b'/') {
        match part {
            b"" | b"." => {}
            b".." if parts.last().is_some_and(|last| *last != b"..") => {
                parts.pop();
            }
            _ => parts.push(part),
        }
    }
    let mut canonical = if absolute { b"/".to_vec() } else { Vec::new() };
    canonical.extend(parts.join(&b'/'));
    if canonical.is_empty() {
        canonical.push(b'.');
    }
    Cow::Owned(canonical)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn text(paths: &[Cow<'_, [u8]>]) -> Vec<String> {
        paths.iter().map(|path| path.escape_ascii().to_string()).collect()
    }

    /// Expected paths are what Ninja 1.13.2's parser returns for the same bytes.
    #[test]
    fn paths_match_ninja() {
        let cases: &[(&[u8], &[&str], &[&str])] = &[
            (b"foo.o: foo.c bar.h\n", &["foo.o"], &["foo.c", "bar.h"]),
            (b"a: b", &["a"], &["b"]),
            (b"a : b\n", &["a"], &["b"]),
            (b" \\\n  out: in\n", &["out"], &["in"]),
            (b"a: b \\\n c\\\n d \\\r\n e\r\n", &["a"], &["b", "c", "d", "e"]),
            (b"a: b\\\\\n", &["a"], &[r"b\\\\"]),
            (b"caf\xc3\xa9.o: \xc3\xa9\\ b.c caf\xe9.h\n", &[r"caf\xc3\xa9.o"], &[r"\xc3\xa9 b.c", r"caf\xe9.h"]),
            (b"a: name\\#part.h x\\\\#y raw#z\n", &["a"], &["name#part.h", r"x\\#y", "raw", "z"]),
            (b"a: p\\ q r\\\\ s t\\\\\\ u\n", &["a"], &["p q", r"r\\\\", "s", r"t\\ u"]),
            (b"a: c$$d $e\n", &["a"], &["c$d", "e"]),
            (b"a: f\\:g h:i\n", &["a"], &["f:g", "h:i"]),
            (b"a\\:b: c\n", &["a:b"], &["c"]),
            (b"c:\\x\\a.o: c:\\x\\a.c c:/y/b.h\n", &[r"c:\\x\\a.o"], &[r"c:\\x\\a.c", "c:/y/b.h"]),
            (b"dir\\: x\n", &[r"dir\\"], &["x"]),
            (b"a: b*c;d\te\n", &["a"], &["b", "c", "d", "e"]),
            (b"a: x\na: x y\nb: z\n", &["a", "b"], &["x", "y", "z"]),
            (b"a: x.h y.h\n\nx.h:\n\ny.h:\n", &["a"], &["x.h", "y.h"]),
            (b"", &[], &[]),
            (b"\n\n", &[], &[]),
        ];
        for (src, outs, ins) in cases {
            let depfile = parse(src).unwrap();
            let name = src.escape_ascii();
            assert_eq!(text(&depfile.outs), *outs, "targets of {name}");
            assert_eq!(text(&depfile.ins), *ins, "inputs of {name}");
        }
    }

    #[test]
    fn malformed_rules_are_errors() {
        assert_eq!(parse(b"foo.o foo.c\n"), Err(ParseError::MissingColon));
        assert_eq!(parse(b"foo.o:foo.c\n"), Err(ParseError::MissingColon));
        assert_eq!(parse(b"foo: x y\nx: z\n"), Err(ParseError::InputWithInputs));
    }

    #[test]
    fn canonical_paths_match_ninja() {
        for (path, expected) in [
            ("", ""),
            ("a.h", "a.h"),
            ("../../src/a.h", "../../src/a.h"),
            ("./a.h", "a.h"),
            ("../src/./x//y/../a.h", "../src/x/a.h"),
            ("a/../../b", "../b"),
            ("a/..", "."),
            ("..", ".."),
            ("dir/", "dir"),
            ("/", "/"),
            ("/usr//include/", "/usr/include"),
            ("/../a", "/../a"),
        ] {
            assert_eq!(canonical_path(path.as_bytes().into()).escape_ascii().to_string(), expected, "{path}");
        }
    }
}
