##! Run one Asterinas or Linux guest case and accept it only with a zero VM status, the case marker and a complete guest proof. Usage: xsh infra/asterinas/run-guest-case.xsh -- asterinas|linux CASE_DIR MODE RESULT_DIR
use cancellable
use cpu_budget

const USAGE = "usage: run-guest-case.xsh asterinas|linux CASE_DIR MODE RESULT_DIR"
const MODE = rx"^[a-z0-9-]+$"
const ANSI = rx"\x1b\[[0-9;]*m"
const SUMMARY = rx"CASE_|NTP_|FREQUENCY_|NET_|SSH_|panic"

proc refuse(message: Str, code: Int) [io, error] {
  io.write_stderr(f"{message}\n")
  io.flush_stderr()
  exit code
}

pure strip_newlines(text: Str) -> Str {
  var end = text.byte_len()
  while end > 0 and text.byte_slice(end - 1, 1) == "\n" {
    end -= 1
  }
  text[0..end]
}

proc capture_text(argv: List[Str]) [process, io, error] -> Result[Str, Error] {
  let out = run.capture --text @argv
  if !out.status.ok {
    io.write_stderr(out.stderr)
    io.flush_stderr()
    exit out.status.shell_code()?
  }
  strip_newlines(out.stdout)
}

proc run_must(argv: List[Str]) [process, io, error] {
  let status = run.status @argv ?
  exit status.shell_code()? unless status.ok
}

proc read_bytes_or_empty(path: Path) -> Result[Bytes, Error] {
  if let Ok(data) = path.read_bytes() { data } else { bytes.from_text("") }
}

proc emit_summary(console: Path) [fs, io, error] {
  let data = read_bytes_or_empty(console)?
  let text = ANSI.replace(data.decode_lossy(), with: "").replace("\r", with: "")
  var emitted = 0
  for line in text.lines() {
    break when emitted >= 40
    if SUMMARY.matches(line) {
      print $line
      emitted += 1
    }
  }
  io.flush_stdout()
}

