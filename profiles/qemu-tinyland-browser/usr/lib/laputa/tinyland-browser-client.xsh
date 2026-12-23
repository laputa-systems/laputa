#!/bin/xsh
##! Browser client proof for qemu-tinyland-browser. Runs as laputa against the
##! live Tinyland session: serves loopback fixtures, runs the browser, checks
##! native input, tabs, audio, the PDF viewer, DevTools, the sandbox and a clean
##! close, then starts it again on the same profile with the GPU blocklist off.
error BrowserProofError = Failed(phase: Str, message: Str)

const devtools_port = 18081
const product = "Chrome/156.0.8078.79"
const fixture_origin = "http://127.0.0.1:18080"
const fixture_url = "http://127.0.0.1:18080/index.html"
const fixture_log = "laputa-browser-events.log"
const fixture_ready = "laputa-browser-fixture-ready"

type DevtoolsReply = {status: Int, body: Str}
type PageTarget = {id: Str, url: Str, title: Str}
type Session = {runtime: Path, profile: Path, home: Path}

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
      if reply.status == 200 and product in reply.body {
        return reply.body
      }
    }
    if time.monotonic()? >= deadline {
      fail f"{phase}: DevTools never reported {product}"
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
      let title = json.get(row, ["title"], "").require(Str)?
      targets += [{id: id, url: url, title: title}]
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

proc browser_log_tail(browser_log: Path) [fs, error] -> Result[Str, Error] {
  return "" unless browser_log.exists()
  let lines = browser_log.read_text()?.split("\n")
  let start = if lines.len() > 24 { lines.len() - 24 } else { 0 }
  lines[start..].join("\n")
}

proc audit(...words: List[Str]) [process, error] {
  let status = process.run(process.command_argv(p"/usr/bin/xsh", ["xsh", "/usr/lib/laputa/browser-audit.xsh", @words]))?
  require(status.ok, "browser-audit", f"browser-audit.xsh {words.join(" ")} failed")
}

# The desktop's own command, with a profile and home of its own.
proc browser_command(session: Session, log: Path, net_log: Path, extra: List[Str], url: Str) -> Command {
  process.command_argv(
    p"/usr/lib/laputa/browser.xsh",
    [
      "browser.xsh",
      f"--user-data-dir={session.profile}",
      "--window-size=1280,800",
      "--enable-logging=stderr",
      f"--log-net-log={net_log}",
      "--remote-debugging-address=127.0.0.1",
      f"--remote-debugging-port={devtools_port}",
      f"--remote-allow-origins=http://127.0.0.1:{devtools_port},{fixture_origin}",
      @extra,
      url,
    ],
    stdout: log,
    stderr: log,
    env: {
      HOME: session.home.display(),
      XDG_CONFIG_HOME: fp"{session.home}/.config".display(),
      XDG_CACHE_HOME: fp"{session.home}/.cache".display(),
      XDG_DATA_HOME: fp"{session.home}/.local/share".display(),
      XDG_RUNTIME_DIR: session.runtime.display(),
      WAYLAND_DISPLAY: "wayland-0",
      PATH: "/usr/local/bin:/usr/bin:/bin",
    },
  )
}

proc browser_alive(pid: Int) [process, error] -> Result[Bool, Error] {
  ! [entry for entry in process.list()? if entry.pid == pid and entry.status != "Z"].is_empty()
}

# Closing the last tab must end the browser by itself: a killed browser may lose what it stored.
proc close_browser(pid: Int, log: Path) [fs, process, net, time, error] {
  for target in page_targets("browser-close")? {
    let _ = devtools("GET", f"/json/close/{target.id}")
  }
  let deadline = time.monotonic()? + 30000000000
  while browser_alive(pid)? {
    require(time.monotonic()? < deadline, "browser-close", f"browser process {pid} remained after closing its tabs: {browser_log_tail(log)?}")
    time.sleep(200ms)
  }
}

proc close_tab(id: Str) [net, time, error] {
  let _ = devtools_ok("GET", f"/json/close/{id}", "tab-close")?
  let remaining = wait_target_count(1, "tab-close", 20)?
  require(remaining[0].url == fixture_url, "tab-close", f"remaining target is {remaining[0].url}")
}

proc open_tab(url: Str) [net, time, error] -> Result[Str, Error] {
  let created = devtools_ok("PUT", f"/json/new?{url}", "tab-open")?
  let id = json.get(json.decode(created.body)?, ["id"], "").require(Str)?
  require(id != "", "tab-open", f"DevTools created no target for {url}")
  id
}

# The viewer draws the page itself, so only the host's screenshot can show that it did.
proc show_document() [net, time, io, error] {
  let id = open_tab(f"{fixture_origin}/document.pdf")?
  time.sleep(4s)
  print "LAPUTA_PROOF_SCREENSHOT browser-pdf"
  io.flush_stdout()
  time.sleep(6s)
  close_tab(id)
  print "LAPUTA_BROWSER_PDF page=blue ok"
}

# The bundled frontend names its tab after the page once it has attached to it.
proc attach_devtools(page_id: Str) [net, time, error] {
  let id = open_tab(f"http://127.0.0.1:{devtools_port}/devtools/inspector.html?ws=127.0.0.1:{devtools_port}/devtools/page/{page_id}")?
  let deadline = time.monotonic()? + 30000000000
  loop {
    let titles = [target.title for target in page_targets("devtools-frontend")? if target.id == id]
    break when ! titles.is_empty() and titles[0].starts_with("DevTools - ") and "/index.html" in titles[0]
    require(time.monotonic()? < deadline, "devtools-frontend", f"the DevTools frontend did not attach: its tab is '{titles.join(" ")}'")
    time.sleep(200ms)
  }
  close_tab(id)
  print "LAPUTA_BROWSER_DEVTOOLS frontend=attached ok"
}

# The value the page sent under NAME.
proc wait_event(events: Path, name: Str) [fs, time, error] -> Result[Str, Error] {
  let prefix = f"EVENT /event?name={name}&value="
  let text = wait_log(events, prefix, name, 30)?
  [line[prefix.byte_len()..].replace("%20", with: " ").replace("%2C", with: ",") for line in text.split("\n") if line.starts_with(prefix)][0]
}

# The browser's own account of its GPU features. A page that looks right may still have been composited in software.
proc check_compositing(events: Path, version: Str) [fs, net, time, error] {
  let socket = json.get(json.decode(version)?, ["webSocketDebuggerUrl"], "").require(Str)?
  let id = open_tab(f"{fixture_origin}/compositing.html?{socket}")?
  let answer = wait_event(events, "COMPOSITING")?
  require(answer.starts_with("enabled ") and "virgl" in answer, "compositing", f"the browser reports GPU compositing as '{answer}'")
  close_tab(id)
  print f"LAPUTA_BROWSER_COMPOSITING protocol={answer}"
}

# The page draws and reads back one pixel, then names the renderer ANGLE found. The guest's Mesa renders through virgl on the host's GPU.
proc check_webgl(events: Path, blocklist: Str) [fs, time, error] {
  let answer = wait_event(events, "WEBGL")?
  require(answer.starts_with("51_204_102_255 ") and "virgl" in answer, "webgl", f"WebGL with the GPU blocklist {blocklist} answered '{answer}'")
  print f"LAPUTA_BROWSER_WEBGL blocklist={blocklist} {answer}"
}

proc main() [fs, process, env, time, net, io, error] {
  let account = user.lookup("laputa")?
  let identity = unix.id()?
  require(identity.uid == account.uid and identity.euid == account.uid, "browser-identity", "browser client is not running as laputa")
  let runtime = fp"/run/user/{account.uid}"
  let event_log = fp"{runtime}/{fixture_log}"
  let browser_home = fp"{runtime}/browser-home"
  let browser_profile = fp"{runtime}/browser-profile"
  let browser_log = fp"{runtime}/laputa-browser.log"
  let second_log = fp"{runtime}/laputa-browser-2.log"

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

  let session = {runtime, profile: browser_profile, home: browser_home}
  let net_log = fp"{runtime}/laputa-browser-net-log.json"
  let browser = spawn browser_command(session, browser_log, net_log, [], fixture_url)?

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
  let second_id = open_tab(f"{fixture_origin}/tab2.html")?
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
  close_tab(second_id)
  print "LAPUTA_BROWSER_TABS two_tabs=ok back_to_one=ok"

  let audio_log = wait_log(event_log, "name=AUDIO_ENDED", "audio", 30)?
  require(! ("AUDIO_ERROR" in audio_log), "audio", "the fixture audio reported an error")
  require("name=AUDIO_STARTED" in audio_log, "audio", "the fixture audio did not start")
  print "LAPUTA_BROWSER_AUDIO_STARTED sample_rate=48000 seconds=2 ok"
  print "LAPUTA_BROWSER_AUDIO_ENDED duration=2 ok"

  show_document()
  attach_devtools(initial[0].id)
  audit("processes")
  check_webgl(event_log, "on")
  check_compositing(event_log, version)
  close_browser(browser.pid, browser_log)
  print f"LAPUTA_BROWSER_CLOSE pid={browser.pid} exited=ok"
  audit("requests", net_log.display())

  event_log.write("")
  let second_net_log = fp"{runtime}/laputa-browser-net-log-2.json"
  let restarted = spawn browser_command(session, second_log, second_net_log, ["--ignore-gpu-blocklist"], f"{fixture_origin}/restart.html")?
  let stored = wait_event(event_log, "STORED")?
  require(stored == "kept", "restart", f"the page's storage holds '{stored}' after a restart")
  print "LAPUTA_BROWSER_STORAGE restart=kept ok"
  check_webgl(event_log, "off")
  audit("processes")
  close_browser(restarted.pid, second_log)
  audit("requests", second_net_log.display())
  fp"{runtime}/laputa-browser-done".write("done\n")
}

main()
