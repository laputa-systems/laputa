##! Run one Laputa qualification cohort or the Asterinas and Linux baseline proof.
use cancellable

const REPEATS = rx"^[1-9][0-9]*$"
const RUNNING = rx"^running [1-9][0-9]* tests\r?$"
const NUMERIC_ID = rx"^tests/xsh/stdlib/numeric\.xsh::"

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

proc read_text_or_exit(path: Path, message: Str) [fs, io, error] -> Str {
  if let Ok(text) = path.read_text() {
    return text
  }
  io.write_stderr(f"{message}\n")
  io.flush_stderr()
  exit 1
}

pure strip_test_suffix(line: Str) -> Str {
  let index = line.find(" ... ")
  return line when index == null
  line[0..index]
}

pure selected_ids(text: Str) -> List[Str] {
  var ids = [strip_test_suffix(line) for line in text.lines() if NUMERIC_ID.matches(line)]
  ids
}

proc run_cohort(repo_root: Path, host_xsh: Str, cohort: Str, backend: Str, case_name: Str) [fs, process, env, io, time, error] {
  let self_xsh = f"{repo_root}/infra/asterinas/qualify.xsh"
  let cohort_runner = f"{repo_root}/infra/asterinas/qualify-cohort.xsh"
  let resources_xsh = f"{repo_root}/infra/asterinas/resources.xsh"
  let published_inputs = f"{repo_root}/infra/asterinas/published-inputs.xsh"
  let output = fp"{repo_root}/.out/asterinas-firecracker"

  if cohort == "device" {
    if case_name == "" {
      let boot_status = cancellable.run_container("", [host_xsh, self_xsh, "--", "baseline", "--backend", backend, "--case", "boot"])?
      exit boot_status unless boot_status == 0
      let device_status = cancellable.run_container("", [host_xsh, cohort_runner, "--", "device", backend, ""])?
      exit device_status unless device_status == 0
    } else if case_name == "boot" {
      let boot_status = cancellable.run_container("", [host_xsh, self_xsh, "--", "baseline", "--backend", backend, "--case", "boot"])?
      exit boot_status unless boot_status == 0
    } else {
      let device_status = cancellable.run_container("", [host_xsh, cohort_runner, "--", "device", backend, case_name])?
      exit device_status unless device_status == 0
    }
    exit 0
  }
  if cohort == "clock-abi" or cohort == "clock" or cohort == "network-state" or cohort == "network" or cohort == "ssh-login" or cohort == "storage" {
    let status = cancellable.run_container("", [host_xsh, cohort_runner, "--", cohort, backend, case_name])?
    exit status
  }
  if cohort == "resources" {
    let status = cancellable.run_container("", [host_xsh, resources_xsh, "--", backend, case_name])?
    exit status
  }
  if cohort == "published-inputs" {
    if backend != "asterinas" or case_name != "" {
      refuse("qualification: published-inputs takes --backend asterinas and no --case", 2)
    }
    let status = cancellable.run_container("", [host_xsh, published_inputs])?
    exit status
  }
  if cohort == "recovery" or cohort == "all" {
    if case_name != "" {
      refuse(f"qualification: {cohort} takes no --case", 2)
    }
    let repeats_env = env.get_or("LAPUTA_RECOVERY_REPEATS", "3")?
    let repeats_text = if repeats_env == "" { "3" } else { repeats_env }
    if !REPEATS.matches(repeats_text) {
      refuse(f"qualification: invalid LAPUTA_RECOVERY_REPEATS: {repeats_text}", 2)
    }
    let repeats = repeats_text.parse_int() ?? 0
    let failures: List[Str] = collect {
      if cohort == "all" {
        for step in ["baseline", "device", "clock-abi", "clock", "network-state", "network", "ssh-login", "storage"] {
          let status = cancellable.run_container("", [host_xsh, self_xsh, "--", step, "--backend", backend])?
          yield step when status != 0
        }
      }

      for round in range(1, repeats + 1) {
        print f"qualification: recovery round {round} of {repeats_text}"
        let boot_status = cancellable.run_container(
          "",
          [host_xsh, self_xsh, "--", "baseline", "--backend", backend, "--case", "boot"],
        )?
        yield f"recovery-{round}-boot" when boot_status != 0

        let restart_status = cancellable.run_container("", [host_xsh, cohort_runner, "--", "network", backend, "restart"])?
        yield f"recovery-{round}-restart" when restart_status != 0

        let carrier_status = cancellable.run_container("", [host_xsh, cohort_runner, "--", "network", backend, "carrier"])?
        yield f"recovery-{round}-carrier" when carrier_status != 0
      }
    }
    if !failures.is_empty() {
      let listed = failures.join(" ")
      refuse(f"qualification: {cohort} failed: {listed}", 1)
    }
    print f"qualification: {cohort} passed for {backend}"
    exit 0
  }

  if case_name != "" and case_name != "boot" and case_name != "numeric" {
    refuse(f"qualification: unknown baseline case: {case_name}", 2)
  }
  let cases = if case_name == "" { ["boot", "numeric"] } else { [case_name] }
  let tmp = fp"{repo_root}/.work/tmp"
  run_must(["mkdir", "-p", f"{tmp}", f"{output}"])
  env ({TMPDIR: f"{tmp}"}) {
    let work = fp"{capture_text(["mktemp", "-d", f"{tmp}/asterinas-qualification.XXXXXXXX"])?}"
    defer work.remove()
    let package_env = env.get_or("LAPUTA_LINUX_KERNEL_PACKAGE", "")?
    let linux_package = if package_env == "" { f"{output}/linux-package.tar.gz" } else { package_env }
    if backend != "asterinas" {
      let reference_status = cancellable.run_container("", [
        host_xsh, f"{repo_root}/infra/asterinas/linux-reference.xsh", "--", linux_package, f"{work}",
      ])?
      exit reference_status unless reference_status == 0
    }
    for current_case in cases {
      let selection = if current_case == "numeric" { "tests/xsh/stdlib/numeric.xsh" } else { "" }
      if backend == "linux" {
        let make_status = env ({XSH_TEST: selection}) {
          cancellable.run_container("", ["make", "-C", f"{repo_root}", "asterinas-build"])?
        }?
        exit make_status unless make_status == 0
      } else {
        let make_status = env ({XSH_TEST: selection}) {
          cancellable.run_container("", ["make", "-C", f"{repo_root}", "asterinas-test"])?
        }?
        exit make_status unless make_status == 0
        run_must(["cp", f"{output}/test-console.log", f"{output}/qualification-asterinas-{current_case}.log"])
        if selection != "" {
          let console_text = fp"{output}/test-console.log".read_text()?
          var running_ok = false
          for line in console_text.lines() {
            if RUNNING.matches(line) {
              running_ok = true
              break
            }
          }
          if !running_ok {
            refuse("qualification: empty XSH selection", 1)
          }
          let ids = selected_ids(console_text)
          if ids.is_empty() {
            exit 1
          }
          fp"{work}/asterinas-ids".write_lines(ids)
        }
      }
      if backend != "asterinas" {
        let bundle = fp"{capture_text(["realpath", f"{output}/current"])?}"
        if (bundle.kind(follow_symlinks: true)? ?? "") != "dir" {
          refuse(f"qualification: cannot enter bundle: {bundle}", 1)
        }
        let checksum_status = process.run(process.command_argv("sha256sum", ["sha256sum", "-c", "SHA256SUMS"], cwd: bundle))?
        exit checksum_status.shell_code()? unless checksum_status.ok
        let linux_root = f"{work}/linux-root.ext2"
        run_must(["cp", f"{bundle}/laputa-root.ext2", linux_root])
        run_must(["chmod", "u+w", linux_root])
        run_must(["cmp", f"{bundle}/laputa-root.ext2", linux_root])
        if selection != "" {
          let image_version = if let Ok(text) = fp"{repo_root}/asterinas/DOCKER_IMAGE_VERSION".read_text() {
            strip_newlines(text)
          } else {
            ""
          }
          let dev_image = capture_text([
            "docker", "image", "inspect", "--format", "{{.Id}}", f"asterinas/dev:{image_version}",
          ])?
          let inject_status = cancellable.run_container("", [
            host_xsh, f"{repo_root}/infra/asterinas/inject-guest-file.xsh", "--",
            linux_root, f"{output}/xsh-test.selection", "usr/lib/asterinas/xsh-test.selection", dev_image,
          ])?
          exit inject_status unless inject_status == 0
        }
        let timeout_seconds = if selection == "" { 60 } else { 300 }
        let memory_mib = if selection == "" { "1024" } else { "4096" }
        let linux_console = f"{output}/qualification-linux-{current_case}.log"
        let linux_qemu = f"{output}/qualification-linux-{current_case}-qemu.log"
        let linux_status = env ({XSH_MODULE_PATH: f"{repo_root}"}) {
          cancellable.run_container("", [
            host_xsh, f"{repo_root}/infra/asterinas/run-linux.xsh", "--",
            f"{work}/linux-kernel", f"{work}/linux-initramfs.cpio.gz", linux_root,
            linux_console, linux_qemu, selection, f"{timeout_seconds}", memory_mib,
          ])?
        }?
        exit linux_status unless linux_status == 0
        if selection != "" and backend == "both" {
          let ids = read_text_or_exit(fp"{linux_console}", f"qualification: cannot read {linux_console}") |> selected_ids(_)
          if ids.is_empty() {
            exit 1
          }
          fp"{work}/linux-ids".write_lines(ids)
          let compare_status = process.run(process.command_argv("cmp", ["cmp", f"{work}/asterinas-ids", f"{work}/linux-ids"]))?
          if !compare_status.ok {
            refuse("qualification: selected test identities differ", 1)
          }
        }
      }
      print f"qualification: baseline {current_case} passed for {backend}"
    }
  }
}

