##! Outbound HTTPS behavior against fixture TLS servers with controlled trust.
##! The XSH client pins its trust snapshot per agent and fails closed on any
##! change until the client is recreated. Custom CA bundles are selected per
##! request; the host trust policy file is never touched by these tests.
use tests.pm.fixtures.tls_fixture

proc fixture(name: Str) -> Path {
  fp"tests/pm/fixtures/trust-update/{name}"
}

proc fixture_routes(ctx: TestContext, name: Str, body: Str) -> Result[Path, Error] {
  let dir = test.temp_dir(ctx, name:)?
  fp"{dir}/hello".write(bytes.from_text(body))
  dir
}

type TrustTlsReply = {status: Int, body: Bytes}

proc https_get(url: Str, bundle: Path, pool: Str) [fs, net, time, error] -> Result[TrustTlsReply, Error] {
  let response = net.request({
    method: "GET",
    url,
    ca_certificate: bundle,
    pool,
    connect_timeout: 10s,
    timeout: 30s,
  })?
  {status: response.status, body: response.body}
}

test trust_tls_accepts_trusted_chain [fs, process, env, time, net, error] { |ctx|
  let bundle = test.temp_path(ctx, name: "trust-tls-bundle.pem")
  bundle.write(fixture("tls/ca-a.crt").read_bytes()?)
  let _ = net.pool("trust-tls-accept", 4, 1s)?
  let routes = fixture_routes(ctx, "trust-tls-accept-routes", "hello fixture\n")?
  let server = tls_fixture.serve(ctx, "trust-tls-accept", "server-a.crt", "server-a.key", routes)?
  defer tls_fixture.stop(server)

  let url = f"https://127.0.0.1:{server.port}/hello"
  let response = https_get(url, bundle, "trust-tls-accept")?
  assert response.status == 200
  assert response.body as Str == "hello fixture\n"
  net.close_pool("trust-tls-accept")
}

test trust_tls_rejects_untrusted_chain [fs, process, env, time, net, error] { |ctx|
  let bundle = test.temp_path(ctx, name: "trust-tls-reject-bundle.pem")
  bundle.write(fixture("tls/ca-b.crt").read_bytes()?)
  let _ = net.pool("trust-tls-reject", 4, 1s)?
  let routes = fixture_routes(ctx, "trust-tls-reject-routes", "hello fixture\n")?
  let server = tls_fixture.serve(ctx, "trust-tls-reject", "server-a.crt", "server-a.key", routes)?
  defer tls_fixture.stop(server)

  let url = f"https://127.0.0.1:{server.port}/hello"
  match https_get(url, bundle, "trust-tls-reject") {
    Ok(_) => test.fail("untrusted certificate chain was accepted"),
    Err(problem) => assert "certificate" in problem.message
  }

  net.close_pool("trust-tls-reject")
}

test trust_tls_poisoned_client_requires_recreation [fs, process, env, time, net, error] { |ctx|
  let bundle = test.temp_path(ctx, name: "trust-tls-poison-bundle.pem")
  bundle.write(fixture("tls/ca-a.crt").read_bytes()?)
  let _ = net.pool("trust-tls-poison", 4, 1s)?
  let routes = fixture_routes(ctx, "trust-tls-poison-routes", "hello fixture\n")?
  let server = tls_fixture.serve(ctx, "trust-tls-poison", "server-a.crt", "server-a.key", routes)?
  defer tls_fixture.stop(server)

  let url = f"https://127.0.0.1:{server.port}/hello"
  let first = https_get(url, bundle, "trust-tls-poison")?
  assert first.status == 200

  bundle.write(bytes.from_text(fixture("tls/ca-a.crt").read_text()? + fixture("tls/ca-b.crt").read_text()?))
  match https_get(url, bundle, "trust-tls-poison") {
    Ok(_) => test.fail("changed CA bundle was accepted without recreating the client"),
    Err(problem) => assert "changed" in problem.message
  }

  let _ = net.pool("trust-tls-poison-new", 4, 1s)?
  let second = https_get(url, bundle, "trust-tls-poison-new")?
  assert second.status == 200
  net.close_pool("trust-tls-poison")
  net.close_pool("trust-tls-poison-new")
}
test trust_tls_unrelated_chains_keep_working [fs, process, env, time, net, error] { |ctx|
  let bundle = test.temp_path(ctx, name: "trust-tls-control-bundle.pem")
  bundle.write(fixture("tls/cross-r1.crt").read_bytes()?)
  let _ = net.pool("trust-tls-control", 4, 1s)?
  let routes = fixture_routes(ctx, "trust-tls-control-routes", "hello fixture\n")?
  let server = tls_fixture.serve(ctx, "trust-tls-control", "chain-control.pem", "ee-control.key", routes)?
  defer tls_fixture.stop(server)

  let url = f"https://127.0.0.1:{server.port}/hello"
  let response = https_get(url, bundle, "trust-tls-control")?
  assert response.status == 200
  net.close_pool("trust-tls-control")
}

test trust_tls_long_lived_service_recovers_by_recreating_pool [fs, process, env, time, net, error] { |ctx|
  let routes = fixture_routes(ctx, "trust-tls-service-routes", "service payload\n")?
  let service_bundle = test.temp_path(ctx, name: "trust-tls-service-bundle.pem")
  service_bundle.write(fixture("tls/ca-a.crt").read_bytes()?)
  let first = tls_fixture.serve(ctx, "trust-tls-service-first", "server-a.crt", "server-a.key", routes)?
  defer tls_fixture.stop(first)

  var served = 0
  let _ = net.pool("trust-tls-service", 4, 1s)?
  let first_url = f"https://127.0.0.1:{first.port}/hello"
  let ready = https_get(first_url, service_bundle, "trust-tls-service")?
  assert ready.status == 200
  served += 1

  tls_fixture.stop(first)
  service_bundle.write(bytes.from_text(fixture("tls/ca-a.crt").read_text()? + fixture("tls/ca-b.crt").read_text()?))
  let second = tls_fixture.serve(ctx, "trust-tls-service-second", "server-b.crt", "server-b.key", routes)?
  defer tls_fixture.stop(second)

  let second_url = f"https://127.0.0.1:{second.port}/hello"
  match https_get(second_url, service_bundle, "trust-tls-service") {
    Ok(_) => test.fail("rotated server chain was accepted without recreating the client"),
    Err(_) => {},
  }

  net.close_pool("trust-tls-service")
  let _ = net.pool("trust-tls-service-next", 4, 1s)?
  let recovered = https_get(second_url, service_bundle, "trust-tls-service-next")?
  assert recovered.status == 200
  assert recovered.body as Str == "service payload\n"
  served += 1
  assert served == 2
  net.close_pool("trust-tls-service-next")
}
