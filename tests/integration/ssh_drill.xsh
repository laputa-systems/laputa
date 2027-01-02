##! SSH administration over the network under test, for the guest drills: a
##! provisioned operator and host key on the state disk, and XSH's native client
##! (fixtures/ssh-network-probe.xsh) that verifies that host key on every
##! connection. The host owns both keys.
use guest_drill

## The operator account the state disk provisions.
export const OPERATOR = "probe"
const SSH_PORT = 22

const PROVISION_DRIVER = r"""use system.first_boot

proc main(...argv: List[Str]) [fs, error] {
  let root = Path(argv[0])
  let operator = argv[1]
  let hostname = argv[2]
  let key = argv[3]
  let document = f"hostname {hostname}\noperator {operator}\nauthorized-key {key}\nnetwork dhcp\ntailscale no\nidentity restore\n"
  first_boot.apply(root, document)?
  print "applied"
}
main(@args)?
"""

## A provisioned state disk and the fingerprint of its host key.
export type Provisioned = {fingerprint: Str, state: Path}

## One guest's SSH endpoint: its address and the host key it must present.
export type SshEndpoint = {drill: guest_drill.Drill, scratch: Path, pin: Str, host: Str}

## The native SSH client script.
export pure probe_fixture(drill: guest_drill.Drill) -> Path {
  fp"{drill.root}/tests/integration/fixtures/ssh-network-probe.xsh"
}

## The host-key generator: the given one, or the one in the artifact store.
## An empty result means neither exists.
export proc find_oxish_keygen(drill: guest_drill.Drill, given: Path, artifact_store: Path) [fs, process, error] -> Result[Path, Error] {
  return Ok(given) when given != p""
  let store = if artifact_store == p"" { fp"{drill.root}/.out/artifacts/x86_64/v2/sha256" } else { artifact_store }
  if store.exists() {
    for entry in fs.children(store)? |> sort-by .name {
      let metadata = fp"{entry.path}/artifact.json"
      let payload = fp"{entry.path}/payload.tar.gz"
      continue when ! metadata.exists() or ! payload.exists()
      continue when json.get(json.read(metadata)?, ["package_name"], null) != "oxish-keygen"
      let tools = fp"{drill.root}/.work/tmp/ssh-recovery-tools"
      tools.mkdir()
      let extracted = run.capture --text tar xzf $payload -C $tools usr/bin/oxish-keygen
      if ! extracted.status.ok {
        fail f"cannot extract oxish-keygen from {payload}: {extracted.stderr}"
      }

      let binary = fp"{tools}/usr/bin/oxish-keygen"
      binary.chmod(0o755)
      return Ok(binary)
    }
  }

  Ok(p"")
}

## Describe each SSH prerequisite that is absent.
export proc missing_ssh_requirements(drill: guest_drill.Drill, keygen: Path) [fs, process, env, error] -> Result[List[Str], Error] {
  var missing = guest_drill.missing_requirements(
    [
      {name: "probe fixture", path: probe_fixture(drill)},
      {name: "ssh-keygen", path: process.which("ssh-keygen") ?? p"/nonexistent"},
    ],
  )?
  if keygen == p"" or ! keygen.exists() {
    missing += ["oxish-keygen (pass --oxish-keygen or populate the artifact store)"]
  }

  Ok(missing)
}

proc run_checked(
  drill: guest_drill.Drill,
  program: Path,
  argv: List[Str],
  limit: Duration,
) [fs, process, env, error] -> Result[guest_drill.Output, Error] {
  let output = guest_drill.capture_in_env(drill, program, argv, limit)?
  if ! output.status.ok {
    fail f"command failed ({output.status.shell_code()?}): {program} {argv.join(" ")}\n{output.stdout}\n{output.stderr}"
  }

  Ok(output)
}

## Build a state disk with an operator, its authorized key, a fresh host key
## and the control agent.
export proc provision_state(
  drill: guest_drill.Drill,
  scratch: Path,
  keygen: Path,
) [fs, process, env, error] -> Result[Provisioned, Error] {
  let work = fp"{scratch}/provision"
  work.mkdir()
  let client_key = fp"{work}/client"
  let _ = run_checked(
    drill,
    process.which("ssh-keygen")?,
    ["-q", "-t", "ed25519", "-N", "", "-C", "ssh-recovery", "-f", f"{client_key}"],
    30s,
  )?

  let staging = fp"{work}/state-staging"
  guest_drill.stage_base(
    drill,
    staging,
    [
      {path: "var/lib/dhcpc", mode: 0o700},
      {path: "var/lib/laputa", mode: 0o755},
      {path: "var/log", mode: 0o755},
    ],
  )

  let host_key = fp"{staging}/etc/oxish/host_ed25519_key"
  host_key.parent().mkdir()
  let _ = run_checked(drill, keygen, ["-f", f"{host_key}", "-C", "laputa-host"], 60s)?
  let fingerprint = run_checked(drill, keygen, ["-l", "-f", f"{host_key}"], 60s)?.stdout.words()[1]
  let public = fp"{client_key}.pub".read_text()?.trim()

  let provision_script = fp"{work}/provision.xsh"
  provision_script.write(PROVISION_DRIVER)
  let suffix = random.bytes(3)?.sha256().hex().byte_slice(0, 6)
  let _ = run_checked(
    drill,
    drill.xsh,
    [f"{provision_script}", "--", f"{staging}", OPERATOR, f"laputa-ssh-{suffix}", public],
    60s,
  )?

  guest_drill.install_agent(drill, staging)
  let state = fp"{work}/state.ext4"
  guest_drill.build_state_image(drill, staging, state)
  guest_drill.log(f"provisioned {OPERATOR} on a fresh state disk with host key {fingerprint}")
  Ok({fingerprint, state})
}

## Run one probe operation over a fresh connection.
export proc ssh_probe(session: SshEndpoint, operation: Str) [fs, process, env, error] -> Result[guest_drill.Output, Error] {
  guest_drill.capture_in_env(
    session.drill,
    session.drill.xsh,
    [
      f"{probe_fixture(session.drill)}",
      "--",
      session.host,
      f"{SSH_PORT}",
      f"{session.scratch}/provision/client",
      session.pin,
      operation,
    ],
    90s,
  )
}

## Run one probe operation that must succeed.
export proc ssh_checked(session: SshEndpoint, operation: Str) [fs, process, env, error] -> Result[guest_drill.Output, Error] {
  let result = ssh_probe(session, operation)?
  if ! result.status.ok {
    fail f"SSH {operation} to {session.host} failed ({result.status.shell_code()?})\n{result.stdout}\n{result.stderr}"
  }

  Ok(result)
}

## Repeat a probe operation until its output holds `needle`.
export proc expect_ssh(
  session: SshEndpoint,
  operation: Str,
  needle: Str,
  seconds: Int,
) [fs, process, env, time, error] -> Result[Str, Error] {
  let deadline = guest_drill.deadline_after(seconds)?
  var last = ""
  while time.monotonic()? < deadline {
    let result = ssh_probe(session, operation)?
    return Ok(result.stdout) when result.status.ok and needle in result.stdout
    let lines = (result.stdout + result.stderr).trim().lines()
    last = if lines.is_empty() { "" } else { lines[-1] }
    time.sleep(1s)
  }

  Err(guest_drill.drill_failure(f"SSH {operation} on {session.host} never returned '{needle}'; last='{last}'"))
}
