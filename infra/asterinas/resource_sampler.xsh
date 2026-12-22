##! Sample the Asterinas or Linux VMM descendants of one process into a record file until terminated. Usage: xsh infra/asterinas/resource_sampler.xsh -- ROOT_PID RECORD
type SideTimes = {system: Int, user: Int}

const COMM_END = rx"\) "

pure strip_newlines(text: Str) -> Str {
  var end = text.byte_len()
  while end > 0 and text.byte_slice(end - 1, 1) == "\n" {
    end -= 1
  }
  text[0..end]
}

pure parse_status(text: Str) -> Int? {
  for line in text.lines() {
    let fields = line.words()
    if fields.len() >= 2 and fields[0] == "VmHWM:" {
      if let Ok(value) = fields[1].parse_int() {
        return value
      }
    }
  }
  null
}

pure parse_stat(text: Str) -> SideTimes? {
  let matches = COMM_END.find(text)
  return null when matches.is_empty()
  let end = matches[-1].end
  let fields = text[end..text.byte_len()].words()
  return null when fields.len() < 13
  let user = fields[11].parse_int() ?? -1
  let system = fields[12].parse_int() ?? -1
  return null when user < 0 or system < 0
  SideTimes(system:, user:)
}

pure descends(pid: Str, root: Str, parent: Map[Str]) -> Bool {
  var ancestor = pid
  while ancestor in parent and ancestor != root {
    ancestor = parent[ancestor]
  }
  ancestor == root
}

proc descendants(root: Str) -> List[Str] {
  let out = run.capture --text ps -e -o pid=,ppid=,comm=
  guard out.status.ok else { return [] }
  var parent: Map[Str] = {}
  var names: Map[Str] = {}
  for line in out.stdout.lines() {
    let fields = line.words()
    continue when fields.len() < 3
    parent[fields[0]] = fields[1]
    names[fields[0]] = fields[2]
  }
  let found: List[Str] = collect {
    for pid in parent.keys() {
      let comm = names[pid]
      if descends(pid, root, parent) and (comm == "firecracker" or comm.starts_with("qemu-system")) {
        yield pid
      }
    }
  }
  found
}

proc configured_memory(pid: Str, comm: Str) -> Str {
  let raw = fp"/proc/{pid}/cmdline".read_bytes() ?? { |_|
    bytes.from_text("")
  }
  return "" when raw.is_empty()
  let pieces = [piece.decode_lossy() for piece in raw.split(b"\0")]
  var previous = ""
  for piece in pieces {
    if comm == "firecracker" and previous == "--config-file" {
      let config = fp"{piece}"
      let out = run.capture --text jaq ".[\"machine-config\"].mem_size_mib" $config
      return strip_newlines(out.stdout) when out.status.ok
      return ""
    }
    return piece when comm != "firecracker" and previous == "-m"
    previous = piece
  }
  ""
}

proc main() [fs, process, time, error, io] {
  let argv = args
  if argv.len() != 2 {
    io.write_stderr("usage: resource_sampler.xsh ROOT_PID RECORD\n")
    io.flush_stderr()
    exit 2
  }
  let root = argv[0]
  let record = fp"{argv[1]}"
  var best_peak = 0
  var best_user = 0
  var best_system = 0
  var memory = ""
  var vmm = ""
  while true {
    for pid in descendants(root) {
      let status_text = fp"/proc/{pid}/status".read_text() ?? { |_|
        ""
      }
      let peak = parse_status(status_text)
      continue when peak == null
      let stat_text = fp"/proc/{pid}/stat".read_text() ?? { |_|
        ""
      }
      let times = parse_stat(stat_text)
      continue when times == null
      let comm = strip_newlines(fp"/proc/{pid}/comm".read_text() ?? { |_|
        ""
      })
      continue when comm == ""
      if memory == "" {
        let found = configured_memory(pid, comm)
        continue when found == ""
        memory = found
      }
      vmm = comm
      let peak_value = peak
      let metrics = times ?? SideTimes(system: 0, user: 0)
      if peak_value > best_peak {
        best_peak = peak_value
      }
      if metrics.user > best_user {
        best_user = metrics.user
      }
      if metrics.system > best_system {
        best_system = metrics.system
      }
      record.write_atomic(f"{vmm} {memory} {best_peak} {best_user} {best_system}\n")
    }
    time.sleep(50ms)
  }
}

main()
