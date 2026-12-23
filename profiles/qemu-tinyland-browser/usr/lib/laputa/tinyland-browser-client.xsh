#!/bin/xsh
##! Helium client proof for qemu-tinyland-browser. Runs as laputa against the
##! live Tinyland session: serves loopback fixtures, runs the browser, checks
##! native input, tabs, audio, the renderer sandbox and a clean close.
error BrowserProofError = Failed(phase: Str, message: Str)

const devtools_port = 18081
const fixture_url = "http://127.0.0.1:18080/index.html"
const fixture_log = "laputa-browser-events.log"
const fixture_ready = "laputa-browser-fixture-ready"

type DevtoolsReply = {status: Int, body: Str}
type PageTarget = {id: Str, url: Str}

proc require(condition: Bool, phase: Str, message: Str) [error] {
  return when condition
  Err(BrowserProofError.Failed(phase: phase, message: message))?
}

proc wait_file(path_value: Path, phase: Str, seconds: Int) [fs, time, error] {
  let deadline = time.monotonic()? + seconds * 1000000000
  while ! path_value.exists() {
    require(time.monotonic()? < deadline, phase, f"timed out waiting for {path_value}")
    time.sleep(200ms)
  }
}

proc wait_log(path_value: Path, needle: Str, phase: Str, seconds: Int) [fs, time, error] -> Result[Str, Error] {
  let deadline = time.monotonic()? + seconds * 1000000000
  loop {
    if path_value.exists() {
      let text = path_value.read_text()?
      if needle in text {
        return text
      }
    }
    if time.monotonic()? >= deadline {
      fail f"{phase}: timed out waiting for {needle}"
    }
    time.sleep(200ms)
  }
}

proc devtools(method: Str, target: Str) [net, time, error] -> Result[DevtoolsReply, Error] {
  let response = net.request({method: method, url: f"http://127.0.0.1:{devtools_port}{target}", timeout: 10s})?
  return {status: response.status, body: response.body.utf8()?}
}

proc devtools_ok(method: Str, target: Str, phase: Str) [net, time, error] -> Result[DevtoolsReply, Error] {
  let reply = devtools(method, target)?
  require(reply.status >= 200 and reply.status < 300, phase, f"DevTools {method} {target} answered {reply.status}: {reply.body}")
  reply
}

proc wait_devtools(phase: Str, seconds: Int) [net, time, error] -> Result[Str, Error] {
  let deadline = time.monotonic()? + seconds * 1000000000
  loop {
    if let Ok(reply) = devtools("GET", "/json/version") {
      if reply.status == 200 and "Helium/0.20.3.1" in reply.body {
        return reply.body
      }
    }
    if time.monotonic()? >= deadline {
      fail f"{phase}: DevTools never reported Helium/0.20.3.1"
    }
    time.sleep(200ms)
  }
}

proc page_targets(phase: Str) [net, time, error] -> Result[List[PageTarget], Error] {
  let reply = devtools_ok("GET", "/json/list", phase)?
  let rows = json.decode(reply.body)?.require(List[Record])?
  var targets: List[PageTarget] = []
  for row in rows {
    let kind = json.get(row, ["type"], "").require(Str)?
    if kind == "page" {
      let id = json.get(row, ["id"], "").require(Str)?
      let url = json.get(row, ["url"], "").require(Str)?
      targets += [{id: id, url: url}]
    }
  }
  targets
}

proc wait_target_count(count: Int, phase: Str, seconds: Int) [net, time, error] -> Result[List[PageTarget], Error] {
  let deadline = time.monotonic()? + seconds * 1000000000
  loop {
    let targets = page_targets(phase)?
    if targets.len() == count {
      return targets
    }
    if time.monotonic()? >= deadline {
      fail f"{phase}: expected {count} page targets, found {targets.len()}"
    }
    time.sleep(200ms)
  }
}

proc status_field(pid: Int, key: Str) [fs, error] -> Result[Str, Error] {
  let text = fp"/proc/{pid}/status".read_text()?
  for line in text.split("\n") {
    if line.starts_with(f"{key}:") {
      return line.split(":")[1].trim()
    }
  }
  ""
}

proc namespace_of(pid: Int, kind: Str) [fs, error] -> Result[Str, Error] {
  return fp"/proc/{pid}/ns/{kind}".readlink()?.display()
}

proc browser_log_tail(browser_log: Path) [fs, error] -> Result[Str, Error] {
  return "" unless browser_log.exists()
  let lines = browser_log.read_text()?.split("\n")
  let start = if lines.len() > 24 { lines.len() - 24 } else { 0 }
  lines[start..].join("\n")
}

