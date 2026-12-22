##! Run the ext2 storage recovery cohort on Asterinas and the Linux reference. Usage: xsh infra/asterinas/storage-cohort.xsh -- linux|asterinas|both CASE
use cancellable
use cpu_budget

const USAGE = "usage: storage-cohort.xsh linux|asterinas|both CASE"
const CASES = ["dirty", "full", "unclean", "corrupt"]
const BIG_IMAGE_MIB = 256
const SMALL_IMAGE_MIB = 16
const PREPARE_IMAGE_MIB = 32
const ANSI = rx"\x1b\[[0-9;]*m"

type Context = {
  repo_root: Path,
  output: Path,
  host_xsh: Str,
  bundle: Path,
  dev_image: Str,
  memory_mib: Str,
  regression: Path,
  witness_source: Path,
  linux_package: Str,
}

proc refuse(message: Str, code: Int) [error, io] {
  io.write_stderr(f"{message}\n")
  io.flush_stderr()
  exit code
}

proc fail_case(message: Str) [error, io] {
  io.write_stderr(f"qualification: {message}\n")
  io.flush_stderr()
}

proc note(message: Str) [error, io] {
  print f"qualification: {message}"
}

pure strip_newlines(text: Str) -> Str {
  var end = text.byte_len()
  while end > 0 and text.byte_slice(end - 1, 1) == "\n" {
    end -= 1
  }

  text[0..end]
}

proc capture_text(argv: List[Str]) [process, error, io] -> Result[Str, Error] {
  let out = run.capture --text @argv
  if ! out.status.ok {
    io.write_stderr(out.stderr)
    io.flush_stderr()
    exit out.status.shell_code()?
  }

  strip_newlines(out.stdout)
}

proc cat_or_empty(path: Path) [process, error, io] -> Result[Str, Error] {
  let argv = ["cat", f"{path}"]
  let out = run.capture --text @argv
  if ! out.status.ok {
    io.write_stderr(out.stderr)
    io.flush_stderr()
  }

  strip_newlines(out.stdout)
}

proc run_must(argv: List[Str]) [process, error, io] {
  let status = run.status @argv ?
  exit status.shell_code()? unless status.ok
}

proc read_text_or_empty(path: Path) [fs, error] -> Result[Str, Error] {
  if let Ok(data) = path.read_bytes() { data.decode_lossy() } else { "" }
}

proc run_logged(argv: List[Str], log: Path) [fs, process, error, io] -> Result[Int, Error] {
  let command = process.command_argv(argv[0], argv, stdout: log, stderr: log)
  let status = process.run(command)?
  Ok(status.shell_code()?)
}

proc superblock_word(path: Path, offset: Int) [process, error, io] -> Result[Str, Error] {
  let argv = ["od", "-An", "-tu2", "-N2", "-j", f"{1024 + offset}", f"{path}"]
  let value = capture_text(argv)?
  value.replace(" ", with: "")
}

proc word_u4(path: Path, offset: Int) [process, error, io] -> Result[Str, Error] {
  let argv = ["od", "-An", "-tu4", "-N4", "-j", f"{1024 + offset}", f"{path}"]
  let value = capture_text(argv)?
  value.replace(" ", with: "")
}

proc superblock_state(path: Path) [process, error, io] -> Result[Str, Error] {
  superblock_word(path, 58)
}

proc superblock_mount_count(path: Path) [process, error, io] -> Result[Str, Error] {
  superblock_word(path, 52)
}

proc image_digest(path: Path) [process, error, io] -> Result[Str, Error] {
  let out = capture_text(["sha256sum", f"{path}"])?
  let fields = out.words()
  if fields.is_empty() { "" } else { fields[0] }
}

proc make_image(path: Path, mib: Int) [process, error, io] {
  run_must(["rm", "-f", f"{path}"])
  run_must(["truncate", "-s", f"{mib}M", f"{path}"])
  run_must(["mke2fs", "-q", "-t", "ext2", "-b", "4096", "-F", f"{path}"])
}

