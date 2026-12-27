##! Store fault drill, the accepted package list: advance the newest list a machine has
##! accepted, below which it refuses every other. The verbs are those of store-fault-artifact.xsh.
use pm.repo_snapshot

const ISSUED = 1700000000

proc accept(root: Path, generation: Int) {
  let name = f"{generation}"
  repo_snapshot.snapshot_persist_accepted(
    repo_snapshot.snapshot_state_paths(root, "drill"),
    {
      generation: name,
      issued_at: ISSUED + generation,
      expires_at: ISSUED + 86400,
      index_sha256: bytes.from_text(name).sha256().hex(),
      verified_at: ISSUED + 100,
    },
  )
}

proc check(root: Path) -> Result[Str] {
  let accepted = repo_snapshot.snapshot_read_accepted(repo_snapshot.snapshot_state_paths(root, "drill"))?
  guard accepted != null else { fail "no accepted list" }
  fail "the accepted list is mixed" unless accepted.index_sha256 == bytes.from_text(accepted.generation).sha256().hex()
  return "old" when accepted.generation == "1"
  fail f"accepted list {accepted.generation}" unless accepted.generation == "2"
  "new"
}

proc main(verb: Str, root: Path, _: Path = p"/stage") [fs, error, io] {
  match verb {
    "seed" => accept(root, 1)
    "write" => accept(root, 2)
    "check" => print f"{check(root)?}"
    "settled" => print f"{check(root)?}"
    else => fail f"unknown verb {verb}"
  }
}

main(@args)?
