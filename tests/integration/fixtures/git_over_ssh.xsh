##! Clone and push with git over the installed `ssh`, with keys from the installed `oxish-keygen`, against a server this program starts on loopback.
##! It runs in a guest beside the unpacked ssh-build release and uses only defaults: git finds `ssh`, and `ssh` finds its key and known_hosts below HOME.

const PORT = 3078

proc main() {
  let home = env.path("HOME")?
  let work = fp"{home}/git-over-ssh"
  work.mkdir()
  work.chmod(0o700)
  let bin = fp"{work}/bin"
  bin.mkdir()
  for name in ["oxish-server", "oxish-session"] {
    fs.install(fp"{process.script_path()?.parent()}/oxish/bin/{name}", fp"{bin}/{name}", 0o755)
  }
  let client = process.which("ssh")?
  guard client == p"/usr/bin/ssh" else { fail f"ssh is {client}" }
  let keygen = process.which("oxish-keygen")?
  guard keygen == p"/usr/bin/oxish-keygen" else { fail f"oxish-keygen is {keygen}" }

  let user_home = fp"{work}/home"
  let settings = fp"{user_home}/.ssh"
  settings.mkdir()
  settings.chmod(0o700)
  let known_hosts = fp"{settings}/known_hosts"
  let _ = run.text $keygen "-f" fp"{settings}/id_ed25519" "-C" drill
  let _ = run.text $keygen "-f" fp"{work}/host" "-C" host
  let host_key = fp"{work}/host.pub".read_text()?
  let user_key = fp"{settings}/id_ed25519.pub".read_text()?
  fp"{work}/authorized_keys".write(f"git-access=\"write\" {user_key}", mode: 0o600)
  run git init "--quiet" "--bare" "-b" main fp"{work}/srv/app.git"

  let log = fp"{work}/server.log"
  let server = spawn process.command_argv(fp"{bin}/oxish-server", ["oxish-server", "-p", f"{PORT}", "--host-key-file", f"{work}/host", "--repo-root", f"{work}/srv", "--git-dir", "/usr/bin", "--authorized-keys", f"{work}/authorized_keys"], work, {PATH: "/usr/bin:/bin"}, stdout: log, stderr: log)?
  defer { let _ = server.cancel(signal: "TERM", kill_after: 5s) }
  wait until (process.port(PORT)? |> count()) > 0 within 10s every 100ms
  let remote = f"ssh://git@127.0.0.1:{PORT}/app.git"

  env ({
    HOME: user_home,
    SSH_AUTH_SOCK: "",
    GIT_AUTHOR_NAME: "Drill",
    GIT_AUTHOR_EMAIL: "drill@example.invalid",
    GIT_COMMITTER_NAME: "Drill",
    GIT_COMMITTER_EMAIL: "drill@example.invalid",
  }) {
    let unknown = run.capture --text git ls-remote $remote
    guard ! unknown.status.ok and "known_hosts" in unknown.stderr else { fail f"an unknown host key was not refused: {unknown.stderr}" }

    known_hosts.write(f"[127.0.0.1]:{PORT} {host_key}")
    let first = run.capture --text git clone "--quiet" $remote fp"{work}/one"
    guard first.status.ok else { fail f"git clone failed: {first.stderr}; server: {log.read_text()?}" }
    fp"{work}/one/file".write("pushed over ssh\n")
    run git "-C" fp"{work}/one" add file
    run git "-C" fp"{work}/one" commit "--quiet" "-m" "add file"
    run git "-C" fp"{work}/one" push "--quiet" origin "HEAD:main"
    run git clone "--quiet" $remote fp"{work}/two"
    guard fp"{work}/two/file".read_text()? == "pushed over ssh\n" else { fail "the second clone lacks the pushed file" }

    known_hosts.write(f"[127.0.0.1]:{PORT} {user_key}")
    let changed = run.capture --text git ls-remote $remote
    guard ! changed.status.ok and "host key mismatch" in changed.stderr else { fail f"a changed host key was not refused: {changed.stderr}" }
  }
  print --flush f"clone, push and clone again through {client} as uid {unix.id()?.euid}; unknown and changed host keys are refused"
}
