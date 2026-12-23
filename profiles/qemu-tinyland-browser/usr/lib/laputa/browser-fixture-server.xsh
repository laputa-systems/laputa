#!/bin/xsh
##! Loopback fixture server for the browser guest proof. It serves the known
##! colour page and appends page events to the session event log.
const listen_host = "127.0.0.1"
const listen_port = 18080
const event_log_name = "laputa-browser-events.log"
const ready_name = "laputa-browser-fixture-ready"

const index_page = """<!doctype html>
<meta charset="utf-8">
<title>Laputa browser fixture</title>
<style>
  html, body { margin: 0; width: 100%; height: 100%; overflow: hidden; background: rgb(51, 204, 102); }
  #text { position: fixed; left: 0; top: 0; width: 100vw; height: 160px; border: 0; background: rgb(255, 204, 0); color: rgb(0, 0, 0); font: 40px sans-serif; }
  #button { position: fixed; left: 100px; top: 220px; width: 1080px; height: 420px; border: 0; background: rgb(204, 51, 102); color: rgb(255, 255, 255); font: 40px sans-serif; }
</style>
<input id="text" autofocus>
<button id="button">fixture</button>
<script src="/fixture.js"></script>
<script>
const input = document.getElementById('text');
const button = document.getElementById('button');
input.focus();
localStorage.setItem('laputa', 'kept');
send('WEBGL', webgl());
setTimeout(() => send('PAGE_LOADED', 'green_51_204_102_button_204_51_102_yellow_255_204_0_focus_' + (document.activeElement === input ? '1' : '0')), 100);
input.addEventListener('focus', () => send('INPUT_FOCUS', 'yes'));
input.addEventListener('input', () => send('INPUT', input.value));
input.addEventListener('keydown', event => send('KEY', event.key));
button.addEventListener('click', () => {
  send('BUTTON_CLICK', 'left');
  playAudio().catch(error => send('AUDIO_ERROR', String(error)));
});
async function playAudio() {
  const sampleRate = 48000;
  const seconds = 2;
  const count = sampleRate * seconds;
  const buffer = new ArrayBuffer(44 + count * 2);
  const view = new DataView(buffer);
  const write = (offset, text) => { for (let i = 0; i < text.length; i++) view.setUint8(offset + i, text.charCodeAt(i)); };
  write(0, 'RIFF');
  view.setUint32(4, 36 + count * 2, true);
  write(8, 'WAVE');
  write(12, 'fmt ');
  view.setUint32(16, 16, true);
  view.setUint16(20, 1, true);
  view.setUint16(22, 1, true);
  view.setUint32(24, sampleRate, true);
  view.setUint32(28, sampleRate * 2, true);
  view.setUint16(32, 2, true);
  view.setUint16(34, 16, true);
  write(36, 'data');
  view.setUint32(40, count * 2, true);
  for (let i = 0; i < count; i++) view.setInt16(44 + i * 2, Math.round(8000 * Math.sin(2 * Math.PI * 440 * i / sampleRate)), true);
  const audio = new Audio(URL.createObjectURL(new Blob([buffer], {type: 'audio/wav'})));
  audio.style.display = 'none';
  document.body.appendChild(audio);
  audio.addEventListener('ended', () => send('AUDIO_ENDED', String(audio.duration)));
  audio.addEventListener('error', () => send('AUDIO_ERROR', String(audio.error)));
  send('AUDIO_STARTED', 'wav');
  await audio.play();
  send('AUDIO_PLAYING', String(audio.currentTime));
}
</script>
"""

const restart_page = """<!doctype html>
<meta charset="utf-8">
<title>Laputa browser restart</title>
<script src="/fixture.js"></script>
<script>
send('STORED', localStorage.getItem('laputa') || 'none');
send('WEBGL', webgl());
</script>
"""

# Asks the browser itself, over the DevTools protocol, how it composites. The query names the browser's DevTools socket.
const compositing_page = """<!doctype html>
<meta charset="utf-8">
<title>Laputa browser compositing</title>
<script src="/fixture.js"></script>
<script>
const socket = new WebSocket(location.search.slice(1));
socket.onopen = () => socket.send(JSON.stringify({id: 1, method: 'SystemInfo.getInfo'}));
socket.onerror = () => send('COMPOSITING', 'unreachable');
socket.onmessage = message => {
  const gpu = JSON.parse(message.data).result.gpu;
  send('COMPOSITING', gpu.featureStatus.gpu_compositing + ' raster ' + gpu.featureStatus.rasterization + ' ' + gpu.auxAttributes.glRenderer);
};
</script>
"""

