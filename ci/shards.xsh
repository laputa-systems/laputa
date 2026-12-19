##! Splits the units of `make test` across CI jobs and checks that the split ran
##! every unit once.
##!
##! A unit is one of the suites `make test` runs, `make test-UNIT`. A job runs one
##! shard, `INDEX/COUNT`, of the units: they are packed heaviest first into the
##! lightest shard, weighted by the milliseconds recorded for them in
##! `ci/timings.json`, whose keys are the units. Every job derives the same
##! partition from that file. A job writes what it ran into a record directory and
##! `verify` reads the directories of all the jobs: every unit must have run once,
##! in the shard that planned it, and passed.
##!
##!     xsh ci/shards.xsh -- plan COUNT
##!     xsh ci/shards.xsh -- run INDEX/COUNT RECORD_DIR COMMAND [ARG...]
##!     xsh ci/shards.xsh -- verify RECORD_DIR...
##!     xsh ci/shards.xsh -- timings RECORD_DIR...
##!
##! `run` starts `COMMAND ARG... test-UNIT` for each unit of the shard, in the order of
##! `make test`'s units, and stops at the first unit that fails. `timings` prints the
##! contents of `ci/timings.json` that the records support, for a reviewed update.

## Where the recorded times live, relative to the repository root.
export const SHARD_TIMINGS_FILE = "ci/timings.json"

## Where a job's record goes, under its record directory.
export const SHARD_RECORD_FILE = "shard.json"

## One job's slice of the units: slice `index` of `count`, counting from 1.
export type ShardSlice = {index: Int, count: Int}

## A unit a job ran: its run time in milliseconds and whether it passed.
export type ShardUnitRun = {unit: Str, ms: Int, passed: Bool}

## What a job ran.
export type ShardRecord = {index: Int, count: Int, units: List[ShardUnitRun]}

## A slice that is not `INDEX/COUNT`; a unit that no job ran, that ran twice, that ran
## in another shard than its own, that nobody planned or that did not pass; or
## records that do not fit together.
export error ShardError =
  BadShard(text: Str) |
  Uncovered(unit: Str) |
  Repeated(unit: Str) |
  Misplaced(unit: Str, planned: Int, ran: Int) |
  Unplanned(unit: Str) |
  NotPassed(unit: Str) |
  BadShape(detail: Str)

type Ranked = {key: Int, unit: Str, ms: Int}

## Parses `INDEX/COUNT`, with `1 <= INDEX <= COUNT`.
export pure shard_parse(text: Str) -> Result[ShardSlice, Error] {
  let parts = text.split("/")
  guard parts.len() == 2 else { return Err(ShardError.BadShard(text:)) }
  let index = parts[0].parse_int() ?? 0
  let count = parts[1].parse_int() ?? 0
  guard index >= 1 and index <= count else { return Err(ShardError.BadShard(text:)) }
  ShardSlice(index:, count:)
}

# The units with their weights, heaviest first and equal weights in name order.
pure ranked(timings: Map[Int]) -> List[Ranked] {
  let names = [unit for {key: unit, value: ms} in timings] |> sort
  let total = names.len()
  let items = [
    Ranked(
      key: (timings.get(names[rank]) ?? 0) * (total + 1) + total - rank,
      unit: names[rank],
      ms: timings.get(names[rank]) ?? 0,
    )
    for rank in range(total)
  ]
  items |> sort-by(desc: true) .key
}

## Packs the units of `timings` into `count` shards, heaviest unit first into the
## shard with the least weight so far, the lowest index on a tie. Each shard lists
## its units in name order.
export pure shard_partition(timings: Map[Int], count: Int) -> List[List[Str]] {
  var loads = [0 for index in range(count)]
  var shards: List[List[Str]] = [[] for index in range(count)]
  for item in ranked(timings) {
    var lightest = 0
    for index in range(count) {
      lightest = index when loads[index] < loads[lightest]
    }

    loads[lightest] += item.ms
    shards[lightest] += [item.unit]
  }

  [shard |> sort for shard in shards]
}

## The units of one shard.
export pure shard_units(timings: Map[Int], slice: ShardSlice) -> List[Str] {
  shard_partition(timings, slice.count)[slice.index - 1]
}

## Requires that `ran` holds every planned unit once and nothing else.
export proc shard_check_once(planned: List[Str], ran: List[Str]) [error] -> Result[Unit, Error] {
  var counts: Map[Int] = {}
  for unit in ran {
    counts[unit] = (counts.get(unit) ?? 0) + 1
  }

  for unit in planned {
    let times = counts.get(unit) ?? 0
    return Err(ShardError.Uncovered(unit:)) when times == 0
    return Err(ShardError.Repeated(unit:)) when times > 1
  }

  let known = planned.to_set()
  for unit in ran {
    return Err(ShardError.Unplanned(unit:)) when unit not in known
  }
}

## Checks the records of the jobs against the plan: the jobs are slices 1 to COUNT of
## one split, each unit ran once, in its planned shard, and passed.
export proc shard_verify(timings: Map[Int], records: List[ShardRecord]) [error] -> Result[Unit, Error] {
  let counts = [record.count for record in records] |> unique-by .
  let found = [record.index for record in records] |> sort
  guard counts.len() == 1 else { return Err(ShardError.BadShape(detail: "the jobs disagree on the number of shards")) }
  let count = counts[0]
  let expected = [index + 1 for index in range(count)]
  guard found == expected else {
    return Err(ShardError.BadShape(detail: "the jobs are not slices 1 to COUNT, each once"))
  }
  let partitions = shard_partition(timings, count)
  var planned_in = {
    unit: index + 1
    for index in range(partitions.len())
    for unit in partitions[index]
  }
  var ran = []
  for record in records {
    for entry in record.units {
      ran += [entry.unit]
      let planned = planned_in.get(entry.unit) ?? 0
      return Err(ShardError.Misplaced(unit: entry.unit, planned:, ran: record.index)) when planned != 0 and planned != record.index
      return Err(ShardError.NotPassed(unit: entry.unit)) unless entry.passed
    }
  }

  shard_check_once(timings.keys() |> sort, ran)
}

