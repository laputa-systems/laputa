##! Signed repository fixture whose served generation is chosen with
##! GET /select/NAME, for the key rotation guest proof.
use tests.pm.fixtures.http_fixture

const GENERATIONS: Map[Str] = {gen1: "snapshot-gen1", gen2: "snapshot-gen2", gen3: "snapshot-gen3-backdated"}

proc main(root_arg: Str, port_file: Str) [net, fs, process, io, error] {
  let root = fp"{root_arg}"
  let index_url = f"indexes/{hash.sha256(fp"{root}/index.json")?.hex()}.json"
  let listener = http_fixture.http_fixture_listen("0.0.0.0", fp"{port_file}")?
  var selected = "gen1"
  while true {
    let request = http_fixture.http_fixture_next(listener)?
    var target = request.target
    while target.starts_with("/") {
      target = target[1..target.byte_len()]
    }
    if target.starts_with("select/") {
      let name = target[7..target.byte_len()]
      if name in GENERATIONS {
        selected = name
        http_fixture.http_fixture_reply(request, 200, "OK", [], b"")
      } else {
        http_fixture.http_fixture_error(request, 404, "Not Found")
      }
      continue
    }
    let generation = GENERATIONS.get(selected)?
    let file = if target == "repo/snapshot.json" {
      f"{generation}/metadata"
    } else if target == "repo/snapshot.sig" {
      f"{generation}/metadata.sig"
    } else if target == f"repo/{index_url}" {
      "index.json"
    } else {
      ""
    }
    if file == "" {
      http_fixture.http_fixture_error(request, 404, "Not Found")
    } else {
      http_fixture.http_fixture_reply(request, 200, "OK", [], fp"{root}/{file}".read_bytes()?)
    }
  }
}

main(args[0], args[1])
