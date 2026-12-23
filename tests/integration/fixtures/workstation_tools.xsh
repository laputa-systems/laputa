##! Use the Workstation's interactive tools as the person at the desk would. tests/integration/workstation_tools.xsh puts this on a disk as drill.xsh.
##! Terminal programs run in a pane of an outer tmux server, which is their terminal.
const NIGHTLY = p"/usr/lib/rust-nightly"
const ESCAPE = "\u{1b}"

type Desk = {home: Path, program: Path}

proc report(name: Str, detail: Str) {
  print --flush f"LAPUTA_TOOLS_{name} {detail}"
}

proc pane_text(server: Str) -> Result[Str, Error] {
  run.text tmux "-L" $server capture-pane "-p"
}

proc wait_for_text(server: Str, wanted: Str) {
  var shown = ""
  for _ in range(100) {
    shown = pane_text(server)?
    return when wanted in shown
    time.sleep(100ms)
  }
  fail f"tmux server {server} never showed {wanted}: {shown}"
}

proc server_lives(server: Str) -> Result[Bool, Error] {
  let asked = run.capture --text tmux "-L" $server has-session
  asked.status.ok
}

proc wait_for_exit(server: Str) {
  wait until ! server_lives(server) within 20s every 100ms
}

# Start COMMAND, a shell command line, in the only pane of a new outer server.
proc open_terminal(server: Str, command: Str) {
  run tmux "-L" $server "-f" /dev/null new-session "-d" "-x" 100 "-y" 30 $command
}

proc last_tick(server: Str) -> Result[Int, Error] {
  let ticks = [line.replace("tick-", with: "") as Int for line in pane_text(server)?.lines() if line.starts_with("tick-")]
  guard ! ticks.is_empty() else { fail f"tmux server {server} shows no ticks" }
  ticks[-1]
}

proc prove_shell() {
  let started = run.text env "-i" "PATH=/usr/bin" sh "-ulc" "cd /usr && env -i /usr/bin/sh -uc 'printf %s \"\$PWD\"'"
  guard started == "/usr" else { fail f"sh started with PWD={started}" }
  report("SHELL", "ok sh -lc runs, and sh sets PWD when its parent gives none")
}

proc prove_rust(desk: Desk) {
  for tool in ["cargo", "rustc", "rustdoc"] {
    let link = process.which(tool)?
    guard link == fp"/usr/bin/{tool}" and link.resolve()? == fp"{NIGHTLY}/bin/{tool}" else { fail f"{tool} is {link}" }
    env ({PATH: f"{NIGHTLY}/bin:/usr/bin:/bin"}) {
      let versioned = process.which(tool)?
      guard versioned == fp"{NIGHTLY}/bin/{tool}" else { fail f"{versioned} shadows the versioned {tool}" }
    }
  }
  let sysroot = (run.text rustc "--print" sysroot).trim()
  guard sysroot == NIGHTLY.display() else { fail f"rustc found the sysroot {sysroot}" }

  let project = fp"{desk.home}/hello"
  run cargo new "--quiet" "--vcs" none $project
  let said = cd (project) { run.text cargo run "--quiet" "--offline" }?
  guard said == "Hello, world!\n" else { fail f"the new project printed {said}" }
  cd (project) { run cargo doc "--quiet" "--offline" }
  guard fp"{project}/target/doc/hello/index.html".exists() else { fail "cargo doc wrote no page" }
  report("RUST", f"ok {(run.text cargo "--version").trim()}; {(run.text rustc "--version").trim()}")
}

# The program that ends here is the only one that ever had the inner session on its terminal.
proc start_and_detach(desk: Desk) {
  let ticker = fp"{desk.home}/ticker.xsh"
  ticker.write("""var tick = 0
while true {
  tick += 1
  print --flush f"tick-{tick}"
  time.sleep(100ms)
}
""")
  open_terminal("outer", f"TMUX= tmux -L work new-session -s kept 'xsh {ticker}'")
  wait_for_text("outer", "tick-3")
  run tmux "-L" outer send-keys C-b d
  wait_for_exit("outer")
  report("TMUX_DETACHED", f"tick={last_tick("work")?}")
}

proc prove_tmux(desk: Desk) {
  run xsh $desk.program start-and-detach
  let clients = run.text tmux "-L" work list-clients
  guard clients.trim() == "" else { fail f"the session still has a client: {clients}" }
  let before = last_tick("work")?
  time.sleep(1s)
  let after = last_tick("work")?
  guard after > before else { fail f"the detached session stopped at {before}" }
  open_terminal("outer", "TMUX= tmux -L work attach-session -t kept")
  wait_for_text("outer", f"tick-{after + 5}")

  run tmux "-L" work new-window
  run tmux "-L" work send-keys "cargo --version" Enter
  wait_for_text("outer", "cargo 1.")
  run tmux "-L" work kill-server
  wait_for_exit("outer")
  report("TMUX", f"ok {(run.text tmux "-V").trim()}; detached at {before}, reattached after {after}; the user's shell runs in a new window")
}

