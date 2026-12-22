use system.build_store

proc hold(root: Path, key: Str, ready: Path, release: Path) [fs, time, error] {
  let acquired = build_store.lease_path(fp"{root}/builds/{key}/disk.img")?
  guard acquired != null else {
    fail "lease holder did not find a published build"
  }
  ready.write("ready\n")
  while ! release.exists() {
    time.sleep(25ms)
  }
  build_store.release_build(acquired?)?
}

hold(fp"{args[0]}", args[1], fp"{args[2]}", fp"{args[3]}")?
