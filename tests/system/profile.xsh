##! Behavior coverage for loading and validating the qemu-tinyland-ghostty profile.
use guest.qemu-workstation-proof as desk
use pm.catalog
use pm.graph
use pm.recipe
use pm.types as pm_types
use system.profile
use system.types

pure profiles_root() -> Path {
  p"profiles"
}

test test_qemu_tinyland_ghostty_profile_has_exact_runtime_intent [fs, error] {
  let value = profile.load_system_profile("qemu-tinyland-ghostty", profiles_root())?
  assert value.package_roots == [
    "baselayout",
    "ca-certificates",
    "xsh",
    "laputa-pm",
    "xinit",
    "laputa-seat",
    "laputa-doas",
    "tinyland",
    "ghostty-custom",
    "play",
    "ffmpeg",
    "font-ttf-noto-sans-devanagari",
    "font-ttc-noto-sans-cjk",
    "font-ttf-noto-color-emoji",
    "e2fsprogs",
    "xfsprogs",
    "laputa-efi-stub",
  ]
  assert value.kernel_package == "linux"
  assert ! (value.kernel_package in value.package_roots)
  assert value.kernel_path == p"boot/vmlinuz"
  assert value.qemu_smp == 2
  assert value.qemu_memory == "1536M"
  assert value.qemu_width == 1280
  assert value.qemu_height == 800
  assert value.forbidden_packages == [
    "llvm-toolchain",
    "pkgconf",
    "cmake",
    "gluon",
    "seatd",
    "mdevd",
    "m4",
    "flex",
    "bison",
    "wayland-dev",
    "wayland-protocols",
    "pixman-dev",
    "dbus",
    "systemd",
    "xwayland",
    "gtk",
    "pango",
    "pipewire",
    "pulseaudio",
    "python",
    "dwl-minimal",
    "wlroots0.20",
    "libinput",
    "wayland-libs-server",
    "fontconfig",
    "expat",
  ]
  assert value.forbidden_sonames == [
    "libLLVM",
    "libclang",
    "libpython",
    "libgtk",
    "libpango",
    "libpipewire",
    "libpulse",
    "libwlroots",
    "libinput",
    "libudev",
  ]
  assert value.qemu_gpu == .Virgl
  assert value.development
}

test test_qemu_tinyland_terminal_is_independent_of_media_and_virgl [fs, error] {
  let kiosk = profile.load_system_profile("qemu-tinyland-ghostty", profiles_root())?
  let terminal = profile.load_system_profile("qemu-tinyland-terminal", profiles_root())?
  assert terminal.package_roots == [name for name in kiosk.package_roots if name not in ["play", "ffmpeg"]].push("font-ttf-dejavu-sans")
  assert terminal.forbidden_packages == [@kiosk.forbidden_packages, "play", "chromium"]
  assert terminal.forbidden_sonames == kiosk.forbidden_sonames
  assert terminal.qemu_gpu == .Virtio2d
  assert terminal.proof.input_mode == .ProofModifiers
  assert terminal.proof.success_marker != kiosk.proof.success_marker
}

test test_qemu_tinyland_browser_profile_reuses_canonical_tinyland_closure [fs, error] {
  let canonical = profile.load_system_profile("qemu-tinyland-ghostty", profiles_root())?
  let value = profile.load_system_profile("qemu-tinyland-browser", profiles_root())?
  assert value.package_roots[0..canonical.package_roots.len()] == canonical.package_roots
  for name in ["chromium", "laputa-audio", "font-ttf-dejavu-sans", "font-ttf-hack"] {
    assert name in value.package_roots, name
  }
  for name in ["dbus", "pulseaudio", "pipewire", "xwayland", "gtk", "pango", "systemd"] {
    assert name in value.forbidden_packages, name
    assert ! (name in value.package_roots), name
  }
  assert value.qemu_audio == .VirtioSnd
  assert value.proof.input_mode == .ProofBrowser
  assert value.qemu_memory == "4096M"
  assert profile.digest(value)? != profile.digest({...value, qemu_audio: .NoAudio})?
  assert profile.digest(value)? != profile.digest({...value, proof.input_mode: .ProofPlain})?
}

