#!/bin/xsh
use installer.host
use system.build as system_build
use system.build_store
use system.image
use system.installer_disk
use system.installer_proof
use system.profile as system_profile
use system.qemu
use system.types
use vmlib.vm

error InstallerDiskTestError = Failed(kind: Str, message: Str)

type ScenarioArgs = {scenario: Str, plan: Path}

proc env_int(name: Str, fallback: Int) -> Result[Int] {
  host.installer_env_value(name, f"{fallback}") as Int
}

proc print_log_tail(log: Path, lines: Int) {
  guard log.exists() else {
    return
  }

  match log.read_text() {
    Ok(text) => {
      let all = text.replace("\r", with: "").lines()
      let kept = if all.len() <= lines { all } else { all[all.len() - lines..] }
      print f"--- {log} tail ---"
      print kept.join("\n")
    }
    Err(_) => {
      print f"--- {log} (unreadable) ---"
    }
  }
}

proc scenario_error(label: Str, outputs: system_build.ProfileOutputs, message: Str) -> Error {
  match qemu.qmp_screenshot(outputs.qmp_socket, outputs.screenshot, 5000) {
    Ok(_) => print f"scenario {label}: failure screenshot {outputs.screenshot}"
    Err(_) => {}
  }
  print_log_tail(outputs.console_log, 160)
  print_log_tail(outputs.qemu_log, 80)
  error.failure(f"scenario {label}: {message}")
}

pure headless_seal_argv(argv: List[Str]) -> List[Str] {
  var result: List[Str] = []
  var index = 0
  while index < argv.len() {
    if argv[index] == "-display" {
      result += ["-display", "none"]
      index += 2
    } else if argv[index] == "-device" and index + 1 < argv.len() and argv[index + 1].starts_with("virtio-gpu-gl-pci") {
      index += 2
    } else {
      result += [argv[index]]
      index += 1
    }
  }
  result
}

