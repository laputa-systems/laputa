##! The CI shards divide the suites of `make test` by recorded time and check that every suite ran once.

use ci.shards

const TIMINGS: Map[Int] = {linux: 6, pm: 66, system: 46, xinit: 29}

pure unit_run(unit: Str, passed: Bool) -> shards.ShardUnitRun {
  shards.ShardUnitRun(unit:, ms: 1, passed:)
}

pure record(index: Int, count: Int, units: List[Str]) -> shards.ShardRecord {
  shards.ShardRecord(index:, count:, units: [unit_run(unit, true) for unit in units])
}

proc verdict(records: List[shards.ShardRecord]) -> Str {
  match shards.shard_verify(TIMINGS, records) {
    Ok(_) => "ok"
    Err(shards.ShardError.Uncovered {unit, ..}) => f"uncovered {unit}"
    Err(shards.ShardError.Repeated {unit, ..}) => f"repeated {unit}"
    Err(shards.ShardError.Misplaced {unit, planned, ran, ..}) => f"misplaced {unit} {planned} {ran}"
    Err(shards.ShardError.Unplanned {unit, ..}) => f"unplanned {unit}"
    Err(shards.ShardError.NotPassed {unit, ..}) => f"not passed {unit}"
    Err(shards.ShardError.BadShape {detail, ..}) => detail
    Err(error) => error.message
  }
}

test test_partition_packs_heaviest_units_first_into_the_lightest_shard {
  assert shards.shard_partition({a: 5, b: 3, c: 3, d: 1}, 2) == [["a", "d"], ["b", "c"]]
  assert shards.shard_partition(TIMINGS, 3) == [["pm"], ["system"], ["linux", "xinit"]]
  assert shards.shard_partition(TIMINGS, 1) == [["linux", "pm", "system", "xinit"]]
  assert shards.shard_partition(TIMINGS, 5)[4] == []
}

test test_partition_does_not_depend_on_the_order_of_the_timings {
  assert shards.shard_partition({a: 2, b: 2, c: 2}, 2) == shards.shard_partition({c: 2, b: 2, a: 2}, 2)
  assert shards.shard_partition({a: 2, b: 2, c: 2}, 2) == [["a", "c"], ["b"]]
}

test test_slices_are_index_over_count_from_one {
  assert shards.shard_parse("2/3")? == shards.ShardSlice(index: 2, count: 3)
  for text in ["0/3", "4/3", "1", "a/3", "1/0", "1/2/3", ""] {
    assert shards.shard_parse(text) is Err(_), text
  }
}

test test_verify_accepts_a_split_that_ran_every_unit_once {
  assert verdict([record(1, 3, ["pm"]), record(2, 3, ["system"]), record(3, 3, ["linux", "xinit"])]) == "ok"
  assert verdict([record(2, 3, ["system"]), record(3, 3, ["xinit", "linux"]), record(1, 3, ["pm"])]) == "ok"
}

test test_verify_rejects_every_way_a_unit_can_miss_its_one_run {
  assert verdict([record(1, 3, ["pm"]), record(2, 3, ["system"]), record(3, 3, ["linux"])]) == "uncovered xinit"
  assert verdict([record(1, 3, []), record(2, 3, ["system"]), record(3, 3, ["linux", "xinit"])]) == "uncovered pm"
  assert verdict([record(1, 3, ["pm"]), record(2, 3, ["system", "pm"]), record(3, 3, ["linux", "xinit"])]) == "misplaced pm 1 2"
  assert verdict([record(1, 2, ["linux", "pm"]), record(1, 2, ["linux", "pm"])]) == "the jobs are not slices 1 to COUNT, each once"
  assert verdict([record(1, 3, ["pm"]), record(2, 3, ["system"]), record(3, 3, ["linux", "xinit", "extra"])]) == "unplanned extra"
  assert verdict([record(1, 3, ["pm"]), record(2, 3, ["system"]), record(3, 3, ["linux", "xinit", "xinit"])]) == "repeated xinit"
}

test test_verify_rejects_a_failed_unit_and_inconsistent_jobs {
  let failed = shards.ShardRecord(index: 3, count: 3, units: [unit_run("linux", true), unit_run("xinit", false)])
  assert verdict([record(1, 3, ["pm"]), record(2, 3, ["system"]), failed]) == "not passed xinit"
  assert verdict([record(1, 3, ["pm"]), record(2, 3, ["system"])]) == "the jobs are not slices 1 to COUNT, each once"
  assert verdict([record(1, 2, ["linux", "pm"]), record(2, 3, ["system", "xinit"])]) == "the jobs disagree on the number of shards"
  assert verdict([]) == "the jobs disagree on the number of shards"
}

test test_timings_name_the_suites_of_make_test {
  let makefile = fp"Makefile".read_text()?
  let declared = [line for line in makefile.lines() if line.starts_with("TEST_UNITS := ")]
  assert declared.len() == 1, "the Makefile must declare TEST_UNITS once"
  let units = declared[0].split(":=")[1].fields() |> sort
  let timings: Map[Int] = json.read(fp"ci/timings.json")?.require()?
  let weighted = [unit for {key: unit, value: ms} in timings] |> sort
  assert units == weighted, "ci/timings.json weights exactly the TEST_UNITS"
  for unit in units {
    assert f"\ntest-{unit}:" in makefile, f"the Makefile has no test-{unit} target"
  }
  for {key: unit, value: ms} in timings {
    assert ms >= 1, unit
  }
}

test test_run_records_the_units_of_a_shard_and_stops_at_a_failure [fs, process, error] { |ctx|
  tempdir dir {
    let passing = run.capture --text $ctx.xsh_bin ci/shards.xsh -- run 3/3 $dir/pass echo
    assert passing.status.ok, passing.stderr
    assert "test-linux" in passing.stdout and "test-xinit" in passing.stdout, passing.stdout
    let passed = json.read(fp"{dir}/pass/shard.json")?.require(shards.ShardRecord)?
    assert [entry.unit for entry in passed.units] == ["linux", "xinit"]
    assert [entry.passed for entry in passed.units] == [true, true]

    let failing = run.capture --text $ctx.xsh_bin ci/shards.xsh -- run 3/3 $dir/fail false
    assert failing.status.exited_with(1), failing.stderr
    assert "linux did not pass" in failing.stderr, failing.stderr
    let stopped = json.read(fp"{dir}/fail/shard.json")?.require(shards.ShardRecord)?
    assert [entry.unit for entry in stopped.units] == ["linux"], "a failed unit stops its shard"
    assert [entry.passed for entry in stopped.units] == [false]

    let verified = run.capture --text $ctx.xsh_bin ci/shards.xsh -- verify $dir/fail
    assert verified.status.exited_with(1), verified.stderr
  }
}