proc main() [fs, process, env, io, time, error] {
  cancellable.install()
  let argv = args
  if argv.len() != 4 {
    refuse(USAGE, 2)
  }
  let repo_root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  let backend = argv[0]
  let case_dir = fp"{capture_text(["realpath", argv[1]])?}"
  let mode = argv[2]
  let result_dir_arg = argv[3]
  if backend != "asterinas" and backend != "linux" {
    refuse(f"run-guest-case: unknown backend: {backend}", 2)
  }
  if (fp"{case_dir}/entry.xsh".kind(follow_symlinks: true)? ?? "") != "file" {
    refuse(f"run-guest-case: {case_dir} has no entry.xsh", 2)
  }
  if !MODE.matches(mode) {
    refuse(f"run-guest-case: invalid mode: {mode}", 2)
  }

  let output = fp"{repo_root}/.out/asterinas-firecracker"
  let host_xsh = f"{repo_root}/.out/host/x86_64/xsh"
  let tmp = fp"{repo_root}/.work/tmp"
  let result_path = fp"{result_dir_arg}"
  env ({TMPDIR: f"{tmp}"}) {
    run_must(["mkdir", "-p", f"{tmp}", result_dir_arg])
    cancellable.checkpoint()
    let result_dir = fp"{capture_text(["realpath", f"{result_path}"])?}"
    let staged = fp"{result_dir}/case"
    run_must(["rm", "-rf", f"{staged}"])
    run_must(["mkdir", "-p", f"{staged}"])
    run_must(["cp", "-rL", f"{case_dir}/.", f"{staged}/"])
    if (fp"{case_dir}/shared-sources".kind(follow_symlinks: true)? ?? "") == "file" {
      for shared in fp"{case_dir}/shared-sources".read_lines()? {
        run_must(["cp", f"{repo_root}/{shared}", f"{staged}/"])
      }
      run_must(["rm", "-f", f"{staged}/shared-sources"])
    }
    let bundle = fp"{capture_text(["realpath", f"{output}/current"])?}"
    let image_version = if let Ok(text) = fp"{repo_root}/asterinas/DOCKER_IMAGE_VERSION".read_text() {
      strip_newlines(text)
    } else {
      ""
    }
    let dev_image = capture_text(["docker", "image", "inspect", "--format", "{{.Id}}", f"asterinas/dev:{image_version}"])?
    let memory_mib = capture_text(["jaq", "-r", ".\"machine-config\".mem_size_mib", f"{bundle}/firecracker.json"])?
    let cpus = env.get_or("CPU_SLOT_CPUS", "")?

    let staged_sources = fs.children(staged, ordered: true)?.collect()?
    for child in staged_sources {
      let base = child.name
      continue unless child.kind == "file" and base.ends_with(".c") and !base.starts_with(".")
      let source = f"{staged}/{base}"
      let stem = base[0..base.byte_len() - 2]
      let docker_args = cpu_budget.docker_args([
        "run", "--rm", "--pull", "never", "--platform", "linux/amd64", "--network", "none",
        "--entrypoint", "/usr/bin/gcc",
        "--mount", f"type=bind,src={staged},dst=/case", dev_image,
        "-Wall", "-O2", "-static", "-o", f"/case/{stem}", f"/case/{base}",
      ], cpus)
      let gcc_status = cancellable.run_container("", ["docker", @docker_args])?
      exit gcc_status unless gcc_status == 0
      run_must(["rm", "-f", source])
    }
    fp"{staged}/name".write(f"{case_dir.basename()}\n")
    fp"{staged}/mode".write(f"{mode}\n")

    var data_disk = ""
    if fs.access(fp"{case_dir}/data-disk.sh", execute: true) ?? false {
      data_disk = f"{result_dir}/data.img"
      let data_status = cancellable.run_container("", ["bash", f"{case_dir}/data-disk.sh", data_disk])?
      exit data_status unless data_status == 0
    }

    let root = f"{result_dir}/root.ext2"
    var firecracker_config = f"{bundle}/firecracker.json"
    if backend == "asterinas" {
      firecracker_config = f"{result_dir}/firecracker.json"
      let root_args = ["jaq", "--arg", "root", root, r".drives[0].path_on_host = $root", f"{bundle}/firecracker.json"]
      let root_command = process.command_argv(root_args[0], root_args, stdout: fp"{firecracker_config}")
      let root_status = process.run(root_command)?
      exit root_status.shell_code()? unless root_status.ok
      if data_disk != "" {
        let tmp_config = f"{firecracker_config}.tmp"
        let data_args = [
          "jaq", "--arg", "data", data_disk,
          ".drives += [{drive_id: \"laputa-data\", path_on_host: $data, is_root_device: false, is_read_only: false}]",
          firecracker_config,
        ]
        let data_command = process.command_argv(data_args[0], data_args, stdout: fp"{tmp_config}")
        let data_status = process.run(data_command)?
        if data_status.ok {
          run_must(["mv", "-f", tmp_config, firecracker_config])
        }
      }
      if env.get_or("LAPUTA_GUEST_NETWORK", "")? == "tap" {
        let tmp_config = f"{firecracker_config}.tmp"
        let net_args = [
          "jaq", ".[\"network-interfaces\"] = [{iface_id: \"eth0\", host_dev_name: \"tap0\", guest_mac: \"AA:FC:00:00:00:01\"}]",
          firecracker_config,
        ]
        let net_command = process.command_argv(net_args[0], net_args, stdout: fp"{tmp_config}")
        let net_status = process.run(net_command)?
        if net_status.ok {
          run_must(["mv", "-f", tmp_config, firecracker_config])
        }
      }
    } else {
      let package = env.get_or("LAPUTA_LINUX_KERNEL_PACKAGE", "")?
      let package_path = if package == "" { f"{output}/linux-package.tar.gz" } else { package }
      let reference_status = cancellable.run_container("", [
        host_xsh, f"{repo_root}/infra/asterinas/linux-reference.xsh", "--", package_path,
        f"{result_dir}/linux-reference",
      ])?
      exit reference_status unless reference_status == 0
    }
    run_must(["cp", f"{bundle}/laputa-root.ext2", root])
    run_must(["chmod", "u+w", root])

    let staged_files = fs.children(staged, ordered: true)?.collect()?
    for child in staged_files {
      let base = child.name
      continue when base.starts_with(".")
      let inject_status = cancellable.run_container("", [
        host_xsh, f"{repo_root}/infra/asterinas/inject-guest-file.xsh", "--", root,
        f"{staged}/{base}", f"usr/lib/asterinas/case/{base}", dev_image,
      ], stdout: p"/dev/null")?
      exit inject_status unless inject_status == 0
    }

    let console = f"{result_dir}/console.log"
    let command_log = f"{result_dir}/command.log"
    let check_log = f"{result_dir}/check.log"
    let timeout_text = env.get_or("LAPUTA_CASE_TIMEOUT", "600")?
    let timeout_value = if timeout_text == "" { "600" } else { timeout_text }
    let timeout_seconds = timeout_value.parse_int() ?? 0
    var vm_command: List[Str] = if backend == "asterinas" {
      [
        host_xsh, f"{repo_root}/infra/asterinas/run-test-vm.xsh", "--",
        f"{output}/bin/firecracker", firecracker_config, console, f"{console}.firecracker",
        "", f"{timeout_seconds * 5}",
      ]
    } else {
      [
        host_xsh, f"{repo_root}/infra/asterinas/run-linux.xsh", "--",
        f"{result_dir}/linux-reference/linux-kernel", f"{result_dir}/linux-reference/linux-initramfs.cpio.gz",
        root, console, f"{console}.qemu", "", f"{timeout_seconds}", memory_mib,
      ]
    }
    if data_disk != "" and backend != "asterinas" {
      vm_command += ["--data-disk", data_disk]
    }
    var container_name = ""
    if env.get_or("LAPUTA_GUEST_NETWORK", "")? == "tap" {
      if backend != "asterinas" {
        vm_command += ["--tap", "tap0"]
      }
      var control_environment = []
      if fs.access(fp"{case_dir}/vmm-control.sh", execute: true) ?? false {
        if backend != "asterinas" {
          vm_command += ["--qmp", "/run/laputa-vmm.sock"]
        }
        control_environment = [
          "--env", "LAPUTA_VMM_CONTROL=/run/laputa-vmm.sock",
          "--env", f"LAPUTA_PEER_BACKEND={backend}",
          "--env", f"LAPUTA_PEER_REPO={repo_root}",
        ]
      }
      var peer_command = ":"
      var peer_environment = []
      if fs.access(fp"{case_dir}/peer.sh", execute: true) ?? false {
        let snapshot_name = capture_text([
          "jaq", "-r", ".xsh.commit + \"-\" + .xsh.build_inputs_sha256", f"{bundle}/manifest.json",
        ])?
        let snapshot = f"{output}/xsh-snapshots/{snapshot_name}"
        if (fp"{snapshot}/core".kind(follow_symlinks: true)? ?? "") != "dir" {
          refuse(f"run-guest-case: no XSH snapshot {snapshot}", 1)
        }
        peer_command = "bash \"$LAPUTA_PEER_DIR/peer.sh\" \"$LAPUTA_PEER_MODE\" \"$LAPUTA_PEER_DIR\" > \"$LAPUTA_PEER_DIR/peer.log\" 2>&1 &"
        peer_environment = [
          "--env", f"LAPUTA_PEER_DIR={staged}",
          "--env", f"LAPUTA_PEER_MODE={mode}",
          "--env", f"LAPUTA_PEER_XSH={host_xsh}",
          "--env", f"LAPUTA_PEER_CORE={snapshot}/core",
        ]
      }
      container_name = f"laputa-asterinas-case-{process.current_pid()?}"
      let shell_script = [
        "set -e",
        "ip tuntap add dev tap0 mode tap",
        "ip addr add 192.0.2.1/24 dev tap0",
        "ip link set tap0 up",
        peer_command,
        "exec \"$@\"",
      ].join("\n")
      let docker_args = cpu_budget.docker_args([
        "run", "--name", container_name, "--rm", "--init", "--pull", "never", "--platform", "linux/amd64",
        "--network", "none", "--cap-add", "NET_ADMIN", "--device", "/dev/net/tun", "--device", "/dev/kvm",
        "--mount", f"type=bind,src={repo_root},dst={repo_root}",
        "--env", f"XSH_MODULE_PATH={repo_root}",
        "--env", "QEMU_SYSTEM_X86_64=/usr/local/qemu/bin/qemu-system-x86_64",
        @peer_environment, @control_environment,
        "--workdir", f"{repo_root}", "--entrypoint", "/bin/bash", dev_image, "-c", shell_script,
        "_", @vm_command
      ], cpus)
      vm_command = ["docker", @docker_args]
    } else if backend != "asterinas" {
      vm_command = ["env", f"XSH_MODULE_PATH={repo_root}", @vm_command]
    }
    let status = cancellable.run_container(container_name, vm_command, stdout: fp"{command_log}", stderr: fp"{command_log}")?

    emit_summary(fp"{console}")

    var accepted = status == 0
    if accepted {
      let data = read_bytes_or_empty(fp"{console}")?
      accepted = data.find(bytes.from_text("LAPUTA_ASTERINAS_CASE_OK")) != null
    }
    if accepted {
      let check_argv = [host_xsh, f"{repo_root}/infra/asterinas/check-guest-output.xsh", "--", console]
      let check_status = env ({XSH_MODULE_PATH: f"{repo_root}"}) {
        cancellable.run_container("", check_argv, stdout: fp"{check_log}", stderr: fp"{check_log}")?
      }?
      accepted = check_status == 0
    }
    cancellable.checkpoint()
    if accepted {
      print f"run-guest-case: {case_dir.basename()} {mode} passed on {backend}"
    } else {
      io.write_stderr(f"run-guest-case: {case_dir.basename()} {mode} failed on {backend}; see {command_log} and {check_log}\n")
      io.flush_stderr()
      exit 1
    }
  }
}

main()
