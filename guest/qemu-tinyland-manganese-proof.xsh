#!/bin/xsh
##! The browser has no debugging endpoint. QEMU types the address and the form value.
const page = """<!doctype html>
<meta charset="utf-8">
<title>Laputa order</title>
<link rel="icon" href="data:,">
<style>
body { margin:0; background:#33cc66 }
input { width:100%; height:100px; padding:0; border:0; background:#ffcc00; font:32px sans-serif }
button { width:80%; height:200px; margin:72px 10%; background:#cc3366 }
footer { height:36px; background:magenta }
</style>
<form><input id="name" autocomplete="off"><button>Send order</button></form>
<footer></footer>
<script>
const field = document.getElementById('name');
const saved = localStorage.getItem('order');
const receipt = location.pathname === '/receipt';
let offers = 0;
if (receipt) {
  document.title = 'Order receipt';
  document.querySelector('button').textContent = 'Save receipt';
}
if (saved !== null) field.value = saved;
field.focus();
field.addEventListener('keydown', event => {
  if (receipt && event.isTrusted && event.key === 'p') {
    event.preventDefault();
    fetch('/receipt-focused');
  }
});
async function sound() {
  const context = new AudioContext({sampleRate: 48000});
  await context.resume();
  const buffer = context.createBuffer(2, 28800, 48000);
  const left = buffer.getChannelData(0);
  const right = buffer.getChannelData(1);
  for (let i = 0; i < 24000; ++i) {
    left[i] = i % 480 < 240 ? 0.125 : -0.125;
    right[i] = -left[i] / 2;
  }
  const source = context.createBufferSource();
  source.buffer = buffer;
  source.connect(context.destination);
  const ended = new Promise(resolve => source.onended = resolve);
  source.start();
  await ended;
  await context.close();
}
document.querySelector('form').onsubmit = async event => {
  event.preventDefault();
  if (!event.isTrusted || field.value !== 'LAPUTA!') return;
  if (receipt) {
    const link = document.createElement('a');
    link.href = URL.createObjectURL(new Blob(['Order ' + saved]));
    link.download = 'laputa-order.txt';
    link.click();
    fetch('/offer/' + ++offers);
    return;
  }
  await sound();
  localStorage.setItem('order', field.value);
  fetch('/order/' + encodeURIComponent(localStorage.getItem('order'))).then(async response => {
    if (response.ok && await response.text() === 'ok') location.assign('/receipt');
  });
};
requestAnimationFrame(() => requestAnimationFrame(() => {
  if (document.activeElement !== field) return;
  if (receipt) {
    if (document.referrer === location.origin + '/') fetch('/receipt/' + encodeURIComponent(saved));
    if (!document.referrer) fetch('/resumed/' + encodeURIComponent(saved));
  } else {
    fetch(saved === null ? '/focused' : '/restored/' + encodeURIComponent(saved));
  }
}));
</script>"""

const nested = """<!doctype html><link rel=icon href=data:,>
<style>body{margin:0;height:2000px}iframe{display:block;width:100%;height:100vh;border:0}</style>
<iframe srcdoc="<!doctype html>
  <style>body{margin:0;height:2000px}input{width:95%;height:90vh}</style><input id=edit>
  <script>
  let clicked=false, wheels=0;
  edit.onclick=e=>clicked=e.isTrusted;
  edit.oninput=e=>{
    if (clicked && e.isTrusted && document.activeElement===edit && parent.document.activeElement===frameElement)
      parent.fetch('/edit/'+edit.value+'/'+scrollY+'/'+parent.scrollY);
  };
  addEventListener('wheel',e=>{
    if (!e.isTrusted) return;
    const count=++wheels;
    if (count===1) e.preventDefault();
    setTimeout(()=>parent.fetch('/wheel/'+count+'/'+e.deltaY+'/'+scrollY+'/'+parent.scrollY),500);
  },{passive:false});
  </script>"></iframe>
<script>
for (const name of ['click','input','wheel']) addEventListener(name,()=>fetch('/outer/'+name));
requestAnimationFrame(()=>requestAnimationFrame(()=>fetch('/marker'+location.pathname)));
</script>"""