proc seal_installed_base(
  staging: Path,
  profile: types.SystemProfile,
  qemu_config: vm.QemuConfig,
  firmware: vm.Firmware,
  profile_kernel: Path,
  generation_sha256: Str,
  expected_root_device: Str,
  timeout_seconds: Int,
  staging_disk: Path,
  staging_vars: Path,
) [fs, process, net, env, time, error] -> Result[Unit, Error] {
  let seal_root = fp"{staging}/seal"
  seal_root.remove()?
  seal_root.mkdir(parents: true)?
  defer seal_root.remove()
  let paths = installer_disk.installer_boot_paths(seal_root, "seal", "base")
  let base_lease = installer_disk.installer_disk_overlay(staging_disk, paths.root_overlay)?
  defer {
    if let held = base_lease {
      let _ = build_store.release_build(held)
    }
  }
  installer_disk.installer_disk_copy_vars(staging_vars, paths.vars)?

  let outputs = system_build.outputs(paths.dir)
  let boot_outputs = {...outputs, disk: paths.root_overlay, kernel: profile_kernel}
  boot_outputs.qmp_socket.remove()
  boot_outputs.screenshot.remove()
  let seal_firmware = vm.Firmware(code: firmware.code, vars: paths.vars)
  let base_argv = qemu.qemu_command_argv(
    qemu_config,
    profile,
    boot_outputs,
    types.Test,
    qemu.Firmware(seal_firmware),
    qemu.Qcow2Overlay,
    qemu.NoExtraDisk,
    qemu.InstalledState,
  )
  let argv = headless_seal_argv(qemu.append_kernel_words(base_argv, "LAPUTA_INSTALLED_DISK_PROBE=1 LAPUTA_INSTALLED_DISK_SEAL=1 LAPUTA_GENERATION_ID=current LAPUTA_BOOT_SERIAL=1"))
  print "seal qemu argv:" argv.join(" ")
  let guest = vm.start(qemu_config.qemu, argv, boot_outputs.console_log, boot_outputs.qemu_log)?
  defer vm.stop(guest)
  let started = time.monotonic()?
  let failures = [@qemu.profile_failure_markers(profile), "LAPUTA_GUEST_BOOT_PROBE_FAILED"]
  let seen = match vm.watch(guest, "LAPUTA_BOOT_PROBE_READY", failures, started, started + timeout_seconds * 1000000000) {
    Ok(seen) => seen
    Err(vm.VmError.GuestFailed {marker}) => {
      print_log_tail(boot_outputs.console_log, 160)
      fail f"seal guest reported failure marker {marker}"
    }
    Err(vm.VmError.Deadline {phase: _}) => {
      print_log_tail(boot_outputs.console_log, 160)
      fail "timed out waiting for LAPUTA_BOOT_PROBE_READY"
    }
    Err(vm.VmError.Exited {phase: _, status: _}) => {
      print_log_tail(boot_outputs.console_log, 160)
      fail "qemu exited before LAPUTA_BOOT_PROBE_READY"
    }
    Err(problem) => {
      print_log_tail(boot_outputs.console_log, 160)
      return Err(problem)
    }
  }
  if seen.exited != null {
    print_log_tail(boot_outputs.console_log, 160)
    fail "qemu exited as LAPUTA_BOOT_PROBE_READY appeared"
  }

  let status = match vm.wait_exit(guest, time.monotonic()? + timeout_seconds * 1000000000) {
    Ok(status) => status
    Err(vm.VmError.Deadline {phase: _}) => {
      print_log_tail(boot_outputs.console_log, 160)
      fail "seal guest did not power off after the clean shutdown request"
    }
    Err(problem) => {
      print_log_tail(boot_outputs.console_log, 160)
      return Err(problem)
    }
  }
  let console = vm.qemu_log_text(boot_outputs.console_log, boot_outputs.qemu_log)?
  let marker = match qemu.guest_boot_marker_report(console, profile.name, generation_sha256) {
    Ok(value) => value
    Err(problem) => {
      print_log_tail(boot_outputs.console_log, 160)
      fail f"seal boot marker check failed: {problem.message}"
    }
  }
  if marker.root_device != expected_root_device {
    print_log_tail(boot_outputs.console_log, 160)
    fail f"seal guest mounted root device {marker.root_device}, expected {expected_root_device}"
  }
  if ! status.ok {
    print_log_tail(boot_outputs.console_log, 160)
    fail "seal guest QEMU exited with a failure status"
  }
  if ! ("reboot: Power down" in console) {
    print_log_tail(boot_outputs.console_log, 160)
    fail "seal guest did not record a clean poweroff"
  }
  print f"installed base seal: clean shutdown in {(time.monotonic()? - started) / 1000000} ms"
}

