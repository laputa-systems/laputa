use tests.pm.fixtures.tls_fixture

proc fixture(name: Str) -> Path {
  fp"tests/pm/fixtures/trust-update/{name}"
}

proc root_bundle(ctx: TestContext) -> Result[Path, Error] {
  let bundle = test.temp_path(ctx, name: "consumer-bundle.pem")
  bundle.write(fixture("tls/cross-r1.crt").read_bytes()?)
  bundle
}

proc uv_reaches_http(ctx: TestContext, uv: Path, bundle: Path, port: Int, label: Str) -> Result[Bool, Error] {
  let dir = test.temp_dir(ctx, name: f"uv-{label}")?
  let requirements = fp"{dir}/requirements.in"
  requirements.write(bytes.from_text("trust-consumer-fixture-package\n"))
  let stderr = fp"{dir}/stderr"
  let command = process.command_argv(
    uv,
    [uv, "pip", "compile", requirements, "--no-cache", "--index-url", f"https://127.0.0.1:{port}/simple/"],
    dir,
    {SSL_CERT_FILE: bundle, UV_NO_CONFIG: "1", HOME: dir, PATH: "/usr/bin:/bin"},
    stderr:,
    timeout: 60s,
  )
  let _ = process.run(command)?
  let text = stderr.read_text()?
  return false when "invalid peer certificate" in text

  assert "unsatisfiable" in text, text
  true
}

proc packaged_root() [env, error] -> Result[Str, Error] {
  (e"LAPUTA_TRUST_CONSUMER_ROOT" ?? "").trim()
}

proc uv_or_skip() -> Result[Path, Error] {
  let root = packaged_root()?
  return fp"{root}/usr/bin/uv" when root != ""

  if let Ok(found) = process.which("uv") {
    found
  } else {
    test.skip("uv is unavailable")
    p"/nonexistent"
  }
}

test uv_accepts_control_and_blocked_intermediate_but_rejects_omitted_root [fs, process, env, time, error] { |ctx|
  let uv = uv_or_skip()?
  let bundle = root_bundle(ctx)?
  let outcomes = collect {
    for entry in [["control", "ee-control"], ["cross-r1", "ee-cross"], ["cross-r2", "ee-cross"]] {
      let server = tls_fixture.serve(ctx, f"uv-server-{entry[0]}", f"chain-{entry[0]}.pem", f"{entry[1]}.key", fixture("release-b"))?
      defer tls_fixture.stop(server)
      yield uv_reaches_http(ctx, uv, bundle, server.port, entry[0])?
    }
  }

  assert outcomes == [true, true, false]
}

proc cargo_or_skip() -> Result[Path, Error] {
  let root = packaged_root()?
  return fp"{root}/usr/lib/rust-nightly/bin/cargo" when root != ""

  if let Ok(found) = process.which("cargo") {
    found
  } else {
    test.skip("cargo is unavailable")
    p"/nonexistent"
  }
}

proc cargo_reaches_registry(ctx: TestContext, cargo: Path, bundle: Path, port: Int, label: Str) -> Result[Bool, Error] {
  let dir = test.temp_dir(ctx, name: f"cargo-{label}")?
  let stderr = fp"{dir}/stderr"
  let command = process.command_argv(
    cargo,
    [cargo, "search", "--index", f"sparse+https://127.0.0.1:{port}/", "zzz"],
    dir,
    {CARGO_HOME: dir, CARGO_HTTP_CAINFO: bundle, HOME: e"HOME" ?? dir.display(), PATH: "/usr/bin:/bin"},
    stderr:,
    timeout: 60s,
  )
  let _ = process.run(command)?
  let text = stderr.read_text()?
  return false when "SSL certificate" in text

  assert "config.json not found" in text, text
  true
}

test cargo_accepts_control_and_blocked_intermediate_but_rejects_omitted_root [fs, process, env, time, error] { |ctx|
  let cargo = cargo_or_skip()?
  let bundle = root_bundle(ctx)?
  let outcomes = collect {
    for entry in [["control", "ee-control"], ["cross-r1", "ee-cross"], ["cross-r2", "ee-cross"]] {
      let server = tls_fixture.serve(ctx, f"cargo-server-{entry[0]}", f"chain-{entry[0]}.pem", f"{entry[1]}.key", fixture("release-b"))?
      defer tls_fixture.stop(server)
      yield cargo_reaches_registry(ctx, cargo, bundle, server.port, entry[0])?
    }
  }

  assert outcomes == [true, true, false]
}