test test_workstation_profile_composes_the_desktop_and_the_developer_closure [fs, error] {
  let desktop = profile.load_system_profile("qemu-tinyland-browser", profiles_root())?
  let developer = profile.load_system_profile("qemu-developer", profiles_root())?
  let value = profile.load_system_profile("qemu-workstation", profiles_root())?
  assert "ghostty-custom" in value.forbidden_packages
  for arch in ["x86_64", "aarch64"] {
    let roots = profile.runtime_roots(value, arch)
    assert "xtty" in roots and "ghostty-custom" not in roots
  }
  let composed = [@[name for name in desktop.package_roots if name != "ghostty-custom"], "xtty", @developer.package_roots]
  for name in composed {
    assert [root for root in value.package_roots if root == name].len() == 1, name
  }
  assert ([name for name in value.package_roots if name not in composed] |> sort) == ["e", "fastermod", "fz", "gh", "tinyland-launcher", "tmux", "tzdata", "wpa_supplicant"]
  for name in ["dbus", "pulseaudio", "pipewire", "xwayland", "gtk", "pango", "systemd", "cmake", "gluon", "pkgconf", "m4", "flex", "bison", "build-essential-native"] {
    assert name in value.forbidden_packages, name
  }
  for name in value.forbidden_packages {
    assert ! (name in value.package_roots), name
  }
  assert "laputa-audio" in value.package_roots
  assert value.development
  assert value.qemu_gpu == .Virgl
  assert value.qemu_audio == .VirtioSnd
}

test test_workstation_files_entry_runs_the_packaged_view [fs, env, error] { |ctx|
  let overlay = fp"{test.temp_dir(ctx, name: "workstation-files")?}/overlay"
  profile.copy_overlay(p"profiles/qemu-workstation", overlay)
  let names = [entry.name for entry in fs.children(fp"{overlay}/usr/share/applications")? |> sort-by .name]
  assert names == desk.LAUNCHER_ENTRIES
  let entry = fp"{overlay}/usr/share/applications/files.desktop".read_lines()?
  let bindings = fp"{overlay}/usr/share/laputa/tinyland/desktop.conf".read_lines()?
  assert !fp"{overlay}/usr/share/tinyland/desktop.conf".exists()?
  assert "Exec=/usr/bin/view" in entry
  assert !("bind super+e" in bindings)
  assert !("bind super+shift+e spawn /usr/bin/view" in bindings)
  assert !("bind super+esc" in bindings)
  assert !("bind super+shift+esc lock" in bindings)
  assert [line for line in bindings if line.starts_with("gap ")] == []
  assert [line for line in bindings if line.starts_with("border ")] == []
  for inherited in [
    "bind super+k focus prev",
    "bind super+m layout monocle",
    "bind super+f toggle-fullscreen",
    "bind super+6 workspace 6",
    "bind super+shift+6 move-to-workspace 6",
    "bind super+9 workspace 9",
    "bind super+shift+9 move-to-workspace 9",
  ] {
    assert !(inherited in bindings), inherited
  }
  assert "bind super+enter spawn /usr/lib/laputa/terminal.xsh" in bindings
  assert "bind ctrl+enter spawn /usr/lib/laputa/terminal.xsh" in bindings
  assert "bind shift+enter spawn /usr/bin/tinyland-launcher --font /usr/share/fonts/TTF/DejaVuSans.ttf --entries /usr/share/applications -- /usr/bin/xtty --windowed --" in bindings
  let session = fp"{overlay}/usr/lib/laputa/tinyland-interactive.xsh".read_text()?
  assert "let settings = [\"--desktop\", \"/usr/share/tinyland/desktop.conf\", \"--desktop\", \"/usr/share/laputa/tinyland/desktop.conf\", @if changes.exists()" in session
  assert "let changes = p\"/etc/tinyland/desktop.conf\"" in session
  assert "@if changes.exists() { [\"--desktop\", f\"{changes}\"] } else { [] }" in session
  assert "\"tinyland\", \"--seat\", @settings, \"--\", \"/usr/lib/laputa/terminal.xsh\"" in session
  let compositor = recipe.load_package(p"packages/tinyland")?
  assert p"usr/share/tinyland/desktop.conf" in [item.path for item in compositor.filetree]
  let pkg = recipe.load_package(p"packages/tinyland-launcher")?
  let paths = [item.path for item in pkg.filetree]
  assert p"usr/bin/view" in paths
  assert p"usr/bin/see" in paths
  assert "font-ttf-dejavu-sans" in pkg.runtime_only_deps
  assert "play" in profile.load_system_profile("qemu-workstation", profiles_root())?.package_roots
  assert p"usr/bin/player" in [item.path for item in recipe.load_package(p"packages/play")?.filetree]
}

test test_workstation_overlay_carries_the_desktop_files_and_the_developer_links [fs, error] { |ctx|
  let overlay = fp"{test.temp_dir(ctx, name: "workstation")?}/overlay"
  profile.copy_overlay(p"profiles/qemu-workstation", overlay)
  let desktop = p"profiles/qemu-tinyland-ghostty/etc/inittab".read_lines()?
  assert fp"{overlay}/etc/inittab".read_lines()? == [line for line in desktop if "tinyland-proof-launch" not in line]
  assert ! profile.image_carries_proof(profile.load_system_profile("qemu-workstation", profiles_root())?)
  let proofs = [entry.path for entry in fs.walk(overlay, hidden: true)? if "proof" in entry.name or entry.name.starts_with("qemu-workstation-")]
  assert proofs == [], "a proof ships in the Workstation image"

  let links = fs.children(p"profiles/qemu-developer/usr/bin")? |> collect
  assert (fs.children(fp"{overlay}/usr/bin")? |> collect).len() == links.len() + 6
  for own in ["drives", "notify", "wifi", "xdg-open"] {
    assert fp"{overlay}/usr/bin/{own}".executable()?, f"{own} is one of the only programs that aren't the developer profile's"
  }
  for link in links {
    assert fp"{overlay}/usr/bin/{link.name}".readlink()? == link.path.readlink()?, f"{link.name}"
  }
  for tool in ["cargo", "rustc", "rustdoc"] {
    assert fp"{overlay}/usr/bin/{tool}".readlink()? == fp"../lib/rust-nightly/bin/{tool}"
  }
}

