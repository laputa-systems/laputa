##! Exercise the packaged desktop clients through Tinyland's XSH client on a Linux host.
##!   make remote-workstation WORKSTATION_ROOT=... TINYLAND_ROOT=... TEST_FONT=...

cli main(workstation: Path, tinyland: Path, test_font: Path) [env, fs, process, time, io, error] {
  let root = workstation.resolve()?
  let source = tinyland.resolve()?
  let font = test_font.resolve()?
  let launcher = root / "usr/bin/tinyland-launcher"
  let script = source / "launcher/tests/launcher.xsh"
  let module = source / "tinyland/xsh/tlr.xsh"
  guard hash.sha256(script)?.hex() == "d637ea21714864ca33c0f37ffe55c7c5dba93495a7c898f176635c46e23398a1" and
    hash.sha256(module)?.hex() == "035eccc491d2be7df6dc9f13befbeece4147f6d8e60ecc4b0a3f0daf9bf46bff" else {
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
    let files = p"tests/integration/fixtures/desktop-files.xsh".resolve()?
    for scenario in [script, files] {
      let command: NonEmpty[Str] = [e"XSH_HOST"?, scenario.display(), "--", (root / "usr/bin/tinyland").display(), dir.display(), font.display()]
      let result = env ({HOME: dir, XDG_RUNTIME_DIR: dir, XSH_MODULE_PATH: source}) {
        run.capture --text --timeout=40s @command
      }?
      guard result.status.ok else { fail f"{scenario.name} failed: {result.stderr}" }
      if (dir / "wayland-test").exists() or (dir / "tinyland-wayland-test.sock").exists() {
        fail f"{scenario.name} left a session socket"
      }
    }
    guard (dir / "Wheel").exists() and !(dir / "Mark").exists() and !(dir / "Marker").exists() else {
      fail "expected only the filtered Wheel entry to start"
    }
  }
  print "workstation remote launcher, view and see: ok"
}