proc compile_witness(
  ctx: Context,
  side: Str,
  directory: Path,
) [fs, process, env, time, error, io] -> Result[Bool, Error] {
  run_must(["mkdir", "-p", f"{directory}"])
  let cpus = env.get_or("CPU_SLOT_CPUS", "")?
  var docker_args = [
    "run",
    "--rm",
    "--pull",
    "never",
    "--platform",
    "linux/amd64",
    "--network",
    "none",
    "--entrypoint",
    "/usr/bin/gcc",
    "--mount",
    f"type=bind,src={ctx.regression},dst=/regression,readonly",
    "--mount",
    f"type=bind,src={directory},dst=/out",
    ctx.dev_image,
    "-Wall",
    "-Werror",
    "-static",
    "-pthread",
  ]
  if side == "asterinas" {
    docker_args += ["-D__asterinas__"]
  }

  docker_args += ["-o", "/out/witness", f"/regression/storage/{ctx.witness_source.basename()}"]
  let final_args = cpu_budget.docker_args(docker_args, cpus)
  let argv = ["docker", @final_args]
  let status = cancellable.run_container("", argv)?
  status == 0
}

proc inject_case(
  ctx: Context,
  directory: Path,
  witness: Path,
  mode: Str,
) [fs, process, time, error, io] -> Result[Bool, Error] {
  run_must(["rm", "-rf", f"{directory}/root"])
  run_must(["mkdir", "-p", f"{directory}/root"])
  run_must(["cp", f"{ctx.bundle}/laputa-root.ext2", f"{directory}/root/root.ext2"])
  run_must(["chmod", "u+w", f"{directory}/root/root.ext2"])
  fp"{directory}/root/storage.mode".write(f"{mode}\n")
  fp"{directory}/root/witness.name".write(f"storage-{mode}\n")
  let root = f"{directory}/root/root.ext2"
  let inject = f"{ctx.repo_root}/infra/asterinas/inject-guest-file.xsh"
  let first = cancellable.run_container(
    "",
    [
      ctx.host_xsh,
      inject,
      "--",
      root,
      f"{witness}",
      "usr/lib/asterinas/witness",
      ctx.dev_image,
    ],
    stdout: p"/dev/null",
  )?
  return false when first != 0
  let second = cancellable.run_container(
    "",
    [
      ctx.host_xsh,
      inject,
      "--",
      root,
      f"{directory}/root/witness.name",
      "usr/lib/asterinas/witness.name",
      ctx.dev_image,
    ],
    stdout: p"/dev/null",
  )?
  return false when second != 0
  let third = cancellable.run_container(
    "",
    [
      ctx.host_xsh,
      inject,
      "--",
      root,
      f"{directory}/root/storage.mode",
      "usr/lib/asterinas/storage.mode",
      ctx.dev_image,
    ],
    stdout: p"/dev/null",
  )?
  third == 0
}