proc prove_editing(desk: Desk) {
  let note = fp"{desk.home}/note.txt"
  open_terminal("editor", f"e {note}")
  wait_for_text("editor", "note.txt")
  run tmux "-L" editor send-keys "written in e"
  wait_for_text("editor", "written in e")
  run tmux "-L" editor send-keys C-s
  wait until note.exists() within 10s every 100ms
  run tmux "-L" editor send-keys C-q
  wait_for_exit("editor")
  let saved = note.read_text()?
  guard saved == "written in e\n" else { fail f"e saved {saved}" }

  let choices = fp"{desk.home}/choices"
  let picked = fp"{desk.home}/picked"
  choices.write("alpha\nbeta\ngamma\n")
  open_terminal("picker", f"fz < {choices} > {picked}")
  wait_for_text("picker", "gamma")
  run tmux "-L" picker send-keys gm
  time.sleep(300ms)
  run tmux "-L" picker send-keys Enter
  wait_for_exit("picker")
  let choice = picked.read_text()?
  guard choice == "gamma\n" else { fail f"fz returned {choice}" }

  let source = fp"{desk.home}/hello/src/main.rs"
  source.write("fn main() {\n    let first = 1;\n    let sum = first + 1;\n    println!(\"{}\", sum);\n}\n")
  run fastermod "--rename" "--apply" first start $source
  let said = cd (fp"{desk.home}/hello") { run.text cargo run "--quiet" "--offline" }?
  guard "let start = 1;" in source.read_text()? and said == "2\n" else { fail f"fastermod left {source.read_text()?}" }
  report("EDITING", f"ok {(run.text e "--version").trim()}; {(run.text fz "--version").trim()}; {(run.text fastermod "--version").trim()}")
}

proc show_github(desk: Desk) {
  let gate = fp"{desk.home}/github.start"
  wait until gate.exists() within 20s every 50ms
  run gh api repos/laputa-systems/xsh
  run gh api repos/laputa-systems/xsh "--jq" .description
  let refused = run.status gh api repos/laputa-systems/xsh/readme
  print f"readme status {refused.shell_code()?}"
  run gh api repos/laputa-systems/xsh/readme "--allow-escape-sequences"
  print --flush "github done"
  time.sleep(20s)
}

proc prove_github(desk: Desk) {
  for name in ["GH_TOKEN", "GITHUB_TOKEN"] {
    guard (env.get(name) ?? "") == "" else { fail f"{name} is set in the guest" }
  }
  let port_file = fp"{desk.home}/github.port"
  let seen = fp"{desk.home}/github.seen"
  let log = fp"{desk.home}/github.log"
  let inputs = desk.program.parent()
  let server = spawn process.command_argv(p"/usr/bin/xsh", ["xsh", f"{inputs}/github_api.xsh", f"{port_file}", f"{seen}"], desk.home, {HOME: desk.home, PATH: "/usr/bin:/bin", XSH_MODULE_PATH: inputs}, stdout: log, stderr: log)?
  defer { let _ = server.cancel(signal: "TERM", kill_after: 5s) }
  wait until port_file.exists() within 20s every 50ms

  env ({GH_HOST: "github.localhost", GH_PAGER: "cat", HTTP_PROXY: f"http://127.0.0.1:{port_file.read_text()?}"}) {
    let answer = run.text gh api repos/laputa-systems/xsh
    let public = json.decode(answer)?
    guard json.get(public, ["full_name"], "").require(Str)? == "laputa-systems/xsh" else { fail "gh returned another repository" }

    let recorded = fp"{desk.home}/github.terminal"
    open_terminal("github", f"xsh {desk.program} show-github")
    run tmux "-L" github pipe-pane f"cat > {recorded}"
    fp"{desk.home}/github.start".write("")
    wait_for_text("github", "github done")
    run tmux "-L" github kill-server
    let shown = recorded.read_text()?
    let parts = shown.split("readme status 1")
    guard parts.len() == 2 else { fail f"gh printed raw text it should refuse: {shown}" }
    guard parts[0].split("^[]0;owned^G^[[31mred").len() == 3 and "refusing to output binary content" in parts[0] else { fail f"gh did not show the control characters as text: {parts[0]}" }
    for raw in [f"{ESCAPE}]0;owned", f"{ESCAPE}[31mred", "\u{9b}"] {
      guard raw not in parts[0] else { fail "gh sent a control sequence from repository content to the terminal" }
    }
    guard f"{ESCAPE}]0;owned" in parts[1] else { fail "the recording does not hold raw bytes, so it proves nothing" }
  }

  let requests = seen.read_lines()?
  guard requests.len() == 5 and [line for line in requests if ! line.ends_with(" credential=false")].is_empty() else { fail f"unexpected requests: {requests.join("; ")}" }
  let kept = [name for name in [".config/gh/hosts.yml", ".netrc", ".git-credentials"] if fp"{desk.home}/{name}".exists()?]
  guard kept.is_empty() else { fail f"the home holds {kept.join(", ")}" }
  report("GH", f"ok {(run.text gh "--version").lines()[0]}; {requests.len()} public requests without a credential")
}

