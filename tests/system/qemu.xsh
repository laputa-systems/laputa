##! Unit coverage for QEMU construction and QEMU proof marker handling.
use system.build
use system.profile
use system.proof
use system.qemu
use system.types
use vmlib.vm

type SupervisorFixture = {
  config: vm.QemuConfig,
  outputs: build.ProfileOutputs,
  qemu_pid: Path,
}

pure fixture_proof() -> types.ProofMarkers {
  {
    cmdline_flag: "LAPUTA_QEMU_FIXTURE_PROOF",
    ready_marker: "LAPUTA_FIXTURE_PROOF_READY",
    success_marker: "LAPUTA_FIXTURE_PROOF_OK",
    failure_marker: "LAPUTA_FIXTURE_PROOF_FAILED",
    input_mode: types.ProofPlain,
  }
}

pure fixture_profile() -> types.SystemProfile {
  {
    name: "qemu-fixture",
    package_roots: [
      "baselayout",
    ],
    kernel_package: "linux",
    kernel_path: p"boot/vmlinuz",
    qemu_smp: 2,
    qemu_memory: "1536M",
    qemu_width: 1280,
    qemu_height: 800,
    forbidden_packages: [],
    forbidden_sonames: [],
    proof: fixture_proof(),
    qemu_gpu: types.Virtio2d,
    qemu_audio: types.NoAudio,
    development: true,
  }
}

# A shell stand-in for QEMU. It answers the `-run-with help` probe that vm.start makes before it launches anything.
pure sh_qemu(body: Str) -> Str {
  f"#!/bin/sh\ncase \"$*\" in *'-run-with help') printf '  exit-with-parent=<bool (on/off)>\\n'; exit 0;; esac\n{body}"
}

proc fixture_qemu(os: Str, arch: Str) -> Result[vm.QemuConfig] {
  let target = vm.qemu_target(os, arch)?
  {qemu: fp"{target.qemu_name}", target}
}

proc command_pair(config: vm.QemuConfig) [error] -> Result[List[List[Str]]] {
  let outputs = build.outputs(p"target/laputa/qemu-fixture")
  [
    qemu.qemu_command_argv(config, fixture_profile(), outputs, types.Test),
    qemu.qemu_command_argv(config, fixture_profile(), outputs, types.Interactive),
  ]
}

test test_qcow2_overlay_root_and_extra_disk_are_attached_in_order [error] {
  let config = fixture_qemu("Linux", "x86_64")?
  let outputs = build.outputs(p"target/laputa/qemu-fixture")
  let firmware = vm.Firmware(code: p"/firmware/code.fd", vars: p"/tmp/boot/vars.fd")
  let argv = qemu.qemu_command_argv(
    config,
    fixture_profile(),
    outputs,
    types.Test,
    qemu.Firmware(firmware),
    qemu.Qcow2Overlay,
    qemu.ExtraDisk("secondary", p"/tmp/boot/secondary-overlay.qcow2"),
  )
  assert "if=none,id=root,format=qcow2,file=target/laputa/qemu-fixture/current/disk.img" in argv
  assert !("if=none,id=root,format=raw,file=target/laputa/qemu-fixture/current/disk.img,snapshot=on" in argv)
  assert "if=none,id=secondary,format=qcow2,file=/tmp/boot/secondary-overlay.qcow2" in argv
  let root = position(argv, "virtio-blk-pci,drive=root,bootindex=0")
  let secondary = position(argv, "virtio-blk-pci,drive=secondary")
  assert root > 0 and secondary > root
  assert "if=pflash,format=raw,unit=1,snapshot=on,file=/tmp/boot/vars.fd" in argv
}

test arm64_extra_disk_follows_the_root_in_guest_order [error] {
  let outputs = build.outputs(p"target/laputa/qemu-fixture")
  let maintained = {...fixture_profile(), development: false}
  for os in ["Linux", "Darwin"] {
    let config = fixture_qemu(os, "aarch64")?
    let argv = qemu.qemu_command_argv(config, maintained, outputs, types.Test, extra_disk: .ExtraDisk("bundle", p"/work/bundle.qcow2"))
    let order = [position(argv, f"virtio-blk-device,drive={name}") for name in ["state", "bundle", "root"]]
    assert order[0] > 0 and order[0] < order[1] and order[1] < order[2]
  }
}

test test_guest_boot_marker_names_the_mounted_root_and_checks_identity [error] {
  let marker = json.encode({format: "laputa-guest-boot-1", profile: "qemu-fixture", generation_sha256: "receipt", root_arg: "root=PARTUUID=11111111-2222-3333-4444-555555555555", root_device: "vda3"})?
  let console = f"LAPUTA_BOOT_MARKER {marker}\nLAPUTA_BOOT_PROBE_READY\n"
  let parsed = qemu.guest_boot_marker_report(console, "qemu-fixture", "receipt")?
  assert parsed.root_device == "vda3" and parsed.root_arg == "root=PARTUUID=11111111-2222-3333-4444-555555555555"
  let mixed = f"{fixture_marker("")?}\n{console}"
  assert qemu.guest_boot_marker_report(mixed, "qemu-fixture", "receipt")?.root_device == "vda3"
  match qemu.guest_boot_marker_report(console, "other-profile", "receipt") {
    Ok(_) => fail "accepted a marker for another profile"
    Err(_) => {}
  }
  match qemu.guest_boot_marker_report(console, "qemu-fixture", "other-receipt") {
    Ok(_) => fail "accepted a marker for another receipt"
    Err(_) => {}
  }
  match qemu.guest_boot_marker_report("LAPUTA_BOOT_MARKER {}\n", "qemu-fixture", "receipt") {
    Ok(_) => fail "accepted a marker without the probe format"
    Err(_) => {}
  }
}

test test_maintained_disk_order_matches_guest_enumeration [error] {
  let outputs = build.outputs(p"target/laputa/qemu-fixture")
  let maintained = {...fixture_profile(), development: false}
  for host in [["Linux", "x86_64"], ["Linux", "aarch64"], ["Darwin", "aarch64"]] {
    let config = fixture_qemu(host[0], host[1])?
    let argv = qemu.qemu_command_argv(config, maintained, outputs, types.Test)
    let root = position(argv, f"{config.target.block_device},drive=root")
    let state = position(argv, f"{config.target.block_device},drive=state")
    assert root >= 0 and state >= 0
    if host[1] == "aarch64" { assert state < root } else { assert root < state }
    let installed = qemu.qemu_command_argv(config, maintained, outputs, types.Test, state: qemu.InstalledState)
    assert position(installed, f"{config.target.block_device},drive=root") >= 0
    assert position(installed, f"{config.target.block_device},drive=state") < 0
  }
}