proc run_vm(
  ctx: Context,
  side: Str,
  base: Path,
  directory: Path,
  state: Str,
  kill_marker: Str,
  timeout: Int,
) [fs, process, env, time, error, io] -> Result[Bool, Error] {
  let root = f"{directory}/root/root.ext2"
  let console = f"{directory}/console.log"
  let backend_log = f"{directory}/vmm.log"
  let runner_log = f"{directory}/runner.log"
  let storage_vm = f"{ctx.repo_root}/infra/asterinas/run-storage-vm.xsh"
  var argv = []
  if side == "asterinas" {
    let config = f"{directory}/firecracker.json"
    let jaq_args = [
      "jaq",
      "--arg",
      "root",
      root,
      "--arg",
      "state",
      state,
      r""".drives[0].path_on_host = $root | .drives += [{drive_id: "storage-state", path_on_host: $state, is_root_device: false, is_read_only: false}]""",
      f"{ctx.bundle}/firecracker.json",
    ]
    let config_command = process.command_argv(jaq_args[0], jaq_args, stdout: fp"{config}")
    let _ = process.run(config_command)?
    argv = [
      "env",
      f"XSH_MODULE_PATH={ctx.repo_root}",
      ctx.host_xsh,
      storage_vm,
      "--",
      "firecracker",
      f"{ctx.output}/bin/firecracker",
      config,
      "",
      "",
      root,
      state,
      console,
      backend_log,
      kill_marker,
      f"{timeout}",
      "--memory-mib",
      ctx.memory_mib,
    ]
  } else {
    argv = [
      "env",
      f"XSH_MODULE_PATH={ctx.repo_root}",
      ctx.host_xsh,
      storage_vm,
      "--",
      "qemu",
      "",
      "",
      f"{base}/linux-reference/linux-kernel",
      f"{base}/linux-reference/linux-initramfs.cpio.gz",
      root,
      state,
      console,
      backend_log,
      kill_marker,
      f"{timeout}",
      "--memory-mib",
      ctx.memory_mib,
    ]
  }

  let status = cancellable.run_container("", argv, stdout: fp"{runner_log}", stderr: fp"{runner_log}")?
  status == 0
}

proc classify(source: Path, directory: Path, label: Str) [fs, process, error, io] -> Result[Str, Error] {
  let checked = f"{directory}/{label}-check.img"
  let repaired = f"{directory}/{label}-repair.img"
  run_must(["cp", f"{source}", checked])
  let rc = run_logged(["e2fsck", "-fn", checked], fp"{directory}/{label}-fn.log")?
  return "clean" when rc == 0
  run_must(["cp", f"{source}", repaired])
  let rc2 = run_logged(["e2fsck", "-fy", repaired], fp"{directory}/{label}-fy.log")?
  if rc2 == 1 or rc2 == 2 {
    let rc3 = run_logged(["e2fsck", "-fn", repaired], fp"{directory}/{label}-recheck.log")?
    return "unrecoverable" when rc3 != 0
    return "repaired"
  }

  "unrecoverable"
}

proc storage_lines(console: Path) [fs, error] -> Result[Str, Error] {
  let cleaned = ANSI.replace(read_text_or_empty(console)?, with: "").replace("\r", with: "")
  var kept = [
    line
    for line in cleaned.split("\n")
    if line.starts_with("STORAGE_") and ! line.starts_with("STORAGE_WRITING ")
  ]
  kept.join("\n") + (if kept.is_empty() { "" } else { "\n" })
}

proc append_storage_lines(console: Path, transcript: Path) [fs, error] {
  let existing = if let Ok(value) = transcript.read_text() { value } else { "" }
  transcript.write(existing + storage_lines(console)?)
}

pure normalize_transcript(case_name: Str, text: Str) -> Str {
  return text when case_name != "full" and case_name != "corrupt"
  let prefix = if case_name == "full" { "STORAGE_FULL_DONE " } else { "STORAGE_CORRUPT_REFUSED " }
  let replacement = if case_name == "full" { "STORAGE_FULL_DONE" } else { "STORAGE_CORRUPT_REFUSED" }
  let out: List[Str] = collect {
    for line in text.split("\n") {
      if line.starts_with(prefix) {
        yield replacement
      } else {
        yield line
      }
    }
  }
  out.join("\n")
}

proc require_console(directory: Path, marker: Str) [fs, error, io] -> Result[Bool, Error] {
  let console = f"{directory}/console.log"
  return true when marker in read_text_or_empty(fp"{console}")?
  fail_case(f"missing guest marker {marker} in {console}")
  false
}

proc has_exact_line(path: Path, needle: Str) [fs, error] -> Result[Bool, Error] {
  for line in read_text_or_empty(path)?.split("\n") {
    return true when line == needle
  }

  false
}

proc last_line_with_prefix(path: Path, prefix: Str) [fs, error] -> Result[Str, Error] {
  var found = ""
  for line in read_text_or_empty(path)?.split("\n") {
    if line.starts_with(prefix) {
      found = ANSI.replace(line.replace("\r", with: ""), with: "")
    }
  }

  found
}