test test_the_station_profile_is_the_workstation_with_another_wifi [fs, error] {
  let workstation = profile.load_system_profile("qemu-workstation", profiles_root())?
  let station = profile.load_system_profile("qemu-workstation-station", profiles_root())?
  assert "wpa_supplicant" in workstation.package_roots and "wpa_supplicant" not in workstation.forbidden_packages
  assert station.package_roots == [name for name in workstation.package_roots if name != "wpa_supplicant"]
  assert station.forbidden_packages == [@workstation.forbidden_packages, "wpa_supplicant"]
  assert {...station, name: workstation.name, package_roots: workstation.package_roots, forbidden_packages: workstation.forbidden_packages} == workstation
  assert ! profile.image_carries_proof(station)

  tempdir scratch {
    let before = scratch / "workstation"
    let after = scratch / "station"
    profile.prepare_overlay(workstation.name, profiles_root(), before)
    profile.prepare_overlay(station.name, profiles_root(), after)
    let own = ["overlay.json", "usr/lib/laputa/wifi-root.xsh", "usr/lib/laputa/wifi.xsh"]
    for entry in fs.walk(before, hidden: true)? {
      let name = f"{entry.path.relative_to(before)}"
      continue when entry.kind == "dir" or name in own
      let copied = after / name
      assert copied.exists(follow_symlinks: false)?, name
      if entry.kind == "symlink" { assert copied.readlink()? == entry.path.readlink()?, name } else {
        assert copied.read_bytes()? == entry.path.read_bytes()?, name
      }
    }
    assert ! (before / "usr/lib/laputa-station").exists()?
    assert ! (before / "usr/lib/xinit/services/laputa-station.xsh").exists()?
    assert (after / "usr/lib/xinit/services/laputa-station.xsh").is_file()?
    let modules = [entry for entry in fs.children(after / "usr/lib/laputa-station/system")?]
    assert modules.len() == 12
    for entry in modules {
      assert entry.kind == "file" and entry.path.read_bytes()? == fp"system/{entry.name}".read_bytes()?, entry.name
    }
    assert (after / "usr/lib/laputa/wifi-root.xsh").read_bytes()? == p"system/wifi_control.xsh".read_bytes()?
    assert (after / "usr/lib/laputa/wifi-root.xsh").executable()?
    for entry in fs.walk(after, hidden: true)? {
      assert ! entry.name.starts_with("wpa_"), entry.path.display()
    }
  }
}

test test_the_browser_never_asks_for_the_file_chooser_it_lacks [fs, error] { |ctx|
  for name in ["qemu-tinyland-browser", "qemu-workstation"] {
    let overlay = fp"{test.temp_dir(ctx, name: name)?}/overlay"
    profile.copy_overlay(fp"profiles/{name}", overlay)
    let policy = json.read(fp"{overlay}/etc/chromium/policies/managed/no-file-chooser.json")?.require(Record)?
    assert policy == {AllowFileSelectionDialogs: false, DownloadDirectory: "/home/\${user_name}/Downloads", PromptForDownloadLocation: false}, name
  }
}

type Started = {shell: Str, plain: Bool, argv: List[Str]}

test test_the_workstation_terminal_starts_without_the_users_shell_or_settings [fs, process, error] { |ctx|
  let work = test.temp_dir(ctx, name: "terminal")?
  let probe = run.capture --text unshare -Urm mount -t tmpfs tmpfs $work
  test.skip("unprivileged user and mount namespaces are unavailable") when ! probe.status.ok
  let output = fp"{work}/started.json"
  let status = linux.run_in_namespaces(
    process.command_argv(ctx.xsh_bin, ["xsh", p"tests/system/fixtures/workstation_terminal_root.xsh".resolve()?, "--", fp"{work}/root"], fs.cwd()?, {XSH_MODULE_PATH: fs.cwd()?.display()}, stdout: output),
    unshare: ["user", "mnt"],
    map_root_user: true,
  )?
  assert status.ok, output.read_text() ?? ""
  let instead = ["/usr/lib/laputa/terminal.xsh", "--instead-of-shell"]
  for started in json.read(output)?.require(List[Started])? {
    let command = if started.plain { ["/bin/xshi", "--no-config"] } else if started.shell in ["/bin/xshi", "/usr/bin/xsh"] { [started.shell] } else { instead }
    assert started.argv == ["xtty", "--windowed", "--still", "--", @command], f"{started.shell}: {started.argv.join(" ")}"
  }
}

