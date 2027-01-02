//! In-process reader for the pkg-config metadata used by dependency().
use std::cmp::Ordering;
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};

#[derive(Clone, Debug)]
struct Package {
    version: String,
    variables: HashMap<String, String>,
    fields: HashMap<String, String>,
}

#[derive(Debug)]
pub(crate) struct Metadata {
    pub version: String,
    pub variables: HashMap<String, String>,
    pub cflags: Vec<String>,
    pub libs: Vec<String>,
}

struct Reader {
    paths: Vec<PathBuf>,
    sysroot: String,
    disable_uninstalled: bool,
    allow_system_cflags: bool,
    allow_system_libs: bool,
    packages: HashMap<String, Package>,
}

// pkgconf compares alternating numeric and alphabetic segments, ignoring
// punctuation. Numeric segments compare by magnitude, not integer width.
fn version_cmp(a: &str, b: &str) -> Ordering {
    let (mut a, mut b) = (a.as_bytes(), b.as_bytes());
    loop {
        while a.first().is_some_and(|c| !c.is_ascii_alphanumeric() && *c != b'~') { a = &a[1..]; }
        while b.first().is_some_and(|c| !c.is_ascii_alphanumeric() && *c != b'~') { b = &b[1..]; }
        if a.first() == Some(&b'~') || b.first() == Some(&b'~') {
            match (a.first() == Some(&b'~'), b.first() == Some(&b'~')) {
                (true, true) => { a = &a[1..]; b = &b[1..]; continue; }
                (true, false) => return Ordering::Less,
                _ => return Ordering::Greater,
            }
        }
        if a.is_empty() || b.is_empty() { return a.len().cmp(&b.len()); }
        let numeric = a[0].is_ascii_digit();
        if numeric != b[0].is_ascii_digit() { return if numeric { Ordering::Greater } else { Ordering::Less }; }
        let segment = |s: &[u8]| s.iter().position(|c| if numeric { !c.is_ascii_digit() } else { !c.is_ascii_alphabetic() }).unwrap_or(s.len());
        let (na, nb) = (segment(a), segment(b));
        let (mut sa, mut sb) = (&a[..na], &b[..nb]);
        if numeric {
            while sa.first() == Some(&b'0') { sa = &sa[1..]; }
            while sb.first() == Some(&b'0') { sb = &sb[1..]; }
            let cmp = sa.len().cmp(&sb.len());
            if cmp != Ordering::Equal { return cmp; }
        }
        let cmp = sa.cmp(sb);
        if cmp != Ordering::Equal { return cmp; }
        a = &a[na..]; b = &b[nb..];
    }
}

fn satisfies(version: &str, op: &str, required: &str) -> bool {
    let cmp = version_cmp(version, required);
    match op { "" => true, "=" | "==" => cmp == Ordering::Equal, "!=" => cmp != Ordering::Equal,
        ">" => cmp == Ordering::Greater, "<" => cmp == Ordering::Less,
        ">=" => cmp != Ordering::Less, "<=" => cmp != Ordering::Greater, _ => false }
}

fn requirement(text: &str) -> Option<(&str, &str)> {
    let text = text.trim();
    for op in [">=", "<=", "!=", "==", "=", ">", "<"] {
        if let Some(v) = text.strip_prefix(op) { return Some((op, v.trim())); }
    }
    if text.is_empty() { None } else { Some((">=", text)) }
}

// Parse a dependency list both with and without commas and spaces around operators.
fn requirements(text: &str) -> Option<Vec<(String, String, String)>> {
    let mut tokens = Vec::new();
    let mut word = String::new();
    for c in text.chars() {
        if c.is_whitespace() || c == ',' {
            if !word.is_empty() { tokens.push(std::mem::take(&mut word)); }
        } else if "<>=!".contains(c) {
            if !word.is_empty() && !word.chars().all(|c| "<>=!".contains(c)) { tokens.push(std::mem::take(&mut word)); }
            word.push(c);
        } else {
            if !word.is_empty() && word.chars().all(|c| "<>=!".contains(c)) { tokens.push(std::mem::take(&mut word)); }
            word.push(c);
        }
    }
    if !word.is_empty() { tokens.push(word); }
    let mut result = Vec::new();
    let mut i = 0;
    while i < tokens.len() {
        let name = tokens[i].clone(); i += 1;
        let (mut op, mut version) = (String::new(), String::new());
        if i < tokens.len() && tokens[i].starts_with(['<', '>', '=', '!']) {
            op = tokens[i].clone(); i += 1;
            version = tokens.get(i)?.clone(); i += 1;
        }
        result.push((name, op, version));
    }
    Some(result)
}

const PKG_CONFIG_COMPAT_VERSION: &str = "0.29.2";

// Variables are expanded as each line is read; substitutions are already
// expanded values, so self-redefinitions refer to the preceding definition.
fn expand(text: &str, vars: &HashMap<String, String>) -> Option<String> {
    let mut result = String::new();
    let mut rest = text;
    while let Some(start) = rest.find('$') {
        result.push_str(&rest[..start]);
        rest = &rest[start + 1..];
        if let Some(tail) = rest.strip_prefix('$') { result.push('$'); rest = tail; }
        else if let Some(tail) = rest.strip_prefix('{') {
            let end = tail.find('}')?;
            result.push_str(vars.get(&tail[..end]).map(String::as_str).unwrap_or(""));
            rest = &tail[end + 1..];
        } else { result.push('$'); }
    }
    result.push_str(rest);
    Some(result)
}

fn uncomment(line: &str) -> String {
    let mut out = String::new();
    let mut chars = line.chars().peekable();
    while let Some(c) = chars.next() {
        if c == '#' { break; }
        if c == '\\' && chars.peek() == Some(&'#') { out.push('#'); chars.next(); }
        else { out.push(c); }
    }
    out
}

// pkgconf unquotes values that start with a quote, retaining interior spaces
// and escapes other than an escaped matching quote.
fn unquote_variable(raw: &str) -> String {
    let Some(quote) = raw.chars().next().filter(|c| *c == '\'' || *c == '"') else { return raw.to_string(); };
    let mut out = String::new();
    let mut chars = raw.chars().peekable();
    while let Some(c) = chars.next() {
        if c == quote { continue; }
        if c == '\\' && chars.peek() == Some(&quote) { out.push(quote); chars.next(); }
        else { out.push(c); }
    }
    out
}