proc run_scenario_boot(
  plan: installer_disk.InstallerDiskPlan,
  profile: types.SystemProfile,
  qemu_config: vm.QemuConfig,
  scenario: Str,
  label: Str,
  root_base: Path,
  secondary_base: Path?,
  wait_ready: Bool,
  expected_root_device: Str,
  expected_root_arg: Str?,
) [fs, process, net, env, time, error] -> Result[Record, Error] {
  let scenarios_root = fp"{plan.scenarios_root}"
  let paths = installer_disk.installer_boot_paths(scenarios_root, scenario, label)
  paths.dir.remove()?
  paths.dir.mkdir(parents: true)?
  let root_lease = installer_disk.installer_disk_overlay(root_base, paths.root_overlay)?
  var secondary_lease: build_store.BuildLease? = null
  if let secondary = secondary_base {
    secondary_lease = installer_disk.installer_disk_overlay(secondary, paths.secondary_overlay)?
  }
  defer {
    if let held = root_lease {
      let _ = build_store.release_build(held)
    }
    if let held = secondary_lease {
      let _ = build_store.release_build(held)
    }
  }
  installer_disk.installer_disk_copy_vars(fp"{plan.base_vars}", paths.vars)?

  let outputs = system_build.outputs(paths.dir)
  let boot_outputs = {...outputs, disk: paths.root_overlay, kernel: fp"{plan.profile_kernel}"}
  boot_outputs.qmp_socket.remove()
  boot_outputs.screenshot.remove()
  let firmware = vm.Firmware(code: fp"{plan.firmware_code}", vars: paths.vars)
  let extra = if secondary_base != null { qemu.ExtraDisk("secondary", paths.secondary_overlay) } else { qemu.NoExtraDisk }
  let base_argv = qemu.qemu_command_argv(
    qemu_config,
    profile,
    boot_outputs,
    types.Test,
    qemu.Firmware(firmware),
    qemu.Qcow2Overlay,
    extra,
    if expected_root_arg == null { qemu.InstalledState } else { qemu.ProfileStateDisk },
  )
  let argv = qemu.append_kernel_words(base_argv, "LAPUTA_INSTALLED_DISK_PROBE=1 LAPUTA_GENERATION_ID=current LAPUTA_BOOT_SERIAL=1")
  print f"scenario {scenario}/{label} qemu argv:" argv.join(" ")

  let guest = vm.start(qemu_config.qemu, argv, boot_outputs.console_log, boot_outputs.qemu_log)?
  defer vm.stop(guest)
  let started = time.monotonic()?
  let ready_marker = if wait_ready { profile.proof.ready_marker } else { "LAPUTA_BOOT_PROBE_READY" }
  let failures = [@qemu.profile_failure_markers(profile), "LAPUTA_GUEST_BOOT_PROBE_FAILED"]
  let seen = match vm.watch(guest, ready_marker, failures, started, started + plan.timeout_seconds * 1000000000) {
    Ok(seen) => seen
    Err(vm.VmError.GuestFailed {marker}) => {
      return Err(scenario_error(label, boot_outputs, f"guest reported failure marker {marker}"))
    }
    Err(vm.VmError.Deadline {phase: _}) => {
      return Err(scenario_error(label, boot_outputs, f"timed out waiting for {ready_marker}"))
    }
    Err(vm.VmError.Exited {phase: _, status: _}) => {
      return Err(scenario_error(label, boot_outputs, f"qemu exited before {ready_marker}"))
    }
    Err(problem) => {
      return Err(scenario_error(label, boot_outputs, f"watch failed: {problem.message}"))
    }
  }
  if seen.exited != null {
    return Err(scenario_error(label, boot_outputs, f"qemu exited as {ready_marker} appeared"))
  }

  let console = vm.qemu_log_text(boot_outputs.console_log, boot_outputs.qemu_log)?
  let marker = match qemu.guest_boot_marker_report(console, profile.name, plan.generation_sha256) {
    Ok(value) => value
    Err(problem) => {
      return Err(scenario_error(label, boot_outputs, f"boot marker check failed: {problem.message}"))
    }
  }
  if marker.root_device != expected_root_device {
    return Err(scenario_error(label, boot_outputs, f"mounted root device {marker.root_device}, expected {expected_root_device}"))
  }
  if let expected = expected_root_arg {
    guard marker.root_arg == expected else {
      return Err(scenario_error(label, boot_outputs, f"mounted root argument {marker.root_arg}, expected {expected}"))
    }
  } else {
    guard marker.root_arg.starts_with("root=PARTUUID=") else {
      return Err(scenario_error(label, boot_outputs, f"mounted root argument {marker.root_arg} is not a PARTUUID"))
    }
    let uuid = marker.root_arg.replace("root=PARTUUID=", with: "")
    guard uuid != plan.profile_root_partuuid and uuid != "44444444-4444-4444-4444-444444444444" and uuid.count_chars() == 36 else {
      return Err(scenario_error(label, boot_outputs, f"installed disk mounted unexpected root {marker.root_arg}"))
    }
  }

  let stats = match qemu.qmp_query_blockstats(boot_outputs.qmp_socket, 5000) {
    Ok(value) => value
    Err(problem) => {
      return Err(scenario_error(label, boot_outputs, f"QMP query-blockstats failed: {problem.message}"))
    }
  }
  var root_rd_bytes = 0
  var root_rd_operations = 0
  if let row = qemu.qmp_blockstats_device(stats, "root") {
    root_rd_bytes = row.rd_bytes
    root_rd_operations = row.rd_operations
  } else {
    return Err(scenario_error(label, boot_outputs, "QMP blockstats has no root block device"))
  }
  if root_rd_bytes <= 0 or root_rd_operations <= 0 {
    return Err(scenario_error(label, boot_outputs, f"QMP blockstats reports root read {root_rd_bytes} bytes in {root_rd_operations} operations"))
  }
  var secondary_rd_bytes = 0
  if let _secondary = secondary_base {
    if let row = qemu.qmp_blockstats_device(stats, "secondary") {
      secondary_rd_bytes = row.rd_bytes
    } else {
      return Err(scenario_error(label, boot_outputs, "QMP blockstats has no secondary block device"))
    }
    if root_rd_bytes <= secondary_rd_bytes {
      return Err(scenario_error(label, boot_outputs, f"QMP blockstats root read {root_rd_bytes} bytes is not above secondary {secondary_rd_bytes} bytes"))
    }
  }

  let elapsed_ms = (time.monotonic()? - started) / 1000000
  Ok({
    label,
    elapsed_ms,
    root_device: marker.root_device,
    root_arg: marker.root_arg,
    root_rd_bytes,
    root_rd_operations,
    secondary_rd_bytes,
  })
}