pure replace_first(text: Str, needle: Str, replacement: Str) -> Str {
  let index = text.find(needle)
  guard let start = index else {
    return text
  }
  text[0..start] + replacement + text[start + needle.byte_len()..]
}

pure int_value(text: Str) -> Int {
  text.trim().parse_int() ?? 0
}

proc verify_payload(
  ctx: Context,
  side: Str,
  base: Path,
  boot: Path,
  witness: Path,
  state: Path,
  expected: Str,
  logs: Path,
) [fs, process, env, time, error, io] -> Result[Bool, Error] {
  run_must(["mkdir", "-p", f"{boot}"])
  if ! inject_case(ctx, boot, witness, "verify") {
    fail_case(f"could not stage the {side} verify guest")
    return false
  }

  let mounts_before = superblock_mount_count(state)? |> int_value(_)
  let valid_before = int_value(superblock_state(state)?) % 2
  if ! run_vm(ctx, side, base, boot, f"{state}", "", 900) {
    fail_case(f"verify guest failed on {side}")
    return false
  }

  return false unless require_console(boot, "STORAGE_VERIFY_OK")
  let actual = last_line_with_prefix(fp"{boot}/console.log", "STORAGE_VERIFY ")?
  if actual != expected {
    fail_case(f"{side} verify mismatch: expected '{expected}', got '{actual}'")
    return false
  }

  let rc = run_logged(["e2fsck", "-fn", f"{state}"], fp"{logs}/verify-fn.log")?
  if rc != 0 {
    fail_case(f"{side} verify image is not clean after unmount (e2fsck {rc})")
    return false
  }

  let state_word = superblock_state(state)? |> int_value(_)
  let valid_after = state_word % 2
  if valid_after != valid_before {
    fail_case(f"{side} verify image changed its clean-unmount flag (was {valid_before}, now {valid_after})")
    return false
  }

  let mounts_after = superblock_mount_count(state)? |> int_value(_)
  if mounts_after != mounts_before + 1 {
    fail_case(f"{side} mount count did not advance from {mounts_before} to {mounts_after}")
    return false
  }

  true
}

proc run_dirty(ctx: Context, side: Str, base: Path) [fs, process, env, time, error, io] -> Result[Bool, Error] {
  let directory = fp"{base}/dirty"
  let transcript = fp"{directory}/transcript"
  run_must(["mkdir", "-p", f"{directory}"])
  transcript.write("")
  let state = fp"{directory}/state.img"
  make_image(state, BIG_IMAGE_MIB)
  if ! inject_case(ctx, directory, fp"{base}/witness", "stage") {
    fail_case(f"could not stage the {side} dirty guest")
    return false
  }

  let mounts_before = superblock_mount_count(state)? |> int_value(_)
  if ! run_vm(ctx, side, base, directory, f"{state}", "STORAGE_WRITING 0", 900) {
    fail_case(f"dirty guest did not reach its write marker on {side}")
    return false
  }

  append_storage_lines(fp"{directory}/console.log", transcript)
  return false unless require_console(directory, "STORAGE_SYNCED")
  if ! has_exact_line(fp"{directory}/runner.log", "STORAGE_VMM_KILLED") {
    fail_case(f"dirty guest VMM was not killed on {side}")
    return false
  }

  let payload_line = last_line_with_prefix(fp"{directory}/console.log", "STORAGE_PAYLOAD ")?
  if payload_line == "" {
    fail_case(f"dirty guest printed no payload identity on {side}")
    return false
  }

  let state_word = superblock_state(state)? |> int_value(_)
  if state_word % 2 != 0 {
    fail_case(f"dirty image is still marked clean on {side} (state {state_word})")
    return false
  }

  let mounts_after = superblock_mount_count(state)? |> int_value(_)
  if mounts_after != mounts_before + 1 {
    fail_case(f"{side} dirty mount count did not advance from {mounts_before} to {mounts_after}")
    return false
  }

  let class = classify(state, directory, "dirty")?
  fp"{directory}/classification".write(f"{class}\n")
  if class == "unrecoverable" {
    fail_case(f"dirty shutdown was unrecoverable on {side}; see {directory}/dirty-fn.log")
    return false
  }

  let source = if class == "repaired" { fp"{directory}/dirty-repair.img" } else { state }
  let expected = replace_first(payload_line, "STORAGE_PAYLOAD", "STORAGE_VERIFY")
  if ! verify_payload(ctx, side, base, fp"{directory}/verify", fp"{base}/witness", source, expected, directory) {
    return false
  }

  append_storage_lines(fp"{directory}/verify/console.log", transcript)
  note(f"storage dirty passed for {side} ({class})")
  true
}