test test_the_workstation_session_has_what_a_login_sets_up [fs, process, error] { |ctx|
  let work = test.temp_dir(ctx, name: "session")?
  let probe = run.capture --text unshare -Urm mount -t tmpfs tmpfs $work
  test.skip("unprivileged user and mount namespaces are unavailable") when ! probe.status.ok
  let output = fp"{work}/environment"
  let status = linux.run_in_namespaces(
    process.command_argv(ctx.xsh_bin, ["xsh", p"tests/system/fixtures/workstation_session_root.xsh".resolve()?, "--", fp"{work}/root"], fs.cwd()?, {XSH_MODULE_PATH: fs.cwd()?.display()}, stdout: output),
    unshare: ["user", "mnt"],
    map_root_user: true,
  )?
  assert status.ok, output.read_text() ?? ""
  let set = [line for line in output.read_text()?.lines() if ! line.starts_with("PATH=")]
  assert set == ["HOME=/home/laputa", "LANG=C.UTF-8", "LIBSEAT_BACKEND=seatd", "LOGNAME=laputa", "MIMALLOC_PURGE_DELAY=0", "PAGER=less", "SHELL=/bin/xshi", "TINYLAND_PLAYER_PREVIEWS=/usr/bin/player", "USER=laputa", "XDG_RUNTIME_DIR=/run/user/1000"], set.join(" ")
}

# The end of the first process of a pid namespace says how the machine went down.
test test_the_workstation_goes_down_through_its_init_and_only_for_root [fs, process, error] { |ctx|
  let work = test.temp_dir(ctx, name: "power")?
  let probe = run.capture --text unshare -Urmpf mount -t tmpfs tmpfs $work
  test.skip("unprivileged user, mount and pid namespaces are unavailable") when ! probe.status.ok
  for ending in [{name: "poweroff", code: 130}, {name: "reboot", code: 129}] {
    let root = fp"{work}/{ending.name}"
    let output = fp"{work}/{ending.name}.txt"
    let status = linux.run_in_namespaces(
      process.command_argv(ctx.xsh_bin, ["xsh", p"tests/system/fixtures/workstation_power_root.xsh".resolve()?, "--", root, ending.name], fs.cwd()?, {XSH_MODULE_PATH: fs.cwd()?.display()}, stdout: output, stderr: output, timeout: 60s),
      unshare: ["user", "mnt", "pid"],
      map_root_user: true,
      fork: true,
    )?
    assert status.shell_code()? == ending.code, f"{ending.name} ended with {status.shell_code()?}: {output.read_text() ?? ""}"
    let log = fp"{root}/log"
    assert fp"{log}/refused".read_text()? == f"2 Usage: doas {ending.name}\n1 {ending.name}: only root can do this, and nothing has changed. Type: doas {ending.name}\n"
    assert fp"{log}/worker".read_text()? == "started\n" 
    assert fp"{log}/down".read_text()? == "left: \n", "a program was still running when the filesystems were to be unmounted"
  }
}

type Refused = {argv: List[Str], code: Int, said: Str}

type Browser = {argv: List[Str], pid: Int, session: Int, group: Int, directory: Str, files: List[Str]}

type Ran = {said: Str, code: Int}

type Links = {refused: List[Refused], opened: List[Browser], survived: Bool, garbled: Ran, missing: Ran}

test test_the_workstation_opens_only_web_addresses_and_leaves_the_browser_on_its_own [fs, process, error] { |ctx|
  let work = test.temp_dir(ctx, name: "links")?
  let probe = run.capture --text unshare -Urm mount -t tmpfs tmpfs $work
  test.skip("unprivileged user and mount namespaces are unavailable") when ! probe.status.ok
  let output = fp"{work}/links.json"
  let status = linux.run_in_namespaces(
    process.command_argv(ctx.xsh_bin, ["xsh", p"tests/system/fixtures/workstation_links_root.xsh".resolve()?, "--", fp"{work}/root"], fs.cwd()?, {XSH_MODULE_PATH: fs.cwd()?.display()}, stdout: output),
    unshare: ["user", "mnt"],
    map_root_user: true,
  )?
  assert status.ok, output.read_text() ?? ""
  let links = json.read(output)?.require(Links)?
  assert links.refused.len() == 50
  for refused in links.refused {
    let usage = refused.argv.len() != 1
    let said = if usage { "Usage: xdg-open ADDRESS, such as https://example.org/\n" } else { "xdg-open: refused, because this is not an http:// or https:// address of up to 8192 bytes without spaces, control characters or marks for the direction of text\n" }
    assert refused.code == (if usage { 2 } else { 1 })
    assert refused.said == said
  }
  assert [browser.argv[0].byte_slice(0, 40) for browser in links.opened] == ["https://example.org", "http://127.0.0.1:8000/?a=1&b=%20#c", "HTTPS://Example.org/Path", "https://a/$(x)`y`;'\"\\*", "https://ex\u{e4}mple.org", "https://de.wikipedia.org/wiki/Z\u{fc}rich", "https://example.org/aaaaaaaaaaaaaaaaaaaa"]
  for browser in links.opened {
    assert browser.argv.len() == 1
    assert browser.session == browser.pid and browser.group == browser.pid, "the browser belongs to the terminal"
    assert browser.files == ["/dev/null", "/dev/null", "/dev/null"] and browser.directory == "/", "the browser holds something of the terminal's"
  }
  assert links.survived, "closing the terminal ended the browser"
  # XSH itself refuses this one, before the script runs.
  assert links.garbled.code == 2 and links.garbled.said == "xsh: argument 2 is not valid UTF-8\n"
  assert links.missing.code == 1 and "xdg-open: executable not found" in links.missing.said
}