proc run_scenario(scenario: Str, plan_path: Path) [fs, process, net, env, time, error] {
  let plan = installer_disk.installer_disk_read_plan(plan_path)?
  let root = fp"{plan.root}"
  let profile = system_profile.load_system_profile(plan.profile, fp"{root}/profiles")?
  let host_target = vm.host_target()?
  guard host_target.arch == plan.arch else {
    fail f"scenario plan arch {plan.arch} does not match host {host_target.arch}"
  }
  let qemu_config = vm.qemu_config(host_target)?
  let scenarios_root = fp"{plan.scenarios_root}"
  let base_disk = fp"{plan.base_disk}"
  let profile_base = fp"{plan.profile_base_qcow2}"
  let started = time.monotonic()?
  let boots = match scenario {
    "boot" => {
      let boot = run_scenario_boot(
        plan,
        profile,
        qemu_config,
        "boot",
        "installed",
        base_disk,
        null,
        true,
        plan.installed_root_device,
        null,
      )?
      [boot]
    }
    "both" => {
      let installed = run_scenario_boot(
        plan,
        profile,
        qemu_config,
        "both",
        "installed-first",
        base_disk,
        profile_base,
        false,
        plan.installed_root_device,
        null,
      )?
      let profile_boot = run_scenario_boot(
        plan,
        profile,
        qemu_config,
        "both",
        "profile-first",
        profile_base,
        base_disk,
        false,
        plan.profile_root_device,
        f"root=PARTUUID={plan.profile_root_partuuid}",
      )?
      [installed, profile_boot]
    }
    other => {
      fail f"unknown scenario {other}"
    }
  }
  let elapsed_ms = (time.monotonic()? - started) / 1000000
  print f"scenario {scenario}: ok ({elapsed_ms} ms)"
  for boot in boots {
    print f"scenario {scenario} boot: {json.encode(boot)?}"
  }
  let result = installer_disk.InstallerScenarioResult(scenario: scenario, elapsed_ms: elapsed_ms)
  fp"{scenarios_root}/{scenario}.result.json".write_atomic(json.encode(result, pretty: true)? + "\n")?
}

proc scenario_args(argv: List[Str]) -> Result[ScenarioArgs, Error] {
  guard argv.len() == 4 and argv[0] == "--scenario" and argv[2] == "--plan" else {
    fail "usage: installer-disk-test.xsh [--scenario boot|both --plan PLAN]"
  }
  guard argv[1] in ["boot", "both"] else {
    fail f"unknown scenario {argv[1]}"
  }
  {scenario: argv[1], plan: fp"{argv[3]}"}
}

