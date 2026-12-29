##! Private, protected network selection for the experimental XSH station.
use system.wifi_name as wifi
use system.wifi_wpa_keys as keys

const REQUEST_BYTES = 512
const STORE_BYTES = 1048576

## Only suites supported by a protected station flow may be offered for selection.
export enum Security { Psk, Sae }

## The SSID is the exact unnormalized byte sequence observed on air.
export type Network = {ssid: Bytes, security: Security}

## Join takes a passphrase or null for a saved credential. Never log this value.
export enum Request { Join(Network, Bytes?), Forget(Network), Restart }

## Connect carries a derived PMK for PSK or the original password bytes for SAE.
export enum Action { Connect(Network, Bytes), Remove(Network) }

## Store identity and snapshot at selection time.
export type Revision = {device: Int, directory: Int, contents: Digest?}

## Private pending work. Discard on failure or cancellation.
export type Plan = {action: Action, revision: Revision, prefer: Bool}

## No secret, SSID, or underlying decoder diagnostic is carried by these failures.
export error SavedError = BadRequest | UnsafeStore | InvalidStore | Unavailable | WrongSecurity | MissingCredential | Changed

type WireRequest = {request: Str, ssid: Str?, security: Str?, password: Str?}
type WireEntry = {ssid: Str, security: Str, secret: Str}
type Document = {version: Int, generation: Int, networks: List[WireEntry]}
type Entry = {network: Network, secret: Bytes}
type Snapshot = {revision: Revision, generation: Int, entries: List[Entry]}

pure network_of(hex: Str, security: Str) -> Result[Network, Error] {
  guard let name = wifi.name_of(hex) else { return Err(SavedError.BadRequest()) }
  let suite: Security = match security {
    "psk" => .Psk
    "sae" => .Sae
    else => { return Err(SavedError.BadRequest()) }
  }
  Network(bytes.from_text(name), suite)
}

pure parse_request(raw: Bytes) -> Result[Request, Error] {
  let wire = json.decode(raw as Str)?.require_exact(WireRequest)?
  if wire.request == "restart" and wire.ssid == null and wire.security == null and wire.password == null {
    return .Restart
  }
  let network = network_of(wire.ssid ?? "", wire.security ?? "")?
  match wire.request {
    "join" => .Join(network, if wire.password != null { bytes.from_text(wire.password) } else { null })
    "forget" => {
      guard wire.password == null else { return Err(SavedError.BadRequest()) }
      .Forget(network)
    }
    else => Err(SavedError.BadRequest())
  }
}

## Decode one private control message without propagating parser diagnostics.
export pure decode_request(raw: Bytes) -> Result[Request, Error] {
  guard raw.len() <= REQUEST_BYTES else { return Err(SavedError.BadRequest()) }
  guard let request = parse_request(raw) else { return Err(SavedError.BadRequest()) }
  request
}

## Reads a single bounded JSON request to EOF on stdin.
export proc read_request() [process, net, error] -> Result[Request, Error] {
  var raw = b""
  while raw.len() <= REQUEST_BYTES {
    let chunk = unix.read_fd(0, REQUEST_BYTES + 1 - raw.len())?
    break when chunk.is_empty()
    raw = bytes.concat([raw, chunk])
  }
  decode_request(raw)
}

pure valid_secret(network: Network, secret: Bytes) -> Result[Bool, Error] {
  match network.security {
    Psk => secret.len() == 32 and ! crypto.constant_time_equal(secret, bytes.zero(32)?)
    Sae => ! secret.is_empty() and secret.len() <= REQUEST_BYTES
  }
}

pure decode_store(raw: Bytes, revision: Revision) -> Result[Snapshot, Error] {
  let doc = json.decode(raw as Str)?.require_exact(Document)?
  guard doc.version == 1 and doc.generation > 0 else { return Err(SavedError.InvalidStore()) }
  var seen: Set[Str] = set.empty()
  let entries: List[Entry] = collect {
    for item in doc.networks {
      let network = network_of(item.ssid, item.security)?
      let secret = item.secret.base64_decode()?
      guard item.ssid not in seen and valid_secret(network, secret) else { return Err(SavedError.InvalidStore()) }
      seen = seen.add(item.ssid)
      yield Entry(network:, secret:)
    }
  }
  Snapshot(revision: {...revision, contents: raw.sha256()}, generation: doc.generation, entries:)
}

proc check_private(file: FsRootRegularRead) {
  guard file.uid == applet.current_euid() and file.mode.bit_and(0o7777) == 0o600 and file.nlink == 1 else { return Err(SavedError.UnsafeStore()) }
}