test test_qemu_qualification_boots_the_disposable_ext2_payload [error] {
  let config = fixture_qemu("Linux", "x86_64")?
  let input = qemu.QemuAsterinasReference(
    kernel: p"/tmp/kernel",
    initramfs: p"/tmp/initramfs",
    disk: p"/tmp/root",
    memory_mib: 4096,
    data_disk: qemu.NoDataDisk,
    network: qemu.NoNetwork,
    control: qemu.NoControl,
  )
  let argv = qemu.qemu_asterinas_reference_argv(config, input)?
  assert "q35,accel=kvm" in argv
  assert "4096" in argv
  assert "/tmp/kernel" in argv
  assert "/tmp/initramfs" in argv
  assert !("if=none,id=data,format=raw,file=/tmp/data" in argv)
  assert "if=none,id=root,format=raw,file=/tmp/root" in argv
  assert "virtio-blk-pci,drive=root" in argv
  assert !("-netdev" in argv)
  assert !("-qmp" in argv)
  let controlled = qemu.qemu_asterinas_reference_argv(config, {...input, control: .QmpSocket(p"/run/vmm.sock")})?
  assert "unix:/run/vmm.sock,server=on,wait=off" in controlled
  let networked = qemu.qemu_asterinas_reference_argv(config, {...input, network: .Tap("tap0")})?
  assert "tap,id=net0,ifname=tap0,script=no,downscript=no" in networked
  assert "virtio-net-pci,netdev=net0,mac=AA:FC:00:00:00:01" in networked
  match qemu.qemu_asterinas_reference_argv(config, {...input, network: .Tap("tap0,script=x")}) {
    Ok(_) => fail "accepted a TAP name that injects QEMU options"
    Err(_) => {}
  }
  let unsupported = fixture_qemu("Linux", "aarch64")?
  match qemu.qemu_asterinas_reference_argv(unsupported, input) {
    Ok(_) => fail "accepted an unsupported qualification target"
    Err(_) => {}
  }
}

pure position(items: List[Str], wanted: Str) -> Int {
  for index in range(items.len()) {
    return index when items[index] == wanted
  }
  -1
}

test test_qemu_qualification_attaches_a_second_disk_after_the_root_disk [error] {
  let config = fixture_qemu("Linux", "x86_64")?
  let input = qemu.QemuAsterinasReference(
    kernel: p"/tmp/kernel",
    initramfs: p"/tmp/initramfs",
    disk: p"/tmp/root",
    memory_mib: 1024,
    data_disk: .DataDisk(p"/tmp/data"),
    network: .Tap("tap0"),
    control: qemu.NoControl,
  )
  let argv = qemu.qemu_asterinas_reference_argv(config, input)?
  let root = position(argv, "if=none,id=root,format=raw,file=/tmp/root")
  let data = position(argv, "if=none,id=data,format=raw,file=/tmp/data")
  assert root < data
  assert argv[data + 1] == "-device"
  assert argv[data + 2] == "virtio-blk-pci,drive=data"
  assert data < position(argv, "tap,id=net0,ifname=tap0,script=no,downscript=no")
}

test test_qemu_qualification_rejects_a_guest_without_completion [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "qemu-qualification")?
  let fake = fp"{root}/qemu"
  fake.write(sh_qemu("printf 'incomplete guest output\\n'\n"), mode: 0o755)
  let config = vm.QemuConfig(fake, vm.qemu_target("Linux", "x86_64")?)
  let input = qemu.QemuAsterinasReference(kernel: fp"{root}/kernel", initramfs: fp"{root}/init", disk: fp"{root}/disk", memory_mib: 1024, data_disk: qemu.NoDataDisk, network: qemu.NoNetwork, control: qemu.NoControl)
  match qemu.qemu_run_asterinas_reference(config, input, fp"{root}/console", fp"{root}/qemu-log", 5, 2) {
    Ok(_) => fail "accepted a guest without its completion marker"
    Err(_) => {}
  }
}

test test_qemu_qualification_stops_a_guest_after_failure [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "qemu-qualification-failure")?
  let fake = fp"{root}/qemu"
  let pid_file = fp"{root}/pid"
  fake.write(sh_qemu(f"printf '%s' $$ > '{pid_file}'\nprintf 'LAPUTA_ASTERINAS_TEST_FAILED\\n'\nexec sleep 30\n"), mode: 0o755)
  let config = vm.QemuConfig(fake, vm.qemu_target("Linux", "x86_64")?)
  let input = qemu.QemuAsterinasReference(kernel: fp"{root}/kernel", initramfs: fp"{root}/init", disk: fp"{root}/disk", memory_mib: 1024, data_disk: qemu.NoDataDisk, network: qemu.NoNetwork, control: qemu.NoControl)
  match qemu.qemu_run_asterinas_reference(config, input, fp"{root}/console", fp"{root}/qemu-log", 5, 2) {
    Ok(_) => fail "accepted a failed guest"
    Err(_) => {}
  }
  let pid = pid_file.read_text()?.parse_int()?
  for entry in process.list()? {
    assert entry.pid != pid, f"qualification guest {pid} remained after failure"
  }
}

proc fake_qualification_qemu(root: Path, script: Str) [fs, process, error] -> Result[vm.QemuConfig] {
  let fake = fp"{root}/qemu"
  fake.write(script, mode: 0o755)
  vm.QemuConfig(fake, vm.qemu_target("Linux", "x86_64")?)
}

pure qualification_input(root: Path) -> qemu.QemuAsterinasReference {
  qemu.QemuAsterinasReference(kernel: fp"{root}/kernel", initramfs: fp"{root}/init", disk: fp"{root}/disk", memory_mib: 1024, data_disk: qemu.NoDataDisk, network: qemu.NoNetwork, control: qemu.NoControl)
}

test test_qemu_qualification_accepts_a_guest_that_powers_off_after_completion [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "qemu-qualification-poweroff")?
  let config = fake_qualification_qemu(root, sh_qemu("printf 'LAPUTA_ASTERINAS_TEST_OK\\n'\nexit 0\n"))?
  qemu.qemu_run_asterinas_reference(config, qualification_input(root), fp"{root}/console", fp"{root}/qemu-log", 5, 2)
}