proc run_full(ctx: Context, side: Str, base: Path) [fs, process, env, time, error, io] -> Result[Bool, Error] {
  let directory = fp"{base}/full"
  let transcript = fp"{directory}/transcript"
  run_must(["mkdir", "-p", f"{directory}"])
  transcript.write("")
  let state = fp"{directory}/state.img"
  make_image(state, SMALL_IMAGE_MIB)
  if ! inject_case(ctx, directory, fp"{base}/witness", "full") {
    fail_case(f"could not stage the {side} full guest")
    return false
  }

  let mounts_before = superblock_mount_count(state)? |> int_value(_)
  if ! run_vm(ctx, side, base, directory, f"{state}", "", 900) {
    fail_case(f"full guest failed on {side}")
    return false
  }

  append_storage_lines(fp"{directory}/console.log", transcript)
  return false unless require_console(directory, "STORAGE_FULL_ENOSPC 28")
  return false unless require_console(directory, "STORAGE_FULL_DONE")
  let payload_line = last_line_with_prefix(fp"{directory}/console.log", "STORAGE_PAYLOAD ")?
  if payload_line == "" {
    fail_case(f"full guest printed no payload identity on {side}")
    return false
  }

  let rc = run_logged(["e2fsck", "-fn", f"{state}"], fp"{directory}/full-fn.log")?
  if rc != 0 {
    fail_case(f"filesystem-full volume is not clean on {side} (e2fsck {rc})")
    return false
  }

  let state_word = superblock_state(state)? |> int_value(_)
  if state_word % 2 == 0 {
    fail_case(f"filesystem-full volume is not marked clean on {side} (state {state_word})")
    return false
  }

  let mounts_after = superblock_mount_count(state)? |> int_value(_)
  if mounts_after != mounts_before + 1 {
    fail_case(f"{side} filesystem-full mount count did not advance from {mounts_before} to {mounts_after}")
    return false
  }

  let expected = replace_first(payload_line, "STORAGE_PAYLOAD", "STORAGE_VERIFY")
  if ! verify_payload(ctx, side, base, fp"{directory}/verify", fp"{base}/witness", state, expected, directory) {
    return false
  }

  append_storage_lines(fp"{directory}/verify/console.log", transcript)
  note(f"storage full passed for {side}")
  true
}

