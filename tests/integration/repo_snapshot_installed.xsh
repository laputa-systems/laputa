##! Installed-guest proof of signed repository snapshots against a local mirror:
##! accept, hold, advance, tamper rejection and rollback rejection across boots.
##!   xsh tests/integration/repo_snapshot_installed.xsh [MIRROR_BINARY]
use maintained_guest

const supervised_flag = "--supervised"
const ok_marker = "LAPUTA_REPO_INSTALLED_OK"
const failed_marker = "LAPUTA_REPO_INSTALLED_FAILED"
const lifetime_seconds = 2592000

type Repository = {data: Path, port: Int, url: Str, signer: Path, seed: Bytes, key_file: Path, work: Path}

proc wait_owned(child: ProcessHandle, argv: List[Str], limit: Duration) {
  let status = maintained_guest.maintained_guest_wait_status(child, limit)?
  if status == null {
    let _ = process.kill_group(child.pid, "KILL")
    child.cancel(signal: "KILL")
    fail f"command timed out: {argv.join(" ")}"
  }
  if !status.ok {
    let _ = process.kill_group(child.pid, "KILL")
    fail f"command failed: {argv.join(" ")}"
  }
}

proc free_port() -> Result[Int] {
  let numbers = linux.net_constants()
  let fd = linux.socket(numbers.AF_INET, numbers.SOCK_STREAM)?
  defer unix.close_fd(fd)
  linux.bind(fd, {family: "inet", address: "127.0.0.1", port: 0})
  linux.getsockname(fd)?.port
}

proc random_seed() -> Result[Bytes] {
  let fd = unix.open_fd(p"/dev/urandom")?
  defer unix.close_fd(fd)
  unix.read_fd(fd, 32)?
}

proc http(work: Path, method: Str, url: Str, data: Path? = null, if_match = "") -> Result[Bytes] {
  var argv = ["curl", "-sS", "--fail", "-X", method, url]
  if if_match != "" {
    argv += ["-H", f"If-Match: {if_match}"]
  }
  if data != null {
    argv += ["--data-binary", f"@{data}"]
  }
  let body = fp"{work}/http.body"
  let status = process.run(process.command_argv(argv[0], argv, stdout: body, stderr: fp"{work}/http.stderr"))?
  if !status.ok {
    fail f"curl {method} {url} failed"
  }
  body.read_bytes()?
}

pure index_rows(version: Str) -> Str {
  let zeros = "0000000000000000000000000000000000000000000000000000000000000000"
  let ones = "1111111111111111111111111111111111111111111111111111111111111111"
  let name = f"zlib-{version}-1-0123456789ab"
  let fields = [
    "\"arch\": \"x86_64\"",
    "\"name\": \"zlib\"",
    f"\"ver\": \"{version}\"",
    "\"rel\": \"1\"",
    "\"deps\": []",
    "\"mkdeps_host\": []",
    "\"mkdeps_target\": []",
    f"\"sha256\": \"{zeros}\"",
    "\"size\": 7",
    f"\"tarball\": \"packages/x86_64/zlib/{name}.tar.gz\"",
    f"\"metadata\": \"metadata/x86_64/zlib/{name}-fedcba987654.json\"",
    f"\"metadata_sha256\": \"{ones}\"",
    "\"source_sha256\": \"\"",
    "\"metapackage\": false",
    "\"artifact_key\": \"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef\"",
    "\"proof_key\": \"fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210\"",
    f"\"proof\": \"proofs/x86_64/zlib/{name}-fedcba987654.json\"",
    f"\"proof_receipt_sha256\": \"{ones}\"",
  ]
  "[{" + fields.join(", ") + "}]"
}

type Signature = {public: Bytes, signature: Bytes}

proc sign(signer: Path, work: Path, seed: Bytes, metadata: Bytes) -> Result[Signature] {
  let output = fp"{work}/signer.out"
  let argv = [f"{signer}"]
  let child = spawn process.command_argv(argv[0], argv, stdin: bytes.concat([seed, metadata]), stdout: output, stderr: fp"{work}/signer.stderr")?
  wait_owned(child, argv, 30s)
  let result = output.read_bytes()?
  if result.len() != 96 {
    fail "fixture signer returned an invalid public key or signature"
  }
  Signature(public: result[..32], signature: result.slice(32))
}

proc start_mirror(binary: Path, repository: Repository) -> Result[ProcessHandle] {
  let argv = [f"{binary}", "--local", f"{repository.data}", "--listen", f"127.0.0.1:{repository.port}"]
  let server = spawn process.command_argv(argv[0], argv, stdout: p"/dev/null", stderr: fp"{repository.work}/mirror.log")?
  for _ in range(50) {
    return server when http(repository.work, "GET", f"{repository.url}/health") is Ok(_)
    time.sleep(200ms)
  }
  server.cancel(signal: "KILL")
  fail "mirror did not start"
}

