##! Exercise the packaged compositor and launcher through Tinyland's XSH client on a Linux host.
##!   make remote-workstation WORKSTATION_ROOT=... TINYLAND_ROOT=... TEST_FONT=...

if args.len() != 3 or "" in args {
  eprint "supply the extracted Workstation root, Tinyland checkout and DejaVuSans.ttf"
  exit 2
}
let root = fp"{args[0]}".resolve()?
let source = fp"{args[1]}".resolve()?
let font = fp"{args[2]}".resolve()?
let launcher = root / "usr/bin/tinyland-launcher"
let script = source / "launcher/tests/launcher.xsh"
let module = source / "tinyland/xsh/tlr.xsh"
guard hash.sha256(script)?.hex() == "d637ea21714864ca33c0f37ffe55c7c5dba93495a7c898f176635c46e23398a1" and
  hash.sha256(module)?.hex() == "32d36dc508fbb640e6cddd50ecd82a582245a5e13b9685bd38570f6638129f71" else {
  eprint "unexpected Tinyland launcher scenario or TLR client"
  exit 1
}
let sockets = fp"{e"HOME"?}/.s"
sockets.mkdir()
with scratch = fs.tempdir_in(sockets)? {
  let dir = scratch.host_path()?
  let entries = dir / "entries"
  entries.mkdir()
  for name in ["Mark", "Marker", "Wheel"] {
    let entry = f"[Desktop Entry]\nName={name}\nExec=touch \"{dir}/{name}\" \"{dir}/started\"\n"
    (entries / f"{name}.desktop").write(entry)
  }
  let config = f"bind super+q exit\nlauncher tinyland-launcher\nbind super+d spawn \"{launcher}\" --font \"{font}\" --entries \"{entries}\"\n"
  (dir / "desktop.conf").write(config)
  let command: NonEmpty[Str] = [e"XSH_HOST"?, script.display(), "--", (root / "usr/bin/tinyland").display(), dir.display()]
  let result = env ({HOME: dir, XDG_RUNTIME_DIR: dir, XSH_MODULE_PATH: source}) {
    run.capture --text --timeout=40s @command
  }?
  assert result.status.ok, result.stderr
  assert (dir / "Wheel").exists()? and !(dir / "Mark").exists()? and !(dir / "Marker").exists()?
  assert !(dir / "wayland-test").exists()? and !(dir / "tinyland-wayland-test.sock").exists()?
}
print "workstation remote launcher: ok"