proc run_unclean(ctx: Context, side: Str, base: Path) [fs, process, env, time, error, io] -> Result[Bool, Error] {
  let directory = fp"{base}/unclean"
  let transcript = fp"{directory}/transcript"
  run_must(["mkdir", "-p", f"{directory}"])
  transcript.write("")
  let state = fp"{directory}/state.img"
  make_image(state, PREPARE_IMAGE_MIB)
  if ! inject_case(ctx, directory, fp"{base}/witness", "stage-clean") {
    fail_case(f"could not stage the {side} unclean guest")
    return false
  }

  let mounts_before = superblock_mount_count(state)? |> int_value(_)
  if ! run_vm(ctx, side, base, directory, f"{state}", "STORAGE_READY", 900) {
    fail_case(f"unclean guest did not reach its readiness marker on {side}")
    return false
  }

  append_storage_lines(fp"{directory}/console.log", transcript)
  return false unless require_console(directory, "STORAGE_SYNCED")
  return false unless require_console(directory, "STORAGE_READY")
  if ! has_exact_line(fp"{directory}/runner.log", "STORAGE_VMM_KILLED") {
    fail_case(f"unclean guest VMM was not killed on {side}")
    return false
  }

  let payload_line = last_line_with_prefix(fp"{directory}/console.log", "STORAGE_PAYLOAD ")?
  if payload_line == "" {
    fail_case(f"unclean guest printed no payload identity on {side}")
    return false
  }

  let state_word = superblock_state(state)? |> int_value(_)
  if state_word % 2 != 0 {
    fail_case(f"synced image is marked clean on {side} (state {state_word})")
    return false
  }

  let mounts_after = superblock_mount_count(state)? |> int_value(_)
  if mounts_after != mounts_before + 1 {
    fail_case(f"{side} unclean mount count did not advance from {mounts_before} to {mounts_after}")
    return false
  }

  let rc = run_logged(["e2fsck", "-fn", f"{state}"], fp"{directory}/unclean-fn.log")?
  if rc != 0 {
    fail_case(f"synced unclean image is not consistent on {side} (e2fsck {rc})")
    return false
  }

  let expected = replace_first(payload_line, "STORAGE_PAYLOAD", "STORAGE_VERIFY")
  if ! verify_payload(ctx, side, base, fp"{directory}/verify", fp"{base}/witness", state, expected, directory) {
    return false
  }

  append_storage_lines(fp"{directory}/verify/console.log", transcript)
  note(f"storage unclean passed for {side}")
  true
}

