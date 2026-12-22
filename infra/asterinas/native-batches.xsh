##! Run native XSH test modules in Firecracker or Linux reference guest batches. Usage: xsh infra/asterinas/native-batches.xsh -- asterinas|linux MODULES_FILE BATCH_SIZE BUDGET_SECONDS RESULT_DIR
use cancellable
use setup_inputs

const USAGE = "usage: native-batches.xsh asterinas|linux MODULES_FILE BATCH_SIZE BUDGET_SECONDS RESULT_DIR"
const POSITIVE = rx"^[1-9][0-9]*$"
const ANSI = rx"\x1b\[[0-9;]*m"
const COMPLETION = rx"^LAPUTA_ASTERINAS_TEST_(OK|FAILED xsh-test)"
const START_PREFIX = "LAPUTA_ASTERINAS_XSH_TEST_START "

proc refuse(message: Str, code: Int) [io, error] {
  io.write_stderr(f"{message}\n")
  io.flush_stderr()
  exit code
}

proc append_text(path: Path, text: Str) [fs, error] {
  let existing = if let Ok(value) = path.read_text() { value } else { "" }
  path.write(existing + text)
}

proc environment_with(overrides: Map[Str, Str]) [env, error] -> Result[Map[Str, Bytes], Error] {
  var merged: Map[Str, Bytes] = {}
  for {name, value} in env.entries()? {
    merged[name.decode_lossy()] = value
  }
  for {key, value} in overrides {
    merged[key] = bytes.from_text(value)
  }
  Ok(merged)
}

proc capture_env(argv: List[Str], environment: Map[Str, Bytes], work: Path) [fs, process, env, time, error] -> Result[Str, Error] {
  let directory = fs.tempdir_in(work)?
  let output = fp"{directory.host_path()?}/stdout"
  let code = cancellable.run_container(
    "",
    argv,
    stdout: output,
    clear_environment: true,
    environment: environment,
  )?
  let text = if output.exists()? { setup_inputs.strip_newlines(output.read_bytes()?.decode_lossy()) } else { "" }
  match directory.close() {
    Ok(_) => {}
    Err(_) => {}
  }
  exit code unless code == 0
  Ok(text)
}

proc plain_console(path: Path) [fs, error] -> Result[Str, Error] {
  let data = if let Ok(bytes) = path.read_bytes() { bytes } else { bytes.from_text("") }
  let text = ANSI.replace(data.decode_lossy(), with: "").replace("\r", with: "")
  Ok(text)
}

proc started_modules(plain: Str, path: Path) [fs, error] -> Result[List[Str], Error] {
  var lines: List[Str] = []
  if plain != "" {
    let parts = plain.split("\n")
    let count = if plain.ends_with("\n") { parts.len() - 1 } else { parts.len() }
    for index in range(count) {
      let line = parts[index]
      if line.starts_with(START_PREFIX) {
        lines += [line[START_PREFIX.byte_len()..]]
      }
    }
  }
  let text = if lines.is_empty() { "" } else { lines.join("\n") + "\n" }
  path.write(text)
  setup_inputs.mapfile_lines(path)?
}

proc completed(plain: Str) -> Bool {
  if plain == "" { return false }
  for line in plain.split("\n") {
    return true when COMPLETION.matches(line)
  }
  false
}

proc now_seconds() -> Int {
  time.now() / 1000
}