test test_qemu_qualification_rejects_a_guest_that_stays_up_after_completion [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "qemu-qualification-stalled")?
  let pid_file = fp"{root}/pid"
  let config = fake_qualification_qemu(root, sh_qemu(f"printf '%s' $$ > '{pid_file}'\nprintf 'LAPUTA_ASTERINAS_TEST_OK\\n'\nexec sleep 30\n"))?
  match qemu.qemu_run_asterinas_reference(config, qualification_input(root), fp"{root}/console", fp"{root}/qemu-log", 5, 1) {
    Ok(_) => fail "accepted a guest that never powered off"
    Err(problem) => assert "did not power off" in problem.message
  }
  let pid = pid_file.read_text()?.parse_int()?
  for entry in process.list()? {
    assert entry.pid != pid, f"qualification guest {pid} remained after the poweroff deadline"
  }
}

test test_qemu_qualification_rejects_a_guest_that_exits_with_failure_after_completion [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "qemu-qualification-status")?
  let config = fake_qualification_qemu(root, sh_qemu("printf 'LAPUTA_ASTERINAS_TEST_OK\\n'\nexit 3\n"))?
  match qemu.qemu_run_asterinas_reference(config, qualification_input(root), fp"{root}/console", fp"{root}/qemu-log", 5, 2) {
    Ok(_) => fail "accepted a guest whose QEMU exited with a failure status"
    Err(_) => {}
  }
}

test test_qemu_qualification_keeps_native_and_laputa_completion_separate [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "qemu-native-proof")?
  let native = fake_qualification_qemu(root, sh_qemu("printf 'XSH_NATIVE_RESULT pass\\n'\nexit 0\n"))?
  qemu.qemu_run_asterinas_reference(native, qualification_input(root), fp"{root}/console", fp"{root}/qemu-log", 5, 2, proof: qemu.NativeXsh)
  match qemu.qemu_run_asterinas_reference(native, qualification_input(root), fp"{root}/console", fp"{root}/qemu-log", 5, 2) {
    Ok(_) => fail "accepted native test completion as the maintained Laputa proof"
    Err(problem) => assert "before its completion marker" in problem.message
  }
  let laputa = fake_qualification_qemu(root, sh_qemu("printf 'LAPUTA_ASTERINAS_TEST_OK\\n'\nexit 0\n"))?
  match qemu.qemu_run_asterinas_reference(laputa, qualification_input(root), fp"{root}/console", fp"{root}/qemu-log", 5, 2, proof: qemu.NativeXsh) {
    Ok(_) => fail "accepted maintained Laputa completion as native test completion"
    Err(problem) => assert "before its completion marker" in problem.message
  }
}

test test_qemu_native_qualification_rejects_failure_before_a_success_marker [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "qemu-native-failure")?
  let config = fake_qualification_qemu(root, sh_qemu("printf 'XSH_NATIVE_RESULT fail status=1\\nXSH_NATIVE_RESULT pass\\n'\nexit 0\n"))?
  match qemu.qemu_run_asterinas_reference(config, qualification_input(root), fp"{root}/console", fp"{root}/qemu-log", 5, 2, proof: qemu.NativeXsh) {
    Ok(_) => fail "accepted native qualification failure"
    Err(problem) => assert "reported failure" in problem.message
  }
}

proc assert_profile_devices(argv: List[Str]) {
  assert "virtio-net-pci,netdev=net0" in argv, "network"
  assert "virtio-gpu-pci,xres=1280,yres=800" in argv, "gpu"
  assert "virtio-keyboard-pci" in argv, "keyboard"
  assert "virtio-tablet-pci" in argv, "tablet"
  assert "virtio-mouse-pci" in argv, "mouse"
  assert "-qmp" in argv, "qmp"
  assert "-no-reboot" in argv, "no reboot"
  assert argv |> any "root=PARTUUID=33333333-3333-3333-3333-333333333333" in ., "root partuuid"
}

test serial_reboot_needs_one_ordered_pair_and_no_desktop_input [fs, error] {
  let serial = profile.load_system_profile("qemu-serial", p"profiles")?
  let config = fixture_qemu("Darwin", "aarch64")?
  let outputs = build.outputs(p"target/laputa/qemu-serial")
  assert serial.proof.input_mode == .ProofReboot
  assert !("-no-reboot" in qemu.qemu_command_argv(config, serial, outputs, types.Test))
  assert "-no-reboot" in qemu.qemu_command_argv(config, serial, outputs, types.Interactive)
  let ready = serial.proof.ready_marker
  let ok = serial.proof.success_marker
  proof.verify_console(serial.proof, f"{ready}\n{ok}")
  for bad in [ok, ready, f"{ok}\n{ready}", f"{ready}\n{ready}\n{ok}", f"{ready}\n{ok}\n{ok}", f"{ready}\nKernel panic\n{ok}"] {
    if let Ok(_) = proof.verify_console(serial.proof, bad) { fail f"accepted {bad}" }
  }
}

test test_qemu_command_on_macos_is_aarch64_under_hvf [error] {
  let config = fixture_qemu("Darwin", "aarch64")?
  let pair = command_pair(config)?

  for argv in pair {
    assert argv[0] == "qemu-system-aarch64"
    assert "virt,accel=hvf,highmem=on" in argv, "machine"
    assert "virtio-blk-device,drive=root" in argv, "root device"
    assert argv |> any "console=ttyAMA0" in ., "pl011 console"
    assert ! (argv |> any "x86_64" in .), "no other architecture"
    assert_profile_devices(argv)
  }

  assert "LAPUTA_QEMU_FIXTURE_PROOF=1" in qemu.kernel_cmdline(config.target, types.Test, fixture_proof()), "test proof flag"
  assert ! ("LAPUTA_QEMU_FIXTURE_PROOF=1" in qemu.kernel_cmdline(config.target, types.Interactive, fixture_proof())), "interactive omits proof flag"
  assert "none" in pair[0], "headless test"
  assert "cocoa,zoom-to-fit=on,show-cursor=on" in pair[1], "cocoa interactive"
}

test test_terminal_on_hvf_uses_one_readable_scanout_and_no_host_gl [fs, error] {
  let config = fixture_qemu("Darwin", "aarch64")?
  let terminal = profile.load_system_profile("qemu-tinyland-terminal", p"profiles")?
  let outputs = build.outputs(p"target/laputa/qemu-tinyland-terminal")
  let argv = qemu.qemu_command_argv(config, terminal, outputs, types.Test)
  assert [word for word in argv if word.starts_with("virtio-gpu")] == ["virtio-gpu-pci,xres=1280,yres=800"]
  assert display_of(argv) == "none"
  assert "virtio-keyboard-pci" in argv
  assert argv |> any "LAPUTA_QEMU_TINYLAND_TERMINAL_PROOF=1" in .
  assert ! proof.succeeded(terminal.proof, "LAPUTA_TINYLAND_GHOSTTY_PROOF_OK")
}