fn search_paths(extra: &[String], path: Option<&std::ffi::OsStr>, libdir: Option<&std::ffi::OsStr>,
                os: &str, arch: &str, target_env: &str) -> Vec<PathBuf> {
    let mut paths: Vec<PathBuf> = extra.iter().map(PathBuf::from).collect();
    if let Some(path) = path { paths.extend(std::env::split_paths(path).filter(|p| !p.as_os_str().is_empty())); }
    if let Some(libdir) = libdir {
        paths.extend(std::env::split_paths(libdir).filter(|p| !p.as_os_str().is_empty()));
        return paths;
    }
    if os == "macos" {
        paths.extend(["/opt/homebrew/lib/pkgconfig", "/opt/homebrew/share/pkgconfig"].iter().map(PathBuf::from));
    }
    let triplet = if os == "linux" && matches!(arch, "x86_64" | "aarch64") {
        Some(format!("{arch}-linux-{}", if target_env == "musl" { "musl" } else { "gnu" }))
    } else { None };
    if let Some(t) = &triplet { paths.push(PathBuf::from(format!("/usr/local/lib/{t}/pkgconfig"))); }
    paths.extend(["/usr/local/lib/pkgconfig", "/usr/local/share/pkgconfig"].iter().map(PathBuf::from));
    if let Some(t) = &triplet { paths.push(PathBuf::from(format!("/usr/lib/{t}/pkgconfig"))); }
    paths.extend(["/usr/lib64/pkgconfig", "/usr/lib/pkgconfig", "/usr/share/pkgconfig"].iter().map(PathBuf::from));
    paths
}

// Homebrew's pkgconf ends its built-in path with the metadata it ships for the
// libraries of this macOS release, such as zlib and sqlite3.
fn homebrew_os_directory(system_version: &str) -> Option<PathBuf> {
    let (_, value) = system_version.split_once("<key>ProductVersion</key>")?;
    let (version, _) = value.split_once("<string>")?.1.split_once("</string>")?;
    let major = version.split('.').next()?;
    Some(Path::new("/opt/homebrew/Library/Homebrew/os/mac/pkgconfig").join(major))
}

impl Reader {
    fn new(extra: &[String]) -> Self {
        let path = std::env::var_os("PKG_CONFIG_PATH");
        let libdir = std::env::var_os("PKG_CONFIG_LIBDIR");
        let mut paths = search_paths(extra, path.as_deref(), libdir.as_deref(), std::env::consts::OS,
            std::env::consts::ARCH, if cfg!(target_env = "musl") { "musl" } else { "gnu" });
        if cfg!(target_os = "macos") && libdir.is_none() {
            paths.extend(std::fs::read_to_string("/System/Library/CoreServices/SystemVersion.plist")
                .ok().and_then(|text| homebrew_os_directory(&text)));
        }
        let sysroot = std::env::var("PKG_CONFIG_SYSROOT_DIR").unwrap_or_default();
        Self { paths, sysroot: if sysroot == "/" { String::new() } else { sysroot },
            disable_uninstalled: std::env::var_os("PKG_CONFIG_DISABLE_UNINSTALLED").is_some(),
            allow_system_cflags: std::env::var_os("PKG_CONFIG_ALLOW_SYSTEM_CFLAGS").is_some(),
            allow_system_libs: std::env::var_os("PKG_CONFIG_ALLOW_SYSTEM_LIBS").is_some(),
            packages: HashMap::new() }
    }

    fn parse(&self, path: &Path) -> Option<Package> {
        let bytes = std::fs::read(path).ok()?;
        let text = String::from_utf8_lossy(&bytes).replace("\\\r\n", "").replace("\\\n", "");
        let mut vars = HashMap::new();
        vars.insert("pcfiledir".to_string(), path.parent()?.to_string_lossy().into_owned());
        vars.insert("pc_sysrootdir".to_string(), if self.sysroot == "/" { String::new() } else { self.sysroot.clone() });
        let mut fields: HashMap<String, String> = HashMap::new();
        for raw in text.lines() {
            let line = uncomment(raw);
            let line = line.trim();
            if line.is_empty() { continue; }
            let eq = line.find('='); let colon = line.find(':');
            if let Some(i) = eq.filter(|i| colon.is_none_or(|c| *i < c)) {
                let raw = unquote_variable(line[i+1..].trim());
                let value = expand(&raw, &vars)?;
                vars.insert(line[..i].trim().to_string(), value);
            } else if let Some(i) = colon {
                let key = line[..i].trim().to_ascii_lowercase();
                let value = expand(line[i+1..].trim(), &vars)?;
                if matches!(key.as_str(), "cflags" | "cflags.private" | "cflags.shared" | "libs" | "libs.private" | "requires" | "requires.private" | "requires.internal" | "provides" | "conflicts") {
                    let entry = fields.entry(key).or_default();
                    if !entry.is_empty() && !value.is_empty() { entry.push(' '); }
                    entry.push_str(&value);
                } else { fields.insert(key, value); }
            }
        }
        if !fields.contains_key("name") || !fields.contains_key("description") { return None; }
        let version = fields.get("version")?.clone();
        Some(Package { version, variables: vars, fields })
    }

    fn load(&mut self, name: &str) -> Option<()> {
        if self.packages.contains_key(name) { return Some(()); }
        // Package names must not escape the configured search path.
        if name.is_empty() || name.contains('/') || name.contains('\\') { return None; }
        let path = self.paths.iter().find_map(|dir| {
            let uninstalled = dir.join(format!("{name}-uninstalled.pc"));
            let installed = dir.join(format!("{name}.pc"));
            if !self.disable_uninstalled && uninstalled.is_file() { Some(uninstalled) }
            else if installed.is_file() { Some(installed) } else { None }
        });
        let package = if let Some(path) = path { self.parse(&path)? }
        else if name == "pkg-config" {
            Package { version: PKG_CONFIG_COMPAT_VERSION.to_string(), variables: HashMap::new(), fields: HashMap::new() }
        } else {
            // Providers are consulted only after an exact file search, and in
            // deterministic path/name order. Parsing does not load unrelated deps.
            let mut found = None;
            for dir in &self.paths {
                let mut paths: Vec<_> = match std::fs::read_dir(dir) { Ok(entries) => entries.filter_map(Result::ok)
                    .map(|e| e.path()).filter(|p| p.extension().is_some_and(|s| s == "pc")).collect(), Err(_) => continue };
                paths.sort();
                for path in paths {
                    let Some(candidate) = self.parse(&path) else { continue; };
                    if requirements(candidate.fields.get("provides").map(String::as_str).unwrap_or(""))?
                        .iter().any(|(provided, _, _)| provided == name) { found = Some(candidate); break; }
                }
                if found.is_some() { break; }
            }
            found?
        };
        self.packages.insert(name.to_string(), package);
        for key in ["requires", "requires.private", "requires.internal"] {
            let reqs = requirements(self.packages[name].fields.get(key).map(String::as_str).unwrap_or(""))?;
            for (dependency, op, ver) in reqs {
                self.load(&dependency)?;
                if !satisfies(self.requirement_version(&dependency), &op, &ver) { return None; }
            }
        }
        Some(())
    }