type Handed = {program: Str, argv: List[Str], directory: Str, path: Str, opener: Str, leads: Bool}

type Download = {asked: Str, code: Int, said: Str, note: Handed?}

type Downloads = {odd: Str, long: Str, shown: List[Download], told: List[Download], folders: List[Download], passed_on: List[Download], garbled: Int, ran: List[Str]}

const DOWNLOADS = "/home/laputa/Downloads"

pure handed(from: Download) -> Result[Handed, Error] {
  if let note = from.note { return note }
  fail f"{from.asked} started nothing: {from.said}"
}

test test_only_the_browser_opens_downloads_and_runs_none_of_them [fs, process, error] { |ctx|
  let work = test.temp_dir(ctx, name: "downloads")?
  let probe = run.capture --text unshare -Urm mount -t tmpfs tmpfs $work
  test.skip("unprivileged user and mount namespaces are unavailable") when ! probe.status.ok
  let output = fp"{work}/downloads.json"
  let status = linux.run_in_namespaces(
    process.command_argv(ctx.xsh_bin, ["xsh", p"tests/system/fixtures/workstation_downloads_root.xsh".resolve()?, "--", fp"{work}/root"], fs.cwd()?, {XSH_MODULE_PATH: fs.cwd()?.display()}, stdout: output),
    unshare: ["user", "mnt"],
    map_root_user: true,
  )?
  assert status.ok, output.read_text() ?? ""
  let downloads = json.read(output)?.require(Downloads)?
  assert downloads.ran == [], "a file or a shell ran something"
  let own = "/usr/lib/laputa/browser-bin:/usr/bin:/bin"

  assert downloads.shown.len() == 16
  for opened in downloads.shown {
    let note = handed(opened)?
    # A link is followed first.
    let name = if opened.asked == f"{DOWNLOADS}/shown.zip" { "a.pdf" } else if opened.asked == f"{DOWNLOADS}/{downloads.odd}.txt" { "%20a%27b%22c%24%28touch%20ran%29%60touch%20ran%60%3b%2541%23%3f%26%5c%0a-e.txt" } else { opened.asked.replace(f"{DOWNLOADS}/", with: "") }
    assert note.program == "usr/bin/chromium" and note.argv[note.argv.len() - 1] == f"file://{DOWNLOADS}/{name}", f"{opened.asked}: {note.argv[note.argv.len() - 1]}"
    assert note.path == own and note.directory == "/" and note.leads, opened.asked
    assert "--render-node-override=/dev/dri/renderD129" in note.argv, opened.asked
  }

  assert downloads.told.len() == 16
  for told in downloads.told {
    let note = handed(told)?
    let name = told.asked.replace(f"{DOWNLOADS}/", with: "")
    let words = if name in ["gone.txt", "never.pdf"] { "No longer" } else { "Not opened, it is" }
    let seen = name.replace("\n", with: "\u{fffd}").replace("\u{202e}", with: "\u{fffd}")
    let whole = f"{words} in {DOWNLOADS}: {seen}"
    assert note.program == "usr/bin/notify" and note.argv.len() == 1, told.asked
    if whole.byte_len() <= 256 {
      assert note.argv[0] == whole, told.asked
    } else {
      assert note.argv[0].byte_len() >= 250 and note.argv[0].byte_len() <= 256 and note.argv[0].ends_with("\u{e4}\u{2026}"), told.asked
      assert whole.starts_with(note.argv[0].replace("\u{2026}", with: "")), told.asked
    }
  }

  let folders = ["", "folder.txt", "-folder", downloads.odd, "away"]
  assert [folder.asked for folder in downloads.folders] == [f"{DOWNLOADS}/{name}" for name in folders]
  for folder in downloads.folders {
    let note = handed(folder)?
    let place = if folder.asked == f"{DOWNLOADS}/away" { "/drive" } else if folder.asked == f"{DOWNLOADS}/" { DOWNLOADS } else { folder.asked }
    # The terminal gets no argument, and none of what is the browser's alone.
    assert note.program == "usr/lib/laputa/terminal.xsh" and note.argv == [] and note.directory == place, folder.asked
    assert note.path == "/usr/bin:/bin" and note.opener == "/usr/bin/xdg-open" and note.leads, folder.asked
  }

  # What is no path goes to the `xdg-open` that the terminals have.
  assert [passed.code for passed in downloads.passed_on] == [2, 1, 1, 1, 0, 2]
  let web = handed(downloads.passed_on[4])?
  assert web.argv[web.argv.len() - 1] == "https://example.org/" and web.path == own
  assert downloads.garbled == 2
}