proc main() [fs, process, env, io, time, error] {
  cancellable.install()
  let repo_root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  let host_xsh = f"{repo_root}/.out/host/x86_64/xsh"
  let argv = args
  let cohort = if argv.is_empty() { "" } else { argv[0] }
  if cohort not in [
    "baseline", "device", "clock-abi", "clock", "network-state", "network", "ssh-login", "storage",
    "recovery", "resources", "published-inputs", "all",
  ] {
    refuse("qualification: unsupported cohort", 2)
  }
  let rest: List[Str] = if argv.len() > 1 { argv[1..] } else { [] }
  var backend = ""
  var case_name = ""
  var index = 0
  while index < rest.len() {
    let argument = rest[index]
    if argument == "--backend" {
      if rest.len() - index < 2 or backend != "" {
        exit 2
      }
      backend = rest[index + 1]
      index += 2
    } else if argument == "--case" {
      if rest.len() - index < 2 or case_name != "" {
        exit 2
      }
      case_name = rest[index + 1]
      index += 2
    } else {
      refuse(f"qualification: unknown argument: {argument}", 2)
    }
  }
  if backend != "linux" and backend != "asterinas" and backend != "both" {
    refuse("qualification: select --backend linux, asterinas, or both", 2)
  }
  let extra = e"ASTERINAS_EXTRA_PACKAGES" ?? { |_|
    "ntpd-rs oxish oxish-client"
  }
  env ({ASTERINAS_EXTRA_PACKAGES: extra}) {
    run_cohort(repo_root, host_xsh, cohort, backend, case_name)
  }
}

main()
