#!/bin/xsh
##! The root step of the wifi command, which runs it through doas. Its only input is one JSON request on standard input, because an argument would show the password to every user.
use wifi

const REQUEST_BYTES = 512

type Request = {request: Str, ssid: Str?, password: Str?}

proc read_request() -> Result[Request, Error] {
  var text = b""
  while text.len() <= REQUEST_BYTES {
    let part = unix.read_fd(0, REQUEST_BYTES + 1 - text.len())?
    break when part.is_empty()
    text = bytes.concat([text, part])
  }
  guard text.len() <= REQUEST_BYTES else { fail "the request is too long" }
  # An error of the decoder can quote what it read, and that can be a password.
  match read_json(text) {
    Ok(request) => request
    Err(_) => { fail "the request is not one that wifi makes" }
  }
}

proc read_json(text: Bytes) -> Result[Request, Error] {
  json.decode(text.utf8()?)?.require_exact(Request)?
}

pure word_of(protection: wifi.Protection) -> Str {
  match protection {
    wifi.Open => "open"
    wifi.Password => "password"
    wifi.Other => "other"
  }
}

proc serve(asked: Request) {
  match asked.request {
    "look" => {
      let seen = wifi.look()?
      let networks = [{ssid: network.ssid, signal: network.signal, protection: word_of(network.protection)} for network in seen.networks]
      print (json.encode({networks, saved: seen.saved, connected: seen.connected})?)
    }
    "join" => wifi.join(asked.ssid ?? "", asked.password)
    "forget" => {
      guard wifi.forget(asked.ssid ?? "")? else { fail "no such network is saved" }
    }
    else => { fail "the request is look, join or forget" }
  }
}

proc main() [fs, net, process, time, error, io] {
  let served = match read_request() {
    Ok(asked) => {
      let turn = fs.lock(p"/run/laputa-wifi.lock", mode: 0o600)?
      defer fs.unlock(turn)
      serve(asked)
    }
    Err(problem) => Err(problem)
  }
  if let Err(problem) = served {
    eprint f"wifi: {problem.message}"
    exit 1
  }
}
main()