test test_audio_profile_adds_sound_routing_to_the_canonical_closure [fs, error] {
  let canonical = profile.load_system_profile("qemu-tinyland-ghostty", profiles_root())?
  let value = profile.load_system_profile("qemu-tinyland-audio", profiles_root())?
  assert value.package_roots == [@canonical.package_roots, "laputa-audio", "alsa-utils-minimal"]
  assert value.forbidden_packages == canonical.forbidden_packages
  assert profile.digest(value)? != profile.digest({...value, qemu_audio: .NoAudio})?
}

test test_profile_load_rejects_unknown_and_path_names [fs, error] {
  match profile.load_system_profile("missing", profiles_root()) {
    Ok(_) => assert false
    Err(_) => {}
  }

  match profile.load_system_profile("../qemu-tinyland-ghostty", profiles_root()) {
    Ok(_) => assert false
    Err(_) => {}
  }

  match profile.load_system_profile("qemu-tinyland-ghostty.xsh", profiles_root()) {
    Ok(_) => assert false
    Err(_) => {}
  }
}

test test_profile_validation_rejects_duplicate_or_invalid_roots [error] {
  let valid: types.SystemProfile = types.SystemProfile(
    name: "valid",
    package_roots: ["one"],
    kernel_package: "linux",
    kernel_path: p"boot/vmlinuz",
    qemu_smp: 1,
    qemu_memory: "512M",
    qemu_width: 1,
    qemu_height: 1,
    forbidden_packages: [],
    forbidden_sonames: [],
    proof: {
      cmdline_flag: "VALID_PROOF",
      ready_marker: "VALID_PROOF_READY",
      success_marker: "VALID_PROOF_OK",
      failure_marker: "VALID_PROOF_FAILED",
    input_mode: .ProofPlain,
    },
    qemu_gpu: .Virtio2d,
    qemu_audio: .NoAudio,
    development: true,
  )
  profile.validate_system_profile(valid)
  match profile.validate_system_profile({...valid, package_roots: ["one", "one"]}) {
    Ok(_) => assert false
    Err(_) => {}
  }

  match profile.validate_system_profile({...valid, package_roots: ["/one"]}) {
    Ok(_) => assert false
    Err(_) => {}
  }

  match profile.validate_system_profile({...valid, proof.success_marker: ""}) {
    Ok(_) => assert false
    Err(_) => {}
  }

  match profile.validate_system_profile({...valid, package_roots: ["linux"]}) {
    Ok(_) => assert false
    Err(_) => {}
  }

  match profile.validate_system_profile({...valid, forbidden_packages: ["/llvm-toolchain"]}) {
    Ok(_) => assert false
    Err(_) => {}
  }

  match profile.validate_system_profile({...valid, forbidden_sonames: ["libLLVM", "libLLVM"]}) {
    Ok(_) => assert false
    Err(_) => {}
  }
}

test test_profile_digest_is_deterministic [fs, error] {
  let value = profile.load_system_profile("qemu-tinyland-ghostty", profiles_root())?
  assert profile.digest(value)? == profile.digest(value)?
  assert profile.digest(value)? != profile.digest({...value, qemu_smp: 3})?
  assert profile.digest(value)? != profile.digest({...value, qemu_gpu: .Virtio2d})?
  assert profile.digest(value)? != profile.digest({...value, proof.input_mode: .ProofPlain})?
}

test test_profile_rejects_forbidden_packages_in_its_runtime_closure [fs, error] {
  let value = profile.load_system_profile("qemu-tinyland-ghostty", p"profiles")?
  assert profile.forbidden_runtime_packages(value, ["baselayout", "musl"]) == []
  assert profile.forbidden_runtime_packages(value, ["baselayout", "dwl-minimal", "musl"]) == ["dwl-minimal"]
  assert profile.forbidden_runtime_packages(value, ["baselayout", "llvm-toolchain", "pkgconf"]) == ["llvm-toolchain", "pkgconf"]
}

