use tests.pm.fixtures.tls_fixture

proc fixture(name: Str) -> Path {
  fp"tests/pm/fixtures/trust-update/{name}"
}

proc run_client(ctx: TestContext, name: Str, port: Int, root: Str, verify: Str, expected: Str, with_policy: Bool) {
  let xsh = (e"XSH_HOST" ?? "").trim()
  assert xsh != "", "XSH_HOST must name the shipped static XSH binary"
  let binary = path.absolute(fp"{xsh}")?
  let fixtures = path.absolute(fixture(""))?
  let script = path.absolute(p"guest/trust-policy-client.xsh")?
  let policy = path.absolute(fixture("release-c/trust-policy"))?
  let output = test.temp_path(ctx, name: f"trust-policy-{name}.log")
  var argv = [
    "docker", "run", "--rm", "--pull=never", "--network", "host",
    "--mount", f"type=bind,src={binary},dst=/xsh,readonly",
    "--mount", f"type=bind,src={fixtures},dst=/fixtures,readonly",
    "--mount", f"type=bind,src={script},dst=/client.xsh,readonly",
  ]
  if with_policy {
    argv += ["--mount", f"type=bind,src={policy},dst=/etc/laputa/trust-policy,readonly"]
  }
  argv += [
    "--entrypoint", "/xsh", "debian:stable-slim", "/client.xsh", "--",
    f"https://127.0.0.1:{port}/hello", root, verify, expected,
  ]
  let command = process.command_argv("docker", argv, stdout: output, stderr: output, timeout: 30s)
  let status = process.run(command)?
  assert status.ok, output.read_text()?
}

test xsh_enforces_intermediate_policy_across_cross_signed_chains [fs, process, env, time, error] { |ctx|
  if process.which("docker") is Err(_) {
    test.skip("the client container needs docker")
    return
  }

  guard (run.capture --text docker image inspect --format "{{.Id}}" "debian:stable-slim").status.exited_with(0) else {
    test.skip("the client container needs debian:stable-slim; run `docker pull debian:stable-slim`")
    return
  }
  let routes = test.temp_dir(ctx, name: "xsh-policy-routes")?
  fp"{routes}/hello".write(b"hello\n")
  let control = tls_fixture.serve(ctx, "xsh-policy-control", "chain-control.pem", "ee-control.key", routes)?
  defer tls_fixture.stop(control)
  run_client(ctx, "control", control.port, "cross-r1", "verify", "accept", true)
  let omitted = tls_fixture.serve(ctx, "xsh-policy-omitted-issuer", "ee-cross.crt", "ee-cross.key", routes)?
  defer tls_fixture.stop(omitted)
  run_client(ctx, "omitted-issuer-without-policy", omitted.port, "cross-r1", "disabled", "accept", false)
  run_client(ctx, "omitted-issuer-with-policy", omitted.port, "cross-r1", "disabled", "reject", true)
  run_client(ctx, "control-disabled", control.port, "cross-r1", "disabled", "reject", true)
  for entry in [["cross-r1", "cross-r1"], ["cross-r2", "cross-r2"]] {
    let server = tls_fixture.serve(ctx, f"xsh-policy-{entry[0]}", f"chain-{entry[0]}.pem", "ee-cross.key", routes)?
    defer tls_fixture.stop(server)
    run_client(ctx, f"{entry[0]}-baseline", server.port, entry[1], "verify", "accept", false)
    run_client(ctx, entry[0], server.port, entry[1], "verify", "reject", true)
    run_client(ctx, f"{entry[0]}-disabled", server.port, entry[1], "disabled", "reject", true)
  }
}
