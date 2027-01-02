##! Temporary writable trees for the read-only installer root.

## Copy the writable trees into tmpfs before binding them over the installer root.
export proc live_root_prepare(root: Path) [fs, process, error] -> Result[Unit, Error] {
  let state = root / "run/laputa-live"
  state.mkdir()
  linux.mount(b"laputa-live", state, fstype: "tmpfs", options: ["mode=0755", "nosuid", "nodev"])
  let copy = process.which("cp")?
  let trees = ["etc", "home", "root", "var", "mnt", "tmp"]
  for name in trees {
    let source = root / name
    guard source.metadata()?.kind == "dir" else { fail f"installer root has no {source} directory" }
    let target = state / name
    run $copy "-a" $source $target
  }
  for name in trees {
    linux.mount((state / name).bytes(), root / name, options: ["bind"])
  }
}