test test_forbidden_soname_entries_match_versioned_sonames [fs, error] {
  let value = profile.load_system_profile("qemu-tinyland-ghostty", p"profiles")?

  for soname in ["libLLVM.so.23", "libLLVM-23.so", "libLLVM.so", "libclang-cpp.so.23", "libpython3.13.so.1.0"] {
    assert profile.soname_is_forbidden(value, soname), soname
  }

  for soname in ["libc.so", "libEGL.so.1", "libgallium-26.2.4.so", "libLLVMish.so"] {
    assert ! profile.soname_is_forbidden(value, soname), soname
  }
}

test test_qemu_developer_profile_carries_the_xsh_build_closure_and_no_build_tools [fs, error] {
  let value = profile.load_system_profile("qemu-developer", profiles_root())?
  assert value.development
  for name in ["linux-headers", "rust-nightly", "git", "oxish-client", "epsh", "gzip", "jaq", "laputa-pager", "buildlib", "laputa-net", "ca-certificates", "e2fsprogs", "xfsprogs", "laputa-efi-stub"] {
    assert name in value.package_roots, name
  }

  for name in ["python", "uv", "nodejs", "lean", "zig", "cmake", "gluon", "pkgconf", "m4", "flex", "bison", "make", "build-essential-native"] {
    assert name in value.forbidden_packages, name
    assert ! (name in value.package_roots), name
  }

  assert profile.forbidden_runtime_packages(value, ["baselayout", "git", "rust-nightly"]) == []
  assert profile.forbidden_runtime_packages(value, ["baselayout", "python", "git"]) == ["python"]
  assert profile.forbidden_runtime_packages(value, ["baselayout", "cmake", "gluon", "pkgconf", "m4", "flex", "bison", "build-essential-native"]) == ["cmake", "gluon", "pkgconf", "m4", "flex", "bison", "build-essential-native"]
  assert value.proof.cmdline_flag.starts_with("LAPUTA_DEVELOPER_")
  assert value.proof.success_marker == "LAPUTA_DEVELOPER_OK"
}

test test_developer_and_workstation_plans_exclude_recipe_build_tools [fs, env, error] {
  let packages = catalog.load_for_target(p".", pm_types.X86_64LinuxMusl)?
  for profile_name in ["qemu-developer", "qemu-workstation"] {
    let value = profile.load_system_profile(profile_name, profiles_root())?
    let closure = graph.runtime_closure(packages, profile.runtime_roots(value, "x86_64"))?
    for name in ["cmake", "gluon", "pkgconf", "m4", "flex", "bison", "build-essential-native"] {
      assert ! (name in closure), f"{profile_name} contains {name}"
      assert profile.forbidden_runtime_packages(value, [name]) == [name], f"{profile_name} does not forbid {name}"
    }
  }
}

test test_runtime_roots_leave_the_efi_stub_out_where_it_is_not_built [fs, error] {
  let value = profile.load_system_profile("qemu-maintained", profiles_root())?
  assert profile.runtime_roots(value, "x86_64") == value.package_roots
  let portable = profile.runtime_roots(value, "aarch64")
  assert "laputa-efi-stub" not in portable
  assert "e2fsprogs" in portable
  assert "xfsprogs" in portable
  assert portable.len() == value.package_roots.len() - 1
}

test test_an_overlay_keeps_its_own_links_and_copies_what_links_to_another_profile [fs, error] {
  let handle = fs.tempdir()?
  let root = handle.host_path()?
  let profiles = fp"{root}/profiles"
  let output = fp"{root}/overlay"
  fp"{profiles}/one/usr/bin".mkdir(parents: true)
  fp"{profiles}/two/usr/bin".mkdir(parents: true)
  fp"{profiles}/one/usr/bin/tool".write("one\n")
  fp"{profiles}/one/usr/bin/tool".chmod(0o755)
  fp"{profiles}/two/usr/bin/tool".symlink(to: p"../../../one/usr/bin/tool")
  fp"{profiles}/two/usr/bin/sh".symlink(to: p"epsh")
  fp"{profiles}/two/usr/bin/sed".symlink(to: p"../lib/core/sed")
  profile.copy_overlay(fp"{profiles}/two", output)
  assert ! fp"{output}/usr/bin/tool".is_symlink()?
  assert fp"{output}/usr/bin/tool".read_text()? == "one\n"
  assert fp"{output}/usr/bin/tool".metadata()?.mode % 4096 == 0o755
  assert fp"{output}/usr/bin/sh".readlink()? == p"epsh"
  assert fp"{output}/usr/bin/sed".readlink()? == p"../lib/core/sed"

  fp"{profiles}/two/usr/bin/lost".symlink(to: p"../../../one/usr/bin/lost")
  assert profile.copy_overlay(fp"{profiles}/two", fp"{root}/again") is Err(_)
}