proc run_corrupt(ctx: Context, side: Str, base: Path) [fs, process, env, time, error, io] -> Result[Bool, Error] {
  let directory = fp"{base}/corrupt"
  let transcript = fp"{directory}/transcript"
  run_must(["mkdir", "-p", f"{directory}"])
  transcript.write("")
  let state = fp"{directory}/state.img"
  make_image(state, PREPARE_IMAGE_MIB)
  if ! inject_case(ctx, directory, fp"{base}/witness", "prepare") {
    fail_case(f"could not stage the {side} prepare guest")
    return false
  }

  let mounts_before = superblock_mount_count(state)? |> int_value(_)
  if ! run_vm(ctx, side, base, directory, f"{state}", "", 900) {
    fail_case(f"prepare guest failed on {side}")
    return false
  }

  append_storage_lines(fp"{directory}/console.log", transcript)
  return false unless require_console(directory, "STORAGE_PREPARED")
  let rc = run_logged(["e2fsck", "-fn", f"{state}"], fp"{directory}/prepare-fn.log")?
  if rc != 0 {
    fail_case(f"cleanly unmounted prepared image is not clean on {side} (e2fsck {rc})")
    return false
  }

  let state_word = superblock_state(state)? |> int_value(_)
  if state_word % 2 == 0 {
    fail_case(f"cleanly unmounted prepared image is not marked clean on {side} (state {state_word})")
    return false
  }

  let mounts_after = superblock_mount_count(state)? |> int_value(_)
  if mounts_after != mounts_before + 1 {
    fail_case(f"{side} prepared mount count did not advance from {mounts_before} to {mounts_after}")
    return false
  }

  let payload_line = last_line_with_prefix(fp"{directory}/console.log", "STORAGE_PAYLOAD ")?
  if payload_line == "" {
    fail_case(f"prepare guest printed no payload identity on {side}")
    return false
  }

  let corrupt = fp"{directory}/corrupt.img"
  run_must(["cp", f"{state}", f"{corrupt}"])
  let log_block_size = word_u4(corrupt, 24)? |> int_value(_)
  let first_data = word_u4(corrupt, 20)? |> int_value(_)
  var block_size = 1024
  for _ in range(log_block_size) {
    block_size *= 2
  }

  let group_table_offset = (first_data + 1) * block_size
  let seek = group_table_offset + 4
  let dd_argv = ["dd", f"of={corrupt}", "bs=1", f"seek={seek}", "conv=notrunc", "status=none"]
  let dd_command = process.command_argv(dd_argv[0], dd_argv, stdin: bytes.from_ints([255, 255, 255, 255])?)
  let dd_status = process.run(dd_command)?
  exit dd_status.shell_code()? unless dd_status.ok

  let digest_before = image_digest(corrupt)?
  if ! inject_case(ctx, fp"{directory}/corrupt-boot", fp"{base}/witness", "corrupt") {
    fail_case(f"could not stage the {side} corrupt guest")
    return false
  }

  if ! run_vm(ctx, side, base, fp"{directory}/corrupt-boot", f"{corrupt}", "", 900) {
    fail_case(f"corrupt guest failed on {side}")
    return false
  }

  append_storage_lines(fp"{directory}/corrupt-boot/console.log", transcript)
  if ! require_console(fp"{directory}/corrupt-boot", "STORAGE_CORRUPT_REFUSED") {
    if "STORAGE_CORRUPT_MOUNTED" in read_text_or_empty(fp"{directory}/corrupt-boot/console.log")? {
      fail_case(f"corrupt image was silently mounted writable on {side}")
    }

    return false
  }

  let digest_after = image_digest(corrupt)?
  if digest_after != digest_before {
    fail_case(f"corrupt mount attempt modified the image on {side}")
    return false
  }

  let class = classify(corrupt, directory, "corrupt")?
  fp"{directory}/classification".write(f"{class}\n")
  if class == "clean" {
    fail_case(f"deliberately corrupted image was classified clean on {side}")
    return false
  }

  if class == "repaired" {
    let expected = replace_first(payload_line, "STORAGE_PAYLOAD", "STORAGE_VERIFY")
    if ! verify_payload(
      ctx,
      side,
      base,
      fp"{directory}/verify",
      fp"{base}/witness",
      fp"{directory}/corrupt-repair.img",
      expected,
      directory,
    ) {
      return false
    }

    append_storage_lines(fp"{directory}/verify/console.log", transcript)
  }

  note(f"storage corrupt passed for {side} ({class})")
  true
}

