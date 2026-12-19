##! Decides whether a change can affect the CI job's tests at all.
##!
##!     sh ci/xsh-run TARGET ci/xsh-runtime.lock ci/changes.xsh -- paths TABLE PATH...
##!     sh ci/xsh-run TARGET ci/xsh-runtime.lock ci/changes.xsh -- ci TABLE REPOSITORY WORKFLOW
##!
##! TABLE is the one checked-in list of globs for the paths that no suite reads
##! (ci/skipped-paths.txt). Each mode prints `test=true` or `test=false` for
##! $GITHUB_OUTPUT: false only when every changed path matches the table.
##!
##! `ci` diffs a pull request's merge commit against its first parent, the base
##! branch tip it was merged into, which is the change since the merge base. A push is
##! diffed against the tip it replaced ($CHANGES_BEFORE, the event's `before`) when
##! that tip is its first parent, which is how a merged pull request or a single
##! commit lands, and WORKFLOW's push run on that tip passed. A filtered push
##! therefore reports green only on top of a green tip, so it cannot hide a red main.
##! Any other event, a push to a tag, a push of several commits or a force-push, a
##! tip whose run failed, is still running or cannot be looked up, a failed diff and a
##! path the table does not name all turn the tests on: a filter that cannot tell what
##! changed runs everything. The lookup needs `gh` and GH_TOKEN with actions: read.
##!
##! Adapted from laputa-systems/stuff xsh/ci/path_filter.xsh at a5981240, reduced to
##! one group and no aggregate job because this workflow has one job. It runs on the
##! pinned runtime of ci/xsh-runtime.lock; its tests run on the XSH that make test uses.

## A workflow run as GitHub lists it.
export type RunRow = {path: Str, status: Str, conclusion: Str?, run_number: Int, run_attempt: Int}

## One page of GitHub's run listing.
export type RunPage = {total_count: Int, workflow_runs: List[RunRow]}

## A table that cannot be read.
export error TableError = UnsupportedGlob(line: Int, pattern: Str) | BadRule(line: Int, text: Str)

## The event that started the run, as far as the filter tells them apart.
export enum Event { PullRequestEvent, PushEvent, OtherEvent(Str) }

## Where a pushed ref points.
export enum RefKind { Branch, Elsewhere(Str) }

## Why every test runs.
export enum Reason {
    NotAMergeCommit,
    NotABranchUpdate(Str),
    NotOnTheReplacedTip,
    NoParent,
    NoBase(Str),
    TipNotPassed(Str),
    LookupFailed(Str),
    DiffFailed(Str),
}

## What a run is diffed against: its first parent, a pushed tip once that tip's
## run is known to have passed, or nothing, which runs everything.
export enum Plan { RunAll(Reason), BaseOfMerge, PushedOnto(Str) }

## What the mapping is taken from: the paths that differ from a revision, or
## everything.
export enum Basis { RunEverything(Reason), Since(Str) }

## Whether a workflow run finished with success; nothing else counts.
export enum Outcome { Passed, NotPassed }

## A workflow run of the lookup, newest by number and attempt.
export type Run = {path: Str, outcome: Outcome, number: Int, attempt: Int}

## Whether `path` matches `pattern`, where each `*` stands for any run of characters,
## `/` included.
export pure glob_matches(pattern: Str, subject: Str) -> Bool {
  let pieces = pattern.split("*")
  return subject == pattern when pieces.len() == 1
  let first = pieces[0]
  let last = pieces[-1]
  return false when ! subject.starts_with(first) or ! subject.ends_with(last)
  let end = subject.byte_len() - last.byte_len()
  var at = first.byte_len()
  return false when end < at
  for middle in pieces[1..pieces.len() - 1] {
    guard let found = subject.find(middle, start: at) else { return false }
    at = found + middle.byte_len()
    return false when at > end
  }

  true
}

## Reads the table: one glob per line, `#` starts a comment. Only `*` is special.
export pure parse_table(text: Str) -> Result[List[Str], Error] {
  var patterns = []
  var line = 0
  for raw in text.lines() {
    line += 1
    let words = raw.split("#")[0].fields()
    continue when words.is_empty()
    return Err(TableError.BadRule(line:, text: words.join(" "))) when words.len() != 1
    return Err(TableError.UnsupportedGlob(line:, pattern: words[0])) when "?" in words[0] or "[" in words[0]
    patterns += [words[0]]
  }

  patterns
}

## Whether any of the paths is one no suite skips: it matches no pattern. A change
## with no paths needs no tests.
export pure needs_tests(patterns: List[Str], paths: List[Str]) -> Bool {
  for changed_path in paths {
    var skipped = false
    for pattern in patterns {
      skipped = true when glob_matches(pattern, changed_path)
    }

    return true when ! skipped
  }

  false
}

## Reads GitHub's event name.
export pure event_of(name: Str) -> Event {
  match name {
    "pull_request" => PullRequestEvent
    "push" => PushEvent
    else => OtherEvent(name)
  }
}

## Reads a pushed ref.
export pure ref_kind(ref: Str) -> RefKind {
  if ref.starts_with("refs/heads/") { Branch } else { Elsewhere(ref) }
}

## What a run is diffed against. `merged` says the checked-out commit has a second
## parent; `parent` is its first parent, if any; `before` is the commit a push
## replaced.
export pure plan(event: Event, ref: RefKind, before: Str, merged: Bool, parent: Str?) -> Plan {
  match event {
    PullRequestEvent => if merged { BaseOfMerge } else { RunAll(NotAMergeCommit) }
    OtherEvent(name) => RunAll(NoBase(name))
    PushEvent => {
      match ref {
        Elsewhere(name) => RunAll(NotABranchUpdate(name))
        Branch => {
          guard let tip = parent else { return RunAll(NoParent) }
          if tip == before { PushedOnto(tip) } else { RunAll(NotOnTheReplacedTip) }
        }
      }
    }
  }
}

