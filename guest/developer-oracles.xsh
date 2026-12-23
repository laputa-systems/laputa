#!/bin/xsh
##! Fetch or build the test-only Developer guest oracle disk from the pinned lock.
##!   xsh guest/developer-oracles.xsh -- fetch
##!   xsh guest/developer-oracles.xsh -- build [--image IMAGE]
use system.developer_oracles as oracles

proc repository_root() -> Result[Path, Error] {
  path.absolute(process.script_path()?)?.resolve()?.parent().parent()
}

cli main(command: Str, image: Str = "") [fs, net, process, error] {
  let root = repository_root()?
  match command {
    "fetch" => {
      oracles.oracle_fetch(root)?
      print "developer oracles: cached"
    }
    "build" => {
      let output = if image == "" { oracles.oracle_disk_path(root) } else { fp"{image}" }
      oracles.build_oracle_image(root, output)?
      print f"developer oracles: {output} {hash.sha256(output)?.hex()}"
    }
    else => fail "usage: developer-oracles.xsh <fetch|build> [IMAGE]"
  }
}
