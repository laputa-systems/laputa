##! Whether a program lives under limits that the kernel would have kept across the start of a setuid program.

# These lines of a thread's status, its namespaces and its root directory have to be those of the service.
const KEPT = ["CapBnd:", "NoNewPrivs:", "Seccomp:", "Seccomp_filters:"]

proc limits(thread: Path) -> Result[List[Str], Error] {
  let lines = [line for line in fp"{thread}/status".read_lines()? if !line.is_empty() and line.words()[0] in KEPT]
  let spaces = [f"{entry.name} {entry.path.readlink()?}" for entry in fs.children(fp"{thread}/ns")?]
  let root = fs.stat(fp"{thread}/root/.")?
  Ok([@lines, @spaces, f"{root.dev}:{root.ino}"] |> sort)
}

## Whether any thread of the process that CALLER shows is under other limits than OWN. Threads can differ from each other. What cannot be read
## counts as another limit.
export proc confined(caller: Path, own = p"/proc/self") -> Result[Bool, Error] {
  let expected = limits(own)?
  guard "NoNewPrivs:\t0" in expected else { fail "the service itself is confined" }
  let threads = fs.children(fp"{caller}/task")?.collect()
  for thread in threads {
    match limits(thread.path) {
      Ok(found) => { return Ok(true) when found != expected }
      Err(_) => { return Ok(true) }
    }
  }
  Ok(threads.is_empty())
}
