##! The locked Rust toolchain that builds the pinned Asterinas kernel: fetch and verify its component archives, assemble them, and mount them in the Asterinas dev image.
use cancellable
use setup_inputs

const CHANNEL = rx"^nightly-([0-9]{4}-[0-9]{2}-[0-9]{2})$"
const ARCHIVE_NAME = rx"^[a-z0-9_-]+\.tar\.xz$"
const SHA256 = rx"^[0-9a-f]{64}$"
const HOST = "x86_64-unknown-linux-gnu"

type Archive = {name: Str, sha256: Str}

## The toolchain `rust-toolchain.lock` records. `digest` identifies its channel and archives.
export type Lock = {channel: Str, date: Str, archives: List[Archive], digest: Str}

## Parse the text of `rust-toolchain.lock`: one `channel NAME` row and `archive NAME SHA256` rows.
export proc parse_lock(text: Str) [error] -> Result[Lock, Error] {
  var channel = ""
  var date = ""
  var archives: List[Archive] = []
  for line in setup_inputs.split_lines(text) {
    let words = line.words()
    if words.is_empty() or line.starts_with("#") {
      continue
    }
    if words.len() == 2 and words[0] == "channel" and channel == "" and CHANNEL.matches(words[1]) {
      channel = words[1]
      date = CHANNEL.captures(channel)[1]
    } else if words.len() == 3 and words[0] == "archive" and ARCHIVE_NAME.matches(words[1]) and SHA256.matches(words[2]) {
      archives += [Archive(name: words[1], sha256: words[2])]
    } else {
      fail f"invalid row in rust-toolchain.lock: {line}"
    }
  }
  if channel == "" or archives.is_empty() {
    fail "rust-toolchain.lock must name a dated nightly channel and its archives"
  }
  let rows = [f"{item.name} {item.sha256}\n" for item in archives].join("")
  Ok(Lock(channel:, date:, archives:, digest: hash.sha256(bytes.from_text(f"{channel}\n{rows}")).hex()))
}

## Read the lock beside `inputs.lock`, refusing it when the kernel's `rust-toolchain.toml` names another `channel`.
export proc read_lock(repo_root: Path, channel: Str) [fs, error] -> Result[Lock, Error] {
  let lock = fp"{repo_root}/infra/asterinas/rust-toolchain.lock"
  if !lock.exists()? {
    fail f"Rust toolchain lock is missing: {lock}"
  }
  let parsed = parse_lock(lock.read_text()?)?
  if parsed.channel != channel {
    fail f"Asterinas source needs Rust {channel}, but rust-toolchain.lock provides {parsed.channel}; update the lock with the kernel pin"
  }
  Ok(parsed)
}

## The assembled toolchain directory for `lock`.
export pure directory(lock: Lock, cache_dir: Path) -> Path {
  cache_dir / f"rust-toolchain/{lock.channel}/{lock.digest}"
}

## The docker arguments that make the assembled toolchain the dev image's Rust.
## `RUSTUP_AUTO_INSTALL=0` keeps rustup from downloading components the kernel's `rust-toolchain.toml` lists and the lock omits.
export pure docker_args(lock: Lock, cache_dir: Path) -> List[Str] {
  [
    "--mount", f"type=bind,src={directory(lock, cache_dir)},dst=/root/.rustup/toolchains/{lock.channel}-{HOST},readonly",
    "--env", f"RUSTUP_TOOLCHAIN={lock.channel}",
    "--env", "RUSTUP_AUTO_INSTALL=0",
  ]
}

proc download(item: Archive, url: Str, scratch: Path, path: Path) [fs, process, io, time, error] -> Result[Unit, Error] {
  let partial = scratch / item.name
  let status = cancellable.run_container(
    "",
    [
      "curl", "--proto", "=https", "--proto-redir", "=https", "--retry", "3", "--fail", "--location",
      "--silent", "--show-error", url, "--output", f"{partial}",
    ],
  )?
  if status != 0 {
    fail f"could not fetch Rust archive {item.name} from {url}"
  }
  let found = setup_inputs.file_sha256(partial)?
  if found != item.sha256 {
    fail f"Rust archive checksum mismatch for {item.name}: expected {item.sha256}, found {found}"
  }
  partial.rename(to: path, overwrite: true)
}

## Verify every locked archive and return the toolchain directory assembled from them. Only `fetch` may use the network.
export proc prepare(lock: Lock, cache_dir: Path, fetch: Bool) [fs, process, io, time, error] -> Result[Path, Error] {
  let toolchain = directory(lock, cache_dir)
  let archives = toolchain.parent()
  archives.mkdir(parents: true)?
  let scratch_handle = fs.tempdir_in(archives)?
  let scratch = scratch_handle.host_path()?
  for item in lock.archives {
    let path = archives / item.name
    if !path.exists()? {
      if !fetch {
        fail f"Rust archive {item.name} is not fetched; run make asterinas-fetch"
      }
      download(item, f"https://static.rust-lang.org/dist/{lock.date}/{item.name}", scratch, path)?
    }
    let found = setup_inputs.file_sha256(path)?
    if found != item.sha256 {
      fail f"Rust archive checksum mismatch for {item.name}: expected {item.sha256}, found {found}; remove {path} and run make asterinas-fetch"
    }
  }
  if !toolchain.exists()? {
    let staging = scratch / "toolchain"
    for item in lock.archives {
      archive.extract(archives / item.name, staging, .Tar, compression: .Xz, strip_components: 2, collision: .Replace)?
    }
    staging.rename(to: toolchain)?
  }
  Ok(toolchain)
}