    fn requirement_version(&self, name: &str) -> &str {
        let pkg = &self.packages[name];
        if let Some((_, _, version)) = requirements(pkg.fields.get("provides").map(String::as_str).unwrap_or(""))
            .and_then(|items| items.into_iter().find(|(provided, _, version)| provided == name && !version.is_empty())) {
            // Borrow the corresponding field instead of the temporary parsed string.
            if let Some(field) = pkg.fields.get("provides") {
                if let Some(start) = field.find(&version) { return &field[start..start + version.len()]; }
            }
        }
        &pkg.version
    }

    fn sysroot_path(&self, path: &str) -> String {
        if path.starts_with('/') && !self.sysroot.is_empty() && self.sysroot != "/"
            && !path.starts_with(&format!("{}/", self.sysroot.trim_end_matches('/'))) && path != self.sysroot {
            format!("{}{}", self.sysroot.trim_end_matches('/'), path)
        } else { path.to_string() }
    }

    fn flags(&self, root: &str, static_link: bool, cflags: bool) -> Option<Vec<String>> {
        // Resolve public back-edges in public-then-private declaration order
        // before flattening. The oracle drops a public edge closing a cycle;
        // private edges still affect the order of public library fragments.
        fn solve(r: &Reader, name: &str, active: &mut HashSet<String>,
                 graph: &mut HashMap<String, [Vec<String>; 3]>) -> Option<()> {
            if graph.contains_key(name) { return Some(()); }
            active.insert(name.to_string());
            let p = r.packages.get(name)?;
            graph.insert(name.to_string(), [Vec::new(), Vec::new(), Vec::new()]);
            for (i, key) in ["requires", "requires.private", "requires.internal"].iter().enumerate() {
                for (dep, _, _) in requirements(p.fields.get(*key).map(String::as_str).unwrap_or(""))? {
                    if i == 0 && active.contains(&dep) { continue; }
                    graph.get_mut(name)?[i].push(dep.clone());
                    solve(r, &dep, active, graph)?;
                }
            }
            active.remove(name);
            Some(())
        }
        fn visit(graph: &HashMap<String, [Vec<String>; 3]>, name: &str, keys: &[usize],
                 seen: &mut HashSet<String>, order: &mut Vec<String>) -> Option<()> {
            if !seen.insert(name.to_string()) { return Some(()); }
            let edges = graph.get(name)?;
            for &key in keys {
                for dep in edges[key].iter().rev() { visit(graph, dep, keys, seen, order)?; }
            }
            order.push(name.to_string());
            Some(())
        }
        let mut graph = HashMap::new();
        solve(self, root, &mut HashSet::new(), &mut graph)?;
        let mut sorted = Vec::new();
        visit(&graph, root, &[2, 1, 0], &mut HashSet::new(), &mut sorted)?;
        sorted.reverse();
        if !static_link {
            let mut visible = HashSet::new();
            let keys: &[usize] = if cflags { &[1, 0] } else { &[2, 0] };
            visit(&graph, root, keys, &mut visible, &mut Vec::new())?;
            sorted.retain(|name| visible.contains(name));
        }
        let mut flags = Vec::new();
        let keys: &[&str] = if cflags && static_link { &["cflags", "cflags.private"] } else if cflags { &["cflags", "cflags.shared"] } else if static_link { &["libs", "libs.private"] } else { &["libs"] };
        for name in &sorted {
            for key in keys {
                // pkgconf collects private compiler flags after the public
                // compiler flags of the entire dependency graph.
                if *key == "cflags.private" { continue; }
                if let Some(field) = self.packages[name].fields.get(*key) { flags.extend(crate::options::split_shell_args(field)); }
            }
        }
        if cflags && static_link {
            for name in &sorted {
                if let Some(field) = self.packages[name].fields.get("cflags.private") { flags.extend(crate::options::split_shell_args(field)); }
            }
        }
        // Merge atomic fragments in input order. A sorted index allows pkgconf's
        // lookup of repeated fragments to be reproduced, including the case
        // where several equal libraries follow an opaque option. Pair options
        // and their arguments are kept together throughout the merge.
        struct Fragment { kind: u8, data: String, words: Vec<String> }
        let mut fragments: Vec<Option<Fragment>> = Vec::new();
        let mut index: Vec<usize> = Vec::new();
        let mut i = 0;
        while i < flags.len() {
            let mut flag = flags[i].clone();
            if matches!(flag.as_str(), "-I" | "-L" | "-l") && i + 1 < flags.len() {
                i += 1;
                flag.push_str(&flags[i]);
            }
            let pair = matches!(flag.as_str(), "-isystem" | "-framework" | "-Xlinker" | "-include" | "-idirafter") && i + 1 < flags.len();
            let mut words = vec![flag.clone()];
            if pair {
                i += 1;
                words.push(if matches!(flag.as_str(), "-isystem" | "-idirafter") { self.sysroot_path(&flags[i]) } else { flags[i].clone() });
            } else if (flag.starts_with("-I") || flag.starts_with("-L")) && flag.len() > 2 {
                let path = self.sysroot_path(&flag[2..]);
                flag = format!("{}{}", &flag[..2], path);
                words[0] = flag.clone();
            }
            i += 1;
            if (flag == "-I/usr/include" && !self.allow_system_cflags)
                || (flag == "-L/usr/lib" && !self.allow_system_libs) { continue; }
            let special = pair || flag == "-pthread" || flag.starts_with("-Wl,");
            let typed = flag.starts_with('-') && flag.len() > 2 && flag.is_char_boundary(2) && !special;
            let kind = if typed { flag.as_bytes()[1] } else { 0 };
            let data = if typed { flag[2..].to_string() } else { flag.clone() };
            let key = (kind, data.as_str());
            // The oracle's lookup returns the first equal midpoint encountered,
            // which matters when an opaque option prevented earlier merging.
            let mut start = 0;
            let mut count = index.len();
            let mut found = None;
            while count > 0 {
                let mid = start + count / 2;
                let item = fragments[index[mid]].as_ref()?;
                match key.cmp(&(item.kind, item.data.as_str())) {
                    std::cmp::Ordering::Equal => { found = Some(mid); break; }
                    std::cmp::Ordering::Greater => { start = mid + 1; count -= count / 2 + 1; }
                    std::cmp::Ordering::Less => { count /= 2; }
                }
            }
            if let Some(pos) = found.filter(|_| !pair) {
                if matches!(kind, b'I' | b'L' | b'F') { continue; }
                let old = index[pos];
                let previous = fragments[..old].iter().rev().flatten().next().map(|f| f.kind);
                if previous.is_none() || matches!(previous, Some(b'I' | b'L' | b'l'))
                    || kind == 0 || previous == Some(kind) {
                    fragments[old] = None;
                    index.remove(pos);
                }
            }
            let pos = index.partition_point(|&n| {
                let item = fragments[n].as_ref().unwrap();
                (item.kind, item.data.as_str()) < key
            });
            index.insert(pos, fragments.len());
            fragments.push(Some(Fragment { kind, data, words }));
        }
        Some(fragments.into_iter().flatten().flat_map(|f| f.words).collect())
    }
}