proc main(...argv: List[Str]) [fs, process, net, env, time, error] {
  if ! argv.is_empty() {
    let args = scenario_args(argv)?
    run_scenario(args.scenario, args.plan)
    return
  }

  let total_started = time.monotonic()?
  let root = host.installer_env_path("LAPUTA_ROOT", fs.cwd()?)?
  let host_target = vm.host_target()?
  let arch = host.installer_env_value("LAPUTA_INSTALLER_ARCH", host_target.arch) |> host.installer_arch(_)?
  guard arch == "x86_64" else {
    return Err(InstallerDiskTestError.Failed(kind: "arch", message: "the installed-disk proof requires x86_64 firmware boot"))
  }
  guard arch == host_target.arch else {
    return Err(InstallerDiskTestError.Failed(kind: "arch", message: f"installer guest {arch} does not match host {host_target.arch}"))
  }
  let profile_name = host.installer_profile()?
  let work = host.installer_env_path("LAPUTA_INSTALLER_WORK", fp"{root}/target/laputa-installer-{arch}-qemu")?
  let installer_iso = host.installer_env_path("LAPUTA_INSTALLER_ISO", fp"{work}/laputa-installer-{arch}.iso")?
  let installer_kernel = host.installer_env_path("LAPUTA_INSTALLER_KERNEL", fp"{work}/laputa-installer-{arch}.vmlinuz")?
  let installer_log = host.installer_env_path("LAPUTA_INSTALLER_QEMU_LOG", fp"{work}/qemu-installer.log")?
  let installer_qemu_log = fp"{work}/qemu-installer-qemu.log"
  let xsh = path.absolute(host.installer_env_path("XSH_HOST", process.which("xsh")?)?)?
  let timeout_seconds = env_int("LAPUTA_INSTALLER_QEMU_TIMEOUT", 600)?
  let growth_mib = env_int("LAPUTA_INSTALLER_GROWTH_MB", 256)?
  let profile = system_profile.load_system_profile(profile_name, fp"{root}/profiles")?
  guard system_profile.image_carries_proof(profile) else { fail f"the image of {profile_name} has no boot probe, which every boot of this test asks for its root" }
  let outputs = system_build.outputs(fp"{root}/target/laputa/{profile_name}")
  for artifact in [outputs.generation, outputs.disk, outputs.kernel] {
    guard artifact.exists() and artifact.is_file() else {
      return Err(InstallerDiskTestError.Failed(kind: "profile", message: f"missing profile artifact {artifact}; run make installer-profile"))
    }
  }
  let output_lease = build_store.lease_path(outputs.disk)?
  defer {
    if let held = output_lease {
      let _ = build_store.release_build(held)
    }
  }
  let qemu_config = vm.qemu_config(host_target)?
  let firmware = vm.firmware(qemu_config)?
  let script = path.absolute(process.script_path()?)?

  installer_disk.installer_base_clean_staging(work)?
  let build_started = time.monotonic()?
  installer_proof.installer_proof_build(root, arch, work, installer_iso, installer_kernel, profile_name, xsh, installer_proof.proof_first_boot(root, profile))?
  let build_ms = (time.monotonic()? - build_started) / 1000000
  guard installer_iso.exists() and installer_iso.is_file() else {
    return Err(InstallerDiskTestError.Failed(kind: "installer-iso", message: f"missing {installer_iso}"))
  }
  guard installer_kernel.exists() and installer_kernel.is_file() else {
    return Err(InstallerDiskTestError.Failed(kind: "installer-kernel", message: f"missing {installer_kernel}"))
  }

  let receipt_sha256 = hash.sha256(outputs.generation)?.hex()
  let generation_sha256 = json.get(json.read(outputs.generation)?, ["generation_sha256"], "").require(Str)?
  guard generation_sha256 != "" else {
    return Err(InstallerDiskTestError.Failed(kind: "profile", message: f"{outputs.generation} has no generation_sha256"))
  }
  let installer_image_sha256 = hash.sha256(installer_iso)?.hex()
  let installer_kernel_sha256 = hash.sha256(installer_kernel)?.hex()
  let target_esp_mib = host.installer_target_esp_mib()?
  let partition = image.root_partition(outputs.disk)?
  let image_mib = (partition.length + 1MiB - 1) / 1MiB
  let shape = installer_disk.installer_disk_shape(arch, profile_name, target_esp_mib, image_mib, growth_mib)
  let key = installer_disk.installer_base_key(shape, receipt_sha256, installer_image_sha256, installer_kernel_sha256)
  let base = installer_disk.installer_base_paths(work, key)
  var base_hit = installer_disk.installer_base_is_ready(base, key, true)?
  var base_install_ms = 0
  var install_ms = 0

  if base_hit {
    let known = json.read(base.manifest)?.require(installer_disk.InstallerBaseManifest)?
    base_install_ms = known.install_ms
    print f"installed base hit: {key}"
  } else {
    print f"installed base miss: {key}"
    let staging = installer_disk.installer_base_staging(work, key)?
    defer staging.remove()
    let raw_target = fp"{staging}/target.img"
    let install = installer_proof.installer_proof_install({
      root,
      arch,
      media_profile: profile_name,
      profile_choice: null,
      profile,
      outputs,
      work,
      installer_iso,
      installer_kernel,
      target_image: raw_target,
      installer_log,
      installer_qemu_log,
      xsh,
      timeout_seconds,
      growth_mib,
    })?
    guard install.clean_shutdown else {
      return Err(InstallerDiskTestError.Failed(kind: "clean-shutdown", message: "installer guest QEMU did not exit cleanly after the install; refusing to publish a base"))
    }
    installer_disk.installer_disk_qcow2_from_raw(raw_target, fp"{staging}/base.qcow2")?
    raw_target.remove()?
    installer_disk.installer_disk_copy_vars(firmware.vars, fp"{staging}/vars.fd")?
    seal_installed_base(
      staging,
      profile,
      qemu_config,
      firmware,
      outputs.kernel,
      generation_sha256,
      installer_disk.installer_installed_root_device,
      timeout_seconds,
      fp"{staging}/base.qcow2",
      fp"{staging}/vars.fd",
    )?
    let manifest = installer_disk.InstallerBaseManifest(
      format: installer_disk.installer_base_format,
      key: key,
      clean_shutdown: true,
      firmware: true,
      receipt_sha256: receipt_sha256,
      generation_sha256: generation_sha256,
      installer_image_sha256: installer_image_sha256,
      installer_kernel_sha256: installer_kernel_sha256,
      shape: shape,
      install_ms: install.install_ms,
      disk_sha256: hash.sha256(fp"{staging}/base.qcow2")?.hex(),
      vars_sha256: hash.sha256(fp"{staging}/vars.fd")?.hex(),
    )
    installer_disk.installer_base_write_manifest(staging, manifest)?
    installer_disk.installer_base_promote(staging, base, true)?
    base_install_ms = install.install_ms
    install_ms = install.install_ms
    base_hit = false
    print f"installed base promoted: {key}"
  }
  guard installer_disk.installer_base_is_ready(base, key, true)? else {
    return Err(InstallerDiskTestError.Failed(kind: "base", message: f"installed base {key} is not ready after promotion"))
  }
  let manifest = json.read(base.manifest)?.require(installer_disk.InstallerBaseManifest)?
  let base_disk_before = hash.sha256(base.disk)?.hex()
  let base_vars_before = hash.sha256(base.vars)?.hex()
  guard base_disk_before == manifest.disk_sha256 and base_vars_before == manifest.vars_sha256 else {
    return Err(InstallerDiskTestError.Failed(kind: "base", message: "installed base hashes do not match its manifest before scenarios"))
  }

  let scenarios_root = fp"{work}/scenarios"
  scenarios_root.remove()?
  scenarios_root.mkdir(parents: true)?
  let profile_base_qcow2 = fp"{scenarios_root}/profile-base.qcow2"
  installer_disk.installer_disk_qcow2_from_raw(outputs.disk, profile_base_qcow2)?
  let plan = installer_disk.InstallerDiskPlan(
    format: installer_disk.installer_disk_plan_format,
    root: root.display(),
    work: work.display(),
    scenarios_root: scenarios_root.display(),
    arch: arch,
    profile: profile_name,
    profile_disk: outputs.disk.display(),
    profile_kernel: outputs.kernel.display(),
    profile_base_qcow2: profile_base_qcow2.display(),
    receipt_sha256: receipt_sha256,
    generation_sha256: generation_sha256,
    base_key: key,
    base_disk: base.disk.display(),
    base_vars: base.vars.display(),
    firmware_code: firmware.code.display(),
    firmware_vars: firmware.vars.display(),
    boot: "firmware",
    timeout_seconds: timeout_seconds,
    profile_root_partuuid: qemu.root_partuuid(),
    installed_root_device: installer_disk.installer_installed_root_device,
    profile_root_device: installer_disk.installer_profile_root_device(arch, profile.development),
  )
  let plan_path = fp"{scenarios_root}/plan.json"
  installer_disk.installer_disk_write_plan(plan_path, plan)?

  let scenarios_started = time.monotonic()?
  let boot_log = fp"{scenarios_root}/boot.log"
  let boot_err = fp"{scenarios_root}/boot.err"
  let both_log = fp"{scenarios_root}/both.log"
  let both_err = fp"{scenarios_root}/both.err"
  let child_env = {LAPUTA_ROOT: root.display(), LAPUTA_INSTALLER_PROFILE: profile_name}
  let first = spawn process.command_argv(
    xsh,
    ["xsh", script.display(), "--", "--scenario", "boot", "--plan", plan_path.display()],
    root,
    env: child_env,
    stdout: boot_log,
    stderr: boot_err,
  )?
  let second = spawn process.command_argv(
    xsh,
    ["xsh", script.display(), "--", "--scenario", "both", "--plan", plan_path.display()],
    root,
    env: child_env,
    stdout: both_log,
    stderr: both_err,
  )?
  let statuses = wait [first, second]?
  for log in [boot_log, both_log] {
    if log.exists() {
      print f"--- {log} ---"
      print log.read_text()?
    }
  }
  if ! statuses[0].ok or ! statuses[1].ok {
    for log in [boot_err, both_err] {
      print_log_tail(log, 120)
    }
    return Err(
      InstallerDiskTestError.Failed(
        kind: "scenario",
        message: f"scenario children failed boot={statuses[0].ok} both={statuses[1].ok}",
      ),
    )
  }
  let scenario_ms = (time.monotonic()? - scenarios_started) / 1000000
  let boot_result = json.read(fp"{scenarios_root}/boot.result.json")?.require(installer_disk.InstallerScenarioResult)?
  let both_result = json.read(fp"{scenarios_root}/both.result.json")?.require(installer_disk.InstallerScenarioResult)?

  let base_disk_after = hash.sha256(base.disk)?.hex()
  let base_vars_after = hash.sha256(base.vars)?.hex()
  guard base_disk_after == base_disk_before and base_vars_after == base_vars_before else {
    return Err(InstallerDiskTestError.Failed(kind: "base", message: "installed base disk or vars file changed during the scenarios"))
  }
  let base_report = json.encode({
    key,
    disk_sha256: base_disk_after,
    vars_sha256: base_vars_after,
    unchanged: true,
    manifest_install_ms: manifest.install_ms,
  })?
  print "LAPUTA_INSTALLER_BASE" $base_report

  let total_ms = (time.monotonic()? - total_started) / 1000000
  let cold_ms = build_ms + base_install_ms + scenario_ms
  let warm_ms = build_ms + scenario_ms
  let timing = json.encode({
    profile: profile_name,
    boot: "firmware",
    base_key: key,
    base_hit,
    build_ms,
    install_ms,
    base_install_ms,
    cold_ms,
    warm_ms,
    scenario_ms,
    boot_scenario_ms: boot_result.elapsed_ms,
    both_scenario_ms: both_result.elapsed_ms,
    total_ms,
    receipt_sha256,
    generation_sha256,
    installer_image_sha256,
  })?
  print "LAPUTA_INSTALLER_TIMING" $timing
  print "installer disk logs:" $base.disk $base.vars $scenarios_root
}
