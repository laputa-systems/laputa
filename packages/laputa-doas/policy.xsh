##! Who may run what as whom. The files have the rules of OpenBSD's doas.conf without quotes. What persist, keepenv, setenv and nolog ask for is not
##! done: each command asks again, gets a new environment and is logged.

## What the rules say about a command.
export enum Answer: Str { No = "no", Password = "password", Free = "free" }

const OPTIONS = ["nopass", "persist", "keepenv", "nolog", "setenv"]

## One line of the file. A part that is null matches everything.
export type Rule = {permit: Bool, nopass: Bool, who: Str, target: Str?, command: Str?, args: List[Str]?}

pure rule_of(words: List[Str]) -> Result[Rule, Error] {
  guard words[0] in ["permit", "deny"] else { fail f"a rule begins with permit or deny, not {words[0]}" }
  let permit = words[0] == "permit"
  var nopass = false
  var rest = words[1..]
  while !rest.is_empty() and rest[0] in OPTIONS {
    guard permit else { fail "deny takes no option" }
    let option = rest[0]
    rest = rest[1..]
    if option == "nopass" { nopass = true }
    if option == "setenv" {
      guard "}" in rest and rest[0] == "{" else { fail "setenv needs { and }" }
      while rest[0] != "}" { rest = rest[1..] }
      rest = rest[1..]
    }
  }
  for word in rest { guard "{" not in word and "}" not in word and "$" not in word else { fail f"{word} is not supported" } }
  guard !rest.is_empty() else { fail "the rule names nobody" }
  let who = rest[0]
  guard who not in ["as", "cmd", "args"] else { fail f"{who} is not supported here" }
  rest = rest[1..]
  var target: Str? = null
  var command: Str? = null
  var args: List[Str]? = null
  if rest.len() >= 2 and rest[0] == "as" {
    target = rest[1]
    rest = rest[2..]
  }
  if rest.len() >= 2 and rest[0] == "cmd" {
    command = rest[1]
    rest = rest[2..]
    if !rest.is_empty() and rest[0] == "args" {
      args = rest[1..]
      rest = []
    }
  }
  guard rest.is_empty() else { fail f"{rest[0]} is not expected here" }
  Ok(Rule(permit:, nopass:, who:, target:, command:, args:))
}

## Read the rules. One line that is not understood makes the whole file wrong, so that nothing is permitted by mistake.
export pure parse(text: Str) -> Result[List[Rule], Error] {
  var rules: List[Rule] = []
  var number = 0
  for line in text.lines() {
    number += 1
    let text = line.split("#")[0]
    let words = text.replace("{", with: " { ").replace("}", with: " } ").words()
    continue when words.is_empty()
    for mark in ["\"", "'", "\\"] { guard mark not in text else { fail f"line {number}: {mark} is not supported" } }
    match rule_of(words) {
      Ok(rule) => { rules += [rule] }
      Err(problem) => { fail f"line {number}: {problem.message}" }
    }
  }
  Ok(rules)
}

## Decide about ARGV. WHO has the names of the caller: the user, its number, and each group with a colon before it. TARGET has those of the user to
## become. The last rule that matches decides.
export pure decide(rules: List[Rule], who: List[Str], target: List[Str], argv: List[Str]) -> Answer {
  var answer: Answer = .No
  for rule in rules {
    continue unless rule.who in who
    if let wanted = rule.target { continue unless wanted in target }
    if let command = rule.command { continue unless command == argv[0] }
    if let args = rule.args { continue unless args == argv[1..] }
    answer = if !rule.permit { .No } else if rule.nopass { .Free } else { .Password }
  }
  answer
}

## Whether only root can change what has this owner and mode.
export pure only_roots(uid: Int, mode: Int) -> Bool {
  uid == 0 and mode.bit_and(0o022) == 0
}

proc require_roots(place: Path, kind: Str) [fs, error] -> Result[Unit, Error] {
  let stat = fs.stat(place)?
  guard stat.kind == kind and only_roots(stat.uid, stat.mode) else { fail f"{place} is not a {kind} that only root can change" }
}

## The rules in FILE, which only root may be able to change.
export proc load(file: Path) [fs, error] -> Result[List[Rule], Error] {
  require_roots(file, "file")
  match parse(file.read_text()?) {
    Ok(rules) => Ok(rules)
    Err(problem) => { fail f"{file}: {problem.message}" }
  }
}

## The files whose names end in .conf in DIRECTORY, in the order of their names. There are none if it is missing.
export proc more_files(directory: Path) [fs, error] -> Result[List[Path], Error] {
  return Ok([]) unless directory.exists(follow_symlinks: false)?
  let names = [entry.name for entry in fs.children(directory)? if entry.name.ends_with(".conf")] |> sort
  Ok([fp"{directory}/{name}" for name in names])
}

## The rules in FILE, then those in the files of DIRECTORY. One wrong file makes all of it wrong, and so does a directory where somebody other than
## root can remove one.
export proc load_all(file: Path, directory: Path) [fs, error] -> Result[List[Rule], Error] {
  var rules = load(file)?
  if directory.exists(follow_symlinks: false)? { require_roots(directory, "dir") }
  for more in more_files(directory)? { rules += load(more)? }
  Ok(rules)
}