## Reads GitHub's status and conclusion of a run.
export pure outcome(status: Str, conclusion: Str?) -> Outcome {
  if status == "completed" and (conclusion ?? "") == "success" { Passed } else { NotPassed }
}

## A run as the lookup reads it.
export pure run_of(row: RunRow) -> Run {
  {path: row.path, outcome: outcome(row.status, row.conclusion), number: row.run_number, attempt: row.run_attempt}
}

## Whether the newest run of the workflow among `runs` finished with success.
export pure newest_passed(runs: List[Run], workflow: Str) -> Bool {
  var newest: Run? = null
  for found in runs {
    continue when found.path != workflow
    if let current = newest {
      continue when found.number < current.number
      continue when found.number == current.number and found.attempt < current.attempt
    }

    newest = found
  }

  guard let latest = newest else { return false }
  latest.outcome == Passed
}

## Describes why every test runs.
export pure describe(reason: Reason) -> Str {
  match reason {
    NotAMergeCommit => "the pull request checkout is not a merge commit"
    NotABranchUpdate(name) => f"a push to {name} is not a branch update"
    NotOnTheReplacedTip => "the push does not land on the tip it replaced"
    NoParent => "the pushed commit has no parent"
    NoBase(event) => f"a {event} event has no base to diff"
    TipNotPassed(workflow) => f"{workflow} has no passing push run on the tip it replaced"
    LookupFailed(message) => f"cannot look up the tip's run: {message}"
    DiffFailed(message) => f"cannot list the changed paths: {message}"
  }
}

proc git(...arguments: List[Str]) -> Result[Str] {
  let response = run.capture --text git -c core.quotepath=off @arguments
  guard response.status.ok else { fail f"git {arguments.join(" ")} failed: {response.stderr.trim()}" }
  response.stdout.trim()
}

proc api(endpoint: Str) -> Result[Str] {
  let response = run.capture --text gh api --method GET $endpoint
  guard response.status.ok else { fail f"cannot query {endpoint}: {response.stderr.trim()}" }
  response.stdout
}

# Whether the workflow's push run on the commit passed.
proc passed_on(repository: Str, workflow: Str, commit: Str) -> Result[Bool, Error] {
  let page = json.decode(api(f"repos/{repository}/actions/runs?head_sha={commit}&event=push&per_page=100")?)?.require(RunPage)?
  guard page.total_count == page.workflow_runs.len() else { fail f"incomplete run list for {commit}" }
  newest_passed([run_of(row) for row in page.workflow_runs], workflow)
}

# The first parent of the checked-out commit, if it has one.
proc first_parent() [process, error] -> Str? {
  let parent = try run.capture --text git rev-parse --verify --quiet "HEAD^1"
  if let Ok(found) = parent { found.stdout.trim() } else { null }
}

proc basis(repository: Str, workflow: Str) -> Basis {
  let merged = try run.capture --text git rev-parse --verify --quiet "HEAD^2"
  let event = event_of(e"GITHUB_EVENT_NAME" ?? "")
  let ref = ref_kind(e"GITHUB_REF" ?? "")
  match plan(event, ref, e"CHANGES_BEFORE" ?? "", merged is Ok(_), first_parent()) {
    RunAll(reason) => RunEverything(reason)
    BaseOfMerge => Since("HEAD^1")
    PushedOnto(tip) => {
      match passed_on(repository, workflow, tip) {
        Ok(passed) => if passed { Since(tip) } else { RunEverything(TipNotPassed(workflow)) }
        Err(failure) => RunEverything(LookupFailed(failure.message))
      }
    }
  }
}

# A move is listed under both of its paths, so a file moved out of a skipped
# directory still counts.
proc changed(base: Str, head: Str) -> Result[List[Str]] {
  git("diff", "--name-only", "--no-renames", base, head)?.lines()
}

proc mapping(patterns: List[Str], source: Basis) [process, error, io] {
  match source {
    Since(base) => {
      match changed(base, "HEAD") {
        Ok(paths) => print f"test={needs_tests(patterns, paths)}"
        Err(failure) => {
          eprint f"ci_changes: {describe(DiffFailed(failure.message))}; running everything"
          print "test=true"
        }
      }
    }
    RunEverything(reason) => {
      eprint f"ci_changes: {describe(reason)}; running everything"
      print "test=true"
    }
  }
}

proc load(table: Str) -> Result[List[Str], Error] {
  parse_table(fp"{table}".read_text()?)
}

proc paths_command(table: Str, paths: List[Str]) [fs, error, io] {
  print f"test={needs_tests(load(table)?, paths)}"
}

proc ci_command(table: Str, repository: Str, workflow: Str) {
  mapping(load(table)?, basis(repository, workflow))
}

proc main(...arguments: List[Str]) [fs, process, env, error, io] {
  guard ! arguments.is_empty() else {
    eprint "ci_changes: expected paths TABLE PATH... or ci TABLE REPOSITORY WORKFLOW"
    exit 2
  }
  match arguments[0] {
    "paths" if arguments.len() >= 3 => paths_command(arguments[1], arguments[2..])
    "ci" if arguments.len() == 4 => ci_command(arguments[1], arguments[2], arguments[3])
    else => {
      eprint "ci_changes: expected paths TABLE PATH... or ci TABLE REPOSITORY WORKFLOW"
      exit 2
    }
  }
}
