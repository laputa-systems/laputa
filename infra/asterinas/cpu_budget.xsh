##! The CPUs a host-wide cpu-slot grant pinned this job to, passed to the containers it starts.

## The arguments of one `docker` call, with the granted CPUs added to a `run`; any other subcommand, and an empty grant, pass through unchanged.
export pure docker_args(args: List[Str], cpus: Str) -> List[Str] {
  if cpus != "" and !args.is_empty() and args[0] == "run" {
    ["run", f"--cpuset-cpus={cpus}", @args[1..]]
  } else {
    args
  }
}