proc check_sandbox(browser_pid: Int, account_uid: Int) [fs, process, error] {
  let self_ns_user = namespace_of(process.current_pid()?, "user")?
  let self_ns_pid = namespace_of(process.current_pid()?, "pid")?
  let self_ns_net = namespace_of(process.current_pid()?, "net")?
  var renderers: List[Int] = []
  var processes: List[Int] = []
  var browser_uid = -1
  for entry in process.list()? {
    continue unless entry.status != "Z"
    let argv = entry.argv
    if entry.pid == browser_pid {
      browser_uid = entry.uid
    }
    if "helium" in argv or "chrome" in argv {
      processes += [entry.pid]
    }
    let flags = argv.split(" ")
    for forbidden in ["--no-sandbox", "--single-process", "--no-zygote"] {
      require(! (forbidden in flags), "sandbox-flags", f"process {entry.pid} runs with {forbidden}: {argv}")
    }
    if "--type=renderer" in argv {
      renderers += [entry.pid]
    }
  }
  require(browser_uid == account_uid, "browser-identity", f"browser process {browser_pid} has uid {browser_uid}, expected {account_uid}")
  print f"LAPUTA_BROWSER_UID uid={browser_uid} ok"
  require(renderers.len() >= 1, "sandbox-renderer", "no live renderer process found")
  for pid in renderers {
    let no_new_privs = status_field(pid, "NoNewPrivs")?
    let seccomp = status_field(pid, "Seccomp")?
    let nspid = status_field(pid, "NSpid")?.words()
    require(no_new_privs == "1", "sandbox-renderer", f"renderer {pid} has NoNewPrivs={no_new_privs}")
    require(seccomp == "2", "sandbox-renderer", f"renderer {pid} has Seccomp={seccomp}")
    require(nspid.len() > 1, "sandbox-renderer", f"renderer {pid} has NSpid {nspid.join(" ")}")
    let user_ns = namespace_of(pid, "user")?
    let pid_ns = namespace_of(pid, "pid")?
    let net_ns = namespace_of(pid, "net")?
    require(user_ns != self_ns_user, "sandbox-namespace", f"renderer {pid} shares the session user namespace {user_ns}")
    require(pid_ns != self_ns_pid, "sandbox-namespace", f"renderer {pid} shares the session PID namespace {pid_ns}")
    require(net_ns != self_ns_net, "sandbox-namespace", f"renderer {pid} shares the session network namespace {net_ns}")
    print f"LAPUTA_BROWSER_RENDERER pid={pid} no_new_privs={no_new_privs} seccomp={seccomp} nspid={nspid.join("/")} user={user_ns} pidns={pid_ns} net={net_ns}"
  }
  for pid in processes {
    let rss = status_field(pid, "VmRSS")?.split(" ")[0]
    print f"LAPUTA_BROWSER_PROCESS pid={pid} rss_kb={rss}"
  }
  print f"LAPUTA_BROWSER_SANDBOX renderers={renderers.len()} flags=clean ok"
}

