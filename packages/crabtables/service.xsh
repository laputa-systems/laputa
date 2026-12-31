##! Oneshot that loads /etc/nftables.conf with nfcrt before listeners start.
const nfcrt_bin = p"/usr/bin/nfcrt"
const nfcrt_conf = p"/etc/nftables.conf"

type MeshUnit = module {
  export let service: Record
}

type BootSelection = {targets: List[Str]}

## The installed unit owns configuration validation and boot selection.
export proc mesh_enabled(unit: Path) [fs, process, error] -> Bool {
  return false unless unit.is_file() ?? false
  let mesh = module.load(unit)?.require(MeshUnit)?.service.require(BootSelection)?
  "boot" in mesh.targets
}

## Send the base policy and conditional additions in one nf_tables batch.
export pure mesh_rules(base: Str) -> Str {
  base + """

add rule inet filter input iifname "wg0" accept
add rule inet filter input udp dport 52840-52903 accept
"""
}

## Argv for the one nfcrt load. A missing ruleset fails closed and runs no nfcrt command.
export pure firewall_plan(conf_present: Bool) -> Result[List[Str], Error] {
  guard conf_present else {
    fail "missing /etc/nftables.conf"
  }

  ["/usr/bin/nfcrt", "-f", "/etc/nftables.conf"]
}

## A non-zero nfcrt status fails the oneshot.
export proc firewall_result(exit_code: Int) [error] -> Result[Unit, Error] {
  guard exit_code == 0 else {
    fail "nfcrt failed"
  }
}

## The xinit service record.
export let service = {
  name: "firewall",
  kind: "oneshot",
  command: process.command_argv(p"/usr/bin/xsh", ["/usr/bin/xsh", "/usr/lib/xinit/services/firewall.xsh"]),
  targets: [
    "boot",
  ],
  logging: "append",
}

## Oneshot entry.
export proc main() [fs, process, error] {
  let argv = firewall_plan(nfcrt_conf.exists()?)?
  let command = if mesh_enabled(p"/usr/lib/xinit/services/xnet.xsh") {
    process.command_argv(nfcrt_bin, [nfcrt_bin, "-f", "-"], stdin: bytes.from_text(mesh_rules(nfcrt_conf.read_text()?)))
  } else {
    process.command_argv(nfcrt_bin, argv)
  }
  let status = process.run(command)?
  firewall_result(status.shell_code()?)
}
