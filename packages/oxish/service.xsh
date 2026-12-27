##! xinit service for the OxiSH login-mode SSH server with a persistent ed25519 host key.
## The state-disk path of the persistent host key `oxish-hostkey` creates.
export const host_key_path = p"/etc/oxish/host_ed25519_key"
## The login-mode accounts file first boot derives from the operator and authorized keys.
export const accounts_path = p"/etc/oxish/accounts"

pure restart_policy() -> Record {
  {mode: "always", delay_ms: 1000, max_delay_ms: 30000, stable_after_ms: 10000}
}

## The oxish-server argv. Accounts resolve in the flat `/etc/passwd` and `/etc/group`; the server
## runs as root, authenticates only, and hands each session to its sibling `oxish-session`
## (`/usr/bin`, beside the executable xinit starts) as the account. On `::` the server accepts IPv4
## and IPv6 whatever net.ipv6.bindv6only says, and only IPv4 on a kernel without IPv6.
export pure oxish_argv(
  bind = "::",
  port = 22,
  host_key = host_key_path,
  accounts = accounts_path,
) -> List[Str] {
  [
    "oxish-server",
    "--mode",
    "login",
    "--bind",
    bind,
    "--port",
    f"{port}",
    "--host-key-file",
    f"{host_key}",
    "--accounts",
    f"{accounts}",
    "--passwd-file",
    "/etc/passwd",
    "--group-file",
    "/etc/group",
  ]
}

let bind = e"XINIT_OXISH_BIND" ?? "::"
let port = (e"XINIT_OXISH_PORT" ?? "22") as Int
let configured_key = env.path("XINIT_OXISH_HOST_KEY", host_key_path)?
let host_key = if configured_key == "" { host_key_path } else { configured_key }
let configured_accounts = env.path("XINIT_OXISH_ACCOUNTS", accounts_path)?
let accounts = if configured_accounts == "" { accounts_path } else { configured_accounts }
let argv = oxish_argv(bind, port, host_key, accounts)

## The xinit service record.
export let service = {
  name: "oxish",
  kind: "longrun",
  command: process.command_argv(p"/usr/bin/oxish-server", argv),
  targets: [
    "boot",
  ],
  dependencies: {
    need: [
      "firewall",
      "oxish-hostkey",
      "net",
    ],
  },
  restart: restart_policy(),
  # A login session outlives the server that started it, so an operator can restart the server from one.
  stop_scope: "group",
  logging: "append",
}

## Whether a listener's local address is one the server opens for `wanted`: that address, or the
## IPv4 wildcard it falls back to when `::` is unavailable.
export pure serves_bind(wanted: Str, protocol: Str, address: Str) -> Bool {
  return true when protocol in ["tcp", "tcp6"] and address == wanted
  wanted == "::" and protocol == "tcp" and address == "0.0.0.0"
}

## Readiness requires the supervised oxish-server to own the configured listening socket.
export proc ready() [fs, process, env, time, error] -> Result[Bool, Error] {
  let service_pid = env.get("XINIT_SERVICE_PID")?.parse_int()?
  for listener in process.port(port)? {
    if serves_bind(bind, listener.protocol, listener.local_address) and listener.state == "LISTEN" and listener.pid == service_pid {
      return true
    }
  }
  false
}
