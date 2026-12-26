##! Run the supervised DHCPv4 client after discarding the cold checker's heap.
use lib.dhcp_client as client
use lib.dhcp_live as live

type ResolverPaths = {run_dir: Path, resolv_dir: Path, resolv_name: Str, static_file: Path}
## Use the host resolver layout with the same lease directory and metric as dhcpc.
export pure settings(interface: Str, paths: ResolverPaths) -> client.Settings {
  {...live.default_settings(interface), run_dir: paths.run_dir, resolv_dir: paths.resolv_dir, resolv_name: paths.resolv_name, static_path: paths.static_file}
}

type Service = module {
  export pure resolver_paths() -> ResolverPaths
}

enum Stage { Prepare, Serve }

proc main(raw: Str, interface: Str) [fs, process, net, env, time, error, io] {
  let stage: Stage = match raw {
    "prepare" => .Prepare
    "serve" => .Serve
    else => { fail f"unknown wired client stage: {raw}" }
  }
  if stage == .Prepare {
    unix.exec(process.command_argv(p"/usr/bin/xsh", ["xsh", process.script_path()?.display(), "serve", interface]))
  }
  let paths = module.load(p"/usr/lib/xinit/services/dhcp-eth0.xsh")?.require(Service)?.resolver_paths()
  let notify = e"NOTIFY_FD"?.parse_int()?
  let _ = live.supervise(settings(interface, paths), .Supervised, notify)?
}
