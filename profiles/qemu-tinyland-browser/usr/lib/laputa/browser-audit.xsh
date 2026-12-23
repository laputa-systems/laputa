#!/bin/xsh
##! Checks on a running browser and on what it asked the network for, shared by the profiles that start one:
##!   browser-audit.xsh processes        every live browser process, run by the browser's own user outside its namespaces
##!   browser-audit.xsh requests NETLOG  the hosts named in the net log of a browser that has exited
const BUNDLE = "/usr/lib/chromium/"
const ANGLE = ["/usr/lib/chromium/libEGL.so", "/usr/lib/chromium/libGLESv2.so"]
const FORBIDDEN_FLAGS = ["--no-sandbox", "--single-process", "--no-zygote", "--disable-gpu-sandbox", "--disable-seccomp-filter-sandbox", "--disable-namespace-sandbox"]
const GRAPHICS_LIBRARY = rx"/(libEGL|libGLES|libgbm|libgallium|libgldispatch|dri_gbm)[^/]*$"
const REQUESTED_HOST = rx"""(https?|wss?)://([^/:;?#"\\ ]+)"""
const LOOPBACK = "127.0.0.1"

type Browser = {pid: Int, uid: Int, argv: Str}

proc browser_processes() -> Result[List[Browser], Error] {
  [{pid: entry.pid, uid: entry.uid, argv: entry.argv} for entry in process.list()? if entry.status != "Z" and entry.command.starts_with("chrome")]
}

proc status_field(pid: Int, key: Str) -> Result[Str, Error] {
  for line in fp"/proc/{pid}/status".read_text()?.split("\n") {
    return line.split(":")[1].trim() when line.starts_with(f"{key}:")
  }

  fail f"/proc/{pid}/status has no {key}"
}

proc namespace_of(pid: Int, kind: Str) -> Result[Str, Error] {
  fp"/proc/{pid}/ns/{kind}".readlink()?.display()
}

proc check_renderer(renderer: Browser) {
  let pid = renderer.pid
  let no_new_privs = status_field(pid, "NoNewPrivs")?
  let seccomp = status_field(pid, "Seccomp")?
  let nspid = status_field(pid, "NSpid")?.words()
  guard no_new_privs == "1" else { fail f"renderer {pid} has NoNewPrivs={no_new_privs}" }
  guard seccomp == "2" else { fail f"renderer {pid} has Seccomp={seccomp}" }
  guard nspid.len() > 1 else { fail f"renderer {pid} has NSpid {nspid.join(" ")}" }
  for kind in ["user", "pid", "net"] {
    let namespace = namespace_of(pid, kind)?
    guard namespace != namespace_of(process.current_pid()?, kind)? else { fail f"renderer {pid} shares the session's {kind} namespace {namespace}" }
  }
  print f"LAPUTA_BROWSER_RENDERER pid={pid} no_new_privs={no_new_privs} seccomp={seccomp} nspid={nspid.join("/")} user={namespace_of(pid, "user")?} pidns={namespace_of(pid, "pid")?} net={namespace_of(pid, "net")?}"
}

# Which graphics libraries a process maps. ANGLE's two come from the browser's bundle and every other one from the system's Mesa.
proc graphics_libraries(pid: Int) -> Result[List[Str], Error] {
  var found: List[Str] = []
  for line in fp"/proc/{pid}/maps".read_text()?.split("\n") {
    let fields = line.words()
    continue unless fields.len() >= 6 and GRAPHICS_LIBRARY.matches(fields[5]) and fields[5] not in found
    found += [fields[5]]
  }
  for library in found {
    guard library in ANGLE or ! library.starts_with(BUNDLE) else { fail f"process {pid} maps the bundled {library}" }
    guard library.starts_with("/usr/lib/") else { fail f"process {pid} maps {library}, which is outside the system's libraries" }
  }
  found
}

proc check_processes() {
  let uid = unix.id()?.uid
  let browsers = browser_processes()?
  guard ! browsers.is_empty() else { fail "no browser is running" }
  for browser in browsers {
    guard browser.uid == uid else { fail f"browser process {browser.pid} has uid {browser.uid}, expected {uid}" }
    for flag in browser.argv.split(" ") {
      guard flag not in FORBIDDEN_FLAGS else { fail f"process {browser.pid} runs with {flag}: {browser.argv}" }
    }
    print f"LAPUTA_BROWSER_PROCESS pid={browser.pid} rss_kb={status_field(browser.pid, "VmRSS")?.split(" ")[0]}"
  }

  let renderers = [browser for browser in browsers if "--type=renderer" in browser.argv]
  guard ! renderers.is_empty() else { fail "no live renderer process found" }
  for renderer in renderers {
    check_renderer(renderer)
    # Chromium starts its renderers with this flag when the GPU process cannot composite.
    guard "--disable-gpu-compositing" not in renderer.argv else { fail f"renderer {renderer.pid} composites in software" }
  }
  print f"LAPUTA_BROWSER_SANDBOX renderers={renderers.len()} uid={uid} flags=clean ok"

  let gpus = [browser for browser in browsers if "--type=gpu-process" in browser.argv]
  guard gpus.len() == 1 else { fail f"expected one GPU process, found {gpus.len()}" }
  let gpu = gpus[0]
  let seccomp = status_field(gpu.pid, "Seccomp")?
  guard seccomp == "2" else { fail f"GPU process {gpu.pid} has Seccomp={seccomp}" }
  let libraries = graphics_libraries(gpu.pid)?
  guard ! [library for library in libraries if library.starts_with("/usr/lib/libgallium-")].is_empty() else { fail f"GPU process {gpu.pid} does not use the system's Mesa: {libraries.join(" ")}" }
  print "LAPUTA_BROWSER_COMPOSITING renderers=gpu ok"
  print f"LAPUTA_BROWSER_GPU_LIBRARIES pid={gpu.pid} seccomp={seccomp} {libraries.join(" ")}"
}

proc check_requests(net_log: Path) {
  let text = net_log.read_text()?
  guard "\"events\"" in text else { fail f"{net_log} is not a net log" }
  var hosts: List[Str] = []
  for found in REQUESTED_HOST.find(text) {
    let host = REQUESTED_HOST.captures(found.text)[2]
    hosts += [host] when host not in hosts
  }
  let others = [host for host in hosts if host != LOOPBACK]
  guard others.is_empty() else { fail f"the browser asked for hosts nobody requested: {others.join(" ")}" }
  print f"LAPUTA_BROWSER_REQUESTS log_bytes={text.byte_len()} hosts={hosts.join(",")} ok"
}

proc main(...argv: List[Str]) [fs, process, error] {
  match argv {
    ["processes"] => check_processes()
    ["requests", net_log] => check_requests(fp"{net_log}")
    else => { fail "usage: browser-audit.xsh processes | requests NETLOG" }
  }
}

main(@args)
