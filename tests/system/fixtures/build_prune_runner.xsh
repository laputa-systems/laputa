use system.build_store

let removed = build_store.prune_builds(fp"{args[0]}", 1)?
print f"removed={removed}\n"