test test_qemu_command_on_linux_x86_64_is_q35_under_kvm [error] {
  let config = fixture_qemu("Linux", "x86_64")?
  let pair = command_pair(config)?

  for argv in pair {
    assert argv[0] == "qemu-system-x86_64"
    assert "q35,accel=kvm" in argv, "machine"
    assert argv |> any . == "-vga", "virtio-gpu is the only display"
    assert "host" in argv, "cpu"
    assert "virtio-blk-pci,drive=root" in argv, "root device"
    assert argv |> any "console=ttyS0" in ., "16550 console"
    assert ! (argv |> any "ttyAMA0" in .), "no PL011 console"
    assert_profile_devices(argv)
  }

  assert "none" in pair[0], "headless test"
  assert ! ("cocoa,zoom-to-fit=on,show-cursor=on" in pair[1]), "no cocoa on Linux"
}

pure display_of(argv: List[Str]) -> Str {
  for index in range(argv.len() - 1) {
    return argv[index + 1] when argv[index] == "-display"
  }
  ""
}

test test_browser_profile_attaches_virtio_sound_and_its_wav_output [error] {
  let config = fixture_qemu("Linux", "x86_64")?
  let browser = {...fixture_profile(), qemu_audio: types.VirtioSnd}
  let outputs = build.outputs(p"target/laputa/qemu-fixture")
  let argv = qemu.qemu_command_argv(config, browser, outputs, types.Test)
  assert "-audiodev" in argv, "audiodev"
  assert "wav,id=snd0,timer-period=2000,path=target/laputa/qemu-fixture/audio.wav" in argv, "wav backend"
  assert "virtio-sound-pci,streams=1,audiodev=snd0" in argv, "virtio sound device"
  assert qemu.audio_wav_path(outputs) == p"target/laputa/qemu-fixture/audio.wav"
  assert ! ("virtio-sound-pci,streams=1,audiodev=snd0" in qemu.qemu_command_argv(config, fixture_profile(), outputs, types.Test)), "no audio for a silent profile"
}

test test_audio_wav_check_requires_nonzero_samples [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "qemu-audio-wav")?
  let outputs = build.outputs(root)
  let wav = qemu.audio_wav_path(outputs)
  var ints = [82, 73, 70, 70, 100, 0, 0, 0, 87, 65, 86, 69, 102, 109, 116, 32, 16, 0, 0, 0, 1, 0, 2, 0, 68, 172, 0, 0, 16, 177, 2, 0, 4, 0, 16, 0, 100, 97, 116, 97, 64, 0, 0, 0]
  for _ in range(500) {
    ints += [232, 3, 24, 252]
  }
  let samples = bytes.from_ints(ints)?
  wav.write(samples)
  let checked = qemu.verify_audio_wav(outputs)?
  assert checked.bytes == samples.len() and checked.nonzero == 1000 and checked.peak == 1000
  wav.write(bytes.from_ints(ints[0..44])?)
  match qemu.verify_audio_wav(outputs) {
    Ok(_) => test.fail("accepted a WAV file with no PCM samples"),
    Err(_) => {}
  }
}

test test_virgl_profile_selects_the_gl_device_and_a_gl_display [error] {
  let outputs = build.outputs(p"target/laputa/qemu-fixture")
  let virgl = {...fixture_profile(), qemu_gpu: types.Virgl}

  for host in [["Linux", "x86_64"], ["Linux", "aarch64"], ["Darwin", "aarch64"]] {
    let config = fixture_qemu(host[0], host[1])?
    let test_argv = qemu.qemu_command_argv(config, virgl, outputs, types.Test)
    let interactive_argv = qemu.qemu_command_argv(config, virgl, outputs, types.Interactive)

    for argv in [test_argv, interactive_argv] {
      var scanout = -1
      var render = -1
      for index in range(argv.len()) {
        if argv[index] == "virtio-gpu-pci,xres=1280,yres=800" { scanout = index }
        if argv[index] == "virtio-gpu-gl-pci,xres=1280,yres=800" { render = index }
      }
      assert scanout >= 0, "2D scanout gpu"
      assert render > scanout, "scanout gpu is card0 and precedes the virgl gpu"
    }

    assert display_of(test_argv) == "egl-headless", "headless GL test display"
    assert display_of(interactive_argv) != "", "interactive GL display"
    assert display_of(interactive_argv) != "egl-headless", "interactive display is visible"
  }
}

test test_qemu_target_runs_on_linux_aarch64_under_kvm_and_rejects_other_hosts [error] {
  let target = vm.qemu_target("Linux", "aarch64")?
  assert target.machine == "virt,accel=kvm"
  assert target.block_device == "virtio-blk-device"

  for host in [["Darwin", "x86_64"], ["FreeBSD", "x86_64"]] {
    match vm.qemu_target(host[0], host[1]) {
      Ok(_) => test.fail(f"{host[0]} {host[1]} unexpectedly has a QEMU target")
      Err(_) => {}
    }
  }
}

test test_console_markers_fail_before_success [error] {
  let markers = fixture_proof()

  for marker in proof.failure_markers {
    assert proof.failure_marker(markers, f"before {marker} after") == marker
  }

  assert proof.failure_marker(markers, "LAPUTA_FIXTURE_PROOF_FAILED input") == "LAPUTA_FIXTURE_PROOF_FAILED"
  assert ! proof.succeeded(markers, "booting")
  assert proof.succeeded(markers, markers.success_marker)
  match proof.verify_console(markers, "LAPUTA_FIXTURE_PROOF_FAILED input") {
    Ok(_) => assert false
    Err(_) => {}
  }

  match proof.verify_console(markers, f"""{markers.success_marker}
QEMU_FATAL after success""") {
    Ok(_) => assert false
    Err(_) => {}
  }
}

proc fixture_marker(failed: Str) -> Result[Str, Error] {
  let marker = {format: "laputa-boot-marker-1", generation_id: "a", boot_serial: 3, failed_generation: failed, root_digest: "digest", profile: "qemu-maintained", services: [{name: "logger", state: "running"}, {name: "dhcp-eth0", state: "running"}]}
  Ok(f"LAPUTA_BOOT_MARKER {json.encode(marker)?}")
}