const page_script = """const send = (name, value) => fetch('/event?name=' + name + '&value=' + encodeURIComponent(value)).catch(() => {});
function webgl() {
  const gl = document.createElement('canvas').getContext('webgl');
  if (!gl) return 'none';
  gl.clearColor(0.2, 0.8, 0.4, 1);
  gl.clear(gl.COLOR_BUFFER_BIT);
  const pixel = new Uint8Array(4);
  gl.readPixels(0, 0, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, pixel);
  const info = gl.getExtension('WEBGL_debug_renderer_info');
  return pixel.join('_') + ' ' + gl.getParameter(info ? info.UNMASKED_RENDERER_WEBGL : gl.RENDERER);
}
"""

const tab2_page = """<!doctype html>
<meta charset="utf-8">
<title>Laputa second tab</title>
<body style="background: rgb(51, 102, 204)">
<script>
fetch('/event?name=TAB2_LOADED&value=rgb_51_102_204').catch(() => {});
</script>
"""

# One Letter page filled with the second tab's blue.
pure document() -> Str {
  let fill = "0.2 0.4 0.8 rg 0 0 612 792 re f"
  let objects = [
    "<< /Type /Catalog /Pages 2 0 R >>",
    "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
    "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R >>",
    f"<< /Length {fill.byte_len()} >>\nstream\n{fill}\nendstream",
  ]
  var text = "%PDF-1.4\n"
  var table = "xref\n0 5\n0000000000 65535 f \n"
  for index in range(objects.len()) {
    let offset = f"{text.byte_len()}"
    table += f"{"0000000000"[offset.byte_len()..]}{offset} 00000 n \n"
    text += f"{index + 1} 0 obj\n{objects[index]}\nendobj\n"
  }
  f"{text}{table}trailer\n<< /Size 5 /Root 1 0 R >>\nstartxref\n{text.byte_len()}\n%%EOF\n"
}

proc append_line(log: Path, line: Str) [fs, error] {
  let existing = if log.exists() { log.read_text()? } else { "" }
  log.write(f"{existing}{line}\n")
}

proc send_text(connection: TcpConnection, status: Str, content_type: Str, body: Str) [net, error] {
  let payload = bytes.from_text(body)
  let head = f"HTTP/1.1 {status}\r\nContent-Type: {content_type}\r\nContent-Length: {payload.len()}\r\nConnection: close\r\n\r\n"
  connection.send(bytes.concat([bytes.from_text(head), payload]), timeout: 10s)
}

proc serve(connection: TcpConnection, log: Path) [fs, net, time, error] {
  var head = ""
  within 10s {
    while ! ("\r\n\r\n" in head) {
      let part = connection.recv(4096, timeout: 5s)?
      head += part.utf8() ?? ""
      break when part.is_empty()
    }
  }
  let request_line = head.split("\r\n")[0]
  let words = request_line.split(" ")
  let target = if words.len() >= 2 { words[1] } else { "" }

  append_line(log, f"REQUEST {target}")?
  if target == "/" or target == "/index.html" {
    send_text(connection, "200 OK", "text/html; charset=utf-8", index_page)?
  } else if target == "/tab2.html" {
    send_text(connection, "200 OK", "text/html; charset=utf-8", tab2_page)?
  } else if target == "/restart.html" {
    send_text(connection, "200 OK", "text/html; charset=utf-8", restart_page)?
  } else if target.starts_with("/compositing.html?") {
    send_text(connection, "200 OK", "text/html; charset=utf-8", compositing_page)?
  } else if target == "/fixture.js" {
    send_text(connection, "200 OK", "text/javascript", page_script)?
  } else if target == "/document.pdf" {
    send_text(connection, "200 OK", "application/pdf", document())?
  } else if target.starts_with("/event?") {
    append_line(log, f"EVENT {target}")?
    send_text(connection, "200 OK", "text/plain", "ok")?
  } else {
    send_text(connection, "404 Not Found", "text/plain", "missing")?
  }
  connection.close()
}

proc main() [fs, net, time, env, error] {
  let runtime_value = (e"XDG_RUNTIME_DIR" ?? "").trim()
  guard runtime_value != "" else { fail "fixture server needs XDG_RUNTIME_DIR" }
  let runtime = fp"{runtime_value}"
  let log = fp"{runtime}/{event_log_name}"
  log.write("")
  let listener = net.listen(listen_host, listen_port)?
  fp"{runtime}/{ready_name}".write("ready\n")
  defer listener.close()
  loop {
    match listener.accept(timeout: 250ms) {
      Ok(connection) => {
        match serve(connection, log) {
          Ok(_) => {}
          Err(error) => {
            append_line(log, f"ERROR {error.message}")?
            connection.close()
          }
        }
      }
      Err(_) => {}
    }
  }
}

main()