# git runs GIT_SSH_COMMAND through sh. oxish rejects the options git passes to OpenSSH, so git falls back to passing only the host and the command.
proc prove_git_over_ssh(desk: Desk) {
  let work = fp"{desk.home}/ssh"
  work.mkdir()
  work.chmod(0o700)
  let bin = fp"{work}/bin"
  bin.mkdir()
  for name in ["oxish", "oxish-keygen", "oxish-server", "oxish-session"] {
    fs.install(fp"{desk.program.parent()}/oxish/bin/{name}", fp"{bin}/{name}", 0o755)
  }
  run git init "--quiet" "--bare" "-b" main fp"{work}/srv/app.git"
  run fp"{bin}/oxish-keygen" "-f" fp"{work}/key" "-C" drill
  run fp"{bin}/oxish-keygen" "-f" fp"{work}/host" "-C" host
  fp"{work}/authorized_keys".write(f"git-access=\"write\" {fp"{work}/key.pub".read_text()?}", mode: 0o600)
  fp"{work}/known_hosts".write(f"[127.0.0.1]:3078 {fp"{work}/host.pub".read_text()?}")
  let log = fp"{work}/server.log"
  let server = spawn process.command_argv(fp"{bin}/oxish-server", ["oxish-server", "-p", "3078", "--host-key-file", f"{work}/host", "--repo-root", f"{work}/srv", "--git-dir", "/usr/bin", "--authorized-keys", f"{work}/authorized_keys"], work, {PATH: "/usr/bin:/bin"}, stdout: log, stderr: log)?
  defer { let _ = server.cancel(signal: "TERM", kill_after: 5s) }
  let remote = "git@127.0.0.1:app.git"
  let identity = {GIT_AUTHOR_NAME: "Drill", GIT_AUTHOR_EMAIL: "drill@example.invalid", GIT_COMMITTER_NAME: "Drill", GIT_COMMITTER_EMAIL: "drill@example.invalid"}

  env ({...identity, GIT_SSH_COMMAND: f"{bin}/oxish -T -p 3078 -i {work}/key --known-hosts {work}/known_hosts"}) {
    var reached = false
    for _ in range(50) {
      reached = (run.capture --text git ls-remote $remote).status.ok
      break when reached
      time.sleep(100ms)
    }
    guard reached else { fail f"git cannot reach the server: {log.read_text()?}" }
    run git clone "--quiet" $remote fp"{work}/one"
    fp"{work}/one/file".write("pushed over ssh\n")
    run git "-C" fp"{work}/one" add file
    run git "-C" fp"{work}/one" commit "--quiet" "-m" "add file"
    run git "-C" fp"{work}/one" push "--quiet" origin "HEAD:main"
    run git clone "--quiet" $remote fp"{work}/two"
    guard fp"{work}/two/file".read_text()? == "pushed over ssh\n" else { fail "the second clone lacks the pushed file" }

    fp"{work}/known_hosts".write(f"[127.0.0.1]:3078 {fp"{work}/key.pub".read_text()?}")
    let refused = run.capture --text git ls-remote $remote
    guard ! refused.status.ok and "host key mismatch" in refused.stderr else { fail f"a changed host key was not refused: {refused.stderr}" }
  }
  report("SSH", "ok clone, push and clone again with the oxish client; a changed host key is refused")
}

proc main(...argv: List[Str]) {
  let desk = Desk(home: env.path("HOME")?, program: process.script_path()?)
  let action = if argv.is_empty() { "" } else { argv[0] }
  if action == "start-and-detach" {
    start_and_detach(desk)
  } else if action == "show-github" {
    show_github(desk)
  } else {
    prove_shell()
    prove_rust(desk)
    prove_tmux(desk)
    prove_editing(desk)
    prove_github(desk)
    prove_git_over_ssh(desk)
    report("OK", f"uid={unix.id()?.euid}")
  }
}