test test_qemu_maintained_profile_is_not_a_development_image [fs, error] {
  let value = profile.load_system_profile("qemu-maintained", profiles_root())?
  assert ! value.development
  assert "oxish" in value.package_roots
  assert "crabtables" in value.package_roots
  assert "laputa-net" in value.package_roots
  assert "laputa-syslog" in value.package_roots
  assert "xinfra" in value.package_roots
  assert ! ("ghostty-custom" in value.package_roots)
  assert value.kernel_package == "linux"
  assert value.kernel_path == p"boot/vmlinuz"
  assert value.qemu_smp == 2
  assert value.qemu_memory == "1536M"
  assert value.qemu_width == 1280
  assert value.qemu_height == 800
  assert value.proof.cmdline_flag.starts_with("LAPUTA_MAINTAINED_PROOF_")
  assert value.proof.ready_marker.starts_with("LAPUTA_MAINTAINED_PROOF_")
  assert value.proof.success_marker.starts_with("LAPUTA_MAINTAINED_PROOF_")
  assert value.proof.failure_marker.starts_with("LAPUTA_MAINTAINED_PROOF_")
}

test test_qemu_maintained_xtty_combines_desktop_and_ssh_roots [fs, error] {
  let desktop = profile.load_system_profile("qemu-xtty", profiles_root())?
  let value = profile.load_system_profile("qemu-maintained-xtty", profiles_root())?
  assert ! value.development
  assert value.proof == desktop.proof
  for package in ["xtty", "tinyland", "oxish", "crabtables", "laputa-net", "laputa-net-ipv6", "mesa-aurora"] {
    assert package in value.package_roots
  }
  for package in desktop.package_roots {
    assert package in value.package_roots
  }
  tempdir scratch {
    let overlay = scratch / "overlay"
    profile.copy_overlay(profiles_root() / value.name, overlay)
    assert "qemu-maintained-xtty-proof.xsh" in (overlay / "usr/lib/laputa/tinyland-proof-launch.xsh").read_text()?
    assert (overlay / "usr/lib/init/rc.early.d/00-maintained-state.boot").is_file()?
    let inittab = (overlay / "etc/inittab").read_text()?
    assert "/usr/lib/laputa/qemu-maintained-health.xsh" in inittab
    assert "/usr/lib/laputa/tinyland-proof-launch.xsh" in inittab
  }
}

test test_xtty_keeps_the_terminal_proof_without_a_browser [fs, error] {
  let reference = profile.load_system_profile("qemu-tinyland-terminal", profiles_root())?
  let candidate = profile.load_system_profile("qemu-xtty", profiles_root())?
  for arch in ["x86_64", "aarch64"] {
    let roots = profile.runtime_roots(candidate, arch)
    assert "xtty" in roots and "tinyland" in roots and "laputa-seat" in roots
    assert "seatd-rs" not in roots
    for package in ["ghostty-custom", "play", "chromium"] {
      assert package not in roots and package in candidate.forbidden_packages
    }
    assert ("laputa-efi-stub" in roots) == (arch == "x86_64")
  }
  assert candidate.proof == {...reference.proof, cmdline_flag: "LAPUTA_QEMU_XTTY_PROOF"}
  assert candidate.qemu_gpu == .Virtio2d
  tempdir scratch {
    let overlay = scratch / "overlay"
    profile.copy_overlay(profiles_root() / candidate.name, overlay)
    assert "/usr/bin/xtty" in (overlay / "usr/lib/laputa/tinyland-interactive.xsh").read_text()?
    assert (overlay / "usr/lib/laputa/tinyland-session.xsh").is_file()?
  }
}


test test_tinyland_2d_profile_and_overlay_keep_the_xtty_proof [fs, error] { |ctx|
  let base = profile.load_system_profile("qemu-xtty", profiles_root())?
  let value = profile.load_system_profile("qemu-tinyland-2d", profiles_root())?
  assert value.package_roots == [@base.package_roots, "tinyland-launcher"]
  assert value.qemu_gpu == .Virtio2d
  assert value.proof == {...base.proof, cmdline_flag: "LAPUTA_QEMU_TINYLAND_2D_PROOF"}
  for name in ["mesa", "mesa-venus", "mesa-aurora"] {
    assert name in value.forbidden_packages, name
  }
  for name in ["libEGL.so.1", "libGLESv1_CM.so.1", "libGLESv2.so.2", "libgbm.so.1", "libgallium-26.2.4.so", "libvulkan_lvp.so", "libvulkan_virtio.so", "lvp_icd.json", "virtio_icd.json"] {
    assert profile.soname_is_forbidden(value, name), name
  }
  let overlay = fp"{test.temp_dir(ctx, name: "tinyland-2d")?}/overlay"
  profile.copy_overlay(profiles_root() / value.name, overlay)
  assert (overlay / "usr/lib/laputa/tinyland-session.xsh").is_file()?
  assert (overlay / "usr/lib/laputa/tinyland-launch.xsh").is_file()?
  assert (overlay / "usr/lib/laputa/tinyland-proof-launch.xsh").executable()?
  assert (overlay / "usr/lib/laputa/tinyland-interactive.xsh").executable()?
}