proc main() [fs, process, env, io, time, error] {
  cancellable.install()
  let repo_root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  let argv = args
  if argv.len() != 5 {
    refuse(USAGE, 2)
  }
  let backend = argv[0]
  let modules_file = fp"{argv[1]}"
  let batch_size_text = argv[2]
  let budget_text = argv[3]
  let result_input = fp"{argv[4]}"
  if backend != "asterinas" and backend != "linux" {
    refuse(f"native-batches: unknown backend: {backend}", 2)
  }
  let module_size = match fs.stat(modules_file, follow_symlinks: true) {
    Ok(entry) => entry.size
    Err(_) => 0
  }
  if module_size <= 0 {
    refuse(f"native-batches: module list is missing or empty: {argv[1]}", 2)
  }
  if !POSITIVE.matches(batch_size_text) or !POSITIVE.matches(budget_text) {
    refuse("native-batches: batch size and budget must be positive integers", 2)
  }
  let batch_size = batch_size_text.parse_int() ?? 0
  let budget_seconds = budget_text.parse_int() ?? 0

  let output = fp"{repo_root}/.out/asterinas-firecracker"
  let tmp = fp"{repo_root}/.work/tmp"
  let environment = environment_with({TMPDIR: f"{tmp}"})?
  tmp.mkdir(parents: true)?
  result_input.mkdir(parents: true)?
  let result_dir = result_input.resolve()?
  if (result_dir / "batches.tsv").exists()? {
    refuse(f"native-batches: result directory already holds a run: {result_dir}", 2)
  }
  let bundle = fp"{output}/current".resolve()?
  let manifest_ok = match json.read(bundle / "manifest.json") {
    Ok(document) => match json.get(document, ["guest_tests", "xsh_corpus"]) {
      Ok(value) => value != null
      Err(_) => false
    }
    Err(_) => false
  }
  if !manifest_ok {
    refuse("native-batches: the current bundle has no XSH test corpus; run XSH_TEST=MODULE make asterinas-build first", 1)
  }
  let dev_version = setup_inputs.read_or_empty(fp"{repo_root}/asterinas/DOCKER_IMAGE_VERSION")?
  let dev_image = capture_env(
    ["docker", "image", "inspect", "--format", "{{.Id}}", f"asterinas/dev:{dev_version}"],
    environment,
    tmp,
  )?
  let host_xsh = f"{repo_root}/.out/host/x86_64/xsh"
  var runtime_root = result_dir / "root.ext2"
  if backend == "asterinas" {
    let config = json.read(bundle / "firecracker.json")?
    let configured = json.get(config, ["drives", 0, "path_on_host"])?.require(Str)?
    runtime_root = fp"{configured}"
    runtime_root.parent().mkdir(parents: true)?
  } else {
    let configured_package = env.get_or("LAPUTA_LINUX_KERNEL_PACKAGE", "")?
    let linux_package = if configured_package == "" {
      f"{output}/linux-package.tar.gz"
    } else {
      configured_package
    }
    let status = cancellable.run_container(
      "",
      [host_xsh, f"{repo_root}/infra/asterinas/linux-reference.xsh", "--", linux_package, f"{result_dir}/linux-reference"],
      clear_environment: true,
      environment: environment,
    )?
    exit status unless status == 0
  }

  var pending = setup_inputs.mapfile_lines(modules_file)?
  (result_dir / "interrupted.txt").write("")
  let deadline = now_seconds() + budget_seconds
  var batch = 0
  while !pending.is_empty() {
    if now_seconds() >= deadline {
      io.write_stderr(f"native-batches: budget reached with {pending.len()} modules unstarted\n")
      io.flush_stderr()
      break
    }
    batch += 1
    let take = if batch_size < pending.len() { batch_size } else { pending.len() }
    let batch_modules = pending[0..take]
    let modules_path = result_dir / f"{batch}.modules"
    modules_path.write(batch_modules.join("\n") + "\n")
    let selection = batch_modules.join(" ")
    let console = result_dir / f"{batch}.console.log"
    let command_log = result_dir / f"{batch}.console.log.command"
    (bundle / "laputa-root.ext2").copy(to: runtime_root, overwrite: true)?
    setup_inputs.make_writable(runtime_root)?
    let inject_status = cancellable.run_container(
      "",
      [
        host_xsh, f"{repo_root}/infra/asterinas/inject-guest-file.xsh", "--",
        f"{runtime_root}", f"{modules_path}", "usr/lib/asterinas/xsh-test.selection", dev_image,
      ],
      stdout: p"/dev/null",
      clear_environment: true,
      environment: environment,
    )?
    exit inject_status unless inject_status == 0
    let started_at = now_seconds()
    var status = 0
    if backend == "asterinas" {
      var polls = 1500 * take
      if polls > 15000 { polls = 15000 }
      let code = cancellable.run_container(
        "",
        [
          host_xsh, f"{repo_root}/infra/asterinas/run-test-vm.xsh", "--",
          f"{output}/bin/firecracker", f"{bundle}/firecracker.json",
          f"{console}", f"{console}.firecracker", selection, f"{polls}",
        ],
        stdout: command_log,
        stderr: command_log,
        clear_environment: true,
        environment: environment,
      )?
      status = code
    } else {
      let linux_environment = environment_with({
        TMPDIR: f"{tmp}",
        XSH_MODULE_PATH: f"{repo_root}",
      })?
      let code = cancellable.run_container(
        "",
        [
          host_xsh, f"{repo_root}/infra/asterinas/run-linux.xsh", "--",
          f"{result_dir}/linux-reference/linux-kernel", f"{result_dir}/linux-reference/linux-initramfs.cpio.gz",
          f"{runtime_root}", f"{console}", f"{console}.qemu", selection, "3000", "4096",
        ],
        stdout: command_log,
        stderr: command_log,
        clear_environment: true,
        environment: linux_environment,
      )?
      status = code
    }
    let elapsed = now_seconds() - started_at
    append_text(result_dir / "batches.tsv", f"{batch}\t{take}\t{status}\t{elapsed}\n")
    let plain = plain_console(console)?
    let plain_path = fp"{console}.plain"
    plain_path.write(plain)
    let started_path = result_dir / f"{batch}.started"
    var started = started_modules(plain, started_path)?
    if started.is_empty() {
      io.write_stderr(f"native-batches: batch {batch} started no module; see {command_log}\n")
      io.flush_stderr()
      exit 1
    }
    if !completed(plain) {
      let last = started[started.len() - 1]
      started = started[0..started.len() - 1]
      if started.is_empty() {
        append_text(result_dir / "interrupted.txt", f"{last}\n")
        started = [last]
      }
    }
    var next: List[Str] = []
    for module in pending {
      if !(module in started) {
        next += [module]
      }
    }
    pending = next
  }
  (result_dir / "unstarted.txt").write(pending.join("\n") + "\n")
  for entry in fs.children(result_dir, ordered: true)? {
    if !entry.name.starts_with(".") and entry.name.ends_with(".console.log.plain") {
      entry.path.remove()
    }
  }
}

main()
