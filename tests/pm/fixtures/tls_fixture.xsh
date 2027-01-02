##! The fixture HTTPS server the trust tests share: `tests/pm/fixtures/trust-server/fixture-tls`, built
##! next to the mirror and named by LAPUTA_TLS_FIXTURE_BIN.

## One running server; stop it with `stop`.
export type TlsFixture = {port: Int, handle: ProcessHandle}

## The built server, or null when LAPUTA_TLS_FIXTURE_BIN does not name one.
export proc binary() [fs, env, error] -> Result[Path?, Error] {
  let configured = fp"{e"LAPUTA_TLS_FIXTURE_BIN" ?? ""}"
  return null when configured == fp"" or ! configured.exists()
  path.absolute(configured)?
}

## Serves `docroot` on an ephemeral 127.0.0.1 port with the `tls/` fixture chain
## and key. A `drip` above zero sends bodies in pieces of that many bytes,
## `delay_ms` apart.
export proc serve(
  ctx: TestContext,
  name: Str,
  chain: Str,
  key: Str,
  docroot: Path,
  drip = 0,
  delay_ms = 0,
) [fs, process, env, time, error] -> Result[TlsFixture, Error] {
  let server = binary()?
  guard server != null else {
    fail "LAPUTA_TLS_FIXTURE_BIN must name a built trust-fixture-server; run this test through make test-pm"
  }

  let tls = p"tests/pm/fixtures/trust-update/tls"
  let port_file = fp"{test.temp_dir(ctx, name:)?}/port"
  var argv = [f"{server}", f"{tls}/{chain}", f"{tls}/{key}", f"{port_file}", f"{docroot}"]
  argv += ["--drip", f"{drip}", "--delay-ms", f"{delay_ms}"] when drip > 0
  let handle = spawn process.command_argv(server, argv)?
  wait until port_file.exists() within 10s every 50ms
  {port: port_file.read_text()?.parse_int_decimal()?, handle}
}

## Kills the server and collects its exit.
export proc stop(server: TlsFixture) [process, error] {
  match process.kill(server.handle.pid, signal: "KILL") {
    Ok(_) | Err(_) => {}
  }

  match process.wait_any([server.handle]) {
    Ok(_) | Err(_) => {}
  }
}
