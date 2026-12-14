##! Normalization for differential parity (P-6).
##!
##! - Paths: replace absolute build/source dirs with placeholders.
##! - Commands: replace compiler paths with basename, sort non-semantic args
##!   (-I, -D, -L, -isystem) while preserving semantic order for -o, inputs.
##! - Artifacts: for text, normalize paths; for binaries, compare symbols.

## A build or source directory and the placeholder that stands for it.
export type Replacement = {old: Str, new: Str}

## Whether two command sets agree, and both sets when they do not.
export type Comparison = {ok: Bool, diff: Str}

pure is_order_insensitive(token: Str) -> Bool {
  token.starts_with("-I") or token.starts_with("-D") or token.starts_with("-L") or token.starts_with("-isystem") or token.starts_with(
    "-isysroot",
  )
}

pure program_name(program: Str) -> Str {
  let components = [component for component in program.split("/") if component != "" and component != "."]
  if components.is_empty() { "" } else { components[-1] }
}

## Replace each build or source directory with its placeholder, in order.
export pure normalize_path(text: Str, replacements: List[Replacement]) -> Str {
  var normalized = text
  for replacement in replacements {
    normalized = normalized.replace(replacement.old, with: replacement.new)
  }

  normalized
}

## Normalize one command line so order-insensitive arguments compare equal.
export pure normalize_command(command: Str, replacements: List[Replacement]) -> Str {
  var parts = normalize_path(command, replacements).words()
  return "" when parts.is_empty()
  if parts[0].starts_with("/") {
    parts = [program_name(parts[0]), @parts[1..]]
  }

  let sortable = [part for part in parts if is_order_insensitive(part)] |> sort
  var rest = [part for part in parts if ! is_order_insensitive(part)]
  if ! sortable.is_empty() {
    var output_at = rest.len()
    for index in range(rest.len()) {
      if rest[index] == "-o" {
        output_at = index
        break
      }
    }

    rest = [@rest[..output_at], @sortable, @rest[output_at..]]
  }

  rest.join(" ")
}

## Compare two command sets after normalization, ignoring command order.
export pure compare_command_sets(
  reference: List[Str],
  candidate: List[Str],
  replacements: List[Replacement],
) -> Comparison {
  let expected = [normalize_command(command, replacements) for command in reference] |> sort
  let actual = [normalize_command(command, replacements) for command in candidate] |> sort
  return Comparison(true, "") when expected == actual
  let report = [
    f"ref cmds ({expected.len()}):",
    @[f"  {command}" for command in expected],
    f"cand cmds ({actual.len()}):",
    @[f"  {command}" for command in actual],
  ]
  Comparison(false, report.join("\n"))
}

proc selftest() {
  let replacements = [
    Replacement(old: "/tmp/ref/build", new: "$BUILD"),
    Replacement(old: "/tmp/cand/build", new: "$BUILD"),
    Replacement(old: "/tmp/src", new: "$SRC"),
  ]
  assert normalize_path("/tmp/ref/build/a.o", replacements) == "$BUILD/a.o"
  assert normalize_path("/tmp/cand/build/a.o", replacements) == "$BUILD/a.o"
  let first = normalize_command("cc -D2 -D1 -c /tmp/src/a.c -o /tmp/ref/build/a.o", replacements)
  let second = normalize_command("/usr/bin/cc -D1 -D2 -c /tmp/src/a.c -o /tmp/cand/build/a.o", replacements)
  assert first == second, f"{first} != {second}"
  assert compare_command_sets(["cc -D1 -c a.c -o a.o"], ["cc -D1 -c a.c -o a.o"], []).ok
  assert ! compare_command_sets(["cc -D1 -c a.c -o a.o"], ["cc -D2 -c a.c -o a.o"], []).ok
  print "normalize selftest ok"
}

proc main(...argv: List[Str]) {
  guard argv == ["--selftest"] else {
    eprint "usage: normalize.xsh --selftest"
    exit 2
  }
  match selftest() {
    Ok(_) => {}
    Err(error) => {
      eprint f"normalize selftest failed: {error.message}"
      exit 1
    }
  }
}