test test_boot_marker_names_the_selected_boot_and_its_history [error] {
  let good = fixture_marker("b")?
  let parsed = proof.boot_marker_report(f"booting\n{good}\nready\n", "a", 3, "b")?
  assert parsed.get("generation_id")?.require(Str)? == "a"
  assert parsed.get("failed_generation")?.require(Str)? == "b"
  assert (parsed.get("services")?.require(List[Record])?).len() == 2
  match proof.boot_marker_report("booting without a marker\n", "a", 3, "") {
    Ok(_) => assert false
    Err(_) => {}
  }
  match proof.boot_marker_report(fixture_marker("")?, "a", 3, "b") {
    Ok(_) => assert false
    Err(_) => {}
  }
  match proof.boot_marker_report(good, "a", 4, "b") {
    Ok(_) => assert false
    Err(_) => {}
  }
  match proof.boot_marker_report("LAPUTA_BOOT_MARKER {\"format\":\"laputa-boot-marker-1\",\"generation_id\":\"a\",\"boot_serial\":3,\"failed_generation\":\"\",\"root_digest\":\"digest\",\"profile\":\"qemu-maintained\",\"services\":[],\"extra\":\"ssh-ed25519 AAAAC3\"}", "a", 3, "") {
    Ok(_) => assert false
    Err(_) => {}
  }
}

test test_qmp_retry_type_rejects_input_dispatch [fs, process, error] { |ctx|
  let module_source = p"system/qemu.xsh".read_text()?
  let invalid_dispatch = module_source + """
proc qmp_retry_input(socket: Path) -> Result[Unit] {
  qemu_qmp_retry(QmpInput, socket, 1)
}
"""
  let result = test.run_script(ctx, invalid_dispatch)?
  assert result.status != 0, "QMP input unexpectedly type-checked as retryable"
  assert "QmpRetryOperation" in result.stderr, result.stderr
}

proc supervisor_fixture(ctx: TestContext, name = "qemu-supervisor") -> Result[SupervisorFixture] {
  let root = test.temp_dir(ctx, name:)?
  let outputs = build.outputs(root)
  let bundle = fp"{outputs.builds}/fixture"
  bundle.mkdir()
  outputs.current.symlink(to: p"builds/fixture")
  outputs.kernel.write("kernel")
  outputs.disk.write("disk")
  let fake_qemu = fp"{root}/fake-qemu"
  let peer = p"tests/system/fixtures/qmp-supervisor-peer.xsh".read_text()?
  fake_qemu.write(f"#!{ctx.xsh_bin}\n{peer}", mode: 0o755)
  {
    config: {qemu: fake_qemu, target: vm.qemu_target("Linux", "x86_64")?},
    outputs,
    qemu_pid: fp"{root}/qemu-pid",
  }
}

test test_screenshot_evidence_must_be_nonempty [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "qemu-screenshot")?
  let screenshot = fp"{root}/screenshot.ppm"
  screenshot.write("")
  assert ! vm.screenshot_is_valid(screenshot)?
  screenshot.write(
    """P6
1 1
255
X""",
  )
  assert vm.screenshot_is_valid(screenshot)?
}

test test_qemu_supervisor_retries_safe_qmp_operations_and_injects_once [fs, process, net, time, error] { |ctx|
  let fixture = supervisor_fixture(ctx)?
  fp"{fixture.outputs.root}/reject-ready".write("")
  fp"{fixture.outputs.root}/reject-screenshot".write("")
  qemu.run_test(fixture.config, fixture_profile(), fixture.outputs)
  assert fp"{fixture.outputs.root}/connections".read_lines()?.len() == 5
  let events = fp"{fixture.outputs.root}/native-events".read_lines()?
  assert events.len() == 18
  assert "l" in events[0] and "ret" in events[12]
  assert fp"{fixture.outputs.root}/screenshot-requests".read_lines()? == [fixture.outputs.screenshot.display(), fixture.outputs.screenshot.display()]
  assert vm.screenshot_is_valid(fixture.outputs.screenshot)?
}

test test_qemu_supervisor_names_its_unactivated_boot_exactly_once [fs, process, net, time, error] { |ctx|
  let fixture = supervisor_fixture(ctx)?
  qemu.run_test(fixture.config, fixture_profile(), fixture.outputs)
  let words = fp"{fixture.outputs.root}/kernel-cmdline".read_text()?.split(" ")
  assert (words |> where .starts_with("LAPUTA_GENERATION_ID=") |> collect) == ["LAPUTA_GENERATION_ID=current"]
  assert (words |> where .starts_with("LAPUTA_BOOT_SERIAL=") |> collect) == ["LAPUTA_BOOT_SERIAL=1"]
}

test test_kiosk_cannot_reuse_a_stale_capture_after_an_interrupted_request [fs, process, net, time, error] { |ctx|
  let fixture = supervisor_fixture(ctx)?
  let kiosk = {...fixture_profile(), name: "qemu-tinyland-ghostty"}
  fp"{fixture.outputs.root}/interrupted-capture".write("")
  qemu.capture_path(fixture.outputs, "ghostty-text").write("stale")
  match qemu.run_test(fixture.config, kiosk, fixture.outputs) {
    Ok(_) => test.fail("accepted a kiosk proof without a verified Ghostty screenshot")
    Err(problem) => assert "missing verified screenshot ghostty-text" in problem.message, problem.message
  }
  # One tablet move precedes the fixture's 18 keyboard events.
  assert (fixture.outputs.root / "native-events").read_lines()?.len() == 19
}

test test_2d_terminal_requires_its_verified_capture [fs, process, net, time, error] { |ctx|
  let fixture = supervisor_fixture(ctx)?
  let value = {...fixture_profile(), name: "qemu-tinyland-2d"}
  (fixture.outputs.root / "interrupted-capture").write("")
  qemu.capture_path(fixture.outputs, "ghostty-text").write("stale")
  match qemu.run_test(fixture.config, value, fixture.outputs) {
    Ok(_) => test.fail("accepted a 2d proof without a verified terminal screenshot")
    Err(problem) => assert "missing verified screenshot ghostty-text" in problem.message, problem.message
  }
  assert qemu.capture_path(fixture.outputs, "terminal-ready").exists()?
}

