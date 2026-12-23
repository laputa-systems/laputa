##! Two public GitHub REST replies whose content holds terminal control characters, for tests/integration/fixtures/workstation_tools.xsh. Requests arrive in proxy form. SEEN gets one line for each request: the target, then whether it carried a credential.
use http_fixture

const REPOSITORY = "{\"full_name\":\"laputa-systems/xsh\",\"description\":\"fixture \\u001b]0;owned\\u0007\\u001b[31mred\\u009b2J\"}\n"
const README = "fixture \u{1b}]0;owned\u{7}\u{1b}[31mred\n"

proc main(port_file: Str, seen: Str) [net, fs, process, io, error] {
  let listener = http_fixture.http_fixture_listen("127.0.0.1", fp"{port_file}")?
  var requests: List[Str] = []
  while true {
    let request = http_fixture.http_fixture_next(listener)?
    requests = requests.push(f"{request.target} credential={"authorization" in request.headers}")
    fp"{seen}".write_atomic(f"{requests.join("\n")}\n")
    if request.target.ends_with("/repos/laputa-systems/xsh") {
      http_fixture.http_fixture_reply(request, 200, "OK", ["Content-Type: application/json; charset=utf-8"], bytes.from_text(REPOSITORY))
    } else if request.target.ends_with("/repos/laputa-systems/xsh/readme") {
      http_fixture.http_fixture_reply(request, 200, "OK", ["Content-Type: application/vnd.github.raw; charset=utf-8"], bytes.from_text(README))
    } else {
      http_fixture.http_fixture_reply(request, 404, "Not Found", ["Content-Type: application/json; charset=utf-8"], bytes.from_text("{\"message\":\"Not Found\"}\n"))
    }
  }
}

main(args[0], args[1])
