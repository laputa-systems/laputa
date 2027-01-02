##! The CI path filter skips the tests only for documents no suite reads, and only on a green tip.

use ci.changes

proc table() -> Result[List[Str]] {
  changes.parse_table(fp"ci/skipped-paths.txt".read_text()?)
}

test test_a_glob_star_crosses_directories_and_nothing_else_is_special {
  assert changes.glob_matches("docs/*.md", "docs/PM.md")
  assert changes.glob_matches("docs/*.md", "docs/rfc/LAP-51-c-free-userspace.md")
  assert ! changes.glob_matches("docs/*.md", "docs/PM.md.bak")
  assert ! changes.glob_matches("docs/*.md", "xdocs/PM.md")
  assert ! changes.glob_matches("TODO.md", "docs/TODO.md")
  assert changes.glob_matches("a*b*c", "aXbYc")
  assert ! changes.glob_matches("a*b*c", "acb")
}

test test_tables_reject_what_they_cannot_match {
  assert changes.parse_table("# note\nTODO.md # trailing\n\ndocs/*.md\n")? == ["TODO.md", "docs/*.md"]
  assert changes.parse_table("docs/?.md\n") is Err(_)
  assert changes.parse_table("docs/[a].md\n") is Err(_)
  assert changes.parse_table("two words\n") is Err(_)
}

test test_the_tests_run_unless_every_path_is_a_skipped_document [fs, error] {
  let patterns = table()?
  assert ! changes.needs_tests(patterns, ["work/tickets/LAP-1.json", "work/decisions/lap-1-choice.json"])
  assert ! changes.needs_tests(
    patterns,
    ["docs/PM.md", "docs/rfc/LAP-51-c-free-userspace.md", "AGENTS.md", "README.md"],
  )
  assert ! changes.needs_tests(patterns, ["xinit/README.md", "xinit/docs/INIT.md"])
  assert changes.needs_tests(patterns, ["docs/PM.md", "Makefile"])
  assert changes.needs_tests(patterns, ["xinit/docs/demo-service.xsh"])
  assert changes.needs_tests(patterns, ["packages/linux/README.md"])
  assert changes.needs_tests(patterns, ["tests/pm/fixtures/trust-server/Cargo.toml"])
  assert changes.needs_tests(patterns, ["tests/pm/fixtures/trust-update/README.md"])
  assert changes.needs_tests(patterns, [".github/workflows/ci.yml"])
  assert changes.needs_tests(patterns, ["ci/changes.xsh"])
  assert changes.needs_tests(patterns, ["docs/new-script.xsh"])
  assert changes.needs_tests(patterns, ["a-file-no-line-names"])
  assert ! changes.needs_tests(patterns, [])
}

test test_only_markdown_and_work_records_are_ever_skipped [fs, error] {
  for pattern in table()? {
    assert pattern.ends_with(".md") or pattern in ["work/tickets/*.json", "work/decisions/*.json"], f"{pattern} would skip more than documents"
  }
}

test test_a_push_is_diffed_only_against_the_tip_it_replaced {
  let tip = "a1"
  assert changes.plan(.PushEvent, .Branch, tip, false, tip) == changes.PushedOnto(tip)
  assert changes.plan(.PushEvent, .Branch, "b2", false, tip) == changes.RunAll(.NotOnTheReplacedTip)
  assert changes.plan(.PushEvent, .Branch, tip, false, null) == changes.RunAll(.NoParent)
  assert changes.plan(.PushEvent, .Elsewhere("refs/tags/v1"), tip, false, tip) == changes.RunAll(
    .NotABranchUpdate("refs/tags/v1"),
  )
  assert changes.plan(.PullRequestEvent, .Branch, "", true, tip) == .BaseOfMerge
  assert changes.plan(.PullRequestEvent, .Branch, "", false, tip) == changes.RunAll(.NotAMergeCommit)
  assert changes.plan(.OtherEvent("workflow_dispatch"), .Branch, "", false, tip) == changes.RunAll(
    .NoBase("workflow_dispatch"),
  )
}

test test_a_tip_counts_as_green_only_when_its_newest_run_passed {
  let workflow = ".github/workflows/ci.yml"
  let failed = changes.RunRow(path: workflow, status: "completed", conclusion: "failure", run_number: 7, run_attempt: 1)
  let passed = changes.RunRow(path: workflow, status: "completed", conclusion: "success", run_number: 7, run_attempt: 2)
  let older = changes.RunRow(path: workflow, status: "completed", conclusion: "success", run_number: 6, run_attempt: 1)
  let other = changes.RunRow(
    path: ".github/workflows/lint.yml",
    status: "completed",
    conclusion: "success",
    run_number: 9,
    run_attempt: 1,
  )
  let running = changes.RunRow(path: workflow, status: "in_progress", conclusion: null, run_number: 8, run_attempt: 1)
  assert ! changes.newest_passed([], workflow)
  assert changes.newest_passed([changes.run_of(older)], workflow)
  assert ! changes.newest_passed([changes.run_of(older), changes.run_of(failed)], workflow)
  assert changes.newest_passed([changes.run_of(failed), changes.run_of(passed)], workflow)
  assert ! changes.newest_passed([changes.run_of(other)], workflow)
  assert ! changes.newest_passed([changes.run_of(older), changes.run_of(running)], workflow)
}