test test_play_waits_only_for_the_terminal_to_be_replaced [fs, process, net, time, error] { |ctx|
  let fixture = supervisor_fixture(ctx)?
  let root = fixture.outputs.root
  let black = b"\x00\x00\x00"
  let bar = bytes.concat([@[b"\xff\x00\xff" for _ in range(400)], black])
  let line = bytes.concat([if (x >= 10 and x < 14) or (x >= 20 and x < 30) { b"\xff\x00\x00" } else { black } for x in range(401)])
  let blank = bytes.concat([black for _ in range(401)])
  (root / "terminal.ppm").write(bytes.concat([b"P6\n401 60\n255\n", @[bar for _ in range(10)], @[line for _ in range(40)], @[blank for _ in range(10)]]))
  match qemu.run_test(fixture.config, fixture_profile(), fixture.outputs) {
    Ok(_) => test.fail("accepted the invalid frame after Ghostty")
    Err(problem) => assert "Play shows" in problem.message, problem.message
  }
  let previous = qemu.capture_path(fixture.outputs, "ghostty-text").display()
  let play = qemu.capture_path(fixture.outputs, "play-text").display()
  assert (root / "screenshot-requests").read_lines()? == [previous, play, play]
}

test test_qemu_supervisor_does_not_replay_input_and_reaps_qemu_after_disconnect [fs, process, net, time, error] { |ctx|
  let fixture = supervisor_fixture(ctx)?
  fp"{fixture.outputs.root}/disconnect-input".write("")
  match qemu.run_test(fixture.config, fixture_profile(), fixture.outputs) {
    Ok(_) => test.fail("supervisor accepted an indeterminate input outcome"),
    Err(problem) => assert "OutcomeIndeterminate" in problem.message, problem.message,
  }
  assert fp"{fixture.outputs.root}/native-events".read_lines()?.len() == 1
  let pid = fixture.qemu_pid.read_text()?.trim() as Int
  for entry in process.list()? {
    assert entry.pid != pid, f"QEMU process {pid} remained after input failure"
  }
}

test test_qemu_supervisor_takes_a_capture_the_guest_asks_for_before_it_is_ready [fs, process, net, time, error] { |ctx|
  let fixture = supervisor_fixture(ctx)?
  fp"{fixture.outputs.root}/ready-after-capture".write("")
  match qemu.run_test(fixture.config, fixture_profile(), fixture.outputs) {
    Ok(_) => test.fail("supervisor accepted a frame without the page it was asked to show")
    Err(problem) => assert "fixture-green" in problem.message, problem.message
  }
  let taken = qemu.capture_path(fixture.outputs, "browser-page")
  assert fp"{fixture.outputs.root}/screenshot-requests".read_lines()? == [taken.display()]
}

test test_qemu_supervisor_rejects_capture_after_foot_reader_exits [fs, process, net, time, error] { |ctx|
  let fixture = supervisor_fixture(ctx)?
  fp"{fixture.outputs.root}/reader-exits".write("")
  match qemu.run_test(fixture.config, fixture_profile(), fixture.outputs) {
    Ok(_) => test.fail("supervisor accepted a screenshot without the live foot marker")
    Err(problem) => assert "visual marker" in problem.message, problem.message
  }
  assert vm.screenshot_is_valid(fixture.outputs.screenshot)?
}

test test_qemu_supervisor_rescans_final_qemu_log_after_screenshot [fs, process, net, time, error] { |ctx|
  let fixture = supervisor_fixture(ctx)?
  fp"{fixture.outputs.root}/final-failure".write("")
  match qemu.run_test(fixture.config, fixture_profile(), fixture.outputs) {
    Ok(_) => test.fail("supervisor accepted QEMU fatal marker written with screenshot")
    Err(_) => {}
  }
  assert vm.screenshot_is_valid(fixture.outputs.screenshot)?
}

test test_generation_overlay_binds_guest_proof_after_run_mount [fs, error] {
  let hook_metadata = p"profiles/qemu-tinyland-ghostty/usr/lib/init/rc.d/laputa-qemu-tinyland-ghostty.boot".metadata()?
  let hook = p"profiles/qemu-tinyland-ghostty/usr/lib/init/rc.d/laputa-qemu-tinyland-ghostty.boot".read_text()?
  let builder = p"system/container_build.xsh".read_text()?
  let guest = p"guest/qemu-tinyland-ghostty-proof.xsh".read_text()?
  let session = p"profiles/qemu-tinyland-ghostty/usr/lib/laputa/tinyland-session.xsh".read_text()?
  assert hook_metadata.mode.bit_and(0o111) == 0o111, f"boot hook mode {hook_metadata.mode % 4096}"
  assert "tinyland-runtime-setup.xsh" in hook
  assert guest.starts_with("""#!/bin/xsh
""")
  assert "container_prepare_overlay" in builder
  assert "fs.install(guest_proof" in builder
  assert ! ("process.which(" in guest)
  assert "/usr/bin/su" in guest
  assert "process.kill(seat_pid" in guest
  assert "/sys/bus/pci/devices/{virtio_pci}/remove" in guest
  assert "loaded OpenGL 4.3" in guest
  assert "LAPUTA_TINYLAND_GHOSTTY_PROOF_OK" in guest
  assert "/usr/bin/tinyland" in session
  assert "/usr/bin/ghostty-custom" in session
  assert "/usr/lib/laputa/tinyland-ghostty-read.xsh" in session
}

test test_browser_profile_shares_the_tinyland_overlay_and_owns_its_proof [fs, error] {
  let profile_source = p"profiles/qemu-tinyland-browser.xsh".read_text()?
  let proof = p"guest/qemu-tinyland-browser-proof.xsh".read_text()?
  let handle = fs.tempdir()?
  let overlay = fp"{handle.host_path()?}/overlay"
  profile.copy_overlay(p"profiles/qemu-tinyland-browser", overlay)
  assert "use profiles.qemu-tinyland-ghostty as tinyland" in profile_source
  assert "@tinyland.profile.package_roots" in profile_source
  assert ! ("baselayout" in profile_source), "the browser profile copies the canonical roots"
  assert "LAPUTA_TINYLAND_BROWSER_PROOF_OK" in proof
  assert "LAPUTA_PROOF_SCREENSHOT browser-page" in proof
  assert "LAPUTA_BROWSER_AUDIO_ENDED" in p"profiles/qemu-tinyland-browser/usr/lib/laputa/tinyland-browser-client.xsh".read_text()?
  for shared in ["etc/inittab", "usr/lib/laputa/tinyland-session.xsh", "usr/lib/xinit/services/devices.xsh", "usr/lib/xinit/services/tinyland.xsh"] {
    let path_value = fp"profiles/qemu-tinyland-browser/{shared}"
    assert path_value.is_symlink()?, shared
    assert "qemu-tinyland-ghostty" in path_value.readlink()?.display(), shared
    assert ! fp"{overlay}/{shared}".is_symlink()?, shared
    assert fp"{overlay}/{shared}".read_bytes()? == fp"profiles/qemu-tinyland-ghostty/{shared}".read_bytes()?, shared
  }
}