proc stop_mirror(server: ProcessHandle) {
  let _ = process.kill(server.pid, "TERM")
  guard maintained_guest.maintained_guest_wait_status(server, 30s)? != null else {
    server.cancel(signal: "KILL")
    fail "mirror did not stop"
  }
}

proc put_index(repository: Repository, version: Str) -> Result[Str] {
  let body = fp"{repository.work}/index-{version}.json"
  body.write(index_rows(version))
  let url = f"{repository.url}/index.json"
  let response = net.request({url: url, method: "GET", timeout: 10s})?
  let tags = response.headers |> where .name.lower() == "etag"
  if tags.is_empty() or tags[0].value == "" {
    fail "mirror index response has no ETag"
  }
  let _ = http(repository.work, "PUT", url, body, tags[0].value)?
  http(repository.work, "GET", url)?.sha256().hex()
}

proc snapshot_dir(repository: Repository, public: Bytes, generation: Int, digest: Str) -> Result[Path] {
  let directory = fp"{repository.work}/snapshot-{generation}"
  directory.mkdir()
  let now = time.now() / 1000
  let text = f"laputa-repo-snapshot-v2\ngeneration {generation}\nissued-at {now - 600}\nexpires-at {now - 600 + lifetime_seconds}\nindex-sha256 {digest}\n"
  let metadata = bytes.from_text(text)
  fp"{directory}/snapshot.json".write(metadata)
  let signed = sign(repository.signer, repository.work, repository.seed, metadata)?
  if signed.public != public {
    fail "fixture signer changed the repository identity"
  }
  fp"{directory}/snapshot.sig".write(signed.signature)
  directory
}

proc publish(repository: Repository, public: Bytes, generation: Int, digest: Str) -> Result[Path] {
  let directory = snapshot_dir(repository, public, generation, digest)?
  let fixture = fp"{maintained_guest.maintained_guest_root()?}/tests/integration/fixtures/repo-snapshot-publish.xsh"
  let _ = maintained_guest.maintained_guest_run_xsh([
    f"{fixture}", "--", repository.url, f"{directory}", f"{repository.key_file}", f"{repository.work}/publish-work",
  ])?
  directory
}

proc watch_boot(console: Path, guest: ProcessHandle, expect: Str) {
  let deadline = time.monotonic()? + 300000000000
  loop {
    if time.monotonic()? >= deadline {
      fail f"timed out waiting for {expect}; inspect {console}"
    }
    let output = if console.exists() { console.read_bytes()? } else { b"" }
    if maintained_guest.maintained_guest_saw(output, failed_marker) {
      let at = regex.find_bytes(failed_marker, output)?[0].start
      let length = if output.len() - at < 300 { output.len() - at } else { 300 }
      let excerpt = output.slice(at, length).utf8() ?? f"inspect {console}"
      fail f"installed fetch failed: {excerpt}"
    }
    break when maintained_guest.maintained_guest_saw(output, f"{ok_marker} {expect}")
    if maintained_guest.maintained_guest_saw(output, "Kernel panic") {
      fail f"guest kernel panicked; inspect {console}"
    }
    time.sleep(1s)
  }
  maintained_guest.maintained_guest_wait_exit(guest, 60s)
}

proc boot(repository: Repository, expect: Str, serial: Int) {
  var argv = maintained_guest.maintained_guest_boot_argv(false)?
  for index in range(argv.len() - 1) {
    if argv[index] == "-append" {
      let tokens = argv[index + 1].split(" ") |> where { |token| token != "LAPUTA_MAINTAINED_PROOF_FLAG=1" }
      argv[index + 1] = tokens.join(" ")
      break
    }
  }
  let extra = f" LAPUTA_GENERATION_ID=current LAPUTA_BOOT_SERIAL={serial} XSH_MODULE_PATH=/usr/lib/pm LAPUTA_REPO_DRILL={expect} LAPUTA_REPO_URL=http://10.0.2.2:{repository.port}"
  let outputs = maintained_guest.maintained_guest_outputs()?
  let console = fp"{outputs}/repo-installed-{serial}.log"
  console.remove()
  let guest = maintained_guest.maintained_guest_launch(
    argv,
    console,
    fp"{outputs}/repo-installed-{serial}.qemu.log",
    extra_cmdline: extra,
  )?
  let outcome = try { watch_boot(console, guest, expect)? }
  guest.cancel(signal: "KILL")
  outcome?
  print f"PASS installed guest: {expect}"
}

