##! Fixture host that refuses clients without a User-Agent.
use tests.pm.fixtures.http_fixture

proc main(port_file: Str) [net, fs, process, io, error] {
  let listener = http_fixture.http_fixture_listen("127.0.0.1", fp"{port_file}")?
  while true {
    let request = http_fixture.http_fixture_next(listener, log: false)?
    let agent = request.headers.get("user-agent") ?? ""
    let body = bytes.from_text(if agent == "" { "forbidden\n" } else { "payload\n" })
    let status = if agent == "" { 403 } else { 200 }
    let reason = if agent == "" { "Forbidden" } else { "OK" }
    http_fixture.http_fixture_reply(request, status, reason, [f"Content-Length: {body.len()}"], body, log: false)
  }
}

main(args[0])
