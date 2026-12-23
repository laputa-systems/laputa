##! Oxish readiness drill: the service readiness probe reports the owned server's
##! listener, and never a foreign one on the same port.

proc exercise(mode: Str, root: Path, xsh: Path, server: Path, work: Path) [fs, net, process, env, error, io] {
  let constants = linux.net_constants()
  let listener = linux.socket(constants.AF_INET, constants.SOCK_STREAM.bit_or(constants.SOCK_CLOEXEC))?
  var listening = true
  defer {
    if listening { unix.close_fd(listener) }
  }
  linux.bind(listener, {family: "inet", address: "127.0.0.1", port: 0})
  let port = linux.getsockname(listener)?.port
  if mode == "conflict" {
    linux.listen(listener)
  } else {
    unix.close_fd(listener)
    listening = false
  }

  let overlay = {
    XSH_MODULE_PATH: root.display(),
    TMPDIR: f"{root}/.work/tmp",
    XSH_LINUX_REAL: "1",
    XSH_UNIX_REAL: "1",
    XINIT_OXISH_BIND: if mode == "wildcard" { "::" } else { "127.0.0.1" },
    XINIT_OXISH_PORT: f"{port}",
    XINIT_OXISH_HOST_KEY: f"{work}/host_ed25519_key",
    XINIT_OXISH_ACCOUNTS: f"{work}/accounts",
  }
  let fixture = fp"{root}/tests/integration/fixtures/oxish-readiness.xsh"
  let result = cd (root) {
    env (overlay) {
      run.capture --text --timeout=10s $xsh $fixture -- $mode $server
    }?
  }?
  io.write_stdout(result.stdout)
  fail f"{mode}: {result.stderr}" unless result.status.ok
}

proc drill(argv: List[Str]) [fs, net, process, env, error, io] {
  let root = process.script_path()?.resolve()?.parent().parent().parent()
  fail "usage: oxish_readiness.xsh OXISH_BIN_DIR" when argv.is_empty()
  let bin_dir = fp"{argv[0]}".resolve()?
  let server = fp"{bin_dir}/oxish-server"
  let keygen = fp"{bin_dir}/oxish-keygen"
  let scratch = fp"{root}/.work/tmp"
  scratch.mkdir()
  let host_xsh = e"XSH_HOST" ?? ""
  let xsh = if host_xsh != "" { fp"{host_xsh}" } else { fp"{root}/.out/host/x86_64/xsh" }
  let account = user.current()?.name
  fail "oxish_readiness.xsh needs an unprivileged account: a root account is refused by login mode" when unix.id()?.uid == 0

  let holder = fs.tempdir_in(scratch)?
  let work = holder.host_path()?
  let host_key = fp"{work}/host_ed25519_key"
  let client_key = fp"{work}/client"
  for key in [host_key, client_key] {
    let made = run.capture --text $keygen -f $key
    fail f"oxish-keygen failed: {made.stderr}" unless made.status.ok
  }

  let accounts = fp"{work}/accounts"
  accounts.write(f"{account} {fp"{work}/client.pub".read_text()?.trim()}\n", mode: 0o600)

  for mode in ["positive", "wildcard", "conflict"] {
    exercise(mode, root, xsh, server, work)
  }
}

proc main(...argv: List[Str]) [fs, net, process, env, error, io] {
  match try {
    drill(argv)?
  } {
    Ok(_) => {}
    Err(problem) => {
      eprint f"oxish_readiness: {problem.message}"
      exit 1
    }
  }
}
