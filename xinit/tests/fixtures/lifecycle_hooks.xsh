##! Lifecycle service fixture whose finish, stop and reload hooks all fail.
## The service record.
export let service = {
  name: "r1-hooks",
  kind: "longrun",
  command: process.command_argv(p"/bin/xsh", ["/bin/xsh", "/etc/r1/worker.xsh", "r1-hooks", "ready"]),
  targets: [
    "boot",
  ],
  stop_timeout_ms: 500,
  restart: {
    mode: "never",
  },
  logging: "off",
}

## Fails after every exit.
export proc finish() [fs, process, env, error] -> Result[Unit, Error] {
  Err(error.failure("finish refused"))
}

## Fails instead of stopping the service.
export proc stop() [fs, process, env, time, error] -> Result[Unit, Error] {
  Err(error.failure("stop refused"))
}

## Fails instead of reloading the service.
export proc reload() [fs, process, env, error] -> Result[Unit, Error] {
  Err(error.failure("reload refused"))
}
