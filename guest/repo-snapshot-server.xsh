##! Signed repository fixture for the fetch guest proof: the first snapshot
##! request serves generation 2, later ones replay generation 1, and tampered/
##! serves an index that does not match its signature.
use tests.pm.fixtures.http_fixture

const SERVED = ["snapshot-gen1/metadata", "snapshot-gen1/metadata.sig", "snapshot-gen2/metadata", "snapshot-gen2/metadata.sig"]

proc main(root_arg: Str, port_file: Str) [net, fs, process, io, error] {
  let root = fp"{root_arg}"
  let index_path = f"indexes/{hash.sha256(fp"{root}/index.json")?.hex()}.json"
  let listener = http_fixture.http_fixture_listen("0.0.0.0", fp"{port_file}")?
  var generation = 0
  while true {
    let request = http_fixture.http_fixture_next(listener)?
    var target = request.target
    while target.starts_with("/") {
      target = target[1..target.byte_len()]
    }
    if target == "snapshot.json" {
      generation += 1
      target = if generation == 1 { "snapshot-gen2/metadata" } else { "snapshot-gen1/metadata" }
    } else if target == "snapshot.sig" {
      target = if generation == 1 { "snapshot-gen2/metadata.sig" } else { "snapshot-gen1/metadata.sig" }
    } else if target == "tampered/snapshot.json" {
      target = "snapshot-gen1/metadata"
    } else if target == "tampered/snapshot.sig" {
      target = "snapshot-gen1/metadata.sig"
    } else if target == f"tampered/{index_path}" {
      let body = fp"{root}/index.json".read_text()?.replace("fixture-payload", with: "tampered-payload")
      http_fixture.http_fixture_reply(request, 200, "OK", [], bytes.from_text(body))
      continue
    }
    if target == index_path {
      target = "index.json"
    } else if target not in SERVED {
      http_fixture.http_fixture_error(request, 404, "Not Found")
      continue
    }
    http_fixture.http_fixture_reply(request, 200, "OK", [], fp"{root}/{target}".read_bytes()?)
  }
}

main(args[0], args[1])
