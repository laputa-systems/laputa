##! Example xinit service that runs without root.
## The command runs as `demo` with its primary group and no others. The service owns `/var/lib/demo`.
export let service = {
  name: "demo-worker",
  command: process.command_argv(
    p"/usr/bin/demo-worker",
    ["demo-worker"],
    cwd: p"/var/lib/demo",
    env: {HOME: "/var/lib/demo"},
  ),
  run_as: {user: "demo"},
  targets: [
    "boot",
  ],
  readiness: "notify",
}