proc main() [fs, process, env, time, error, io] {
  cancellable.install()
  let repo_root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  let argv = args
  if argv.len() != 2 {
    refuse(USAGE, 2)
  }

  let backend = argv[0]
  let selected = argv[1]
  var backends = []
  if backend == "linux" {
    backends = ["linux"]
  } else if backend == "asterinas" {
    backends = ["asterinas"]
  } else if backend == "both" {
    backends = ["linux", "asterinas"]
  } else {
    exit 2
  }

  if selected != "" and ! (selected in CASES) {
    refuse(f"qualification: unknown storage case: {selected}", 2)
  }

  let cases = if selected == "" { CASES } else { [selected] }

  let output = fp"{repo_root}/.out/asterinas-firecracker"
  let bundle = fp"{capture_text(["realpath", f"{output}/current"])?}"
  let host_xsh = f"{repo_root}/.out/host/x86_64/xsh"
  let image_version = cat_or_empty(fp"{repo_root}/asterinas/DOCKER_IMAGE_VERSION")?
  let dev_image = capture_text(["docker", "image", "inspect", "--format", "{{.Id}}", f"asterinas/dev:{image_version}"])?
  let memory_mib = capture_text(["jaq", "-r", ".\"machine-config\".mem_size_mib", f"{bundle}/firecracker.json"])?
  let regression = fp"{repo_root}/asterinas/test/initramfs/src/regression"
  let witness_source = fp"{regression}/storage/qualify.c"
  let package_env = env.get_or("LAPUTA_LINUX_KERNEL_PACKAGE", "")?
  let linux_package = if package_env == "" { f"{output}/linux-package.tar.gz" } else { package_env }
  let tmp = fp"{repo_root}/.work/tmp"
  run_must(["mkdir", "-p", f"{tmp}"])

  env ({TMPDIR: f"{tmp}"}) {
    let work = fp"{capture_text(["mktemp", "-d", f"{tmp}/storage.XXXXXXXX"])?}"
    var keep_work = false
    defer { work.remove() unless keep_work }
    var failed = false
    var passed = 0
    let ctx = Context(
      repo_root:,
      output:,
      host_xsh:,
      bundle:,
      dev_image:,
      memory_mib:,
      regression:,
      witness_source:,
      linux_package:,
    )

    for side in backends {
      let side_dir = fp"{work}/{side}"
      run_must(["mkdir", "-p", f"{side_dir}"])
      if ! compile_witness(ctx, side, fp"{side_dir}/bin") {
        fail_case(f"could not compile the storage witness for {side}")
        failed = true
        continue
      }

      run_must(["cp", f"{side_dir}/bin/witness", f"{side_dir}/witness"])
      if side != "asterinas" {
        let reference_status = cancellable.run_container(
          "",
          [
            host_xsh,
            f"{repo_root}/infra/asterinas/linux-reference.xsh",
            "--",
            linux_package,
            f"{side_dir}/linux-reference",
          ],
        )?
        if reference_status != 0 {
          fail_case(f"could not prepare the Linux reference for {side}")
          failed = true
          continue
        }
      }

      for case_name in cases {
        let ok = if case_name == "dirty" {
          run_dirty(ctx, side, side_dir)?
        } else if case_name == "full" {
          run_full(ctx, side, side_dir)?
        } else if case_name == "unclean" {
          run_unclean(ctx, side, side_dir)?
        } else {
          run_corrupt(ctx, side, side_dir)?
        }
        if ok {
          passed += 1
        } else {
          failed = true
        }
      }
    }

    if backend == "both" {
      for case_name in cases {
        let linux_transcript = fp"{work}/linux/{case_name}/transcript"
        let linux_size = if let Ok(entry) = linux_transcript.metadata() { entry.size } else { 0 }
        if linux_size == 0 {
          fail_case(f"{case_name} produced no Linux transcript")
          failed = true
          continue
        }

        let linux_normalized = fp"{work}/{case_name}-linux.transcript"
        let asterinas_normalized = fp"{work}/{case_name}-asterinas.transcript"
        linux_normalized.write(normalize_transcript(case_name, read_text_or_empty(linux_transcript)?))
        asterinas_normalized.write(
          normalize_transcript(
            case_name,
            read_text_or_empty(fp"{work}/asterinas/{case_name}/transcript")?,
          ),
        )
        let diff_argv = ["diff", "-u", f"{linux_normalized}", f"{asterinas_normalized}"]
        let diff_out = run.capture --bytes @diff_argv
        if ! diff_out.stdout.is_empty() {
          io.write_stderr_bytes(diff_out.stdout)
        }

        if ! diff_out.stderr.is_empty() {
          io.write_stderr_bytes(diff_out.stderr)
        }

        if ! diff_out.stdout.is_empty() or ! diff_out.stderr.is_empty() {
          io.flush_stderr()
        }

        if ! diff_out.status.ok {
          fail_case(f"{case_name} guest behavior differs between Linux and Asterinas")
          failed = true
        }
      }
    }

    if failed {
      keep_work = true
      io.write_stderr(f"qualification: storage failed; results kept in {work}\n")
      io.flush_stderr()
      exit 1
    }

    if passed <= 0 {
      keep_work = true
      io.write_stderr("qualification: storage ran no case\n")
      io.flush_stderr()
      exit 1
    }

    if env.get_or("LAPUTA_STORAGE_KEEP", "0")? == "1" {
      print f"qualification: storage evidence kept in {work}"
      keep_work = true
    } else {
      work.remove()
    }

    print f"qualification: storage passed {passed} cases for {backend}"
  }
}

main()