proc exercise(repository: Repository, public: Bytes) {
  let gen1 = put_index(repository, "1")? |> publish(repository, public, 1, _)?
  let outputs = maintained_guest.maintained_guest_outputs()?
  fp"{outputs}/state.ext4".remove()
  maintained_guest.maintained_guest_ensure_state_image(outputs, apply_args: [public.base64()])
  boot(repository, "accept-1", 1)
  let digest_two = put_index(repository, "2")?
  boot(repository, "accept-1", 2)
  let _ = publish(repository, public, 2, digest_two)?
  boot(repository, "accept-2", 3)
  let signed_index = fp"{repository.data}/indexes/{digest_two}.json"
  let original = signed_index.read_text()?
  signed_index.write(original.replace("\"size\": 7", with: "\"size\": 8"))
  boot(repository, "reject-tamper", 4)
  signed_index.write(original)
  fp"{gen1}/snapshot.json".copy(to: fp"{repository.data}/snapshot.json", overwrite: true)
  fp"{gen1}/snapshot.sig".copy(to: fp"{repository.data}/snapshot.sig", overwrite: true)
  boot(repository, "reject-rollback", 5)
}

proc drill(mirror_binary: Path) {
  let root = maintained_guest.maintained_guest_root()?
  let work = fp"{root}/.work/repo-snapshot-installed"
  work.remove()
  work.mkdir()
  let target = fp"{root}/.work/tmp/repo-snapshot-fixture-signer-target"
  let build = [
    "cargo", "build", "--locked", "-j", "1", "-p", "repo-snapshot-fixture-signer", "--target-dir", f"{target}",
  ]
  let cargo = spawn process.command_argv(build[0], build, cwd: fp"{root}/mirror")?
  wait_owned(cargo, build, 900s)
  let data = fp"{work}/mirror-data"
  data.mkdir()
  let port = free_port()?
  let signer = fp"{target}/debug/repo-snapshot-fixture-signer"
  let seed = random_seed()?
  let public = sign(signer, work, seed, b"")?.public
  let key_file = fp"{work}/repo-snapshot-keys"
  key_file.write(public)
  let repository = Repository(data:, port:, url: f"http://127.0.0.1:{port}", signer:, seed:, key_file:, work:)
  let server = start_mirror(mirror_binary, repository)?
  let outcome = try { exercise(repository, public)? }
  stop_mirror(server)
  outcome?
}

# Every command the drill starts leads its own process group. The drill is
# stopped first so it cannot start another while those groups are collected.
proc stop_drill(drill_pid: Int) {
  process.kill(drill_pid, "STOP")
  for child in process.list()? |> where .parent_pid == drill_pid {
    let _ = process.kill_group(child.pid, "KILL")
  }
  process.kill(drill_pid, "KILL")
}

# XSH takes signal hooks only as top-level statements, which a file below an
# `xsht test` root cannot hold, so a supervising copy of this script catches INT
# and TERM, stops the drill and ends by the same signal.
proc supervise(argv: List[Str]) {
  unix.signal_setup(["INT", "TERM"])
  let interpreter = p"/proc/self/exe".readlink()?
  let command = [f"{interpreter}", f"{process.script_path()?}", "--", supervised_flag, @argv]
  let child = spawn process.command_argv(command[0], command)?
  var interrupted = null
  loop {
    for signal in unix.take_signals()? {
      interrupted = signal
      stop_drill(child.pid)
    }
    let done = maintained_guest.maintained_guest_wait_status(child, 200ms)?
    continue when done == null
    if interrupted != null {
      eprint "snapshot fixture interrupted; child processes stopped"
      io.flush_stderr()
      # XSH records, and does not deliver, a captured signal that a script sends
      # to itself, and an installed system's `kill` is an XSH script too. The
      # shell's own `kill` after exec starts from the default action.
      unix.exec(process.command_argv("sh", ["sh", "-c", "kill -s \"$1\" $$", "sh", interrupted]))
    }
    exit done.shell_code()?
  }
}

proc run_drill(argv: List[Str]) {
  let outcome = try {
    let binary = if argv.is_empty() {
      fp"{maintained_guest.maintained_guest_root()?}/mirror/target/debug/laputa-mirror"
    } else {
      path.absolute(fp"{argv[0]}")?
    }
    drill(binary)?
  }
  if let Err(problem) = outcome {
    eprint $problem.message
    exit 1
  }
}

proc main(...argv: List[Str]) {
  if !argv.is_empty() and argv[0] == supervised_flag {
    run_drill(argv[1..])?
  } else {
    supervise(argv)?
  }
}
