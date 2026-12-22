proc hold(lock_path: Path, ready: Path, release: Path) [fs, time, error] {
  let lock = fs.lock(lock_path)?
  ready.write("ready\n")
  while ! release.exists() {
    time.sleep(25ms)
  }
  fs.unlock(lock)?
}

hold(fp"{args[0]}", fp"{args[1]}", fp"{args[2]}")?