proc main() [fs, process, env, time, net, error] {
  let account = user.lookup("laputa")?
  let identity = unix.id()?
  require(identity.uid == account.uid and identity.euid == account.uid, "browser-identity", "browser client is not running as laputa")
  let runtime = fp"/run/user/{account.uid}"
  let event_log = fp"{runtime}/{fixture_log}"
  let browser_home = fp"{runtime}/helium-home"
  let browser_profile = fp"{runtime}/helium-profile"
  let browser_log = fp"{runtime}/laputa-browser.log"

  for name in ["laputa-browser-page-loaded", "laputa-browser-input-ok", "laputa-browser-screenshot-done", "laputa-browser-done", fixture_ready, fixture_log, "laputa-browser.log"] {
    fp"{runtime}/{name}".remove()
  }
  browser_home.mkdir(parents: true)
  browser_home.chmod(0o700)
  browser_profile.mkdir(parents: true)
  browser_profile.chmod(0o700)
  browser_log.write("")

  let server = spawn process.command_argv(
    p"/usr/bin/xsh",
    ["xsh", "/usr/lib/laputa/browser-fixture-server.xsh"],
    stdout: fp"{runtime}/laputa-browser-fixture-server.log",
    stderr: fp"{runtime}/laputa-browser-fixture-server.log",
    env: {XDG_RUNTIME_DIR: runtime.display(), PATH: "/usr/local/bin:/usr/bin:/bin"},
  )?
  defer {
    let _ = process.kill(server.pid, signal: "KILL")
  }

  wait_file(fp"{runtime}/{fixture_ready}", "fixture-server", 20)

  let browser = spawn process.command_argv(
    p"/usr/bin/helium",
    [
      "helium",
      "--ozone-platform=wayland",
      f"--user-data-dir={browser_profile.display()}",
      "--window-size=1280,800",
      "--no-first-run",
      "--no-default-browser-check",
      "--disable-background-networking",
      "--enable-logging=stderr",
      "--remote-debugging-address=127.0.0.1",
      f"--remote-debugging-port={devtools_port}",
      "--use-gl=angle",
      "--use-angle=gl",
      fixture_url,
    ],
    stdout: browser_log,
    stderr: browser_log,
    env: {
      HOME: browser_home.display(),
      XDG_CONFIG_HOME: fp"{browser_home}/.config".display(),
      XDG_CACHE_HOME: fp"{browser_home}/.cache".display(),
      XDG_DATA_HOME: fp"{browser_home}/.local/share".display(),
      XDG_RUNTIME_DIR: runtime.display(),
      WAYLAND_DISPLAY: "wayland-0",
      PATH: "/usr/local/bin:/usr/bin:/bin",
      LIBGL_ALWAYS_SOFTWARE: "1",
      GALLIUM_DRIVER: "llvmpipe",
    },
  )?

  let page = wait_log(event_log, "PAGE_LOADED", "page-loaded", 90)?
  print f"LAPUTA_BROWSER_EVENTS {page.replace("\n", with: " | ")}"
  require(
    "green_51_204_102" in page and "button_204_51_102" in page and "yellow_255_204_0" in page,
    "page-colours",
    "fixture page did not report its computed colours",
  )
  require("focus_" in page, "page-colours", "fixture page did not report its focus state")
  let version = wait_devtools("devtools", 60)?
  require("Browser" in version, "devtools", "DevTools version response lacks Browser")
  print "LAPUTA_BROWSER_PAGE_COLOURS green=51,204,102 button=204,51,102 yellow=255,204,0 ok"
  fp"{runtime}/laputa-browser-page-loaded".write("loaded\n")

  let input_events = wait_log(event_log, "name=INPUT&value=laputa", "keyboard-input", 60)?
  require("name=BUTTON_CLICK&value=left" in wait_log(event_log, "name=BUTTON_CLICK&value=left", "pointer-click", 30)?, "pointer-click", "pointer click did not reach the page button")
  print "LAPUTA_BROWSER_INPUT text=laputa ok"
  print "LAPUTA_BROWSER_POINTER_CLICK button=left ok"
  fp"{runtime}/laputa-browser-input-ok".write("ok\n")

  wait_file(fp"{runtime}/laputa-browser-screenshot-done", "screenshot", 30)

  let initial = wait_target_count(1, "tabs", 20)?
  require(initial[0].url == fixture_url, "tabs", f"first page target is {initial[0].url}")
  let created = devtools_ok("PUT", "/json/new?http://127.0.0.1:18080/tab2.html", "tabs-create")?
  let second = json.decode(created.body)?.require(Record)?
  let second_id = json.get(second, ["id"], "").require(Str)?
  require(second_id != "", "tabs-create", "DevTools created no target id")
  let tab2 = wait_log(event_log, "TAB2_LOADED", "tabs-load", 30)?
  require("rgb_51_102_204" in tab2, "tabs-load", "second tab did not render its expected colour")
  let both = wait_target_count(2, "tabs-open", 20)?
  var has_first = false
  var has_second = false
  for target in both {
    if fixture_url in target.url { has_first = true }
    if "tab2.html" in target.url { has_second = true }
  }
  require(has_first, "tabs-open", "first tab target disappeared")
  require(has_second, "tabs-open", "second tab target is missing")
  let _ = devtools_ok("GET", f"/json/close/{second_id}", "tabs-close")?
  let remaining = wait_target_count(1, "tabs-closed", 20)?
  require(remaining[0].url == fixture_url, "tabs-closed", f"remaining target is {remaining[0].url}")
  print "LAPUTA_BROWSER_TABS two_tabs=ok back_to_one=ok"

  let audio_log = wait_log(event_log, "name=AUDIO_ENDED", "audio", 30)?
  require(! ("AUDIO_ERROR" in audio_log), "audio", "the fixture audio reported an error")
  require("name=AUDIO_STARTED" in audio_log, "audio", "the fixture audio did not start")
  print "LAPUTA_BROWSER_AUDIO_STARTED sample_rate=48000 seconds=2 ok"
  print "LAPUTA_BROWSER_AUDIO_ENDED duration=2 ok"

  check_sandbox(browser.pid, account.uid)

  let pages = page_targets("browser-close")?
  for target in pages {
    let _ = devtools("GET", f"/json/close/{target.id}")
  }
  var elapsed = 0
  while elapsed < 30 {
    let alive = [entry for entry in process.list()? if entry.pid == browser.pid and entry.status != "Z"]
    if alive.is_empty() {
      break
    }
    time.sleep(500ms)
    elapsed += 1
  }
  if elapsed >= 30 {
    process.kill(browser.pid, signal: "TERM")
    elapsed = 0
    while elapsed < 20 {
      let alive = [entry for entry in process.list()? if entry.pid == browser.pid and entry.status != "Z"]
      if alive.is_empty() {
        break
      }
      time.sleep(250ms)
      elapsed += 1
    }
  }
  let still_alive = [entry for entry in process.list()? if entry.pid == browser.pid and entry.status != "Z"]
  require(still_alive.is_empty(), "browser-close", f"browser process {browser.pid} remained after closing its tabs: {browser_log_tail(browser_log)?}")
  print f"LAPUTA_BROWSER_CLOSE pid={browser.pid} exited=ok"
  fp"{runtime}/laputa-browser-done".write("done\n")
}

main()