proc reply(connection: TcpConnection) [net, error] -> Result[Str, Error] {
  defer connection.close()
  var head = ""
  while ! ("\r\n\r\n" in head) {
    let part = connection.recv(4096, timeout: 5s)?
    guard ! part.is_empty() and head.byte_len() + part.len() <= 16384 else { fail "expected bounded HTTP headers" }
    head += part as Str
  }
  let words = head.split("\r\n")[0].split(" ")
  guard words.len() == 3 and words[0] == "GET" else { fail "expected an HTTP GET" }
  let path = words[1]
  let body = if path in ["/", "/receipt"] { page } else if path == "/b" {
    nested
  } else if path == "/a" {
    """<!doctype html><link rel=icon href=data:,><script>
    requestAnimationFrame(() => requestAnimationFrame(() => fetch('/marker' + location.pathname)));
    </script>"""
  } else { "ok" }
  let response = f"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {body.byte_len()}\r\nConnection: close\r\n\r\n{body}"
  connection.send(bytes.from_text(response), timeout: 5s)
  path
}

proc expect_pages(listener: TcpListener, expected: List[Str], marker: Str) {
  var pending = expected
  for _ in expected {
    let incoming = listener.accept(timeout: 20s) ?? { fail f"waiting for {marker}: {.message}" }
    let actual = reply(incoming)?
    guard actual in pending else { fail f"unexpected request {actual} during {marker}" }
    p"/dev/console".write(f"LAPUTA_BROWSER_REQUEST {actual}\n")
    pending = [item for item in pending if item != actual]
  }
  p"/dev/console".write(f"{marker}\n")
}