proc read_locked(root: FsRoot, lock: FsLock) -> Result[Snapshot, Error] {
  let folder = root.stat(p".")?
  let held = fs.lock_identity(lock)?
  guard folder.dev == held.dev and folder.ino == held.ino and folder.uid == applet.current_euid() and folder.mode.bit_and(0o7777) == 0o700 else { return Err(SavedError.UnsafeStore()) }
  let revision = Revision(device: held.dev, directory: held.ino, contents: null)
  let listing = root.children(p".")?
  guard listing.enumeration_succeeded else { return Err(SavedError.UnsafeStore()) }
  for child in listing.children {
    continue unless rx"^\.networks\.[A-Za-z0-9]{6}\.tmp$".matches(child.name())
    check_private(root.read_regular(child, max_bytes: STORE_BYTES)?)
    root.remove(child)
    root.fsync(p".")
  }
  match root.read_regular(p"networks", max_bytes: STORE_BYTES) {
    Err(is NotFound) => Snapshot(revision:, generation: 0, entries: [])
    Err(_) => Err(SavedError.UnsafeStore())
    Ok(file) => {
      check_private(file)
      guard let snapshot = decode_store(file.data, revision) else { return Err(SavedError.InvalidStore()) }
      snapshot
    }
  }
}

proc select_action(request: Request, visible: List[Network], snapshot: Snapshot) -> Result[Plan, Error] {
  let revision = snapshot.revision
  match request {
    Restart => {
      for entry in snapshot.entries {
        if entry.network in visible {
          return Plan(action: .Connect(entry.network, entry.secret), revision:, prefer: false)
        }
      }
      Err(SavedError.Unavailable())
    }
    Forget(network) => {
      guard snapshot.entries |> any { .network == network } else { return Err(SavedError.MissingCredential()) }
      Plan(action: .Remove(network), revision:, prefer: false)
    }
    Join(network, password) => {
      guard wifi.name_of(network.ssid.hex()) != null else { return Err(SavedError.BadRequest()) }
      guard network in visible else { return Err(SavedError.Unavailable()) }
      var saved = null
      for entry in snapshot.entries {
        continue unless entry.network.ssid == network.ssid
        guard entry.network.security == network.security else { return Err(SavedError.WrongSecurity()) }
        saved = entry.secret
      }
      if password != null {
        match network.security {
          Psk => {
            guard let text = password.utf8() else { return Err(SavedError.BadRequest()) }
            guard rx"^[ -~]{8,63}$".matches(text) else { return Err(SavedError.BadRequest()) }
            saved = keys.passphrase_pmk(password, network.ssid)?
          }
          Sae => { saved = password }
        }
      }
      guard saved != null else { return Err(SavedError.MissingCredential()) }
      guard valid_secret(network, saved) else { return Err(SavedError.BadRequest()) }
      Plan(action: .Connect(network, saved), revision:, prefer: true)
    }
  }
}

proc load_snapshot(directory: Path) -> Result[Snapshot, Error] {
  let root = fs.open_root(directory)?
  defer root.close()
  let lock = fs.lock(directory)?
  defer fs.unlock(lock)
  read_locked(root, lock)
}

## Preferred protected networks, without credentials. No scan needed for an empty store.
export proc networks(directory: Path) [fs, process, error] -> Result[List[Network], Error] {
  [entry.network for entry in load_snapshot(directory)?.entries]
}

## Resolve an explicit request or restore the most recently preferred visible exact match.
## The caller supplies an existing 0700 directory owned by the service under a trusted parent.
export proc prepare(directory: Path, request: Request, visible: List[Network]) [fs, process, error] -> Result[Plan, Error] {
  select_action(request, visible, load_snapshot(directory)?)
}

## Publish only after the driver confirms the join or tears down the forgotten link.
## A concurrent change invalidates the plan. Close the new link on commit failure.
export proc commit(directory: Path, plan: Plan) [fs, process, error] {
  let root = fs.open_root(directory)?
  defer root.close()
  let lock = fs.lock(directory)?
  defer fs.unlock(lock)
  let current = read_locked(root, lock)?
  guard current.revision == plan.revision else { return Err(SavedError.Changed()) }
  var entries = current.entries
  match plan.action {
    Connect(network, secret) => {
      guard wifi.name_of(network.ssid.hex()) != null and valid_secret(network, secret) else { return Err(SavedError.BadRequest()) }
      guard ! (entries |> any { .network.ssid == network.ssid and .network.security != network.security }) else { return Err(SavedError.WrongSecurity()) }
      return unless plan.prefer
      entries = [Entry(network:, secret:), @[item for item in entries if item.network != network]]
    }
    Remove(network) => { entries = [item for item in entries if item.network != network] }
  }
  let records = [WireEntry(ssid: entry.network.ssid.hex(), security: if entry.network.security == .Psk { "psk" } else { "sae" }, secret: entry.secret.base64()) for entry in entries]
  guard current.generation < 9223372036854775807 else { return Err(SavedError.InvalidStore()) }
  let data = json.encode(Document(version: 1, generation: current.generation + 1, networks: records))?
  guard data.byte_len() <= STORE_BYTES else { return Err(SavedError.InvalidStore()) }
  root.write_atomic(p"networks", data, mode: 0o600, replace: "regular_or_absent")
}