pub(crate) fn version_matches(version: &str, requirements: &[String]) -> bool {
    requirements.iter().all(|req| requirement(req).is_some_and(|(op, expected)| satisfies(version, op, expected)))
}

pub(crate) fn resolve(name: &str, versions: &[String], static_link: bool, extra: &[String]) -> Option<Metadata> {
    resolve_with(Reader::new(extra), name, versions, static_link)
}

fn resolve_with(mut r: Reader, name: &str, versions: &[String], static_link: bool) -> Option<Metadata> {
    r.load(name)?;
    if !version_matches(r.requirement_version(name), versions) { return None; }
    for pkg in r.packages.values() {
        for (other, op, version) in requirements(pkg.fields.get("conflicts").map(String::as_str).unwrap_or(""))? {
            if r.packages.get(&other).is_some_and(|p| satisfies(&p.version, &op, &version)) { return None; }
        }
    }
    let mut variables = r.packages[name].variables.clone();
    if !r.sysroot.is_empty() && r.sysroot != "/" {
        for value in variables.values_mut() {
            if value.starts_with('/') && !value.starts_with(&format!("{}/", r.sysroot.trim_end_matches('/'))) && *value != r.sysroot {
                *value = format!("{}{}", r.sysroot.trim_end_matches('/'), value);
            }
        }
    }
    variables.insert("pc_sysrootdir".to_string(), String::new());
    Some(Metadata { version: r.packages[name].version.clone(), variables, cflags: r.flags(name, static_link, true)?, libs: r.flags(name, static_link, false)? })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::process::Command;

    struct Fixture(std::path::PathBuf);
    impl Fixture {
        fn new() -> Self {
            let path = std::env::temp_dir().join(format!("gluon-pc-follow-{}-{}", std::process::id(),
                std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()));
            std::fs::create_dir_all(&path).unwrap();
            Self(path)
        }
        fn write(&self, name: &str, body: &str) {
            std::fs::write(self.0.join(format!("{name}.pc")), body).unwrap();
        }
        fn reader(&self) -> Reader {
            Reader { paths: vec![self.0.clone()], sysroot: String::new(), disable_uninstalled: false,
                allow_system_cflags: false, allow_system_libs: false, packages: HashMap::new() }
        }
    }
    impl Drop for Fixture { fn drop(&mut self) { let _ = std::fs::remove_dir_all(&self.0); } }

    #[test]
    fn parse_comments_and_incremental_variables() {
        let f = Fixture::new();
        f.write("p", "inc=-I/a\ninc=${inc} -I/b\nunused=${unused}\nName: p\nDescription: x\nVersion: 1\nCflags: ${inc} -DONE # comment\n");
        assert_eq!(resolve_with(f.reader(), "p", &[], false).unwrap().cflags, ["-I/a", "-I/b", "-DONE"]);
    }
    #[test]
    fn fields_case_repeat_private_and_shared() {
        let f = Fixture::new();
        f.write("p", "name: p\ndescription: x\nversion: 1\ncflags: -DA\nCFLAGS: -DB\nCflags.private: -DSTATIC\nCflags.shared: -DSHARED\n");
        assert_eq!(resolve_with(f.reader(), "p", &[], false).unwrap().cflags, ["-DA", "-DB", "-DSHARED"]);
        assert_eq!(resolve_with(f.reader(), "p", &[], true).unwrap().cflags, ["-DA", "-DB", "-DSTATIC"]);
    }
    #[test]
    fn variables_dollars_quotes_and_non_utf8_description() {
        let f = Fixture::new();
        let mut text = b"quoted=\"hello world\"\nmixed=\"hello\" world\ninside=pre\"hello\"post\nmoney=$$foo\nName: p\nDescription: ".to_vec();
        text.extend([0xff]);
        text.extend(b"\nVersion: 1\nCflags: -D${money}\n");
        std::fs::write(f.0.join("p.pc"), text).unwrap();
        let got = resolve_with(f.reader(), "p", &[], false).unwrap();
        assert_eq!(got.variables["quoted"], "hello world");
        assert_eq!(got.variables["mixed"], "hello world");
        assert_eq!(got.variables["inside"], "pre\"hello\"post");
        assert_eq!(got.cflags, ["-D$foo"]);
    }
    #[test]
    fn split_flags_and_paired_compiler_options() {
        let f = Fixture::new();
        f.write("p", "Name: p\nDescription: x\nVersion: 1\nCflags: -I /x -include /a.h -include /b.h -idirafter /d -idirafter /e\nLibs: -L /x -l a\n");
        let got = resolve_with(f.reader(), "p", &[], false).unwrap();
        assert_eq!(got.cflags, ["-I/x", "-include", "/a.h", "-include", "/b.h", "-idirafter", "/d", "-idirafter", "/e"]);
        assert_eq!(got.libs, ["-L/x", "-la"]);
    }
    #[test]
    fn provides_and_builtin_package() {
        let f = Fixture::new();
        f.write("actual", "Name: actual\nDescription: x\nVersion: 1\nProvides: virtual = 4\nCflags: -DPROVIDED\n");
        f.write("root", "Name: root\nDescription: x\nVersion: 1\nRequires: virtual >= 4, pkg-config >= 0.29\n");
        assert!(resolve_with(f.reader(), "root", &[], false).is_some());
        assert_eq!(resolve_with(f.reader(), "virtual", &[], false).unwrap().cflags, ["-DPROVIDED"]);
        assert_eq!(resolve_with(f.reader(), "pkg-config", &[], false).unwrap().version, "0.29.2");
        f.write("pkg-config", "Name: pkg-config\nDescription: real file\nVersion: 9\n");
        assert_eq!(resolve_with(f.reader(), "pkg-config", &[], false).unwrap().version, "9");
    }
    #[test]
    fn requires_internal_affects_libs_and_static_cflags() {
        let f = Fixture::new();
        f.write("root", "Name: root\nDescription: x\nVersion: 1\nRequires.internal: inner\nCflags: -DROOT\nLibs: -lroot\n");
        f.write("inner", "Name: inner\nDescription: x\nVersion: 1\nCflags: -DINNER\nLibs: -linner\n");
        let shared = resolve_with(f.reader(), "root", &[], false).unwrap();
        assert_eq!(shared.cflags, ["-DROOT"]);
        assert_eq!(shared.libs, ["-lroot", "-linner"]);
        assert_eq!(resolve_with(f.reader(), "root", &[], true).unwrap().cflags, ["-DROOT", "-DINNER"]);
        std::fs::remove_file(f.0.join("inner.pc")).unwrap();
        assert!(resolve_with(f.reader(), "root", &[], false).is_none());
    }
    #[test]
    fn extended_fields_and_quoted_variables_match_pkgconf() {
        let f = Fixture::new();
        let mut root = b"quoted=\"hello world\"\nmixed=\"hello\" world\nsingle='hello world'\ninside=pre\"hello\"post\nmoney=$$foo\ninc=-I/a\ninc=${inc} -I/b\nunused=${unused}\nname: root\ndescription: ".to_vec();
        root.push(0xff);
        root.extend(b"\nversion: 1\nRequires.internal: inner\ncflags: ${inc} -DROOT # comment\nCFLAGS: -DREPEAT\nCflags.shared: -DSHARED\nCflags.private: -DROOTPRIVATE\nLibs: -lroot\n");
        std::fs::write(f.0.join("root.pc"), root).unwrap();
        f.write("inner", "Name: inner\nDescription: x\nVersion: 1\nCflags: -DINNER\nCflags.private: -DINNERPRIVATE\nLibs: -linner\n");
        f.write("actual", "Name: actual\nDescription: x\nVersion: 1\nProvides: virtual = 4\nCflags: -DPROVIDED\n");
        let shared = resolve_with(f.reader(), "root", &[], false).unwrap();
        let static_dep = resolve_with(f.reader(), "root", &[], true).unwrap();
        assert_eq!(shared.cflags, ["-I/a", "-I/b", "-DROOT", "-DREPEAT", "-DSHARED"]);
        assert_eq!(shared.libs, ["-lroot", "-linner"]);
        assert_eq!(static_dep.cflags, ["-I/a", "-I/b", "-DROOT", "-DREPEAT", "-DINNER", "-DROOTPRIVATE", "-DINNERPRIVATE"]);
        assert_eq!(static_dep.libs, ["-lroot", "-linner"]);
        for (name, value) in [("quoted", "hello world"), ("mixed", "hello world"), ("single", "hello world"),
            ("inside", "pre\"hello\"post"), ("money", "$foo")] { assert_eq!(shared.variables[name], value); }
        match Command::new("pkgconf").arg("--version").output() {
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
                eprintln!("SKIP extended field and quoted variable oracle comparisons: pkgconf is not installed");
                return;
            }
            Ok(output) => assert!(output.status.success(), "pkgconf --version failed: {output:?}"),
            Err(e) => panic!("cannot run pkgconf: {e}"),
        }
        let oracle = |args: &[&str]| Command::new("pkgconf").args(args)
            .env("PKG_CONFIG_PATH", "").env("PKG_CONFIG_LIBDIR", &f.0).env("PKG_CONFIG_SYSROOT_DIR", "")
            .env_remove("PKG_CONFIG_ALLOW_SYSTEM_CFLAGS").env_remove("PKG_CONFIG_ALLOW_SYSTEM_LIBS")
            .env_remove("PKG_CONFIG_DISABLE_UNINSTALLED").output().unwrap();
        for (args, expected) in [(vec!["--cflags", "root"], &shared.cflags), (vec!["--libs", "root"], &shared.libs),
            (vec!["--static", "--cflags", "root"], &static_dep.cflags), (vec!["--static", "--libs", "root"], &static_dep.libs)] {
            let output = oracle(&args);
            assert!(output.status.success(), "{output:?}");
            assert_eq!(*expected, crate::options::split_shell_args(&String::from_utf8(output.stdout).unwrap()), "{args:?}");
        }
        for name in ["quoted", "mixed", "single", "inside", "money"] {
            let output = oracle(&["--variable", name, "root"]);
            assert!(output.status.success(), "{output:?}");
            assert_eq!(shared.variables[name], String::from_utf8(output.stdout).unwrap().trim_end_matches('\n'), "{name}");
        }
        for (name, req) in [("virtual", ">= 4"), ("virtual", "> 4"), ("pkg-config", ">= 0.29")] {
            let expression = format!("{name} {req}");
            let output = oracle(&["--exists", &expression]);
            assert_eq!(resolve_with(f.reader(), name, &[req.to_string()], false).is_some(), output.status.success(), "{expression}");
        }
        let output = oracle(&["--cflags", "virtual"]);
        assert!(output.status.success(), "{output:?}");
        assert_eq!(resolve_with(f.reader(), "virtual", &[], false).unwrap().cflags,
            crate::options::split_shell_args(&String::from_utf8(output.stdout).unwrap()));
        eprintln!("pkgconf extended fields, quoted variables and providers: 13 comparisons passed");
    }

    #[test]
    fn search_paths_respect_environment_and_target() {
        use std::ffi::OsStr;
        let path = Some(OsStr::new("/env/a:/env/b"));
        let extra = vec!["/option".to_string()];
        for (arch, env, triple) in [("x86_64", "gnu", "x86_64-linux-gnu"),
            ("x86_64", "musl", "x86_64-linux-musl"), ("aarch64", "gnu", "aarch64-linux-gnu"),
            ("aarch64", "musl", "aarch64-linux-musl")] {
            let paths = search_paths(&extra, path, None, "linux", arch, env);
            assert_eq!(&paths[..3], &[PathBuf::from("/option"), PathBuf::from("/env/a"), PathBuf::from("/env/b")]);
            let local = PathBuf::from(format!("/usr/local/lib/{triple}/pkgconfig"));
            let system = PathBuf::from(format!("/usr/lib/{triple}/pkgconfig"));
            assert!(paths.iter().position(|p| p == &local).unwrap() < paths.iter().position(|p| p == Path::new("/usr/local/lib/pkgconfig")).unwrap());
            assert!(paths.contains(&system));
        }
        let mac = search_paths(&[], None, None, "macos", "aarch64", "");
        assert_eq!(&mac[..2], &[PathBuf::from("/opt/homebrew/lib/pkgconfig"), PathBuf::from("/opt/homebrew/share/pkgconfig")]);
        let overridden = search_paths(&extra, path, Some(OsStr::new("/isolated")), "macos", "aarch64", "");
        assert_eq!(overridden, ["/option", "/env/a", "/env/b", "/isolated"].map(PathBuf::from));
    }

    #[test]
    fn homebrew_metadata_follows_the_macos_release() {
        let plist = "<dict>\n\t<key>ProductName</key>\n\t<string>macOS</string>\n\t<key>ProductVersion</key>\n\t<string>27.2.1</string>\n</dict>";
        assert_eq!(homebrew_os_directory(plist).unwrap(),
            Path::new("/opt/homebrew/Library/Homebrew/os/mac/pkgconfig/27"));
        assert_eq!(homebrew_os_directory("<dict></dict>"), None);
    }

    #[test]
    fn slash_sysroot_filters_system_include() {
        let f = Fixture::new();
        f.write("p", "Name: p\nDescription: x\nVersion: 1\nCflags: -I${pc_sysrootdir}/usr/include -DOK\n");
        let mut reader = f.reader(); reader.sysroot = "/".into();
        assert_eq!(resolve_with(reader, "p", &[], false).unwrap().cflags, ["-DOK"]);
    }

    #[test]
    fn pkgconf_fragment_and_graph_order() {
        let have_oracle = match Command::new("pkgconf").arg("--version").output() {
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => false,
            Ok(output) => { assert!(output.status.success(), "pkgconf --version failed: {output:?}"); true },
            Err(e) => panic!("cannot run pkgconf: {e}"),
        };
        struct TempDir(std::path::PathBuf);
        impl Drop for TempDir { fn drop(&mut self) { let _ = std::fs::remove_dir_all(&self.0); } }
        let dir = TempDir(std::env::temp_dir().join(format!("gluon-pc-order-{}-{}", std::process::id(),
            std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos())));
        std::fs::create_dir_all(&dir.0).unwrap();
        let write = |name: &str, body: &str| std::fs::write(dir.0.join(format!("{name}.pc")),
            format!("Name: {name}\nDescription: fixture\nVersion: 1\n{body}\n")).unwrap();
        write("includes", "Cflags: -isystem /inc/a -isystem /inc/b -isystem /inc/a");
        write("frameworks", "Libs: -framework A -framework B -framework A");
        write("mixedlibs", "Libs: -framework A -lfoo -lbar -lfoo -L/x -lfoo -lbar -lfoo");
        write("mixedcflags", "Cflags: -isystem /x -DA -DB -DA -I/x -DA -DB -DA");
        write("threads", "Libs: -pthread -la -lb -la");
        write("multipleframeworks", "Libs: -framework A -la -lb -la -framework B -la -lb -la");
        write("repeatedmixed", "Libs: -framework A -la -lb -lc -la -ld -la");
        write("repeatedspecial", "Libs: -pthread -Wl,foo -pthread");
        write("xlinker", "Libs: -Xlinker --as-needed -Xlinker --no-as-needed");
        write("archives", "Libs: -L/a -L/b -L/a -lfirst -lsecond -lfirst -lthird\nLibs.private: -lprivate");
        write("groups", "Libs: -Wl,--start-group -lfirst -lsecond -lfirst -Wl,--end-group");
        write("diamond", "Requires: left right\nRequires.private: private\nCflags: -DA\nLibs: -la\nLibs.private: -lpa");
        write("left", "Requires: leaf\nRequires.private: leafprivate\nCflags: -DB\nLibs: -lb\nLibs.private: -lpb");
        write("right", "Requires: leaf\nCflags: -DC\nLibs: -lc");
        write("private", "Requires: leaf\nCflags: -DD\nLibs: -ld");
        write("leaf", "Cflags: -DE\nLibs: -le");
        write("leafprivate", "Cflags: -DF\nLibs: -lf");
        write("cycle", "Requires: cycleb sibling\nCflags: -DCA\nLibs: -lca");
        write("cycleb", "Requires.private: cyclec\nCflags: -DCB\nLibs: -lcb");
        write("cyclec", "Requires: cycleb cycleleaf\nCflags: -DCC\nLibs: -lcc");
        write("sibling", "Requires: cycleleaf\nCflags: -DCD\nLibs: -lcd");
        write("cycleleaf", "Cflags: -DCE\nLibs: -lce");
        // Private edges also affect the order of publicly reachable nodes.
        write("cross0", "Requires: cross3\nRequires.private: cross0\nCflags: -DN0\nLibs: -ln0\nLibs.private: -lpn0");
        write("cross1", "Requires: cross2\nRequires.private: cross3\nCflags: -DN1\nLibs: -ln1\nLibs.private: -lpn1");
        write("cross2", "Requires: cross0\nRequires.private: cross1\nCflags: -DN2\nLibs: -ln2\nLibs.private: -lpn2");
        write("cross3", "Requires: cross1\nRequires.private: cross2\nCflags: -DN3\nLibs: -ln3\nLibs.private: -lpn3");
        let reader = || Reader { paths: vec![dir.0.clone()], sysroot: String::new(),
            disable_uninstalled: false, allow_system_cflags: false, allow_system_libs: false, packages: HashMap::new() };
        let oracle = |name: &str, cflags: bool, static_link: bool| {
            let mut args = vec![if cflags { "--cflags" } else { "--libs" }];
            if static_link { args.push("--static"); }
            args.push(name);
            let output = Command::new("pkgconf").args(args).env("PKG_CONFIG_PATH", "")
                .env("PKG_CONFIG_LIBDIR", &dir.0).env("PKG_CONFIG_SYSROOT_DIR", "")
                .env_remove("PKG_CONFIG_DISABLE_UNINSTALLED").env_remove("PKG_CONFIG_ALLOW_SYSTEM_CFLAGS")
                .env_remove("PKG_CONFIG_ALLOW_SYSTEM_LIBS").output().unwrap();
            assert!(output.status.success(), "{output:?}");
            crate::options::split_shell_args(&String::from_utf8(output.stdout).unwrap())
        };
        // Expected word sequences also pin the exact observable order, rather
        // than allowing the reader and oracle to agree on a missing fragment.
        let cases = [
            ("includes", true, false, "-isystem /inc/a -isystem /inc/b -isystem /inc/a"),
            ("frameworks", false, false, "-framework A -framework B -framework A"),
            ("mixedlibs", false, false, "-framework A -lfoo -lfoo -L/x -lbar -lfoo"),
            ("mixedcflags", true, false, "-isystem /x -DA -DA -I/x -DA -DB -DA"),
            ("threads", false, false, "-pthread -la -lb -la"),
            ("multipleframeworks", false, false, "-framework A -la -framework B -la -lb -la"),
            ("repeatedmixed", false, false, "-framework A -la -lb -lc -ld -la"),
            ("repeatedspecial", false, false, "-Wl,foo -pthread"),
            ("archives", false, false, "-L/a -L/b -lsecond -lfirst -lthird"),
            ("archives", false, true, "-L/a -L/b -lsecond -lfirst -lthird -lprivate"),
            ("groups", false, true, "-Wl,--start-group -lfirst -lsecond -lfirst -Wl,--end-group"),
            ("diamond", true, false, "-DA -DB -DF -DC -DD -DE"),
            ("diamond", false, false, "-la -lb -lc -le"),
            ("diamond", false, true, "-la -lpa -lb -lpb -lf -lc -ld -le"),
            ("cycle", true, false, "-DCA -DCB -DCC -DCD -DCE"),
            ("cycle", false, false, "-lca -lcb -lcd -lce"),
            ("cycle", false, true, "-lca -lcb -lcc -lcd -lce"),
            ("cross0", true, false, "-DN0 -DN3 -DN2 -DN1"),
            ("cross0", false, false, "-ln0 -ln3 -ln2 -ln1"),
            ("cross0", false, true, "-ln0 -lpn0 -ln3 -lpn3 -ln2 -lpn2 -ln1 -lpn1"),
        ];
        for (name, cflags, static_link, expected) in cases {
            let expected = crate::options::split_shell_args(expected);
            let got = resolve_with(reader(), name, &[], static_link).unwrap();
            assert_eq!(if cflags { got.cflags } else { got.libs }, expected, "reader {name}");
            if have_oracle { assert_eq!(oracle(name, cflags, static_link), expected, "pkgconf {name}"); }
        }
        let intact = vec!["-Xlinker", "--as-needed", "-Xlinker", "--no-as-needed"];
        for static_link in [false, true] {
            assert_eq!(resolve_with(reader(), "xlinker", &[], static_link).unwrap().libs, intact);
        }
        if !have_oracle {
            eprintln!("SKIP pkgconf oracle comparisons: pkgconf is not installed; 20 reader cases passed");
            return;
        }
        // Exercise combinations too: opaque fragments can change which earlier
        // duplicate pkgconf merges, even when each individual flag matches.
        let options = ["-la", "-lb", "-lc", "-L/x", "-L/y", "-pthread", "-Wl,foo",
            "-framework A", "-framework B", "-isystem /x", "-DA", "-DB", "-I/x"];
        let mut seed = 10u64;
        for case in 0..128 {
            let mut words = Vec::new();
            for _ in 0..(case % 10 + 2) {
                seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1);
                words.push(options[((seed >> 32) as usize) % options.len()]);
            }
            let text = words.join(" ");
            write("mixed", &format!("Cflags: {text}\nLibs: {text}"));
            let actual = resolve_with(reader(), "mixed", &[], false).unwrap();
            assert_eq!(actual.cflags, oracle("mixed", true, false), "Cflags: {text}");
            assert_eq!(actual.libs, oracle("mixed", false, false), "Libs: {text}");
        }
        for case in 0..128 {
            for node in 0..5 {
                let mut lists = [Vec::new(), Vec::new(), Vec::new()];
                for list in &mut lists {
                    for _ in 0..2 {
                        seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1);
                        let dep = ((seed >> 32) % 7) as usize;
                        if dep < 5 { list.push(format!("graph{dep}")); }
                    }
                }
                let mut body = format!("Cflags: -DN{node}\nLibs: -ln{node}\nLibs.private: -lpn{node}");
                if !lists[0].is_empty() { body.push_str(&format!("\nRequires: {}", lists[0].join(" "))); }
                if !lists[1].is_empty() { body.push_str(&format!("\nRequires.private: {}", lists[1].join(" "))); }
                write(&format!("graph{node}"), &body);
            }
            for (cflags, static_link) in [(true, false), (false, false), (false, true)] {
                let actual = resolve_with(reader(), "graph0", &[], static_link).unwrap();
                assert_eq!(if cflags { actual.cflags } else { actual.libs }, oracle("graph0", cflags, static_link),
                    "graph {case}, cflags={cflags}, static={static_link}");
            }
        }
        // pkgconf 3.0.11 produces `--as-needed -Xlinker --no-as-needed`,
        // orphaning its first argument. Preserve both pairs instead; a newer
        // oracle which preserves the pairs is also acceptable.
        for static_link in [false, true] {
            let actual_oracle = oracle("xlinker", false, static_link);
            assert!(actual_oracle == intact || actual_oracle == ["--as-needed", "-Xlinker", "--no-as-needed"], "{actual_oracle:?}");
            assert_eq!(resolve_with(reader(), "xlinker", &[], static_link).unwrap().libs, intact);
        }
        eprintln!("pkgconf fragment and graph order: 20 exact cases, 256 mixed and 384 graph comparisons, plus shared and static Xlinker pair controls");
    }

    #[test]
    fn pkgconf_differential_corpus() {
        match Command::new("pkgconf").arg("--version").output() {
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
                eprintln!("SKIP pkgconf differential corpus: pkgconf is not installed");
                return;
            }
            Ok(output) => assert!(output.status.success(), "pkgconf --version failed: {output:?}"),
            Err(e) => panic!("cannot run pkgconf: {e}"),
        }
        let dir = std::env::temp_dir().join(format!("gluon-pkgconf-{}-{}", std::process::id(),
            std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()));
        std::fs::create_dir_all(dir.join("first")).unwrap();
        std::fs::create_dir_all(dir.join("second")).unwrap();
        let first = dir.join("first"); let second = dir.join("second");
        let write = |dir: &Path, name: &str, body: &str| {
            std::fs::write(dir.join(format!("{name}.pc")), format!("Name: {name}\nDescription: test\n{body}\n")).unwrap();
        };
        write(&first, "root", "prefix=/opt/root\ncustom=${prefix}/share\nVersion: 1.02b\nRequires: public >= 1.0\nRequires.private: private = 2\nCflags: -I${prefix}/include -DROOT -isystem /opt/system -include /opt/one -include /opt/two\nLibs: -L${prefix}/lib -lroot -lcommon -framework Cocoa -framework CoreFoundation -Wl,--start-group -la -lb -la -Wl,--end-group\nLibs.private: -lhidden");
        write(&first, "public", "Version: 1.0\nCflags: -I/opt/public -DPUBLIC\nLibs: -lpublic -lcommon");
        write(&first, "private", "Version: 2\nCflags: -DPRIVATE\nLibs: -lprivate");
        write(&first, "diamond", "Version: 1\nRequires: left right\nCflags: -DDIAMOND\nLibs: -ldiamond");
        write(&first, "left", "Version: 1\nRequires: leaf\nCflags: -DLEFT\nLibs: -lleft");
        write(&first, "right", "Version: 1\nRequires: leaf\nCflags: -DRIGHT\nLibs: -lright");
        write(&first, "leaf", "Version: 1\nCflags: -DLEAF\nLibs: -lleaf");
        write(&first, "independent", "Version: 1\nRequires: deep lone\nLibs: -lindependent");
        write(&first, "deep", "Version: 1\nRequires: leaf\nLibs: -ldeep");
        write(&first, "lone", "Version: 1\nLibs: -llone");
        write(&first, "bad", "Version: 1\nRequires: absent\nLibs: -lbad");
        write(&first, "bad-private", "Version: 1\nRequires.private: absent");
        write(&first, "conflict", "Version: 1\nRequires: public\nConflicts: public >= 1\nLibs: -lconflict");
        write(&second, "root", "Version: 9\nCflags: -DWRONG\nLibs: -lwrong");
        let paths = std::env::join_paths([&first, &second]).unwrap();
        let oracle = |args: &[&str], sysroot: &str| {
            Command::new("pkgconf").args(args).env("PKG_CONFIG_PATH", &paths)
                .env("PKG_CONFIG_LIBDIR", "").env("PKG_CONFIG_SYSROOT_DIR", sysroot)
                .env_remove("PKG_CONFIG_ALLOW_SYSTEM_CFLAGS").env_remove("PKG_CONFIG_ALLOW_SYSTEM_LIBS").env_remove("PKG_CONFIG_DISABLE_UNINSTALLED")
                .output().unwrap()
        };
        let reader = |sysroot: &str| Reader { paths: vec![first.clone(), second.clone()], sysroot: sysroot.to_string(), disable_uninstalled: false, allow_system_cflags: false, allow_system_libs: false, packages: HashMap::new() };
        let mut comparisons = 0;
        for sysroot in ["", "/opt/sysroot"] {
            for static_link in [false, true] {
                let got = resolve_with(reader(sysroot), "root", &[], static_link).unwrap();
                for (flag, value) in [("--cflags", &got.cflags), ("--libs", &got.libs)] {
                    let mut args = vec![flag]; if static_link { args.push("--static"); } args.push("root");
                    let expected = oracle(&args, sysroot);
                    assert!(expected.status.success(), "{:?}", expected);
                    assert_eq!(*value, crate::options::split_shell_args(&String::from_utf8(expected.stdout).unwrap()), "{args:?}, sysroot={sysroot}");
                    comparisons += 1;
                }
            }
            let got = resolve_with(reader(sysroot), "root", &[], false).unwrap();
            for var in ["custom", "prefix", "pcfiledir", "pc_sysrootdir"] {
                let output = oracle(&["--variable", var, "root"], sysroot);
                assert!(output.status.success());
                assert_eq!(got.variables[var], String::from_utf8(output.stdout).unwrap().trim(), "{var}");
                comparisons += 1;
            }
        }
        for (name, req) in [("root", ">=1.2"), ("root", "<1.2"), ("root", "=1.02b"), ("root", ">=9"), ("root", "!=1.02b"), ("absent", ""), ("bad", ""), ("bad-private", ""), ("conflict", "")] {
            let expr = if req.is_empty() { name.to_string() } else { format!("{name} {req}") };
            let expected = oracle(&["--exists", &expr], "").status.success();
            let versions = if req.is_empty() { vec![] } else { vec![req.to_string()] };
            assert_eq!(resolve_with(reader(""), name, &versions, false).is_some(), expected, "{expr}");
            comparisons += 1;
        }
        for left in ["1", "1.0", "1.02", "1.2a", "1.2~rc1", "1.2", "1.10", "2a", "2.0"] {
            write(&first, "versioned", &format!("Version: {left}"));
            for right in ["1", "1.0", "1.2", "1.2~rc1", "1.2a", "1.10", "2"] {
                for op in ["=", "<", ">"] {
                    let req = format!("{op} {right}");
                    let expr = format!("versioned {req}");
                    assert_eq!(version_matches(left, &[req]), oracle(&["--exists", &expr], "").status.success(), "{expr} actual {left}");
                    comparisons += 1;
                }
            }
        }
        for flag in ["--cflags", "--libs"] {
            let expected = oracle(&[flag, "diamond"], "");
            let got = resolve_with(reader(""), "diamond", &[], false).unwrap();
            let actual = if flag == "--cflags" { got.cflags } else { got.libs };
            assert_eq!(actual, crate::options::split_shell_args(&String::from_utf8(expected.stdout).unwrap()));
            comparisons += 1;
        }
        let expected = oracle(&["--libs", "independent"], "");
        assert_eq!(resolve_with(reader(""), "independent", &[], false).unwrap().libs,
            crate::options::split_shell_args(&String::from_utf8(expected.stdout).unwrap()));
        comparisons += 1;
        // Swap PKG_CONFIG_PATH ordering and compare the selected version.
        let reverse = std::env::join_paths([&second, &first]).unwrap();
        let expected = Command::new("pkgconf").args(["--modversion", "root"])
            .env("PKG_CONFIG_PATH", reverse).env("PKG_CONFIG_LIBDIR", "").output().unwrap();
        let mut reversed = reader(""); reversed.paths.reverse();
        assert_eq!(resolve_with(reversed, "root", &[], false).unwrap().version,
            String::from_utf8(expected.stdout).unwrap().trim());
        comparisons += 1;
        write(&first, "uninstalled", "Version: 1");
        write(&first, "uninstalled-uninstalled", "Version: 2");
        let expected = oracle(&["--modversion", "uninstalled"], "");
        assert_eq!(resolve_with(reader(""), "uninstalled", &[], false).unwrap().version,
            String::from_utf8(expected.stdout).unwrap().trim());
        comparisons += 1;
        assert_eq!(comparisons, 219);
        eprintln!("pkgconf differential corpus: {comparisons} comparisons passed");
        std::fs::remove_dir_all(dir).unwrap();
    }
}
