##! Who may run what as whom. The file has the rules of OpenBSD's doas.conf without quotes, variables, persist, keepenv and setenv.

## What the rules say about a command.
export enum Answer: Str { No = "no", Password = "password", Free = "free" }

## One line of the file. A part that is null matches everything.
export type Rule = {permit: Bool, nopass: Bool, who: Str, target: Str?, command: Str?, args: List[Str]?}

pure rule_of(words: List[Str]) -> Result[Rule, Error] {
  guard words[0] in ["permit", "deny"] else { fail f"a rule begins with permit or deny, not {words[0]}" }
  let permit = words[0] == "permit"
  let nopass = words.len() > 1 and words[1] == "nopass"
  guard permit or !nopass else { fail "deny takes no option" }
  var rest = words[if nopass { 2 } else { 1 }..]
  guard !rest.is_empty() else { fail "the rule names nobody" }
  let who = rest[0]
  guard who not in ["nopass", "nolog", "persist", "keepenv", "setenv", "as", "cmd", "args"] else { fail f"{who} is not supported here" }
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
    let words = line.split("#")[0].words()
    continue when words.is_empty()
    for mark in ["\"", "'", "\\", "{", "}", "$"] {
      guard mark not in line.split("#")[0] else { fail f"line {number}: {mark} is not supported" }
    }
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

## The rules in FILE, which only root may be able to change.
export proc load(file: Path) [fs, error] -> Result[List[Rule], Error] {
  let stat = fs.stat(file)?
  guard stat.kind == "file" and stat.uid == 0 and stat.mode.bit_and(0o022) == 0 else { fail f"{file} is not a file that only root can change" }
  parse(file.read_text()?)
}