test test_workstation_starts_and_audits_the_browser_like_the_browser_profile [fs, error] {
  let handle = fs.tempdir()?
  let overlay = fp"{handle.host_path()?}/overlay"
  profile.copy_overlay(p"profiles/qemu-workstation", overlay)
  for shared in ["usr/lib/laputa/browser.xsh", "usr/lib/laputa/browser-audit.xsh"] {
    assert ! fp"{overlay}/{shared}".is_symlink()?, shared
    assert fp"{overlay}/{shared}".read_bytes()? == fp"profiles/qemu-tinyland-browser/{shared}".read_bytes()?, shared
    assert fp"{overlay}/{shared}".executable()?, shared
  }
}

test test_ready_wait_ends_with_the_guest_in_every_way_a_boot_can_end [fs, process, time, error] { |ctx|
  let stays_up = "exec sleep 30\n"
  for case in [
    {name: "ready", body: f"printf 'LAPUTA_FIXTURE_PROOF_READY\\n'\n{stays_up}", message: ""},
    {name: "failed", body: f"printf 'Kernel panic - not syncing\\n'\n{stays_up}", message: "qemu-fixture guest reported Kernel panic"},
    {name: "exited", body: "exit 1\n", message: "QEMU exited before qemu-fixture was ready"},
    {name: "stalled", body: stays_up, message: "timed out waiting for qemu-fixture to be ready"},
  ] {
    let fixture = supervisor_fixture(ctx, f"qemu-ready-{case.name}")?
    fixture.config.qemu.write(sh_qemu(f"printf '%s' $$ > '{fixture.qemu_pid}'\n{case.body}"), mode: 0o755)
    match qemu.run_until_ready(fixture.config, fixture_profile(), fixture.outputs, 1) {
      Ok(milliseconds) => assert case.message == "" and milliseconds < 1000, f"{case.name}: {milliseconds} ms"
      Err(problem) => assert case.message != "" and case.message in problem.message, f"{case.name}: {problem.message}"
    }
    let pid = fixture.qemu_pid.read_text()?.trim() as Int
    for entry in process.list()? {
      assert entry.pid != pid, f"{case.name}: QEMU process {pid} remained"
    }
  }
}

test test_qemu_supervisor_reports_qemu_that_exits_at_startup [fs, process, net, time, error] { |ctx|
  let fixture = supervisor_fixture(ctx)?
  fp"{fixture.outputs.root}/startup-exit".write("")

  match qemu.run_test(fixture.config, fixture_profile(), fixture.outputs) {
    Ok(_) => test.fail("supervisor accepted a QEMU that exited at startup")
    Err(problem) => assert "QEMU exited before qemu-fixture proof" in problem.message, problem.message
  }
}

test test_qmp_socket_fits_a_unix_socket_path_from_any_checkout_depth [error] {
  let deep = fp"/{["very-long-directory-name" for _ in range(12)].join("/")}/target/laputa/qemu-fixture"
  let socket = build.outputs(deep).qmp_socket.display()
  assert socket.byte_len() < 108, socket
  assert build.outputs(deep).qmp_socket != build.outputs(p"/other/target/laputa/qemu-fixture").qmp_socket
}

test test_self_hosting_inputs_are_readonly_at_the_block_device [error] {
  let config = fixture_qemu("Linux", "x86_64")?
  let argv = qemu.qemu_self_hosting_disks_argv(config.target, p"/inputs", p"/output")
  assert "if=none,id=inputs,format=raw,file=/inputs,readonly=on" in argv
  assert "if=none,id=output,format=raw,file=/output" in argv
}

test test_firmware_boot_passes_no_kernel_and_carries_kernel_words_in_smbios [error] {
  let config = fixture_qemu("Linux", "x86_64")?
  let outputs = build.outputs(p"target/laputa/qemu-fixture")
  let firmware = {code: p"/usr/share/qemu/edk2-x86_64-code.fd", vars: p"/usr/share/qemu/edk2-i386-vars.fd"}
  let argv = qemu.qemu_command_argv(config, fixture_profile(), outputs, types.Test, qemu.Firmware(firmware))
  assert ! ("-kernel" in argv) and ! ("-append" in argv), "no kernel injection"
  assert "if=pflash,format=raw,unit=0,readonly=on,file=/usr/share/qemu/edk2-x86_64-code.fd" in argv, "code flash"
  assert "if=pflash,format=raw,unit=1,snapshot=on,file=/usr/share/qemu/edk2-i386-vars.fd" in argv, "disposable variable store"
  assert "type=11,value=laputa.cmdline-extra=LAPUTA_QEMU_FIXTURE_PROOF=1" in argv, "proof flag"
  assert "virtio-blk-pci,drive=root,bootindex=0" in argv, "root disk boots first"

  let machine = qemu.qemu_command_argv(config, fixture_profile(), outputs, types.Test, qemu.Firmware(firmware), variables: qemu.KeepVariables)
  assert "if=pflash,format=raw,unit=1,file=/usr/share/qemu/edk2-i386-vars.fd" in machine, "kept variable store"

  let selected = qemu.append_kernel_words(argv, "LAPUTA_GENERATION_ID=current LAPUTA_BOOT_SERIAL=1")
  assert "type=11,value=laputa.cmdline-extra=LAPUTA_QEMU_FIXTURE_PROOF=1 LAPUTA_GENERATION_ID=current LAPUTA_BOOT_SERIAL=1" in selected

  let interactive = qemu.qemu_command_argv(config, fixture_profile(), outputs, types.Interactive, qemu.Firmware(firmware))
  assert "type=11,value=laputa.cmdline-extra=a,,b" in qemu.append_kernel_words(interactive, "a,b"), "commas escaped"
}

test arm64_proof_disk_is_last_in_guest_order [error] {
  let outputs = build.outputs(p"/work/fixture")
  let proof = qemu.ProofDisk(disk: p"/work/inputs.qcow2", program: ["proof.xsh"], init: "/init")
  for os in ["Linux", "Darwin"] {
    let config = fixture_qemu(os, "aarch64")?
    for development in [true, false] {
      let argv = qemu.qemu_command_argv(config, {...fixture_profile(), development}, outputs, types.Test)
      let attached = qemu.with_proof_disk(argv, config.target, proof)
      assert attached[0] == config.qemu.display()
      let index = position(attached, "virtio-blk-device,drive=proof")
      let first = if development { "root" } else { "state" }
      assert index > 0 and index < position(attached, f"virtio-blk-device,drive={first}")
      let words = attached[position(attached, "-append") + 1]
      let device = if development { "vdb" } else { "vdc" }
      assert f"mount -t ext4 -o ro /dev/{device} /run" in words
    }
  }
}