proc browser_proof() [fs, net, process, time, error] {
  let account = user.lookup("laputa")?
  let download = fp"{account.home}/Downloads/laputa-order.txt"
  guard !download.exists() else { fail "order receipt already present" }
  let browser = p"/sys/fs/cgroup/xinit/tinyland/browser"
  let pool = fp"{browser}/renderers"
  let listener = net.listen("127.0.0.1", 18080)?
  defer listener.close()
  let log = p"/var/log/tinyland/current"
  wait until log.exists() and "TINYLAND_TOPLEVEL_MAPPED mapped=1" in log.read_text()? within 60s every 100ms
  let terminal = [entry.pid for entry in process.list()? if entry.status != "Z" and entry.command == "ghostty-custom"]
  guard terminal.len() == 1 else { fail "expected one Ghostty window before browser launch" }
  guard fp"/run/user/{account.uid}/tinyland-wayland-0.sock".exists() else { fail "missing Tinyland desktop" }
  p"/dev/console".write("LAPUTA_TINYLAND_MANGANESE_PROOF_READY\n")
  guard fp"{browser}/memory.max".read_text()?.trim() == "402653184" and fp"{browser}/memory.swap.max".read_text()?.trim() == "0" else {
    fail "unbounded browser session"
  }
  guard fp"{pool}/memory.max".read_text()?.trim() == "268435456" and fp"{pool}/memory.swap.max".read_text()?.trim() == "0" else {
    fail "unbounded renderer pool"
  }
  for attempt in [1, 2, 3] {
    # Restored startup loads the first page before mapping the window.
    if attempt == 3 {
      expect_pages(listener, ["/receipt", "/resumed/LAPUTA!", "/a", "/marker/a"], "LAPUTA_TABS_RESTORED")
    }
    wait until "populated 1" in fp"{pool}/cgroup.events".read_lines()? within 20s every 100ms
    wait until log.read_text()?.split("TINYLAND_TOPLEVEL_MAPPED mapped=2").len() > attempt within 20s every 100ms
    p"/dev/console".write(f"LAPUTA_BROWSER_WINDOW_{attempt}\n")
    if attempt == 2 {
      expect_pages(listener, ["/", "/focused"], "LAPUTA_SECONDARY_EMPTY")
      wait until "populated 0" in fp"{browser}/cgroup.events".read_lines()? within 20s every 100ms
      guard "oom_kill 0" in fp"{browser}/memory.events".read_lines()? else { fail "secondary browser died under memory pressure" }
      p"/dev/console".write("LAPUTA_SECONDARY_STOPPED\n")
      continue
    }
    if attempt == 3 {
      expect_pages(listener, ["/b", "/marker/b"], "LAPUTA_TAB_FORWARD")
      expect_pages(listener, ["/edit/a/0/0"], "LAPUTA_FRAME_EDIT")
      expect_pages(listener, ["/wheel/1/10/0/0"], "LAPUTA_WHEEL_CANCEL")
      expect_pages(listener, ["/wheel/2/10/10/0"], "LAPUTA_FRAME_SCROLL")
      expect_pages(listener, ["/receipt-focused"], "LAPUTA_RECEIPT_FOCUS")
      expect_pages(listener, ["/edit/ac/10/0"], "LAPUTA_FRAME_FOCUS")
    }
    let requests = if attempt == 1 {
      ["/", "/focused", "/order/LAPUTA!", "/receipt", "/receipt/LAPUTA!", "/offer/1", "/offer/2"]
    } else { ["/", "/restored/LAPUTA!"] }
    for expected in requests {
      let incoming = listener.accept(timeout: 20s) ?? { fail f"waiting for {expected}: {.message}" }
      let actual = reply(incoming)?
      guard actual == expected else { fail f"expected {expected}, saw {actual}" }
      p"/dev/console".write(f"LAPUTA_BROWSER_REQUEST {actual}\n")
      if actual == "/focused" {
        p"/dev/console".write("LAPUTA_BROWSER_FIELD_READY\n")
      } else if actual == "/receipt/LAPUTA!" {
        p"/dev/console".write("LAPUTA_PROOF_SCREENSHOT browser-page\nLAPUTA_BROWSER_RECEIPT\n")
      } else if actual == "/offer/2" {
        guard !download.exists() else { fail "receipt saved before approval" }
        p"/dev/console".write("LAPUTA_BROWSER_SAVE_READY\n")
      }
    }
    if attempt == 1 {
      wait until download.exists() within 10s every 100ms
      guard download.read_text()? == "Order LAPUTA!" else { fail "wrong order receipt" }
      guard !("ALSA playback disabled" in log.read_text()?) else { fail "browser could not play through ALSA" }
      p"/dev/console".write("LAPUTA_BROWSER_ORDERED\n")
      expect_pages(listener, ["/a", "/marker/a"], "LAPUTA_TAB_FIRST")
      expect_pages(listener, ["/b", "/marker/b"], "LAPUTA_TAB_SECOND")
      expect_pages(listener, ["/a", "/marker/a"], "LAPUTA_TAB_BACK")
      wait until "populated 0" in fp"{browser}/cgroup.events".read_lines()? within 20s every 100ms
      guard "oom_kill 0" in fp"{browser}/memory.events".read_lines()? else { fail "browser died under memory pressure" }
      p"/dev/console".write("LAPUTA_BROWSER_STOPPED\n")
    }
  }
  guard [entry.pid for entry in process.list()? if entry.status != "Z" and entry.command == "ghostty-custom"] == terminal else {
    fail "closing the browser disturbed the terminal"
  }
}

match browser_proof() {
  Ok(_) => { p"/dev/console".write("LAPUTA_TINYLAND_MANGANESE_PROOF_OK\n") }
  Err(problem) => {
    for path in [p"/proc/asound/cards", p"/proc/asound/pcm", p"/run/xinit/tinyland.json", p"/var/log/tinyland/current", p"/var/log/seatd/current"] {
      if let Ok(text) = path.read_text() {
        p"/dev/console".write(f"{path} {text}\n")
      }
    }
    p"/dev/console".write(f"LAPUTA_TINYLAND_MANGANESE_PROOF_FAILED {problem.message}\n")
  }
}