## The timings that the records support: each unit's time of its run, at least a millisecond.
export pure shard_recorded_times(records: List[ShardRecord]) -> Map[Int] {
  var times: Map[Int] = {}
  for record in records {
    for entry in record.units {
      times[entry.unit] = if entry.ms < 1 { 1 } else { entry.ms }
    }
  }

  times
}

proc read_timings() -> Result[Map[Int], Error] {
  json.read(fp"{SHARD_TIMINGS_FILE}")?.require()?
}

proc read_records(directories: List[Path]) -> Result[List[ShardRecord], Error] {
  collect {
    for directory in directories {
      yield json.read(fp"{directory}/{SHARD_RECORD_FILE}")?.require(ShardRecord)?
    }
  }
}

# Runs `command UNIT-TARGET` for each unit of the shard and writes the record, also
# when a unit failed, so that the job's artifact says which one.
proc run_shard(slice: ShardSlice, directory: Path, command: List[Str]) {
  let timings = read_timings()?
  let program = process.which(command[0])?
  let root = fs.cwd()?
  var failed = ""
  let ran: List[ShardUnitRun] = collect {
    for unit in shard_units(timings, slice) {
      let argv = [@command, f"test-{unit}"]
      print f"ci_shards: {unit}"
      let started = time.monotonic()?
      let status = process.run(process.command_argv(program, argv, root))?
      let ms = (time.monotonic()? - started) / 1000000
      yield ShardUnitRun(unit:, ms:, passed: status.ok)
      if ! status.ok {
        failed = unit
        break
      }
    }
  }
  directory.mkdir()
  fp"{directory}/{SHARD_RECORD_FILE}".write_atomic(json.encode(ShardRecord(...slice, units: ran))?)
  return Err(ShardError.NotPassed(unit: failed)) unless failed == ""
}

proc plan_command(text: Str) [fs, error, io] {
  let count = text.parse_int() ?? 0
  return Err(ShardError.BadShard(text:)) when count < 1
  let partitions = shard_partition(read_timings()?, count)
  for index in range(count) {
    print f"{index + 1}/{count} {partitions[index].join(" ")}"
  }
}

proc verify_command(directories: List[Path]) [fs, error, io] {
  let records = read_records(directories)?
  for record in records |> sort-by .index {
    let seconds = (record.units |> map .ms |> sum) / 1000
    print f"ci_shards: shard {record.index}/{record.count}: {[entry.unit for entry in record.units].join(" ")} in {seconds}s"
  }
  shard_verify(read_timings()?, records)
  let units = records |> map .units |> map .len() |> sum
  print f"ci_shards: {units} units ran once across {records.len()} shards"
}

proc timings_command(directories: List[Path]) [fs, error, io] {
  print (json.encode(shard_recorded_times(read_records(directories)?), pretty: true)?)
}

proc run_command(argv: List[Str]) -> Result[Unit, Error] {
  match argv[0] {
    "plan" if argv.len() == 2 => plan_command(argv[1])
    "run" if argv.len() >= 4 => run_shard(shard_parse(argv[1])?, fp"{argv[2]}", argv[3..])
    "verify" if argv.len() >= 2 => verify_command([fp"{word}" for word in argv[1..]])
    "timings" if argv.len() >= 2 => timings_command([fp"{word}" for word in argv[1..]])
    else => Err(ShardError.BadShard(text: argv.join(" ")))
  }
}

proc main(...argv: List[Str]) [fs, process, time, error, io] {
  guard ! argv.is_empty() else {
    eprint "ci_shards: expected plan COUNT, run INDEX/COUNT RECORD_DIR COMMAND..., verify RECORD_DIR... or timings RECORD_DIR..."
    exit 2
  }
  match run_command(argv) {
    Ok(_) => {}
    Err(ShardError.BadShard {text, ..}) => {
      eprint f"ci_shards: cannot use '{text}': expected plan COUNT, run INDEX/COUNT RECORD_DIR COMMAND..., verify RECORD_DIR... or timings RECORD_DIR..."
      exit 2
    }
    Err(ShardError.Uncovered {unit, ..}) => {
      eprint f"ci_shards: no job ran {unit}"
      exit 1
    }
    Err(ShardError.Repeated {unit, ..}) => {
      eprint f"ci_shards: {unit} ran more than once"
      exit 1
    }
    Err(ShardError.Misplaced {unit, planned, ran, ..}) => {
      eprint f"ci_shards: shard {ran} ran {unit}, which belongs to shard {planned}"
      exit 1
    }
    Err(ShardError.Unplanned {unit, ..}) => {
      eprint f"ci_shards: {unit} ran but is not in ci/timings.json"
      exit 1
    }
    Err(ShardError.NotPassed {unit, ..}) => {
      eprint f"ci_shards: {unit} did not pass"
      exit 1
    }
    Err(ShardError.BadShape {detail, ..}) => {
      eprint f"ci_shards: {detail}"
      exit 1
    }
    Err(error) => {
      eprint f"ci_shards: {error.message}"
      exit 1
    }
  }
}