test test_a_proof_disk_is_the_last_disk_and_its_setup_the_last_kernel_words [error] {
  let config = fixture_qemu("Linux", "x86_64")?
  let outputs = build.outputs(p"/work/fixture")
  let firmware = {code: p"/usr/share/qemu/edk2-x86_64-code.fd", vars: p"/usr/share/qemu/edk2-i386-vars.fd"}
  let proof = qemu.ProofDisk(disk: p"/work/inputs.qcow2", program: ["proof.xsh", "installed"], init: "/agent")
  for kernel_boot in [qemu.DirectKernel, qemu.Firmware(firmware)] {
    let argv = qemu.append_kernel_words(
      qemu.qemu_command_argv(config, fixture_profile(), outputs, types.Test, kernel_boot, extra_disk: .ExtraDisk("bundle", p"/work/bundle.qcow2")),
      "LAPUTA_BOOT_SERIAL=1",
    )
    assert qemu.with_proof_disk(argv, config.target, null) == argv
    let attached = qemu.with_proof_disk(argv, config.target, proof)
    assert attached[attached.len() - 4..] == ["-drive", "if=none,id=proof,format=qcow2,readonly=on,file=/work/inputs.qcow2", "-device", "virtio-blk-pci,drive=proof"]
    let words = [word for word in attached if "LAPUTA_BOOT_SERIAL=1" in word]
    assert words.len() == 1
    # The boot stub drops every word of the firmware that is not LAPUTA_NAME=value, an init= too.
    let start = if kernel_boot == .DirectKernel {
      "init=/usr/bin/sh -- -c \"/usr/bin/xsh /usr/lib/xsh/core/mount -t ext4 -o ro /dev/vdc /run && /usr/bin/xsh /run/setup.xsh proof.xsh installed && exec /agent\""
    } else {
      "LAPUTA_PROOF_DISK=/dev/vdc LAPUTA_PROOF_PROGRAM=proof.xsh,,installed"
    }
    assert words[0].ends_with(f" LAPUTA_BOOT_SERIAL=1 {start}"), words[0]
  }
}

test test_installer_argv_keeps_x86_64_firmware_boot [error] {
  let config = fixture_qemu("Linux", "x86_64")?
  let firmware = {code: p"/usr/share/qemu/edk2-x86_64-code.fd", vars: p"/usr/share/qemu/edk2-i386-vars.fd"}
  let argv = qemu.qemu_installer_argv(
    config,
    qemu.Firmware(firmware),
    "",
    "init=/laputa-rejected-extra",
    "512M",
    p"/work/installer.vmlinuz",
    p"/work/installer.iso",
    p"/work/target.img",
    qemu.SerialFile(p"/work/qemu-installer.log"),
  )
  assert argv == [
    "qemu-system-x86_64",
    "-M", "pc", "-accel", "kvm",
    "-cpu", "max",
    "-m", "512M",
    "-object", "rng-random,filename=/dev/urandom,id=rng0",
    "-device", "virtio-rng-pci,rng=rng0",
    "-drive", "if=pflash,format=raw,unit=0,readonly=on,file=/usr/share/qemu/edk2-x86_64-code.fd",
    "-drive", "if=pflash,format=raw,unit=1,snapshot=on,file=/usr/share/qemu/edk2-i386-vars.fd",
    "-smbios", "type=11,value=laputa.cmdline-extra=init=/laputa-rejected-extra",
    "-drive", "if=none,id=installer,format=raw,file=/work/installer.iso",
    "-device", "virtio-blk-pci,drive=installer,bootindex=0",
    "-drive", "if=none,id=target,format=raw,file=/work/target.img",
    "-device", "virtio-blk-pci,drive=target",
    "-netdev", "user,id=net0",
    "-device", "virtio-net-pci,netdev=net0",
    "-display", "none",
    "-serial", "file:/work/qemu-installer.log",
    "-monitor", "none",
  ]
}

test test_installer_argv_uses_the_aarch64_host_target [error] {
  let config = fixture_qemu("Linux", "aarch64")?
  let argv = qemu.qemu_installer_argv(
    config,
    qemu.DirectKernel,
    "console=ttyAMA0",
    "",
    "256M",
    p"/work/installer.vmlinuz",
    p"/work/installer.iso",
    p"/work/target.img",
    qemu.SerialFile(p"/work/qemu-installer.log"),
  )
  assert argv[0] == "qemu-system-aarch64", argv[0]
  assert "virt,accel=kvm" in argv, "machine"
  assert "host" in argv, "cpu"
  assert "if=none,id=installer,format=raw,file=/work/installer.iso" in argv, "installer iso"
  assert "virtio-blk-device,drive=installer" in argv, "block device"
  assert "virtio-net-pci,netdev=net0" in argv, "net device"
  assert "-kernel" in argv and "/work/installer.vmlinuz" in argv, "direct kernel"
  assert "-append" in argv and "console=ttyAMA0" in argv, "direct cmdline"
  assert ! ("-smbios" in argv), "no firmware smbios"
}

test test_firmware_is_found_beside_the_qemu_binary [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "qemu-firmware")?
  fp"{root}/bin".mkdir()
  fp"{root}/share/qemu".mkdir()
  let x86 = {...fixture_qemu("Linux", "x86_64")?, qemu: fp"{root}/bin/qemu-system-x86_64"}

  match vm.firmware(x86) {
    Ok(_) => test.fail("missing firmware was accepted")
    Err(_) => {}
  }

  fp"{root}/share/qemu/edk2-x86_64-code.fd".write("code")
  fp"{root}/share/qemu/edk2-i386-vars.fd".write("vars")
  let found = vm.firmware(x86)?
  assert found.code == fp"{root}/share/qemu/edk2-x86_64-code.fd"
  assert found.vars == fp"{root}/share/qemu/edk2-i386-vars.fd"

  let arm = {...fixture_qemu("Linux", "aarch64")?, qemu: fp"{root}/bin/qemu-system-aarch64"}
  match vm.firmware(arm) {
    Ok(_) => test.fail("the x86_64 images were accepted for aarch64")
    Err(_) => {}
  }

  fp"{root}/share/qemu/edk2-aarch64-code.fd".write("code")
  fp"{root}/share/qemu/edk2-arm-vars.fd".write("vars")
  assert vm.firmware(arm)?.code == fp"{root}/share/qemu/edk2-aarch64-code.fd"
}
