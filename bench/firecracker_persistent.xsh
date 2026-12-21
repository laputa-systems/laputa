##! Paired, interleaved measurement of the persistent Firecracker barrier store.
##!
##! One invocation is the restore suite (`make test-firecracker-restore`: the
##! nine-guest trust-journal proof and the two-guest isolation proof). Each round
##! empties the store, then runs invocations 1 to N of the suite twice at each
##! index, once with LAPUTA_FC_BARRIER_STORE set (the barrier outlives the
##! invocation) and once without (every test builds its own), in alternating
##! order so each pair shares its host conditions. With --base DIR, a third arm
##! runs the same suite from a checkout of the revision before the store existed.
##! Rows are JSON, one per invocation, with wall time, the CPU the run's cgroup consumed, bytes it read
##! and wrote, host load1 and MemAvailable at the start, and the store's disk use.
##! Run it inside one admitted leaf; only ratios within a pair are meaningful.

enum Arm: Str {
  Persistent = "persistent",
  PerInvocation = "per-invocation",
  Base = "base",
}

type Sample = {
  round: Int,
  invocation: Int,
  arm: Arm,
  ok: Bool,
  wall_ms: Float,
  cpu_ms: Float,
  read_kib: Float,
  written_kib: Float,
  load1: Float,
  mem_available_mib: Float,
  store_kib: Int,
  test_ms: List[Float],
}

proc number_after(text: Str, key: Str) [error] -> Result[Float, Error] {
  for line in text.split("\n") {
    guard line.starts_with(key) else {
      continue
    }

    for field in line.byte_slice(key.byte_len(), line.byte_len()).split(" ") {
      if field != "" {
        return Ok(field.parse_float()?)
      }
    }
  }

  Ok(0.0)
}

proc io_total(path_value: Path, key: Str) [fs, error] -> Result[Float, Error] {
  var total = 0.0
  guard path_value.exists()? else {
    return Ok(0.0)
  }

  for line in path_value.read_text()?.split("\n") {
    for field in line.split(" ") {
      if field.starts_with(f"{key}=") {
        total += field.byte_slice(key.byte_len() + 1, field.byte_len()).parse_float()?
      }
    }
  }

  Ok(total)
}

proc own_cgroup() [fs, error] -> Result[Path, Error] {
  for line in p"/proc/self/cgroup".read_text()?.split("\n") {
    if line.starts_with("0::") {
      return Ok(fp"/sys/fs/cgroup{line.byte_slice(3, line.byte_len()).trim()}")
    }
  }

  Ok(p"/sys/fs/cgroup")
}

type Counters = {cpu_usec: Float, read_bytes: Float, written_bytes: Float}

proc counters(cgroup: Path) [fs, error] -> Result[Counters, Error] {
  Ok({
    cpu_usec: number_after(fp"{cgroup}/cpu.stat".read_text()?, "usage_usec")?,
    read_bytes: io_total(fp"{cgroup}/io.stat", "rbytes")?,
    written_bytes: io_total(fp"{cgroup}/io.stat", "wbytes")?,
  })
}

proc store_kib(store: Path) [fs, error] -> Result[Int, Error] {
  guard store.exists()? else {
    return Ok(0)
  }

  var blocks = 0
  for entry in fs.walk(store, hidden: true, gitignore: false)? {
    blocks += entry.blocks_512
  }

  Ok(blocks / 2)
}

## The milliseconds of each "... ok 2.1s" or "... ok 978ms" line of xsht's output.
proc test_times(output: Str) [error] -> Result[List[Float], Error] {
  var times: List[Float] = []
  for line in output.split("\n") {
    let at = line.find(" ... ok ")
    guard let found = at else {
      continue
    }

    let text = line.byte_slice(found + 8, line.byte_len()).trim()
    if text.ends_with("ms") {
      times += [text.byte_slice(0, text.byte_len() - 2).parse_float()?]
    } else if text.ends_with("s") {
      times += [text.byte_slice(0, text.byte_len() - 1).parse_float()? * 1000.0]
    }
  }

  Ok(times)
}

proc measure(round: Int, invocation: Int, arm: Arm, store: Path, base: Path, cgroup: Path) [fs, process, env, io, time, error] -> Result[Sample, Error] {
  let load1 = number_after(p"/proc/loadavg".read_text()?, "")?
  let available = number_after(p"/proc/meminfo".read_text()?, "MemAvailable:")? / 1024.0
  let before = counters(cgroup)?
  let started = time.monotonic()?
  var overlay: Map[Str] = {}
  if arm == .Persistent {
    overlay = {LAPUTA_FC_BARRIER_STORE: store.display()}
  }
  var directory = p"."
  if arm == .Base {
    directory = base
  }
  let out = cd (directory) { env (overlay) { run.capture --text make test-firecracker-restore }? }?
  let wall = (time.monotonic()? - started).float() / 1000000.0
  let after = counters(cgroup)?
  var stored = 0
  if arm == .Persistent {
    stored = store_kib(store)?
  }
  Ok({
    round: round,
    invocation: invocation,
    arm: arm,
    ok: out.status.ok,
    wall_ms: wall,
    cpu_ms: (after.cpu_usec - before.cpu_usec) / 1000.0,
    read_kib: (after.read_bytes - before.read_bytes) / 1024.0,
    written_kib: (after.written_bytes - before.written_bytes) / 1024.0,
    load1: load1,
    mem_available_mib: available,
    store_kib: stored,
    test_ms: test_times(out.stdout)?,
  })
}

cli main(out: Path, store: Path, rounds = 5, invocations = 5, base = "") {
  guard rounds >= 1 and invocations >= 1 else {
    fail "rounds and invocations must be at least 1"
  }

  guard (e"LAPUTA_FC_BARRIER_STORE" ?? "") == "" else {
    fail "unset LAPUTA_FC_BARRIER_STORE: the per-invocation arm must not see a store"
  }

  let cgroup = own_cgroup()?
  var rows: List[Str] = []
  for round in range(rounds) {
    store.remove()?
    for invocation in range(invocations) {
      var arms: List[Arm] = [Persistent, PerInvocation]
      if base != "" {
        arms += [Base]
      }
      let turn = (round + invocation) % arms.len()
      for step in range(arms.len()) {
        let arm = arms[(turn + step) % arms.len()]
        let sample = measure(round, invocation + 1, arm, store, fp"{base}", cgroup)?
        rows += [json.encode(sample)?]
        out.write(bytes.from_text(rows.join("\n") + "\n"))
        exit 1 unless sample.ok
      }
    }
  }
  store.remove()?
}
